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

    /// T1.5 覆盖点：**连接失败后事件流必须被 finish**，否则订阅方会永远挂住。
    /// 这里我们在开 for-await 之前拿住 stream，触发 connect 失败 + disconnect，
    /// 然后要求 stream 能在 2s 内正常结束（`for-await` 退出循环）。
    func testEventStreamFinishesAfterFailedConnect() async {
        let engine = LibSSH2Engine()
        let stream = engine.events

        // 后台起一个 collector；如果 stream 不 finish，这个 task 会永远挂着
        let collector = Task { () -> Int in
            var n = 0
            for await _ in stream { n += 1 }
            return n
        }

        // 触发一个必失败的连接（保留端口 1）
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 1),
            credential: .password(user: "nobody", password: "nobody"),
            forwards: [],
            connectTimeout: 1
        )
        _ = try? await engine.connect(cfg)
        await engine.disconnect()

        // 等 collector 收敛；如果 stream 没有 finish，withTimeout 会超时
        let value = await withTaskGroup(of: Int?.self) { group -> Int? in
            group.addTask { await collector.value }
            group.addTask {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                collector.cancel()
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? nil
        }
        XCTAssertNotNil(value, "events stream should finish after disconnect (avoid consumer hang)")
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
        // T1.5 覆盖点：**method_pref 必须让协商选中 ED25519**。
        // 如果 ECDSA 悄悄回来了，这里给一个有信息量的断言，
        // 直接指认对面回归的算法，避免只看到 base64 不同一头雾水。
        let ecdsaFingerprint = "SHA256:/Lzu9TX1HRwfCogIzj6RNfb2ng0dov4wAx2U6Vm0HOI"
        XCTAssertNotEqual(
            fp, ecdsaFingerprint,
            "hostkey negotiation regressed to ECDSA — check libssh2_session_method_pref call"
        )
        await engine.disconnect()
    }
}
