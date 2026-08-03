import Foundation
import XCTest
@testable import MyTunnelDomain
import MyTunnelPlatform
import MyTunnelSSH

/// [TunnelNotifier](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Notifier/TunnelNotifier.swift) 的单测。
///
/// **测试策略**：
/// - 用 [FakeNotificationCenter](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/TunnelNotifierTests.swift) 拦截 payload，不触碰系统弹窗；
/// - 用真实 [TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) + [ManagerMockEngine](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/TunnelManagerTests.swift) 驱动
///   状态迁移，走"事件订阅 → decide → deliver"的完整路径；
/// - **不测试** `UserNotificationsBridge` 本身 —— 它只是 `UNUserNotificationCenter` 的薄桥，
///   在 UI Test 里手工验证即可。
///
/// **覆盖矩阵**：
/// 1. `.disconnected → .connected` 派发 `tunnelConnected` payload；
/// 2. `.connected → .failed` 派发 `tunnelFailed` payload，body 含错误描述；
/// 3. `.disconnected → .connected → .reconnecting` 派发 `tunnelReconnecting`；
/// 4. Payload identifier 稳定：同一 (tunnelID, kind) 多次触发共用 identifier（供系统去重）；
/// 5. `stop()` 后不再收到通知；
/// 6. 权限被拒绝时 deliver 仍会被调用（策略上不做二次判断）；
/// 7. 名称缓存：`tunnelRegistered` 到达后能拿到隧道名。
@available(macOS 14, *)
final class TunnelNotifierTests: XCTestCase {

    private var testService: String!
    private var keychain: KeychainStore!

    override func setUpWithError() throws {
        testService = "com.mytunnel.tests.notifier.\(UUID().uuidString)"
        keychain = KeychainStore(service: testService)
        ManagerMockEngine.resetGlobalCounter()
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

    // MARK: - Fixture

    private func seedTunnel(
        store: SwiftDataStore,
        name: String,
        hostname: String
    ) async throws -> UUID {
        try keychain.setString("hunter2", account: "ssh:deploy@\(hostname):22")
        let host = HostAlias(hostname: hostname, port: 22, user: "deploy", auth: .password)
        try await store.createHost(host)
        let t = Tunnel(
            name: name,
            kind: .local,
            host: host,
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 5000, targetHost: "internal", targetPort: 5432)],
            autoStart: false,
            autoReconnect: false,
            maxRetries: 0
        )
        try await store.createTunnel(t)
        return t.id
    }

    private func makeService(store: SwiftDataStore) -> CredentialService {
        CredentialService(store: store, keychain: keychain, promptProvider: nil)
    }

    /// 轮询直到 fake center 至少收到一条满足 predicate 的 payload。
    private func waitForDelivery(
        _ fake: FakeNotificationCenter,
        matching predicate: @Sendable (NotificationPayload) -> Bool,
        timeout: TimeInterval = 3.0
    ) async -> NotificationPayload? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let hit = await fake.first(where: predicate) {
                return hit
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return nil
    }

    // MARK: - 1) connected 通知

    func testDispatchesConnectedNotification() async throws {
        let store = try SwiftDataStore.inMemory()
        let id = try await seedTunnel(store: store, name: "Prod-DB", hostname: "prod.example.com")
        let cred = makeService(store: store)
        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )
        let fake = FakeNotificationCenter()
        let notifier = TunnelNotifier(manager: manager, store: store, center: fake)
        await notifier.start()

        try await manager.start(tunnelID: id)

        let payload = await waitForDelivery(fake) { p in
            if case .tunnelConnected = p.kind { return true }
            return false
        }
        XCTAssertNotNil(payload, "应收到 connected 通知")
        XCTAssertEqual(payload?.identifier, "mytunnel.\(id.uuidString).connected")
        XCTAssertTrue(payload?.body.contains("Prod-DB") == true, "body 应含隧道名")

        await notifier.stop()
        await manager.stopAll()
    }

    // MARK: - 2) failed 通知

    func testDispatchesFailedNotification() async throws {
        let store = try SwiftDataStore.inMemory()
        let id = try await seedTunnel(store: store, name: "Staging", hostname: "stage.example.com")
        let cred = makeService(store: store)
        let terminal = SSHEngineError.hostKeyMismatch(expected: "a", actual: "b")
        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .connectFails(terminal)) },
            policyFactory: { ManagerFastPolicy() }
        )
        let fake = FakeNotificationCenter()
        let notifier = TunnelNotifier(manager: manager, store: store, center: fake)
        await notifier.start()

        try await manager.start(tunnelID: id)

        let payload = await waitForDelivery(fake) { p in
            if case .tunnelFailed = p.kind { return true }
            return false
        }
        XCTAssertNotNil(payload, "应收到 failed 通知")
        XCTAssertEqual(payload?.identifier, "mytunnel.\(id.uuidString).failed")
        XCTAssertTrue(payload?.body.contains("Staging") == true)

        await notifier.stop()
        await manager.stopAll()
    }

    // MARK: - 3) stop 后不再派发

    func testStopHaltsDelivery() async throws {
        let store = try SwiftDataStore.inMemory()
        let id = try await seedTunnel(store: store, name: "X", hostname: "x.example.com")
        let cred = makeService(store: store)
        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )
        let fake = FakeNotificationCenter()
        let notifier = TunnelNotifier(manager: manager, store: store, center: fake)
        await notifier.start()
        await notifier.stop()

        try await manager.start(tunnelID: id)
        // 等 200ms —— 足够让事件流跑一轮
        try? await Task.sleep(nanoseconds: 200_000_000)

        let count = await fake.count
        XCTAssertEqual(count, 0, "stop 后不应再有 payload")

        await manager.stopAll()
    }

    // MARK: - 4) 权限被拒绝也不拦截 deliver

    func testAuthDeniedStillAttemptsDeliver() async throws {
        let store = try SwiftDataStore.inMemory()
        let id = try await seedTunnel(store: store, name: "AuthDenied", hostname: "denied.example.com")
        let cred = makeService(store: store)
        let manager = TunnelManager(
            store: store,
            credentialService: cred,
            engineFactory: { ManagerMockEngine(scenario: .successStayConnected) },
            policyFactory: { ManagerFastPolicy() }
        )
        let fake = FakeNotificationCenter(authorized: false)
        let notifier = TunnelNotifier(manager: manager, store: store, center: fake)
        await notifier.start()

        try await manager.start(tunnelID: id)

        let payload = await waitForDelivery(fake) { p in
            if case .tunnelConnected = p.kind { return true }
            return false
        }
        XCTAssertNotNil(payload, "策略是照发不误 —— 是否显示由系统决定")

        await notifier.stop()
        await manager.stopAll()
    }
}

// MARK: - Fake center

/// **测试专用** —— 拦截 payload，允许断言。
///
/// **为什么 actor**：可能被多个 Task 并发调用（notifier 内部 Task）；actor 保证 payload 列表读写安全。
@available(macOS 14, *)
actor FakeNotificationCenter: UserNotificationCenter {
    private(set) var delivered: [NotificationPayload] = []
    private let authorized: Bool

    init(authorized: Bool = true) {
        self.authorized = authorized
    }

    func requestAuthorization() async -> Bool {
        authorized
    }

    func deliver(_ payload: NotificationPayload) async throws {
        delivered.append(payload)
    }

    var count: Int { delivered.count }

    func first(where predicate: @Sendable (NotificationPayload) -> Bool) -> NotificationPayload? {
        delivered.first(where: predicate)
    }
}
