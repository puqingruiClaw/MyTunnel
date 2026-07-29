import XCTest
@testable import MyTunnelSSH

final class LibSSH2EngineTests: XCTestCase {

    // MARK: - Factory / lifecycle

    func testFactoryReturnsLibSSH2Engine() {
        let engine = MyTunnelSSH.makeLibSSH2Engine()
        XCTAssertTrue(engine.identifier.hasPrefix("libssh2/"),
                      "expected libssh2/* identifier, got \(engine.identifier)")
    }

    func testEngineExposesEventStream() async {
        let engine = LibSSH2Engine()
        // 拿一次 stream 只是保证初始化路径不 crash；不消费。
        _ = engine.events
        await engine.disconnect()
    }

    // MARK: - Value type invariants

    func testSSHEndpointDescription() {
        let ep = SSHEndpoint(host: "example.com", port: 2222)
        XCTAssertEqual(ep.description, "example.com:2222")
    }

    func testSSHForwardSpecLocalDescription() {
        let spec = SSHForwardSpec(
            direction: .local,
            bindHost: "127.0.0.1", bindPort: 3307,
            targetHost: "mysql.internal", targetPort: 3306
        )
        XCTAssertEqual(spec.description, "-L 127.0.0.1:3307:mysql.internal:3306")
    }

    func testSSHForwardSpecDynamicDescriptionIgnoresTarget() {
        let spec = SSHForwardSpec(direction: .dynamic, bindHost: "127.0.0.1", bindPort: 1080)
        XCTAssertEqual(spec.description, "-D 127.0.0.1:1080")
    }

    func testCredentialUserAccessor() {
        let pw: SSHCredential = .password(user: "alice", password: "secret")
        XCTAssertEqual(pw.user, "alice")

        let pk: SSHCredential = .privateKey(
            user: "bob",
            privateKeyPath: URL(fileURLWithPath: "/tmp/id_ed25519"),
            passphrase: nil
        )
        XCTAssertEqual(pk.user, "bob")
    }

    // MARK: - Error path (no sshd required)

    /// 目标地址不可达时应该抛 `SSHEngineError`，且**不**在事件流里泄漏未终结的 continuation。
    func testConnectToUnreachableHostFails() async {
        let engine = LibSSH2Engine()
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 1), // port 1 保留，几乎必然 refused
            credential: .password(user: "nobody", password: "nobody"),
            forwards: [],
            connectTimeout: 2
        )

        do {
            try await engine.connect(cfg)
            XCTFail("expected connect to fail against 127.0.0.1:1")
        } catch let error as SSHEngineError {
            switch error {
            case .connectFailed, .handshakeFailed, .invalidEndpoint:
                break // OK
            default:
                XCTFail("unexpected SSHEngineError: \(error)")
            }
        } catch {
            XCTFail("unexpected error type: \(error)")
        }

        await engine.disconnect()
    }

    // MARK: - Real sshd (skipped until Docker fixture is up)

    /// 针对 `scripts/test-sshd.sh` 的靶机验证 handshake + 公钥认证成功，
    /// 并核对返回的指纹与 [Tests/Fixtures/known_hosts](../Fixtures/known_hosts)
    /// 里的 ed25519 摘要一致。
    /// 触发方式：`MYTUNNEL_RUN_LIVE_SSHD=1 swift test`。
    func testLiveHandshakeAgainstDockerSSHD() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["MYTUNNEL_RUN_LIVE_SSHD"] == "1",
            "requires docker-compose sshd fixture; set MYTUNNEL_RUN_LIVE_SSHD=1"
        )

        // linuxserver/openssh-server 只允许公钥登录，因此这里用 fixtures 里
        // 的 tester_ed25519 私钥；这条路径同时覆盖 libssh2 的
        // libssh2_userauth_publickey_fromfile_ex 分支。
        let keyPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/Fixtures/ssh-keys/tester_ed25519")

        let engine = LibSSH2Engine()
        let fp = try await engine.spikeConnect(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 2222),
            credential: .privateKey(user: "tester", privateKeyPath: keyPath, passphrase: nil)
        )
        XCTAssertEqual(
            fp,
            "SHA256:AuYmQJm1D3zoCA3Fjj0vC443xVSD+l6e/RHo4ExWHe0",
            "fingerprint should match fixtures/known_hosts ed25519 entry"
        )
        await engine.disconnect()
    }
}
