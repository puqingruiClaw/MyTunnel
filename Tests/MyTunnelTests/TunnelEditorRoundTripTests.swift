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
            identityFile: nil,
            usePassphrase: false,
            passphrase: "",
            kind: .local,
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
            identityFile: nil,
            usePassphrase: false,
            passphrase: "",
            kind: .local,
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
            identityFile: nil,
            usePassphrase: false,
            passphrase: "",
            kind: .local,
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

    func testSaveExistingMigratesPasswordWhenEndpointChanges() async throws {
        let store = try SwiftDataStore.inMemory()
        let backend = TunnelEditorStoreBackend(store: store, keychain: keychain)

        var draft = TunnelEditorDraft(
            name: "migrate-password",
            autoStart: false,
            autoReconnect: true,
            maxRetries: 0,
            hostname: "old.example",
            hostPort: 22,
            user: "old-user",
            auth: .password,
            password: "keep-me",
            identityFile: nil,
            usePassphrase: false,
            passphrase: "",
            kind: .local,
            listenHost: "127.0.0.1",
            listenPort: 3307,
            targetHost: "mysql.internal",
            targetPort: 3306
        )
        let id = try await backend.saveNew(draft: draft)

        draft.hostname = "new.example"
        draft.hostPort = 2222
        draft.user = "new-user"
        draft.password = ""
        try await backend.saveExisting(id: id, draft: draft)

        let newAccount = "ssh:new-user@new.example:2222"
        XCTAssertEqual(try keychain.getString(account: newAccount), "keep-me")
        let credential = try await CredentialService(
            store: store,
            keychain: keychain,
            promptProvider: nil
        ).fetchCredential(tunnelID: id)
        XCTAssertEqual(credential, .password(user: "new-user", password: "keep-me"),
                       "endpoint 变更后 CredentialService 必须能按新 account 读到旧密码")
    }

    // MARK: - T3.2 Public-key + passphrase 集成

    /// 编辑器保存 `.publicKey(passphraseInKeychain: true)` 时，应把 passphrase 写入
    /// `passphrase:<host>@<ref>` 而非 `ssh:` 前缀 —— 与 [CredentialAccountKey](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 契约一致。
    func testSaveNewPublicKeyStoresPassphraseUnderPassphraseAccount() async throws {
        let store = try SwiftDataStore.inMemory()
        let backend = TunnelEditorStoreBackend(store: store, keychain: keychain)

        let identity = URL(fileURLWithPath: "/tmp/id_ed25519")
        let draft = TunnelEditorDraft(
            name: "pk-tunnel",
            autoStart: false,
            autoReconnect: true,
            maxRetries: 0,
            hostname: "bastion.prod",
            hostPort: 22,
            user: "deploy",
            auth: .publicKey(passphraseInKeychain: true),
            password: "",
            identityFile: identity,
            usePassphrase: true,
            passphrase: "pk-secret",
            kind: .local,
            listenHost: "127.0.0.1",
            listenPort: 3307,
            targetHost: "mysql.internal",
            targetPort: 3306
        )
        let id = try await backend.saveNew(draft: draft)

        // 隧道加载回来：identityFile / auth 一致；passphrase 不回显。
        let loaded = try await backend.loadExisting(id: id)
        XCTAssertEqual(loaded.identityFile, identity)
        XCTAssertEqual(loaded.auth, .publicKey(passphraseInKeychain: true))
        XCTAssertTrue(loaded.usePassphrase)
        XCTAssertEqual(loaded.passphrase, "")

        // Keychain: `ssh:` 账号不应命中；`passphrase:<host>@<ref>` 应命中。
        let sshAccount = "ssh:deploy@bastion.prod:22"
        let passphraseAccount = "passphrase:bastion.prod@\(sshAccount)"
        XCTAssertEqual(try keychain.getString(account: passphraseAccount), "pk-secret")
    }

    func testSaveExistingMigratesPassphraseWhenHostChanges() async throws {
        let store = try SwiftDataStore.inMemory()
        let backend = TunnelEditorStoreBackend(store: store, keychain: keychain)
        let identity = URL(fileURLWithPath: "/tmp/id_ed25519")
        var draft = TunnelEditorDraft(
            name: "migrate-passphrase",
            autoStart: false,
            autoReconnect: true,
            maxRetries: 0,
            hostname: "old.example",
            hostPort: 22,
            user: "deploy",
            auth: .publicKey(passphraseInKeychain: true),
            password: "",
            identityFile: identity,
            usePassphrase: true,
            passphrase: "keep-passphrase",
            kind: .local,
            listenHost: "127.0.0.1",
            listenPort: 3307,
            targetHost: "mysql.internal",
            targetPort: 3306
        )
        let id = try await backend.saveNew(draft: draft)

        draft.hostname = "new.example"
        draft.passphrase = ""
        try await backend.saveExisting(id: id, draft: draft)

        let newRef = "ssh:deploy@new.example:22"
        let newAccount = "passphrase:new.example@\(newRef)"
        XCTAssertEqual(try keychain.getString(account: newAccount), "keep-passphrase")
        let credential = try await CredentialService(
            store: store,
            keychain: keychain,
            promptProvider: nil
        ).fetchCredential(tunnelID: id)
        XCTAssertEqual(
            credential,
            .privateKey(user: "deploy", privateKeyPath: identity, passphrase: "keep-passphrase")
        )
    }

    func testSaveExistingRepairsMissingHost() async throws {
        let store = try SwiftDataStore.inMemory()
        let backend = TunnelEditorStoreBackend(store: store, keychain: keychain)
        let tunnel = Tunnel(name: "damaged", kind: .local, host: nil)
        try await store.createTunnel(tunnel)

        let draft = TunnelEditorDraft(
            name: "repaired",
            autoStart: false,
            autoReconnect: true,
            maxRetries: 0,
            hostname: "repaired.example",
            hostPort: 22,
            user: "deploy",
            auth: .password,
            password: "repaired-secret",
            identityFile: nil,
            usePassphrase: false,
            passphrase: "",
            kind: .local,
            listenHost: "127.0.0.1",
            listenPort: 3307,
            targetHost: "mysql.internal",
            targetPort: 3306
        )
        try await backend.saveExisting(id: tunnel.id, draft: draft)

        let repaired = try await store.fetchTunnel(id: tunnel.id)
        XCTAssertEqual(repaired.host?.hostname, "repaired.example")
        XCTAssertEqual(repaired.host?.keychainRef, "ssh:deploy@repaired.example:22")
        let credential = try await CredentialService(
            store: store,
            keychain: keychain,
            promptProvider: nil
        ).fetchCredential(tunnelID: tunnel.id)
        XCTAssertEqual(credential, .password(user: "deploy", password: "repaired-secret"))
    }

    // MARK: - T3.4 Dynamic (SOCKS5) 集成

    /// dynamic 隧道保存后：kindRaw 落库为 "dynamic"，Bindings 里 targetHost/Port 被清零。
    func testSaveNewDynamicKindClearsTargetAndPersistsKind() async throws {
        let store = try SwiftDataStore.inMemory()
        let backend = TunnelEditorStoreBackend(store: store, keychain: keychain)

        let draft = TunnelEditorDraft(
            name: "socks",
            autoStart: false,
            autoReconnect: true,
            maxRetries: 0,
            hostname: "bastion.prod",
            hostPort: 22,
            user: "deploy",
            auth: .password,
            password: "s3cret",
            identityFile: nil,
            usePassphrase: false,
            passphrase: "",
            kind: .dynamic,
            listenHost: "127.0.0.1",
            listenPort: 1080,
            targetHost: "ignored",
            targetPort: 9999
        )
        let id = try await backend.saveNew(draft: draft)
        let loaded = try await backend.loadExisting(id: id)
        XCTAssertEqual(loaded.kind, .dynamic)
        XCTAssertEqual(loaded.listenPort, 1080)
        XCTAssertEqual(loaded.targetHost, "", "dynamic binding 应清空 targetHost")
        XCTAssertEqual(loaded.targetPort, 0, "dynamic binding 应清空 targetPort")
    }
}
