import Foundation
import XCTest
@testable import MyTunnelDomain
import MyTunnelPlatform
import MyTunnelSSH

/// [ConnectionSupervisor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/ConnectionSupervisor.swift) 的针对性单测。
///
/// **测试隔离策略**：
/// - **无 libssh2 依赖**：全部用 `MockSSHEngine`（本文件内） —— 可编程 `connect` 结果、可
///   驱动的事件流；把并发状态机的复杂性与真正的 SSH 网络行为解耦。
/// - **SwiftData**：`SwiftDataStore.inMemory()` 每用例一个新容器。
/// - **Keychain**：使用 UUID 前缀 service 避免脏数据；`tearDown` 里 `SecItemDelete` 清扫。
/// - **可预测重试策略**：`FastPolicy(delay: 0)` 或 `PolicyRecorder` 让重连不真实 sleep。
///
/// **覆盖矩阵**（每条对应一个 test method）：
/// 1. `start()` happy path：`.disconnected → .connecting → .connected`。
/// 2. `start()` 幂等：连调两次只出一次 `.connecting`。
/// 3. `stop()` 从 `.connected` 平滑退出，最终态 `.disconnected`。
/// 4. `stop()` 幂等：连调两次不 crash、状态不再变。
/// 5. 引擎 connect 失败 + autoReconnect=true → 进入 `.reconnecting(attempt=1)` + `.reconnectScheduled`。
/// 6. `maxRetries` 到顶 → 走 `.giveUp` → 最终态 `.failed(_, attempts:)`。
/// 7. `.hostKeyMismatch`（不可重试错误） → 一次就 `.failed`，即使 autoReconnect=true。
/// 8. `stop()` 在 `.reconnecting` 期间 → 打断 backoff 立即到 `.disconnected`。
/// 9. `retryNow()` 从 `.failed` 复活 → 走一次新的尝试。
/// 10. `SSHConfigBuilder` 拒绝空 hostname → `.failed` 里带 `.unexpected("config: ...")`。
/// 11. `retryNow()` 在 `.connected` 时是 no-op。
/// 12. `start()` 从 `.failed` 重启，不被已结束的 runTask 句柄阻挡。
/// 13. 引擎在 `connect()` 返回前断开时，终止事件不会丢失。
@available(macOS 14, *)
final class ConnectionSupervisorTests: XCTestCase {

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
        autoReconnect: Bool = true,
        maxRetries: Int = 0
    ) async throws -> UUID {
        try keychain.setString("hunter2", account: "ssh:deploy@example.com:22")
        let host = HostAlias(
            hostname: "example.com",
            port: 22,
            user: "deploy",
            auth: .password
        )
        try await store.createHost(host)
        let t = Tunnel(
            name: "T",
            kind: .local,
            host: host,
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 5000, targetHost: "internal", targetPort: 5432)],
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

    /// 收集 supervisor 事件流最多 N 秒 —— 拿快照做断言。
    private func collectEvents(
        _ supervisor: ConnectionSupervisor,
        until predicate: @escaping @Sendable ([SupervisorEvent]) -> Bool,
        timeout: TimeInterval = 3.0
    ) async -> [SupervisorEvent] {
        let stream = supervisor.events
        let collector = EventCollector()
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

    // MARK: - 1) Happy path

    func testStartReachesConnected() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .successStayConnected)
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()

        // 等到 state == .connected
        let events = await collectEvents(sup) { events in
            events.contains { if case .stateChanged(_, .connected) = $0 { return true }; return false }
        }

        let states = events.compactMap { if case .stateChanged(_, let to) = $0 { return to.label }; return nil }
        XCTAssertEqual(states.prefix(2), ["connecting", "connected"], "\(states)")

        await sup.stop()
    }

    // MARK: - 2) start() 幂等

    func testStartIsIdempotent() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .successStayConnected)
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()
        await sup.start()
        await sup.start()

        let events = await collectEvents(sup) { events in
            events.contains { if case .stateChanged(_, .connected) = $0 { return true }; return false }
        }
        let connectingCount = events.reduce(0) { acc, ev in
            if case .stateChanged(_, .connecting) = ev { return acc + 1 }
            return acc
        }
        XCTAssertEqual(connectingCount, 1, "start() 重复调用不应产生多次 connecting")

        await sup.stop()
    }

    // MARK: - 3) stop() 从 .connected

    func testStopFromConnectedReachesDisconnected() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .successStayConnected)
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()
        // 等 connected
        _ = await collectEvents(sup) { events in
            events.contains { if case .stateChanged(_, .connected) = $0 { return true }; return false }
        }
        await sup.stop()

        let finalState = await sup.state
        XCTAssertEqual(finalState.label, "disconnected")
    }

    // MARK: - 4) stop() 幂等

    func testStopIsIdempotent() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .successStayConnected)
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.stop()  // 从未 start
        await sup.stop()  // 再来一次 —— 不该 crash

        await sup.start()
        _ = await collectEvents(sup) { events in
            events.contains { if case .stateChanged(_, .connected) = $0 { return true }; return false }
        }
        await sup.stop()
        await sup.stop()  // 再来一次

        let finalState = await sup.state
        XCTAssertEqual(finalState.label, "disconnected")
    }

    // MARK: - 5) 失败 → reconnecting

    func testConnectFailureLeadsToReconnecting() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store, autoReconnect: true, maxRetries: 5)
        let cred = makeService(store: store)

        // 只允许无限失败 —— 快速 policy 保证不真等 60s
        let engine = MockSSHEngine(scenario: .connectFails(.connectFailed(underlying: "ECONNREFUSED")))
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()
        let events = await collectEvents(sup) { events in
            events.contains { if case .reconnectScheduled = $0 { return true }; return false }
        }

        let hasScheduled = events.contains { if case .reconnectScheduled(let n, _) = $0 { return n == 1 }; return false }
        XCTAssertTrue(hasScheduled, "应该 emit reconnectScheduled(attempt=1)")

        await sup.stop()
    }

    // MARK: - 6) maxRetries 到顶 → failed

    func testMaxRetriesExhaustedGivesUp() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store, autoReconnect: true, maxRetries: 2)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .connectFails(.connectFailed(underlying: "boom")))
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()
        _ = await collectEvents(sup, until: { events in
            events.contains { if case .gaveUp = $0 { return true }; return false }
        }, timeout: 5.0)

        let finalState = await sup.state
        if case .failed(_, let attempts) = finalState {
            XCTAssertGreaterThan(attempts, 2, "应在 attempt=3（>maxRetries=2）时 giveUp")
        } else {
            XCTFail("最终态应为 .failed，实际 \(finalState.label)")
        }
    }

    // MARK: - 7) 不可重试错误一次即 failed

    func testHostKeyMismatchIsTerminal() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store, autoReconnect: true, maxRetries: 100)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .connectFails(.hostKeyMismatch(expected: "a", actual: "b")))
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()
        _ = await collectEvents(sup, until: { events in
            events.contains { if case .gaveUp = $0 { return true }; return false }
        }, timeout: 3.0)

        let finalState = await sup.state
        if case .failed(let err, let attempts) = finalState {
            XCTAssertEqual(attempts, 1, "hostKeyMismatch 不应重试")
            if case .hostKeyMismatch = err {} else { XCTFail("错误应为 hostKeyMismatch") }
        } else {
            XCTFail("最终态应为 .failed，实际 \(finalState.label)")
        }
    }

    // MARK: - 8) stop() 打断 reconnecting

    func testStopInterruptsReconnecting() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store, autoReconnect: true, maxRetries: 0)
        let cred = makeService(store: store)

        // 用 SlowPolicy（延迟 30s）保证 supervisor 卡在 backoff 里 —— stop 必须能打断
        let engine = MockSSHEngine(scenario: .connectFails(.connectFailed(underlying: "x")))
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: SlowPolicy()
        )

        await sup.start()
        _ = await collectEvents(sup) { events in
            events.contains { if case .stateChanged(_, .reconnecting) = $0 { return true }; return false }
        }

        // 此时 supervisor 应在 backoff sleep 30s；stop 必须秒回
        let before = Date()
        await sup.stop()
        let elapsed = Date().timeIntervalSince(before)
        XCTAssertLessThan(elapsed, 1.0, "stop() 应立即打断 backoff（实测 \(elapsed)s）")

        let finalState = await sup.state
        XCTAssertEqual(finalState.label, "disconnected")
    }

    // MARK: - 9) retryNow() 从 failed

    func testRetryNowFromFailed() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store, autoReconnect: false)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .failThenSuccess(.connectFailed(underlying: "once")))
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()
        _ = await collectEvents(sup, until: { events in
            events.contains { if case .gaveUp = $0 { return true }; return false }
        }, timeout: 3.0)

        // 已 .failed（autoReconnect=false 一次就停）
        let stateBeforeRetry = await sup.state
        XCTAssertEqual(stateBeforeRetry.label.hasPrefix("failed"), true)

        // retryNow —— engine 这次会成功
        await sup.retryNow()
        _ = await collectEvents(sup) { events in
            events.suffix(4).contains { if case .stateChanged(_, .connected) = $0 { return true }; return false }
        }

        await sup.stop()
    }

    // MARK: - 10) 配置错误 → failed

    func testConfigInvalidGoesToFailed() async throws {
        let store = try SwiftDataStore.inMemory()
        // 建一个 hostname 空的 HostAlias（绕过 UI 校验的脏数据）
        let host = HostAlias(hostname: "   ", port: 22, user: "deploy", auth: .password)
        try await store.createHost(host)
        try keychain.setString("x", account: "ssh:deploy@   :22")
        let t = Tunnel(name: "bad", kind: .local, host: host, autoReconnect: false)
        try await store.createTunnel(t)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .successStayConnected)
        let sup = ConnectionSupervisor(
            tunnelID: t.id,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )
        await sup.start()

        _ = await collectEvents(sup, until: { events in
            events.contains { if case .gaveUp = $0 { return true }; return false }
        }, timeout: 3.0)
        let s = await sup.state
        XCTAssertTrue(s.label.hasPrefix("failed"), "hostname 空应立即 giveUp（.unexpected 配置错误）→ \(s.label)")
    }

    // MARK: - 11) retryNow() 在 .connected / .connecting 期间是 no-op

    /// **为什么值得测**：`retryNow()` 是 UI 电源按钮在 `.failed` 状态下的"复活"入口；
    /// 但当用户在其它状态误触发时（比如快速连点 UI），实现必须**无副作用地忽略** —— 而不是崩、不是重置。
    /// 见 [ConnectionSupervisor.retryNow](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/ConnectionSupervisor.swift) 的 `.disconnected/.connecting/.connected` 分支：logger.debug + return。
    func testRetryNowIgnoredWhenConnected() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .successStayConnected)
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()
        _ = await collectEvents(sup) { events in
            events.contains { if case .stateChanged(_, .connected) = $0 { return true }; return false }
        }

        // 从 .connected 触发 retryNow —— 应无状态变化
        await sup.retryNow()
        try await Task.sleep(nanoseconds: 100_000_000) // 100ms 观察窗口
        let stateAfter = await sup.state
        XCTAssertEqual(stateAfter.label, "connected",
                       "retryNow 在 .connected 下应为 no-op，实际 = \(stateAfter.label)")

        await sup.stop()
    }

    // MARK: - 12) start() 从 .failed 重启

    func testStartFromFailedRestarts() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store, autoReconnect: false)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .failThenSuccess(.connectFailed(underlying: "once")))
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()
        _ = await collectEvents(sup) { events in
            events.contains { if case .gaveUp = $0 { return true }; return false }
        }
        let failedState = await sup.state
        XCTAssertTrue(failedState.label.hasPrefix("failed"))

        // Public API 承诺 start() 可以从 .failed 再启动，不应必须改用 retryNow()。
        await sup.start()
        _ = await collectEvents(sup) { events in
            events.contains { if case .stateChanged(_, .connected) = $0 { return true }; return false }
        }
        let restartedState = await sup.state
        XCTAssertEqual(restartedState.label, "connected")

        await sup.stop()
    }

    // MARK: - 13) connect 返回前的终止事件

    func testTerminationEventBeforeConnectReturnsDoesNotHang() async throws {
        let store = try SwiftDataStore.inMemory()
        let tunnelID = try await seedRunnableTunnel(store: store, autoReconnect: false)
        let cred = makeService(store: store)

        let engine = MockSSHEngine(scenario: .disconnectsBeforeConnectReturns)
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: cred,
            store: store,
            engineFactory: { engine },
            policy: FastPolicy()
        )

        await sup.start()
        let events = await collectEvents(sup) { events in
            events.contains { if case .gaveUp = $0 { return true }; return false }
        }
        XCTAssertTrue(events.contains { if case .gaveUp = $0 { return true }; return false },
                      "早到的 disconnected 必须被记住，不能让 supervisor 永久卡住")
        let finalState = await sup.state
        XCTAssertTrue(finalState.label.hasPrefix("failed"))
    }
}

// MARK: - EventCollector

/// 事件收集器 —— actor 保证 append/read 线程安全，`collectEvents` 用它跨 Task 汇总。
@available(macOS 14, *)
private actor EventCollector {
    private var events: [SupervisorEvent] = []
    private(set) var isDone: Bool = false

    func append(_ ev: SupervisorEvent, predicate: @Sendable ([SupervisorEvent]) -> Bool) -> Bool {
        events.append(ev)
        if predicate(events) {
            isDone = true
            return true
        }
        return false
    }

    func snapshot() -> [SupervisorEvent] { events }
}

// MARK: - MockSSHEngine

/// 可编程 SSH 引擎 —— 全部同步逻辑 + AsyncStream 事件，隔离 libssh2 网络行为。
///
/// **场景**：
/// - `.successStayConnected`：`connect` 返回成功 + emit `.connecting/.authenticated`；之后不 emit disconnected（除非被 disconnect() 调用）
/// - `.connectFails(err)`：`connect` 抛 err
/// - `.failThenSuccess(err)`：第一次抛 err，第二次成功
/// - `.disconnectsBeforeConnectReturns`：先 emit disconnected，稍后 connect 才返回
@available(macOS 14, *)
final class MockSSHEngine: SSHEngine, @unchecked Sendable {

    enum Scenario: Sendable {
        case successStayConnected
        case connectFails(SSHEngineError)
        case failThenSuccess(SSHEngineError)
        case disconnectsBeforeConnectReturns
    }

    let identifier = "mock/1.0"

    let events: AsyncStream<SSHEngineEvent>
    private let cont: AsyncStream<SSHEngineEvent>.Continuation
    private let scenario: Scenario
    private let counter = Counter()

    private final class Counter: @unchecked Sendable {
        private var n = 0
        private let lock = NSLock()
        func increment() -> Int {
            lock.lock(); defer { lock.unlock() }
            n += 1
            return n
        }
    }

    init(scenario: Scenario) {
        self.scenario = scenario
        var localCont: AsyncStream<SSHEngineEvent>.Continuation!
        self.events = AsyncStream { localCont = $0 }
        self.cont = localCont
    }

    func connect(_ config: SSHConnectionConfig) async throws {
        let n = counter.increment()

        cont.yield(.connecting(config.endpoint))

        switch scenario {
        case .successStayConnected:
            cont.yield(.authenticated(user: "deploy"))

        case .connectFails(let err):
            throw err

        case .failThenSuccess(let err):
            if n == 1 { throw err }
            cont.yield(.authenticated(user: "deploy"))

        case .disconnectsBeforeConnectReturns:
            cont.yield(.authenticated(user: "deploy"))
            cont.yield(.disconnected(reason: "early termination"))
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func disconnect() async {
        cont.yield(.disconnected(reason: nil))
        cont.finish()
    }
}

// MARK: - Policies for tests

/// 立刻返回 retry(delay: 0)，直到 attempt > maxRetries 或不可重试错误。
@available(macOS 14, *)
struct FastPolicy: ReconnectPolicy {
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

/// 30s 延迟 —— 用来测 stop() 打断 backoff。
@available(macOS 14, *)
struct SlowPolicy: ReconnectPolicy {
    func nextDecision(
        attempt: Int,
        error: SSHEngineError,
        autoReconnect: Bool,
        maxRetries: Int
    ) -> ReconnectDecision {
        guard autoReconnect else { return .giveUp }
        if ExponentialBackoffPolicy.isTerminal(error) { return .giveUp }
        return .retry(delay: 30.0)
    }
}
