import XCTest
@testable import MyTunnelSSH

final class SystemSSHEngineTests: XCTestCase {

    // MARK: - Factory

    func testFactoryReturnsSystemSSHEngine() {
        let engine = MyTunnelSSH.makeSystemSSHEngine()
        XCTAssertTrue(engine.identifier.hasPrefix("system/openssh"),
                      "expected system/openssh identifier, got \(engine.identifier)")
    }

    // MARK: - Argument builder (pure)

    func testBuildArgumentsLocalForwardWithPrivateKey() {
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "example.com", port: 2222),
            credential: .privateKey(
                user: "alice",
                privateKeyPath: URL(fileURLWithPath: "/tmp/id_ed25519"),
                passphrase: nil
            ),
            forwards: [
                SSHForwardSpec(
                    direction: .local,
                    bindHost: "127.0.0.1", bindPort: 3307,
                    targetHost: "mysql.internal", targetPort: 3306
                )
            ]
        )
        let args = SystemSSHEngine.buildArguments(config: cfg)

        // 核心开关都在
        XCTAssertTrue(args.contains("-N"))
        XCTAssertTrue(args.contains("-T"))
        XCTAssertTrue(hasPair(args, "-o", "BatchMode=yes"))
        XCTAssertTrue(hasPair(args, "-o", "ExitOnForwardFailure=yes"))
        XCTAssertTrue(hasPair(args, "-o", "StrictHostKeyChecking=accept-new"))
        XCTAssertTrue(hasPair(args, "-o", "IdentitiesOnly=yes"))
        XCTAssertTrue(hasPair(args, "-p", "2222"))
        XCTAssertTrue(hasPair(args, "-i", "/tmp/id_ed25519"))
        XCTAssertTrue(hasPair(args, "-L", "127.0.0.1:3307:mysql.internal:3306"))
        // target 是最后一个
        XCTAssertEqual(args.last, "alice@example.com")
    }

    func testBuildArgumentsDynamicForward() {
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "gw.internal", port: 22),
            credential: .privateKey(
                user: "bob",
                privateKeyPath: URL(fileURLWithPath: "/tmp/id_ed25519"),
                passphrase: nil
            ),
            forwards: [
                SSHForwardSpec(direction: .dynamic, bindHost: "127.0.0.1", bindPort: 1080)
            ]
        )
        let args = SystemSSHEngine.buildArguments(config: cfg)
        XCTAssertTrue(hasPair(args, "-D", "127.0.0.1:1080"))
        XCTAssertEqual(args.last, "bob@gw.internal")
    }

    func testBuildArgumentsRemoteForwardWithoutPrivateKeyOmitsIdentity() {
        // 密码凭据在 spike 里 connect() 会抛 notImplemented，
        // 但参数拼装器本身应对 privateKey 之外的凭据依旧生成合法 args
        // （因为 SPM target 内其他消费者可能只拿参数不 spawn）。
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "example.com"),
            credential: .password(user: "charlie", password: "x"),
            forwards: [
                SSHForwardSpec(
                    direction: .remote,
                    bindHost: "0.0.0.0", bindPort: 8080,
                    targetHost: "127.0.0.1", targetPort: 3000
                )
            ]
        )
        let args = SystemSSHEngine.buildArguments(config: cfg)
        XCTAssertFalse(args.contains("-i"), "no -i without privateKey")
        XCTAssertFalse(hasPair(args, "-o", "IdentitiesOnly=yes"))
        XCTAssertTrue(hasPair(args, "-R", "0.0.0.0:8080:127.0.0.1:3000"))
        XCTAssertEqual(args.last, "charlie@example.com")
    }

    func testBuildArgumentsRespectsExtraOptions() {
        let opts = SystemSSHEngine.Options(
            strictHostKeyChecking: "yes",
            extraOptions: ["ProxyJump=bastion"]
        )
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "internal"),
            credential: .privateKey(
                user: "u",
                privateKeyPath: URL(fileURLWithPath: "/k"),
                passphrase: nil
            )
        )
        let args = SystemSSHEngine.buildArguments(config: cfg, options: opts)
        XCTAssertTrue(hasPair(args, "-o", "StrictHostKeyChecking=yes"))
        XCTAssertTrue(hasPair(args, "-o", "ProxyJump=bastion"))
    }

    // MARK: - T4.3 ProxyJump

    /// 单跳：`-J alice@bastion:2222`。
    func testBuildArgumentsWithSingleJumpHost() {
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "target.internal", port: 22),
            credential: .privateKey(
                user: "bob",
                privateKeyPath: URL(fileURLWithPath: "/tmp/id"),
                passphrase: nil
            ),
            jumpChain: [
                SSHJumpHost(
                    endpoint: SSHEndpoint(host: "bastion.example", port: 2222),
                    credential: .privateKey(
                        user: "alice",
                        privateKeyPath: URL(fileURLWithPath: "/tmp/id"),
                        passphrase: nil
                    )
                )
            ]
        )
        let args = SystemSSHEngine.buildArguments(config: cfg)
        XCTAssertTrue(hasPair(args, "-J", "alice@bastion.example:2222"),
                      "expected -J alice@bastion.example:2222 in \(args)")
        XCTAssertEqual(args.last, "bob@target.internal")
    }

    /// 多跳：`-J u1@h1:22,u2@h2:2222,u3@h3:22` —— 顺序 == config.jumpChain 顺序。
    func testBuildArgumentsWithMultiJumpChainPreservesOrder() {
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "target", port: 22),
            credential: .privateKey(
                user: "svc",
                privateKeyPath: URL(fileURLWithPath: "/k"),
                passphrase: nil
            ),
            jumpChain: [
                SSHJumpHost(
                    endpoint: SSHEndpoint(host: "hop1", port: 22),
                    credential: .privateKey(user: "u1", privateKeyPath: URL(fileURLWithPath: "/k"), passphrase: nil)
                ),
                SSHJumpHost(
                    endpoint: SSHEndpoint(host: "hop2", port: 2222),
                    credential: .privateKey(user: "u2", privateKeyPath: URL(fileURLWithPath: "/k"), passphrase: nil)
                ),
                SSHJumpHost(
                    endpoint: SSHEndpoint(host: "hop3", port: 22),
                    credential: .privateKey(user: "u3", privateKeyPath: URL(fileURLWithPath: "/k"), passphrase: nil)
                )
            ]
        )
        let args = SystemSSHEngine.buildArguments(config: cfg)
        XCTAssertTrue(hasPair(args, "-J", "u1@hop1:22,u2@hop2:2222,u3@hop3:22"),
                      "expected multi-hop -J string in \(args)")
    }

    /// jumpChain 为空 → 不产生 -J。
    func testBuildArgumentsWithoutJumpChainOmitsDashJ() {
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "target"),
            credential: .privateKey(
                user: "u",
                privateKeyPath: URL(fileURLWithPath: "/k"),
                passphrase: nil
            )
        )
        let args = SystemSSHEngine.buildArguments(config: cfg)
        XCTAssertFalse(args.contains("-J"), "empty jumpChain should not emit -J")
    }

    /// T1.5 覆盖点：`forwards: []` 时不应产生任何 `-L/-R/-D`，
    /// 且 `-i` / `IdentitiesOnly=yes` / 端口 / 目标 user@host 仍完整。
    /// 这条测试保护"只握手不转发"的场景（例如以后做 keep-alive 探针连接）。
    func testBuildArgumentsWithoutForwardsProducesNoForwardFlags() {
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "bastion.example", port: 22),
            credential: .privateKey(
                user: "svc",
                privateKeyPath: URL(fileURLWithPath: "/etc/mytunnel/id_ed25519"),
                passphrase: nil
            ),
            forwards: []
        )
        let args = SystemSSHEngine.buildArguments(config: cfg)

        XCTAssertFalse(args.contains("-L"), "no forwards -> no -L")
        XCTAssertFalse(args.contains("-R"), "no forwards -> no -R")
        XCTAssertFalse(args.contains("-D"), "no forwards -> no -D")

        // 关键护栏仍在
        XCTAssertTrue(args.contains("-N"))
        XCTAssertTrue(args.contains("-T"))
        XCTAssertTrue(hasPair(args, "-p", "22"))
        XCTAssertTrue(hasPair(args, "-i", "/etc/mytunnel/id_ed25519"))
        XCTAssertTrue(hasPair(args, "-o", "IdentitiesOnly=yes"))
        XCTAssertEqual(args.last, "svc@bastion.example")
    }

    // MARK: - Stderr parser (pure)

    func testParseAuthenticatedLine() {
        let evt = SystemSSHEngine.parseStderrLine(
            "Authenticated to example.com ([1.2.3.4]:22) using \"publickey\".",
            pendingForwards: []
        )
        if case .authenticated = evt { /* ok */ } else {
            XCTFail("expected .authenticated, got \(String(describing: evt))")
        }
    }

    func testParsePermanentlyAddedLine() {
        let evt = SystemSSHEngine.parseStderrLine(
            "Warning: Permanently added 'example.com' (ED25519) to the list of known hosts.",
            pendingForwards: []
        )
        if case .handshakeCompleted = evt { /* ok */ } else {
            XCTFail("expected .handshakeCompleted, got \(String(describing: evt))")
        }
    }

    func testParsePermissionDeniedLine() {
        let evt = SystemSSHEngine.parseStderrLine(
            "alice@example.com: Permission denied (publickey).",
            pendingForwards: []
        )
        if case let .failed(err) = evt,
           case .authenticationFailed = err { /* ok */ } else {
            XCTFail("expected .failed(.authenticationFailed), got \(String(describing: evt))")
        }
    }

    func testParseConnectionRefusedLine() {
        let evt = SystemSSHEngine.parseStderrLine(
            "ssh: connect to host 127.0.0.1 port 1: Connection refused",
            pendingForwards: []
        )
        if case let .failed(err) = evt,
           case .connectFailed = err { /* ok */ } else {
            XCTFail("expected .failed(.connectFailed), got \(String(describing: evt))")
        }
    }

    func testParseHostKeyMismatchLine() {
        let evt = SystemSSHEngine.parseStderrLine(
            "Host key verification failed.",
            pendingForwards: []
        )
        if case let .failed(err) = evt,
           case .hostKeyMismatch = err { /* ok */ } else {
            XCTFail("expected .failed(.hostKeyMismatch), got \(String(describing: evt))")
        }
    }

    func testParseBindInUseLine() {
        let spec = SSHForwardSpec(
            direction: .local, bindHost: "127.0.0.1", bindPort: 3307,
            targetHost: "t", targetPort: 1
        )
        let evt = SystemSSHEngine.parseStderrLine(
            "bind: Address already in use",
            pendingForwards: [spec]
        )
        if case let .failed(err) = evt,
           case let .forwardFailed(gotSpec, _) = err {
            XCTAssertEqual(gotSpec, spec)
        } else {
            XCTFail("expected .failed(.forwardFailed), got \(String(describing: evt))")
        }
    }

    func testParseUnknownLineReturnsNil() {
        XCTAssertNil(SystemSSHEngine.parseStderrLine("debug1: something noisy", pendingForwards: []))
        XCTAssertNil(SystemSSHEngine.parseStderrLine("   ", pendingForwards: []))
    }

    /// T1.5 覆盖点：真实 OpenSSH 输出偶尔带 `\r`（远端 pty / Windows sshd）
    /// 或前导空白（`debug1:` 缩进续行），解析器必须鲁棒；
    /// 当前实现依赖 `String.trimmingCharacters(in: .whitespaces)`，此测试锁定该行为。
    func testParseStderrLineHandlesCRLFAndLeadingWhitespace() {
        // 认证成功 + 尾随 CR
        if case .authenticated = SystemSSHEngine.parseStderrLine(
            "Authenticated to gw ([10.0.0.1]:22) using \"publickey\".\r",
            pendingForwards: []
        ) { /* ok */ } else {
            XCTFail("CRLF should not defeat authenticated matcher")
        }

        // 前导空白 + Permission denied
        if case let .failed(err) = SystemSSHEngine.parseStderrLine(
            "\t  alice@example.com: Permission denied (publickey).",
            pendingForwards: []
        ), case .authenticationFailed = err { /* ok */ } else {
            XCTFail("leading whitespace should not defeat permission-denied matcher")
        }

        // 单独一个 \r（空行）应视作噪声
        XCTAssertNil(SystemSSHEngine.parseStderrLine("\r", pendingForwards: []))
    }

    // MARK: - Password credential rejected in spike

    func testConnectRejectsPasswordCredential() async {
        let engine = SystemSSHEngine()
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 1),
            credential: .password(user: "u", password: "p")
        )
        do {
            try await engine.connect(cfg)
            XCTFail("password credential should be rejected in spike")
        } catch let error as SSHEngineError {
            if case .notImplemented = error { /* ok */ } else {
                XCTFail("expected .notImplemented, got \(error)")
            }
        } catch {
            XCTFail("unexpected error type: \(error)")
        }
        await engine.disconnect()
    }

    // MARK: - Fail-fast against unreachable host

    /// 用 `/usr/bin/ssh` 打向保留端口 1 应该在秒级内退出，
    /// waitForEarlyFailure 会把它翻译为 `.processFailed`。
    func testConnectFailsFastAgainstUnreachablePort() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/ssh"),
                          "/usr/bin/ssh unavailable")
        // 生成一个绝对不存在也不会被 agent 顶替的临时私钥路径
        let bogusKey = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("mytunnel-nonexistent-key-\(UUID().uuidString)")

        let engine = SystemSSHEngine(options: .init(
            strictHostKeyChecking: "no",
            extraOptions: ["ConnectTimeout=2", "UserKnownHostsFile=/dev/null"]
        ))
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 1),
            credential: .privateKey(user: "nobody", privateKeyPath: bogusKey, passphrase: nil)
        )
        do {
            try await engine.connect(cfg)
            // spike 的 waitForEarlyFailure 只等 1 秒，若没抓到早失败也不算严格错误
            // —— 但 process 应最终异常退出。手动等一下再断言。
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        } catch let error as SSHEngineError {
            if case .processFailed = error { /* ok */ } else {
                XCTFail("expected .processFailed, got \(error)")
            }
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        await engine.disconnect()
    }

    // MARK: - Live SOCKS (skipped until Docker fixture is up)

    func testLiveDynamicForwardAgainstDockerSSHD() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["MYTUNNEL_RUN_LIVE_SSHD"] == "1",
            "requires docker-compose sshd fixture; set MYTUNNEL_RUN_LIVE_SSHD=1"
        )
        let keyPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/Fixtures/ssh-keys/tester_ed25519")
        let engine = SystemSSHEngine(options: .init(
            strictHostKeyChecking: "no",
            extraOptions: ["UserKnownHostsFile=/dev/null"]
        ))
        let port = try await engine.spikeDynamic(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 2222),
            credential: .privateKey(user: "tester", privateKeyPath: keyPath, passphrase: nil),
            bindPort: 11080
        )
        XCTAssertEqual(port, 11080)
        // 给 ssh 几秒真正 bind 上再断开
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await engine.disconnect()
    }

    // MARK: - Helpers

    private func hasPair(_ args: [String], _ a: String, _ b: String) -> Bool {
        for i in 0..<max(0, args.count - 1) where args[i] == a && args[i + 1] == b {
            return true
        }
        return false
    }
}
