import Foundation
import SwiftData
import XCTest
@testable import MyTunnelDomain

@available(macOS 14, *)
final class SwiftDataStoreTests: XCTestCase {

    // MARK: - Helpers

    private func makeStore(file: StaticString = #file, line: UInt = #line) async throws -> SwiftDataStore {
        do {
            return try SwiftDataStore.inMemory()
        } catch {
            XCTFail("failed to create in-memory store: \(error)", file: file, line: line)
            throw error
        }
    }

    // MARK: - Tunnel CRUD 生命周期

    func testCreateFetchUpdateDeleteTunnel() async throws {
        let store = try await makeStore()

        // Create
        let host = HostAlias(hostname: "bastion.prod", user: "deploy")
        let tunnel = Tunnel(
            name: "Prod MySQL",
            kind: .local,
            host: host,
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 3307,
                                      targetHost: "mysql.internal", targetPort: 3306)]
        )
        let id = tunnel.id
        _ = try await store.createTunnel(tunnel)

        // Read
        let fetched = try await store.fetchTunnel(id: id)
        XCTAssertEqual(fetched.name, "Prod MySQL")
        XCTAssertEqual(fetched.bindings.count, 1)
        XCTAssertEqual(fetched.host?.hostname, "bastion.prod")

        // Update
        try await store.updateTunnel(id: id) { $0.name = "Prod MySQL (renamed)" }
        let renamed = try await store.fetchTunnel(id: id)
        XCTAssertEqual(renamed.name, "Prod MySQL (renamed)")

        // Delete
        try await store.deleteTunnel(id: id)
        do {
            _ = try await store.fetchTunnel(id: id)
            XCTFail("fetchTunnel 应在删除后抛 .notFound")
        } catch StoreError.notFound(let missingID) {
            XCTAssertEqual(missingID, id)
        } catch {
            XCTFail("期望 StoreError.notFound，实际抛 \(error)")
        }
    }

    // MARK: - fetchTunnels 排序

    func testFetchTunnelsSortsByUpdatedAtDescending() async throws {
        let store = try await makeStore()

        // 手动错开 updatedAt；SwiftData 的 Date 精度足够（ns 级）。
        let older = Tunnel(name: "older", kind: .local,
                           createdAt: .now, updatedAt: Date(timeIntervalSince1970: 1000))
        let newer = Tunnel(name: "newer", kind: .local,
                           createdAt: .now, updatedAt: Date(timeIntervalSince1970: 2000))
        _ = try await store.createTunnel(older)
        _ = try await store.createTunnel(newer)

        let all = try await store.fetchTunnels()
        XCTAssertEqual(all.map(\.name), ["newer", "older"],
                       "fetchTunnels 默认应按 updatedAt 降序（最近使用置顶）")
    }

    // MARK: - updateTunnel 自动刷 updatedAt

    func testUpdateTunnelBumpsUpdatedAt() async throws {
        let store = try await makeStore()
        let seed = Date(timeIntervalSince1970: 1000)
        let tunnel = Tunnel(name: "t", kind: .local, updatedAt: seed)
        let id = tunnel.id
        _ = try await store.createTunnel(tunnel)

        try await store.updateTunnel(id: id) { $0.name = "t2" }
        let after = try await store.fetchTunnel(id: id)
        XCTAssertGreaterThan(after.updatedAt, seed,
                             "updateTunnel 必须显式刷 updatedAt，UI 排序依赖")
    }

    // MARK: - upsertTag 幂等

    func testUpsertTagIsIdempotentAndUpdatesColor() async throws {
        let store = try await makeStore()

        let first = try await store.upsertTag(name: "prod", color: "#FF0000")
        let second = try await store.upsertTag(name: "prod", color: "#00FF00")
        XCTAssertEqual(first.id, second.id, "同名 Tag 必须返回同一实例")
        XCTAssertEqual(second.color, "#00FF00", "第二次 upsert 应更新 color")

        let all = try await store.fetchTags()
        XCTAssertEqual(all.count, 1, "@Attribute(.unique) name 生效，只应有一条")
    }

    // MARK: - Delete Tag 联动 Tunnel.tags 清空

    func testDeleteTagNullifiesTunnelTagAssociation() async throws {
        let store = try await makeStore()

        // Build one detached graph and insert its root. Mixing a context-bound
        // tag with a detached tunnel is rejected by SwiftData 1.0.
        let tag = Tag(name: "temp")
        let tunnel = Tunnel(name: "t", kind: .local, tags: [tag])
        let tid = tunnel.id
        _ = try await store.createTunnel(tunnel)

        try await store.deleteTag(id: tag.id)
        let after = try await store.fetchTunnel(id: tid)
        XCTAssertEqual(after.tags.count, 0,
                       "deleteRule: .nullify 从 store 层观察：Tunnel 仍在，但 tags 已清空")
    }

    // MARK: - notFound 分支

    func testDeleteTunnelNotFoundThrows() async throws {
        let store = try await makeStore()
        let ghost = UUID()
        do {
            try await store.deleteTunnel(id: ghost)
            XCTFail("删除不存在的 Tunnel 必须抛 notFound")
        } catch StoreError.notFound(let id) {
            XCTAssertEqual(id, ghost)
        } catch {
            XCTFail("期望 .notFound，实际 \(error)")
        }
    }

    // MARK: - counts 聚合

    func testCountsReflectsCurrentState() async throws {
        let store = try await makeStore()
        let host = HostAlias(hostname: "gw", user: "u")
        let tag = Tag(name: "prod")
        let tunnel = Tunnel(name: "t", kind: .local, host: host, tags: [tag])
        // Inserting the graph root registers its new related models as well.
        _ = try await store.createTunnel(tunnel)

        let (tunnels, hosts, tags) = try await store.counts()
        XCTAssertEqual(tunnels, 1)
        XCTAssertEqual(hosts, 1)
        XCTAssertEqual(tags, 1)
    }

    // MARK: - Concurrency：actor 串行化保证

    func testConcurrentWritesAreSerializedByActor() async throws {
        let store = try await makeStore()
        let total = 50

        // 50 个并发任务写入；actor 会串行化 —— 最终应恰好 50 条，无 crash / 无丢失。
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<total {
                group.addTask {
                    let tunnel = Tunnel(name: "t\(index)", kind: .local)
                    _ = try? await store.createTunnel(tunnel)
                }
            }
        }

        let all = try await store.fetchTunnels()
        XCTAssertEqual(all.count, total,
                       "actor 串行化保证：\(total) 个并发写入应全部落库，一个不多一个不少")
    }

    // MARK: - bindings 编码往返（store 视角）

    func testBindingsSurviveRoundTripThroughStore() async throws {
        let store = try await makeStore()
        let bindings = [
            ForwardBinding(listenHost: "127.0.0.1", listenPort: 3307,
                           targetHost: "mysql.internal", targetPort: 3306),
            ForwardBinding(listenHost: "0.0.0.0", listenPort: 8080,
                           targetHost: "web.internal", targetPort: 80)
        ]
        let tunnel = Tunnel(name: "multi", kind: .local, bindings: bindings)
        let id = tunnel.id
        _ = try await store.createTunnel(tunnel)

        let fetched = try await store.fetchTunnel(id: id)
        XCTAssertEqual(fetched.bindings, bindings,
                       "bindings 经 Codec + SwiftData 往返后仍应完全一致")
    }

    // MARK: - setJumpChain 事务性（store 视角）

    func testSetJumpChainPersistsOrderThroughStore() async throws {
        let store = try await makeStore()
        let jump1 = HostAlias(hostname: "gw1", user: "u")
        let jump2 = HostAlias(hostname: "gw2", user: "u")
        let jump3 = HostAlias(hostname: "gw3", user: "u")

        let tunnel = Tunnel(name: "chained", kind: .local)
        let id = tunnel.id
        _ = try await store.createTunnel(tunnel)

        try await store.setJumpChain(tunnelID: id, hosts: [jump1, jump2, jump3])

        let fetched = try await store.fetchTunnel(id: id)
        XCTAssertEqual(fetched.orderedJumpChain.map(\.hostname), ["gw1", "gw2", "gw3"],
                       "store.setJumpChain 必须让 orderedJumpChain 严格保序")
    }
}
