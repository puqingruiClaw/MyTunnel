import Foundation
import SwiftData
import XCTest
@testable import MyTunnelDomain

@available(macOS 14, *)
final class TunnelModelTests: XCTestCase {

    // MARK: - Test container

    /// 内存 `ModelContainer` —— 每条测试独立、无落盘、无跨用例污染。
    ///
    /// `isStoredInMemoryOnly: true` 是关键；否则 SwiftData 会在系统临时目录 mmap 一个 sqlite，
    /// 并行测试之间会互相踩踏。
    private func makeInMemoryContainer(file: StaticString = #file, line: UInt = #line) throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        do {
            return try ModelContainer(for: TunnelSchema.makeSchema(), configurations: [config])
        } catch {
            XCTFail("failed to build in-memory ModelContainer: \(error)", file: file, line: line)
            throw error
        }
    }

    // MARK: - ForwardBinding codec (纯函数，独立测试)

    func testForwardBindingCodecRoundTrip() {
        let bindings = [
            ForwardBinding(listenHost: "127.0.0.1", listenPort: 3307,
                           targetHost: "mysql.internal", targetPort: 3306),
            ForwardBinding(listenHost: "0.0.0.0", listenPort: 0,
                           targetHost: "redis.internal", targetPort: 6379)
        ]

        let data = ForwardBindingCodec.encode(bindings)
        let decoded = ForwardBindingCodec.decode(data)

        XCTAssertEqual(decoded, bindings, "编码->解码必须无损")
    }

    func testForwardBindingCodecEmptyArrayEncodesToEmptyJSON() {
        let data = ForwardBindingCodec.encode([])
        XCTAssertEqual(String(data: data, encoding: .utf8), "[]", "空数组应编码为 \"[]\"，便于 diff/导出")
        XCTAssertEqual(ForwardBindingCodec.decode(data), [], "\"[]\" 应解回空数组")
    }

    func testForwardBindingCodecDecodesGarbageAsEmptyArray() {
        // 关键契约：即使 DB 里的 blob 被外部污染，也不会 crash，只降级为空数组。
        let garbage = Data("not-a-json".utf8)
        XCTAssertEqual(ForwardBindingCodec.decode(garbage), [],
                       "损坏数据必须降级为空数组，绝不 crash")
        XCTAssertEqual(ForwardBindingCodec.decode(Data()), [],
                       "空 Data 直接返回空数组")
    }

    // MARK: - Tunnel 基础 CRUD

    @MainActor
    func testInsertAndFetchTunnel() throws {
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        let host = HostAlias(hostname: "bastion.prod.example.com", user: "deploy",
                             auth: .publicKey(passphraseInKeychain: false),
                             strictHostKeyChecking: .strict)
        let tunnel = Tunnel(
            name: "Prod MySQL",
            kind: .local,
            host: host,
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 3307,
                                      targetHost: "mysql.internal", targetPort: 3306)]
        )
        ctx.insert(tunnel)
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<Tunnel>())
        XCTAssertEqual(fetched.count, 1)
        let got = try XCTUnwrap(fetched.first)
        XCTAssertEqual(got.name, "Prod MySQL")
        XCTAssertEqual(got.kind, .local, "kindRaw <-> kind 计算属性映射生效")
        XCTAssertEqual(got.bindings.count, 1)
        XCTAssertEqual(got.bindings.first?.listenPort, 3307)
        XCTAssertEqual(got.host?.hostname, "bastion.prod.example.com")
    }

    // MARK: - bindings 计算属性

    @MainActor
    func testBindingsSetterUpdatesTimestamp() throws {
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        let tunnel = Tunnel(name: "t", kind: .local)
        let originalUpdated = tunnel.updatedAt
        ctx.insert(tunnel)

        // 保证时间粒度可辨（Date 精度到 ns，但快 CPU 上仍可能一样）。
        Thread.sleep(forTimeInterval: 0.01)
        tunnel.bindings = [ForwardBinding(listenHost: "127.0.0.1", listenPort: 8080,
                                          targetHost: "web", targetPort: 80)]
        try ctx.save()

        XCTAssertGreaterThan(tunnel.updatedAt, originalUpdated,
                             "写 bindings 必须刷 updatedAt，用于列表按更新时间排序")
        XCTAssertEqual(tunnel.bindings.count, 1)
    }

    // MARK: - 唯一约束 (@Attribute(.unique))

    @MainActor
    func testDuplicateTagNameFailsOrUpserts() throws {
        // SwiftData 对 @Attribute(.unique) 的默认行为是 upsert（合并），并非硬抛。
        // 我们的契约：同名 Tag 保存后，容器里只能有 1 条 —— 无论 SwiftData 走 upsert 还是 error。
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        ctx.insert(Tag(name: "prod", color: "#FF0000"))
        try ctx.save()

        ctx.insert(Tag(name: "prod", color: "#00FF00"))
        // 允许 save 抛错（严格模式）或成功（upsert 模式）；关键在于最终计数为 1。
        _ = try? ctx.save()

        let tags = try ctx.fetch(FetchDescriptor<Tag>())
        XCTAssertEqual(tags.count, 1, "@Attribute(.unique) name 必须防止同名 Tag 存两条")
    }

    // MARK: - Relationship 反向 & 删除规则

    @MainActor
    func testHostAliasInverseRelationshipIsPopulated() throws {
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        let host = HostAlias(hostname: "gw.example", user: "svc")
        let t1 = Tunnel(name: "t1", kind: .local)
        let t2 = Tunnel(name: "t2", kind: .dynamic)
        ctx.insert(host)
        ctx.insert(t1)
        ctx.insert(t2)
        // SwiftData 1.0 only updates the in-memory inverse reliably when both
        // sides have been registered before the relationship is assigned.
        t1.host = host
        t2.host = host
        try ctx.save()

        let verifyContext = ModelContext(container)
        let persistedHost = try XCTUnwrap(verifyContext.fetch(FetchDescriptor<HostAlias>()).first)
        XCTAssertEqual(persistedHost.tunnelsUsingAsHost.count, 2,
                       "@Relationship(inverse:) 应把 t1/t2 反向绑定到 host.tunnelsUsingAsHost")
    }

    @MainActor
    func testDeletingTagNullifiesTunnelAssociation() throws {
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        let tag = Tag(name: "temp", color: "#111111")
        let tunnel = Tunnel(name: "t", kind: .local)
        ctx.insert(tag)
        ctx.insert(tunnel)
        tunnel.tags = [tag]
        try ctx.save()

        ctx.delete(tag)
        try ctx.save()

        // SwiftData 1.0 may keep the deleted object in an already-loaded array;
        // verify the relationship through a fresh context instead.
        let verifyContext = ModelContext(container)
        let persistedTunnel = try XCTUnwrap(verifyContext.fetch(FetchDescriptor<Tunnel>()).first)
        XCTAssertEqual(persistedTunnel.tags.count, 0,
                       "deleteRule: .nullify 语义：删 Tag 不删 Tunnel，但把关联清空")
    }

    // MARK: - jumpChain 顺序稳定性（T2.3 修复后）

    @MainActor
    func testOrderedJumpChainPreservesInsertionOrder() throws {
        // T2.3 强化契约：orderedJumpChain 必须按 setJumpChain 传入的顺序回读，
        // 即使 SwiftData 底层 to-many 集合乱序也不影响。
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        let jump1 = HostAlias(hostname: "gw1", user: "u")
        let jump2 = HostAlias(hostname: "gw2", user: "u")
        let jump3 = HostAlias(hostname: "gw3", user: "u")

        let tunnel = Tunnel(name: "chained", kind: .local)
        ctx.insert(jump1); ctx.insert(jump2); ctx.insert(jump3); ctx.insert(tunnel)
        tunnel.setJumpChain([jump1, jump2, jump3])
        try ctx.save()

        XCTAssertEqual(tunnel.orderedJumpChain.map(\.hostname), ["gw1", "gw2", "gw3"],
                       "orderedJumpChain 必须严格保序（T2.3 承诺）")
    }

    @MainActor
    func testOrderedJumpChainDropsDanglingUUIDs() throws {
        // 悬空 UUID 场景：HostAlias 被从 SwiftData 独立删除（.nullify 触发反向清理），
        // jumpChainOrderData 里仍留着它的 UUID —— orderedJumpChain 必须直接丢弃悬空项。
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        let jump1 = HostAlias(hostname: "gw1", user: "u")
        let jump2 = HostAlias(hostname: "gw2", user: "u")
        let jump3 = HostAlias(hostname: "gw3", user: "u")

        let tunnel = Tunnel(name: "chained", kind: .local)
        ctx.insert(jump1); ctx.insert(jump2); ctx.insert(jump3); ctx.insert(tunnel)
        tunnel.setJumpChain([jump1, jump2, jump3])
        try ctx.save()

        // 独立删中间节点 —— .nullify 会从 jumpChain 里摘掉 gw2；但 order 里 UUID 还在
        ctx.delete(jump2)
        try ctx.save()

        XCTAssertEqual(tunnel.orderedJumpChain.map(\.hostname), ["gw1", "gw3"],
                       "orderedJumpChain 必须丢弃悬空 UUID（gw2 已被 .nullify），保留剩余顺序")
    }

    @MainActor
    func testOrderedJumpChainAppendsOrphansFromLegacyData() throws {
        // 遗留数据场景：旧的 Tunnel 只赋了 jumpChain 但 order 是空 —— 兼容性：直接原样返回。
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        let jump1 = HostAlias(hostname: "gw1", user: "u")
        let jump2 = HostAlias(hostname: "gw2", user: "u")

        let tunnel = Tunnel(name: "chained", kind: .local)
        ctx.insert(jump1); ctx.insert(jump2); ctx.insert(tunnel)
        // 绕过 setJumpChain，直接改底层关系（模拟旧数据 / 外部脏写）
        tunnel.jumpChain = [jump1, jump2]
        tunnel.jumpChainOrderData = Data("[]".utf8)
        try ctx.save()

        // 空 order 情况：orderedJumpChain 应回落到 jumpChain 原样（顺序由 SwiftData 决定，
        // 我们只锁定"两个元素都在"，与旧的 testJumpChainPreservesMembershipInSameContext 同构）
        XCTAssertEqual(Set(tunnel.orderedJumpChain.map(\.hostname)), Set(["gw1", "gw2"]),
                       "空 order 时应回落到 jumpChain 原样，不丢元素")
        XCTAssertEqual(tunnel.orderedJumpChain.count, 2)
    }

    @MainActor
    func testSetJumpChainDeduplicates() throws {
        // 顺序敏感 struct 里同一跳板出现两次没意义 —— setJumpChain 必须去重（保留首次）。
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        let jump1 = HostAlias(hostname: "gw1", user: "u")
        let jump2 = HostAlias(hostname: "gw2", user: "u")

        let tunnel = Tunnel(name: "chained", kind: .local)
        ctx.insert(jump1); ctx.insert(jump2); ctx.insert(tunnel)
        tunnel.setJumpChain([jump1, jump2, jump1]) // gw1 重复
        try ctx.save()

        XCTAssertEqual(tunnel.orderedJumpChain.map(\.hostname), ["gw1", "gw2"],
                       "重复 UUID 必须去重，保留首次出现的位置")
    }

    // MARK: - jumpChain 集合语义（保留：弱契约仍应满足，回归防护）

    @MainActor
    func testJumpChainPreservesMembershipInSameContext() throws {
        // T2.3 前的**弱契约**：三个跳板全部持久化成功，元素集合一致（不锁顺序）。
        // 强契约见 testOrderedJumpChainPreservesInsertionOrder；此测试留作回归防护，
        // 保证即使我们哪天误删了 jumpChain 反向关系，SwiftData 集合语义至少还在。
        let container = try makeInMemoryContainer()
        let ctx = container.mainContext

        let jump1 = HostAlias(hostname: "gw1", user: "u")
        let jump2 = HostAlias(hostname: "gw2", user: "u")
        let jump3 = HostAlias(hostname: "gw3", user: "u")

        let tunnel = Tunnel(name: "chained", kind: .local, jumpChain: [jump1, jump2, jump3])
        ctx.insert(jump1)
        ctx.insert(jump2)
        ctx.insert(jump3)
        ctx.insert(tunnel)
        try ctx.save()

        XCTAssertEqual(Set(tunnel.jumpChain.map(\.hostname)), Set(["gw1", "gw2", "gw3"]),
                       "jumpChain 元素集合必须完整持久化（弱契约）")
        XCTAssertEqual(tunnel.jumpChain.count, 3, "元素数量必须准确，无重复也无丢失")
    }
}
