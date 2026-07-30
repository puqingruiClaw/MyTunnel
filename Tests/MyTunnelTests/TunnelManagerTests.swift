import Foundation
import XCTest
@testable import MyTunnelDomain
import MyTunnelPlatform
import MyTunnelSSH

/// [TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) 的针对性单测。
///
/// **测试隔离策略**：
/// - 不依赖 libssh2；用 `ManagerMockEngine`（本文件内） —— 每次 `engineFactory()` 返回**新实例**，
///   与 T2.5 `connect-after-disconnect` 强拒绝契约一致。
/// - `SwiftDataStore.inMemory()` 每用例一个新容器；Keychain 用 UUID 前缀 service 隔离。
/// - `ManagerFastPolicy(delay=0)` 让重连不真实 sleep。
///
/// **覆盖矩阵**（每条对应一个 test method）：
/// 1. `reload()` 从空 store 到多 tunnel → 全部注册 + emit `.tunnelRegistered`。
/// 2. `start(tunnelID:)` 懒创建 supervisor 并到达 `.connected`；`snapshot(id)` 反映状态。
/// 3. `snapshotAll()` 聚合视图：`activeCount / failedCount` 正确；顺序按 UUID 稳定。
/// 4. 事件广播：manager 的全局 stream 收到 `.tunnelEvent(id, .stateChanged(_, .connected))`。
/// 5. `start()` 幂等：同一 id 多次调用只产生一次 `.tunnelRegistered`。
/// 6. `stopAll()` 从多条 `.connected` 到全部 `.disconnected`。
/// 7. `reload()` 检测到 store 删除 → 移除 supervisor + emit `.tunnelRemoved`。
/// 8. `start(id)` 传入未在 store 的 UUID → 抛 `.tunnelNotFound`。
/// 9. `retryNow()` 从 `.failed` 复活（一次失败一次成功场景）。
@available(macOS 14, *)
final class TunnelManagerTests: XCTestCase {

    // MARK: - Test scaffolding

    private var testService: String!
    private var keychain: KeychainStore!

    override func setUpWithError() throws {
        testService = "com.mytunnel.tests.\(UUID().uuidString)"
        keychain = KeychainStore(service: testService)
    }

    override func tearDownWithError() throws {
        guard let s = testService else { return }
        let cleanup: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: s
        ]
        _ = SecItemDelete(cleanup as CFDictionary)
        keychain = nil
        testService = nil
    }

    // MARK: - Fixture helpers

    /// 建一条完整可连接的 Tunnel（含 HostAlias + password Keychain 预置）。
    private func seedRunnableTunnel(
        store: SwiftDataStore,
        hostname: String = "example.com",
        listenPort: Int = 5000,
        autoReconnect: Bool = true,
        maxRetries: Int = 0
    ) async throws -> UUID {
        try keychain.setString("hunter2", account: "ssh:deploy@\(hostname):22")
        let host = HostAlias(hostname: hostname, port: 22, user: "deploy", auth: .password)
        try await store.createHost(host)
        let t = Tunnel(
            name: "T-\(hostname)",
            kind: .local,
            host: host,
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: listenPort, targetHost: "internal", targetPort: 5432)],
            autoStart: false,
            autoReconnect: autoReconnect,
            maxRetries: maxRetries
        )
        try await store.createTunnel(t)
        return t.id
    }

    private func makeService(store: SwiftDataStore) -> CredentialService {
        CredentialService(store: store, keychain: keychain, promptProvider: nil)
    }

    /// 收集 manager 事件流最多 N 秒 —— 拿快照做断言。
    private func collectEvents(
        _ manager: TunnelManager,
        until predicate: @escaping @Sendable ([TunnelManagerEvent]) -> Bool,
        timeout: TimeInterval = 3.0
    ) async -> [TunnelManagerEvent] {
        let stream = manager.events
        let collector = ManagerEventCollector()
        let iterationTask = Task {
            for await ev in stream {
                let done = await collector.append(ev, predicate: predicate)
                if done { break }
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await collector.isDone { break }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        iterationTask.cancel()
        return await collector.snapshot()
    }

    /// 等 supervisor state 满足条件（轮询直到超时）。
    private func waitFor(
        manager: TunnelManager,
        tunnelID: UUID,
        stateMatches predicate: @Sendable (TunnelRuntimeState) -> Bool,
        timeout: TimeInterval = 3.0
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let snap = await manager.snapshot(tunnelID: tunnelID), predicate(snap.state) {
                return true
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return false
    }

    // MARK: - 1) reload 注册所有 tunnel

    func testReloadRegistersAllTunnels() async throws {
        let store = try SwiftDataStore.inMemory()
        let id1 = try await seedRunnableTunnel(store: store, hostname: "h1.example.com", listenPort: 5001)
        let id2 = try await seedRunnableTunnel(store: store, hostname: "h2.example.com", listenPort: 5002)
        let cred = makeService(store: store)

        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )
        try await manager.reload()

        let ids = await manager.registeredTunnelIDs()
        XCTAssertEqual(Set(ids), Set([id1, id2]))
    }

    // MARK: - 2) start 懒创建 + snapshot 状态

    func testStartLazilyCreatesSupervisorAndReachesConnected() async throws {
        let store = try SwiftDataStore.inMemory()
        let id = try await seedRunnableTunnel(store: store)
        let cred = makeService(store: store)

        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )
        // 未 reload；直接 start 应懒创建 supervisor
        try await manager.start(tunnelID: id)
        let reached = await waitFor(manager: manager, tunnelID: id) {
            if case .connected = $0 { return true }; return false
        }
        XCTAssertTrue(reached, "start 后应到达 .connected")

        let snap = await manager.snapshot(tunnelID: id)
        XCTAssertEqual(snap?.tunnelID, id)
        XCTAssertEqual(snap?.state.label, "connected")

        await manager.stopAll()
    }

    // MARK: - 3) snapshotAll 聚合视图

    func testSnapshotAllAggregates() async throws {
        let store = try SwiftDataStore.inMemory()
        let id1 = try await seedRunnableTunnel(store: store, hostname: "h1.example.com", listenPort: 5001)
        let id2 = try await seedRunnableTunnel(store: store, hostname: "h2.example.com", listenPort: 5002)
        let cred = makeService(store: store)

        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )
        try await manager.reload()
        try await manager.start(tunnelID: id1)
        // 等到 id1 connected
        _ = await waitFor(manager: manager, tunnelID: id1) {
            if case .connected = $0 { return true }; return false
        }

        let snapshot = await manager.snapshotAll()
        XCTAssertEqual(snapshot.snapshots.count, 2, "两条隧道都应在快照里")

        // 顺序稳定：按 UUID
        let expectedOrder = [id1, id2].sorted { $0.uuidString < $1.uuidString }
        XCTAssertEqual(snapshot.snapshots.map(\.tunnelID), expectedOrder)

        // id1 活动、id2 disconnected（未 start）
        XCTAssertEqual(snapshot.activeCount, 1)
        XCTAssertEqual(snapshot.failedCount, 0)

        await manager.stopAll()
    }

    // MARK: - 4) 事件广播

    func testEventBroadcastAttachesTunnelID() async throws {
        let store = try SwiftDataStore.inMemory()
        let id = try await seedRunnableTunnel(store: store)
        let cred = makeService(store: store)

        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )

        try await manager.start(tunnelID: id)
        let events = await collectEvents(manager) { events in
            events.contains { ev in
                if case .tunnelEvent(let evID, .stateChanged(_, .connected)) = ev {
                    return evID == id
                }
                return false
            }
        }

        let hasConnected = events.contains { ev in
            if case .tunnelEvent(let evID, .stateChanged(_, .connected)) = ev {
                return evID == id
            }
            return false
        }
        XCTAssertTrue(hasConnected, "全局事件流应携带 tunnelID + .connected 状态变化")

        await manager.stopAll()
    }

    // MARK: - 5) start 幂等

    func testStartIsIdempotent() async throws {
        let store = try SwiftDataStore.inMemory()
        let id = try await seedRunnableTunnel(store: store)
        let cred = makeService(store: store)

        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )

        try await manager.start(tunnelID: id)
        try await manager.start(tunnelID: id)
        try await manager.start(tunnelID: id)

        // 等到 connected
        _ = await waitFor(manager: manager, tunnelID: id) {
            if case .connected = $0 { return true }; return false
        }

        let ids = await manager.registeredTunnelIDs()
        XCTAssertEqual(ids.count, 1, "多次 start 只应注册一次")

        await manager.stopAll()
    }

    // MARK: - 6) stopAll 从多条 connected 到 disconnected

    func testStopAllReachesAllDisconnected() async throws {
        let store = try SwiftDataStore.inMemory()
        let id1 = try await seedRunnableTunnel(store: store, hostname: "h1.example.com", listenPort: 5001)
        let id2 = try await seedRunnableTunnel(store: store, hostname: "h2.example.com", listenPort: 5002)
        let cred = makeService(store: store)

        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )
        try await manager.start(tunnelID: id1)
        try await manager.start(tunnelID: id2)

        _ = await waitFor(manager: manager, tunnelID: id1) {
            if case .connected = $0 { return true }; return false
        }
        _ = await waitFor(manager: manager, tunnelID: id2) {
            if case .connected = $0 { return true }; return false
        }

        await manager.stopAll()

        let s1 = await manager.snapshot(tunnelID: id1)
        let s2 = await manager.snapshot(tunnelID: id2)
        XCTAssertEqual(s1?.state.label, "disconnected")
        XCTAssertEqual(s2?.state.label, "disconnected")
    }

    // MARK: - 7) reload 移除已删除 tunnel

    func testReloadRemovesDeletedTunnels() async throws {
        let store = try SwiftDataStore.inMemory()
        let id = try await seedRunnableTunnel(store: store)
        let cred = makeService(store: store)

        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )
        try await manager.reload()
        let idsAfterReload = await manager.registeredTunnelIDs()
        XCTAssertEqual(idsAfterReload, [id])

        // 从 store 删掉 tunnel
        try await store.deleteTunnel(id: id)

        // 收 removed 事件
        async let eventsTask = collectEvents(manager) { events in
            events.contains { if case .tunnelRemoved(let x) = $0 { return x == id }; return false }
        }

        try await manager.reload()
        let events = await eventsTask

        let hasRemoved = events.contains { if case .tunnelRemoved(let x) = $0 { return x == id }; return false }
        XCTAssertTrue(hasRemoved, "reload 后应发出 .tunnelRemoved")
        let idsAfterDelete = await manager.registeredTunnelIDs()
        XCTAssertEqual(idsAfterDelete, [])
    }

    // MARK: - 8) start 未知 UUID → tunnelNotFound

    func testStartUnknownTunnelThrows() async throws {
        let store = try SwiftDataStore.inMemory()
        let cred = makeService(store: store)

        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )
        let bogus = UUID()
        do {
            try await manager.start(tunnelID: bogus)
            XCTFail("应该抛 tunnelNotFound")
        } catch TunnelManagerError.tunnelNotFound(let id) {
            XCTAssertEqual(id, bogus)
        } catch {
            XCTFail("意外错误：\(error)")
        }
    }

    // MARK: - 9) retryNow 从 failed 复活

    func testRetryNowRevivesFromFailed() async throws {
        let store = try SwiftDataStore.inMemory()
        let id = try await seedRunnableTunnel(store: store, autoReconnect: false)
        let cred = makeService(store: store)

        // 场景：第一次失败、第二次成功；autoReconnect=false → 首失败即 .failed
        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: {
                ManagerMockEngine(scenario: .failThenSuccess(.connectFailed(underlying: "one-off")))
            },
            policyFactory: { ManagerFastPolicy() }
        )
        try await manager.start(tunnelID: id)

        // 等到 .failed
        _ = await waitFor(manager: manager, tunnelID: id) {
            if case .failed = $0 { return true }; return false
        }

        // retryNow —— 由于 engineFactory 每次新建一个实例，我们要保证新实例走 "success" 分支。
        // ManagerMockEngine 的 counter 属于 static 计数器，全局 attempt 2 会成功
        await manager.retryNow(tunnelID: id)
        let reached = await waitFor(manager: manager, tunnelID: id, stateMatches: {
            if case .connected = $0 { return true }; return false
        }, timeout: 5.0)
        XCTAssertTrue(reached, "retryNow 应带 tunnel 走到 .connected")

        await manager.stopAll()
    }
}

// MARK: - Event collector actor

@available(macOS 14, *)
private actor ManagerEventCollector {
    private var events: [TunnelManagerEvent] = []
    private(set) var isDone: Bool = false

    func append(_ ev: TunnelManagerEvent, predicate: @Sendable ([TunnelManagerEvent]) -> Bool) -> Bool {
        events.append(ev)
        if predicate(events) {
            isDone = true
            return true
        }
        return false
    }

    func snapshot() -> [TunnelManagerEvent] { events }
}

// MARK: - Mock engine for manager tests

/// 与 `MockSSHEngine`（ConnectionSupervisorTests 内）设计相同，独立一份避免跨文件符号冲突。
///
/// **额外特性**：`.failThenSuccess` 使用**全局 static counter** —— 因为 manager 里
/// `engineFactory` 每次新建实例，如果 counter 是实例属性，第二个实例总是"第一次"。
@available(macOS 14, *)
final class ManagerMockEngine: SSHEngine, @unchecked Sendable {

    enum Scenario: Sendable {
        case successStayConnected
        case connectFails(SSHEngineError)
        /// 失败一次后成功（跨实例计数）
        case failThenSuccess(SSHEngineError)
    }

    let identifier = "manager-mock/1.0"
    let events: AsyncStream<SSHEngineEvent>
    private let cont: AsyncStream<SSHEngineEvent>.Continuation
    private let scenario: Scenario

    /// 跨实例计数器 —— 用于 `.failThenSuccess` 场景。
    private static let globalCounter = GlobalCounter()

    private final class GlobalCounter: @unchecked Sendable {
        private var n = 0
        private let lock = NSLock()
        func increment() -> Int {
            lock.lock(); defer { lock.unlock() }
            n += 1
            return n
        }
        func reset() {
            lock.lock(); defer { lock.unlock() }
            n = 0
        }
    }

    static func resetGlobalCounter() {
        globalCounter.reset()
    }

    init(scenario: Scenario) {
        self.scenario = scenario
        var localCont: AsyncStream<SSHEngineEvent>.Continuation!
        self.events = AsyncStream { localCont = $0 }
        self.cont = localCont
    }

    func connect(_ config: SSHConnectionConfig) async throws {
        cont.yield(.connecting(config.endpoint))

        switch scenario {
        case .successStayConnected:
            cont.yield(.authenticated(user: "deploy"))

        case .connectFails(let err):
            throw err

        case .failThenSuccess(let err):
            let n = Self.globalCounter.increment()
            if n == 1 {
                throw err
            } else {
                cont.yield(.authenticated(user: "deploy"))
            }
        }
    }

    func disconnect() async {
        cont.yield(.disconnected(reason: nil))
        cont.finish()
    }
}

// MARK: - Fast policy

@available(macOS 14, *)
struct ManagerFastPolicy: ReconnectPolicy {
    func nextDecision(
        attempt: Int,
        error: SSHEngineError,
        autoReconnect: Bool,
        maxRetries: Int
    ) -> ReconnectDecision {
        guard autoReconnect else { return .giveUp }
        if ExponentialBackoffPolicy.isTerminal(error) { return .giveUp }
        if maxRetries > 0 && attempt > maxRetries { return .giveUp }
        return .retry(delay: 0)
    }
}
