import Foundation
import XCTest
@testable import MyTunnelDomain
import MyTunnelPlatform
import MyTunnelSSH

/// [CredentialService](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 的针对性单测。
///
/// **测试隔离策略**：
/// - Keychain：每个用例用 UUID 前缀 service，`tearDown` 用 `SecItemDelete` 全 service 清扫；
/// - SwiftData：`SwiftDataStore.inMemory()` 每次全新容器；
/// - Prompt provider：`StubPromptProvider` 用 `Sendable` 引用类型持有可变状态（`@unchecked` +
///   `NSLock`），支持"返回固定值 / 抛错 / 记录调用次数"三种模式。
///
/// **覆盖矩阵**：
/// 1. `.password` + Keychain 已有 → 直接命中
/// 2. `.password` + Keychain 缺 + prompt 有 → 走 prompt + 回写 Keychain
/// 3. `.password` + Keychain 缺 + 无 provider → 抛 `.configurationInvalid`
/// 4. `.publicKey(passphraseInKeychain=false)` → `.privateKey(passphrase: nil)`
/// 5. `.publicKey(passphraseInKeychain=true)` + Keychain 命中 → `.privateKey(passphrase: ...)`
/// 6. `.publicKey` 但 `identityFile == nil` → `.configurationInvalid`
/// 7. `.publicKey(passphraseInKeychain=true)` 但 `keychainRef == nil` → `.configurationInvalid`
/// 8. `.agent` / `.keyboardInteractive` → `.configurationInvalid`
/// 9. `tunnel.host == nil` → `.hostMissing`
/// 10. `storePassword` + `fetchCredential` 端到端；`forgetSecret` 幂等
/// 11. Prompt 抛 `.userCancelled` → 透传
/// 12. `CredentialAccountKey` 形状锁定
@available(macOS 14, *)
final class CredentialServiceTests: XCTestCase {

    // MARK: - Test isolation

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

    // MARK: - Helpers

    private func makeStore() throws -> SwiftDataStore {
        try SwiftDataStore.inMemory()
    }

    private func makeService(prompt: (any CredentialPromptProviding)? = nil) throws -> (CredentialService, SwiftDataStore) {
        let store = try makeStore()
        let svc = CredentialService(store: store, keychain: keychain, promptProvider: prompt)
        return (svc, store)
    }

    /// 构造一条完整的 Tunnel（含 HostAlias）并落库，返回 tunnelID。
    private func seedTunnel(
        store: SwiftDataStore,
        auth: AuthMethod,
        identityFile: URL? = nil,
        keychainRef: String? = nil,
        hostname: String = "bastion.example.com",
        port: Int = 22,
        user: String = "deploy"
    ) async throws -> UUID {
        let host = HostAlias(
            hostname: hostname,
            port: port,
            user: user,
            auth: auth,
            keychainRef: keychainRef,
            identityFile: identityFile
        )
        let tunnel = Tunnel(name: "t-\(UUID().uuidString.prefix(6))", kind: .local, host: host)
        _ = try await store.createTunnel(tunnel)
        return tunnel.id
    }

    // MARK: - 1) password path: keychain hit

    func testFetchCredentialPasswordFromKeychain() async throws {
        let (svc, store) = try makeService()
        let tid = try await seedTunnel(store: store, auth: .password)
        // 预置密码到 Keychain
        try keychain.setString("s3cret", account: "ssh:deploy@bastion.example.com:22")

        let cred = try await svc.fetchCredential(tunnelID: tid)
        guard case let .password(user, pw) = cred else {
            return XCTFail("expected .password, got \(cred)")
        }
        XCTAssertEqual(user, "deploy")
        XCTAssertEqual(pw, "s3cret")
    }

    // MARK: - 2) password path: keychain miss → prompt → write back

    func testFetchCredentialPasswordViaPromptAndPersist() async throws {
        let prompt = StubPromptProvider(mode: .returns("typed-in-pw"))
        let (svc, store) = try makeService(prompt: prompt)
        let tid = try await seedTunnel(store: store, auth: .password)

        let cred = try await svc.fetchCredential(tunnelID: tid)
        guard case let .password(_, pw) = cred else {
            return XCTFail("expected .password")
        }
        XCTAssertEqual(pw, "typed-in-pw")
        XCTAssertEqual(prompt.callCount, 1, "prompt 应被调一次")

        // 第二次调用应该 Keychain 命中，不再触发 prompt
        _ = try await svc.fetchCredential(tunnelID: tid)
        XCTAssertEqual(prompt.callCount, 1, "prompt 不应被再次调用")
    }

    // MARK: - 3) password miss & no provider → configurationInvalid

    func testFetchCredentialMissingSecretWithoutPromptFails() async throws {
        let (svc, store) = try makeService(prompt: nil)
        let tid = try await seedTunnel(store: store, auth: .password)

        await XCTAssertThrowsErrorAsync(try await svc.fetchCredential(tunnelID: tid)) { err in
            guard case .configurationInvalid = err else {
                return XCTFail("expected .configurationInvalid, got \(err)")
            }
        }
    }

    // MARK: - 4) publicKey w/o passphrase

    func testFetchCredentialPublicKeyNoPassphrase() async throws {
        let (svc, store) = try makeService()
        let key = URL(fileURLWithPath: "/Users/tester/.ssh/id_ed25519")
        let tid = try await seedTunnel(
            store: store,
            auth: .publicKey(passphraseInKeychain: false),
            identityFile: key
        )

        let cred = try await svc.fetchCredential(tunnelID: tid)
        guard case let .privateKey(user, path, pass) = cred else {
            return XCTFail("expected .privateKey")
        }
        XCTAssertEqual(user, "deploy")
        XCTAssertEqual(path, key)
        XCTAssertNil(pass)
    }

    // MARK: - 5) publicKey with passphrase in keychain (hit)

    func testFetchCredentialPublicKeyWithPassphrase() async throws {
        let (svc, store) = try makeService()
        let key = URL(fileURLWithPath: "/Users/tester/.ssh/id_ed25519")
        let ref = "mykey-v1"
        try keychain.setString("phrase!", account: "passphrase:bastion.example.com@\(ref)")

        let tid = try await seedTunnel(
            store: store,
            auth: .publicKey(passphraseInKeychain: true),
            identityFile: key,
            keychainRef: ref
        )

        let cred = try await svc.fetchCredential(tunnelID: tid)
        guard case let .privateKey(_, _, pass) = cred else {
            return XCTFail("expected .privateKey")
        }
        XCTAssertEqual(pass, "phrase!")
    }

    // MARK: - 6) publicKey but identityFile == nil

    func testFetchCredentialPublicKeyMissingIdentityFileFails() async throws {
        let (svc, store) = try makeService()
        let tid = try await seedTunnel(
            store: store,
            auth: .publicKey(passphraseInKeychain: false),
            identityFile: nil
        )
        await XCTAssertThrowsErrorAsync(try await svc.fetchCredential(tunnelID: tid)) { err in
            guard case let .configurationInvalid(reason) = err else {
                return XCTFail("expected .configurationInvalid")
            }
            XCTAssertTrue(reason.contains("identityFile"))
        }
    }

    // MARK: - 7) publicKey+passphraseInKeychain but keychainRef == nil

    func testFetchCredentialPublicKeyMissingKeychainRefFails() async throws {
        let (svc, store) = try makeService()
        let key = URL(fileURLWithPath: "/Users/tester/.ssh/id_ed25519")
        let tid = try await seedTunnel(
            store: store,
            auth: .publicKey(passphraseInKeychain: true),
            identityFile: key,
            keychainRef: nil
        )
        await XCTAssertThrowsErrorAsync(try await svc.fetchCredential(tunnelID: tid)) { err in
            guard case let .configurationInvalid(reason) = err else {
                return XCTFail("expected .configurationInvalid")
            }
            XCTAssertTrue(reason.contains("keychainRef"))
        }
    }

    // MARK: - 8) unsupported auth methods

    func testFetchCredentialAgentReturnsAgentCredential() async throws {
        let (svc, store) = try makeService()
        let tid = try await seedTunnel(store: store, auth: .agent, user: "alice")
        let cred = try await svc.fetchCredential(tunnelID: tid)
        guard case let .agent(user) = cred else {
            return XCTFail("expected .agent, got \(cred)")
        }
        XCTAssertEqual(user, "alice")
    }

    func testFetchCredentialKeyboardInteractiveIsRejectedForNow() async throws {
        let (svc, store) = try makeService()
        let tid = try await seedTunnel(store: store, auth: .keyboardInteractive)
        await XCTAssertThrowsErrorAsync(try await svc.fetchCredential(tunnelID: tid)) { err in
            guard case .configurationInvalid = err else {
                return XCTFail("expected .configurationInvalid")
            }
        }
    }

    // MARK: - 9) tunnel without host

    func testFetchCredentialHostMissingFails() async throws {
        let (svc, store) = try makeService()
        // 直接建一个 host 为空的 Tunnel（半成品配置）
        let tunnel = Tunnel(name: "draft", kind: .local, host: nil)
        _ = try await store.createTunnel(tunnel)

        await XCTAssertThrowsErrorAsync(try await svc.fetchCredential(tunnelID: tunnel.id)) { err in
            guard case let .hostMissing(id) = err else {
                return XCTFail("expected .hostMissing")
            }
            XCTAssertEqual(id, tunnel.id)
        }
    }

    // MARK: - 10) explicit CRUD API: storePassword + forgetSecret

    func testStorePasswordThenFetchAndForget() async throws {
        let (svc, store) = try makeService()
        let tid = try await seedTunnel(
            store: store, auth: .password,
            hostname: "db01", port: 2222, user: "root"
        )
        try await svc.storePassword("hunter2", user: "root", host: "db01", port: 2222)

        let cred = try await svc.fetchCredential(tunnelID: tid)
        guard case let .password(_, pw) = cred, pw == "hunter2" else {
            return XCTFail("expected password 'hunter2', got \(cred)")
        }

        // forgetSecret 幂等：第一次成功，第二次也不抛
        let account = CredentialAccountKey.password(user: "root", host: "db01", port: 2222)
        try await svc.forgetSecret(account: account)
        try await svc.forgetSecret(account: account)

        // 删完后 fetch（无 prompt）→ 抛 configurationInvalid
        await XCTAssertThrowsErrorAsync(try await svc.fetchCredential(tunnelID: tid)) { err in
            guard case .configurationInvalid = err else {
                return XCTFail("expected .configurationInvalid post-forget")
            }
        }
    }

    // MARK: - 11) prompt cancellation propagates

    func testPromptCancellationPropagates() async throws {
        let prompt = StubPromptProvider(mode: .throws(CredentialServiceError.userCancelled))
        let (svc, store) = try makeService(prompt: prompt)
        let tid = try await seedTunnel(store: store, auth: .password)

        await XCTAssertThrowsErrorAsync(try await svc.fetchCredential(tunnelID: tid)) { err in
            guard case .userCancelled = err else {
                return XCTFail("expected .userCancelled, got \(err)")
            }
        }
    }

    // MARK: - 12) account key shape

    func testAccountKeyShape() {
        XCTAssertEqual(
            CredentialAccountKey.password(user: "u", host: "h", port: 22),
            "ssh:u@h:22"
        )
        XCTAssertEqual(
            CredentialAccountKey.passphrase(host: "h", ref: "r"),
            "passphrase:h@r"
        )
    }
}

// MARK: - Async XCTAssertThrowsError

/// XCTest 官方 `XCTAssertThrowsError` 不支持 `async` throw；这是社区通行的补丁。
@available(macOS 14, *)
func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ errorHandler: (CredentialServiceError) -> Void = { _ in }
) async {
    do {
        _ = try await expression()
        XCTFail("expected throw but succeeded", file: file, line: line)
    } catch let err as CredentialServiceError {
        errorHandler(err)
    } catch {
        XCTFail("expected CredentialServiceError but got \(error)", file: file, line: line)
    }
}

// MARK: - StubPromptProvider

/// 测试用 prompt provider —— 支持两种模式：
/// - `.returns(String)`：无论 reason 是什么都返回固定字符串；
/// - `.throws(CredentialServiceError)`：直接抛出预设错误。
///
/// 用 `@unchecked Sendable` + `NSLock` 是因为需要在测试断言里读 `callCount`，
/// 又要满足 `CredentialPromptProviding: Sendable` 约束；对测试代码这个复杂度可以接受。
final class StubPromptProvider: CredentialPromptProviding, @unchecked Sendable {
    enum Mode {
        case returns(String)
        case failure(CredentialServiceError)

        static func `throws`(_ error: CredentialServiceError) -> Mode { .failure(error) }
    }

    private let lock = NSLock()
    private var _callCount = 0
    private let mode: Mode

    var callCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _callCount
    }

    init(mode: Mode) {
        self.mode = mode
    }

    func requestSecret(reason: String) async throws -> String {
        lock.lock()
        _callCount += 1
        lock.unlock()
        switch mode {
        case .returns(let s): return s
        case .failure(let error): throw error
        }
    }
}
