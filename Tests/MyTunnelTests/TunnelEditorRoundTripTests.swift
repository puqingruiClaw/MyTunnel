import Foundation
import Security
import XCTest
@testable import MyTunnelDomain
@testable import MyTunnelPlatform
@testable import MyTunnelUI

/// [TunnelEditorStoreBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) × [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift) × [KeychainStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/KeychainStore.swift) 跨层集成测试。
///
/// **为什么这条测试对 T2.10 是关键增量**（在既有 `KeychainStoreTests` / `SwiftDataStoreTests` 之上）：
/// - 前两组测试是**独立层**内的 round-trip；本 suite 验证的是**用户实际编辑流程**：
///   view model → backend → SwiftData 写入 → Keychain upsert → 再读回来能重建同一个 draft。
/// - 覆盖 T2.9 编辑器与 T2.10 Keychain 契约的**接缝**：如果任何一层的键名 / 编码 / 关系映射出错，
///   这条集成用例会立刻炸；仅靠层内测试无法暴露。
///
/// **门控**：与 [KeychainStoreTests](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/KeychainStoreTests.swift) 同款 `MYTUNNEL_SKIP_KEYCHAIN` 门。
@available(macOS 14, *)
@MainActor
final class TunnelEditorRoundTripTests: XCTestCase {

    private var testService: String!
    private var keychain: KeychainStore!

    override func setUpWithError() throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["MYTUNNEL_SKIP_KEYCHAIN"] == "1",
            "MYTUNNEL_SKIP_KEYCHAIN=1：跳过 Keychain 集成测试"
        )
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

    // MARK: - saveNew + loadExisting 往返

    func testSaveNewThenLoadReturnsEquivalentDraft() async throws {
        let store = try SwiftDataStore.inMemory()
        let backend = TunnelEditorStoreBackend(store: store, keychain: keychain)

        let draft = TunnelEditorDraft(
            name: "prod-mysql",
            autoStart: false,
            autoReconnect: true,
            maxRetries: 3,
            hostname: "bastion.prod",
            hostPort: 22,
            user: "deploy",
            auth: .password,
            password: "s3cret",
            listenHost: "127.0.0.1",
            listenPort: 3307,
            targetHost: "mysql.internal",
            targetPort: 3306
        )

        let id = try await backend.saveNew(draft: draft)
        let loaded = try await backend.loadExisting(id: id)

        // password 永不回显（安全约束）；其它字段应等价。
        XCTAssertEqual(loaded.name, draft.name)
        XCTAssertEqual(loaded.hostname, draft.hostname)
        XCTAssertEqual(loaded.hostPort, draft.hostPort)
        XCTAssertEqual(loaded.user, draft.user)
        XCTAssertEqual(loaded.auth, draft.auth)
        XCTAssertEqual(loaded.listenHost, draft.listenHost)
        XCTAssertEqual(loaded.listenPort, draft.listenPort)
        XCTAssertEqual(loaded.targetHost, draft.targetHost)
        XCTAssertEqual(loaded.targetPort, draft.targetPort)
        XCTAssertEqual(loaded.autoReconnect, draft.autoReconnect)
        XCTAssertEqual(loaded.maxRetries, draft.maxRetries)
        XCTAssertEqual(loaded.password, "", "password 永不通过 loadExisting 回显")

        // Keychain 侧：能通过预期账号读到密码。
        let account = "ssh:deploy@bastion.prod:22"
        let secret = try keychain.getString(account: account)
        XCTAssertEqual(secret, "s3cret", "编辑器的 Keychain 写入路径必须与 CredentialAccountKey 契约一致")
    }

    // MARK: - saveExisting 覆盖既有值 + Keychain upsert

    func testSaveExistingUpdatesTunnelAndUpsertsKeychain() async throws {
        let store = try SwiftDataStore.inMemory()
        let backend = TunnelEditorStoreBackend(store: store, keychain: keychain)

        let initial = TunnelEditorDraft(
            name: "v1",
            autoStart: false,
            autoReconnect: true,
            maxRetries: 0,
            hostname: "bastion.prod",
            hostPort: 22,
            user: "deploy",
            auth: .password,
            password: "pw-v1",
            listenHost: "127.0.0.1",
            listenPort: 3307,
            targetHost: "mysql.internal",
            targetPort: 3306
        )
        let id = try await backend.saveNew(draft: initial)

        var updated = initial
        updated.name = "v2"
        updated.maxRetries = 5
        updated.targetPort = 3308
        updated.password = "pw-v2"
        try await backend.saveExisting(id: id, draft: updated)

        // 隧道字段
        let reloaded = try await backend.loadExisting(id: id)
        XCTAssertEqual(reloaded.name, "v2")
        XCTAssertEqual(reloaded.maxRetries, 5)
        XCTAssertEqual(reloaded.targetPort, 3308)

        // Keychain 应 upsert 到 pw-v2（不是 duplicate item）
        let account = "ssh:deploy@bastion.prod:22"
        XCTAssertEqual(try keychain.getString(account: account), "pw-v2",
                       "第二次保存必须走 Keychain upsert，不能残留 pw-v1")
    }

    // MARK: - 空 password 保留既有值（编辑既有隧道时的常见路径）

    func testSaveExistingWithEmptyPasswordDoesNotOverwriteKeychain() async throws {
        let store = try SwiftDataStore.inMemory()
        let backend = TunnelEditorStoreBackend(store: store, keychain: keychain)

        var draft = TunnelEditorDraft(
            name: "hold",
            autoStart: false,
            autoReconnect: true,
            maxRetries: 0,
            hostname: "bastion.prod",
            hostPort: 22,
            user: "deploy",
            auth: .password,
            password: "keep-me",
            listenHost: "127.0.0.1",
            listenPort: 3307,
            targetHost: "mysql.internal",
            targetPort: 3306
        )
        let id = try await backend.saveNew(draft: draft)

        // 编辑：改 name，password 留空（模拟用户不重置密码）
        draft.name = "hold-v2"
        draft.password = ""
        try await backend.saveExisting(id: id, draft: draft)

        let account = "ssh:deploy@bastion.prod:22"
        XCTAssertEqual(try keychain.getString(account: account), "keep-me",
                       "编辑时留空密码不应擦除既存 Keychain item")
    }
}
