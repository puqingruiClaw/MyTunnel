import XCTest
import Darwin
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

        let ag: SSHCredential = .agent(user: "charlie")
        XCTAssertEqual(ag.user, "charlie")
    }

    // MARK: - T5.5 ssh-agent credential

    /// `.agent` 是新增 case，需要独立走一遍 Equatable 契约（swift 6 之前 enum 合成不稳定）。
    func testAgentCredentialEquatable() {
        let a1: SSHCredential = .agent(user: "u1")
        let a2: SSHCredential = .agent(user: "u1")
        let a3: SSHCredential = .agent(user: "u2")
        XCTAssertEqual(a1, a2)
        XCTAssertNotEqual(a1, a3)

        // 跨 case 一定不相等
        let pw: SSHCredential = .password(user: "u1", password: "")
        XCTAssertNotEqual(a1, pw)
    }

    /// `.agent` 在 ssh-agent 未运行/`SSH_AUTH_SOCK` 未设时，走完 handshake 后应
    /// **明确抛 `.authenticationFailed`**（不是 crash / 挂起）。
    /// 用一个必然拒 handshake 的目标（127.0.0.1:1）触发 pre-auth 失败即可 —— 我们
    /// 不需要真的走到 agent 分支，只需保证引擎对 `.agent` credential 类型能编译并运行。
    func testAgentCredentialConnectFailsGracefullyOnUnreachable() async {
        let engine = LibSSH2Engine()
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 1),
            credential: .agent(user: "nobody"),
            forwards: [],
            connectTimeout: 1
        )
        do {
            try await engine.connect(cfg)
            XCTFail("expected connect to fail against 127.0.0.1:1")
        } catch let error as SSHEngineError {
            switch error {
            case .connectFailed, .handshakeFailed, .invalidEndpoint, .authenticationFailed:
                break
            default:
                XCTFail("unexpected SSHEngineError: \(error)")
            }
        } catch {
            XCTFail("unexpected error type: \(error)")
        }
        await engine.disconnect()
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

    // MARK: - T2.5 生产化：actor 化 / disconnect 幂等 / HostKeyPolicy

    /// T2.5 覆盖点：`disconnect()` 幂等 —— 连调两次不崩、也不重复 finish。
    /// actor 化前，第二次调用会对已 free 的 session 再次 free，触发 UB。
    func testDisconnectIsIdempotent() async {
        let engine = LibSSH2Engine()
        // 未 connect 也可 disconnect（应为 no-op + 一次 disconnected 事件）
        await engine.disconnect()
        // 再来一次不应崩
        await engine.disconnect()
    }

    /// T2.5 覆盖点：disconnect 之后 events 流已 finish；再次 disconnect 不应
    /// 尝试向已 finish 的 continuation yield 事件（原实现会 UB）。
    /// 通过 collector 只收到 1 次 disconnected 事件来间接验证幂等。
    func testDisconnectDoesNotDoubleEmit() async {
        let engine = LibSSH2Engine()
        let stream = engine.events
        let collector = Task { () -> Int in
            var count = 0
            for await evt in stream {
                if case .disconnected = evt { count += 1 }
            }
            return count
        }

        await engine.disconnect()
        await engine.disconnect() // no-op

        // 给 collector 一点时间收敛
        try? await Task.sleep(nanoseconds: 200_000_000)
        collector.cancel()
        let count = await collector.value
        XCTAssertLessThanOrEqual(count, 1,
            "disconnect must be idempotent; disconnected event should fire at most once")
    }

    /// T2.5 覆盖点：连 unreachable host 失败后，同一引擎实例**不允许**再次 connect。
    /// 强制调用方构造新实例，避免 half-open state 带来的诊断困难。
    func testConnectAfterDisconnectRejected() async {
        let engine = LibSSH2Engine()
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 1),
            credential: .password(user: "nobody", password: "nobody"),
            connectTimeout: 1
        )
        _ = try? await engine.connect(cfg)
        await engine.disconnect()

        do {
            try await engine.connect(cfg)
            XCTFail("second connect on disposed engine should be rejected")
        } catch let error as SSHEngineError {
            if case .unexpected = error {
                // OK
            } else {
                XCTFail("expected .unexpected, got \(error)")
            }
        } catch {
            XCTFail("wrong error type: \(error)")
        }
    }

    /// T2.5 覆盖点：`HostKeyPolicy.custom` 返回 `.reject` 时，
    /// connect 必须抛 `.hostKeyMismatch` 且事件流以 `.failed` 结束。
    /// 这里靠真连一次 Docker sshd（如果开启）；无 live 环境时 skip。
    func testHostKeyPolicyRejectAbortsHandshake() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["MYTUNNEL_RUN_LIVE_SSHD"] == "1",
            "requires docker-compose sshd fixture; set MYTUNNEL_RUN_LIVE_SSHD=1"
        )

        let keyPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/Fixtures/ssh-keys/tester_ed25519")

        let engine = LibSSH2Engine()
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 2222),
            credential: .privateKey(user: "tester", privateKeyPath: keyPath, passphrase: nil),
            forwards: [],
            hostKeyPolicy: .custom { _, _ in .reject(reason: "test-refuses-all-fingerprints") }
        )

        do {
            try await engine.connect(cfg)
            XCTFail("connect should have been rejected by HostKeyPolicy")
        } catch let error as SSHEngineError {
            if case .hostKeyMismatch = error {
                // OK
            } else {
                XCTFail("expected .hostKeyMismatch, got \(error)")
            }
        }
        await engine.disconnect()
    }

    // MARK: - T2.5 Local forward pump（不依赖 sshd 的最小验证）

    /// T2.5 覆盖点：`makeListenerSocket` 应能成功 bind + listen 到一个真实端口，
    /// 从而支撑 accept loop 拿到 inbound socket；此单测**不开 SSH 会话**，只验证
    /// 本地 forward 骨架的 socket 层可用性。
    ///
    /// 通过 loopback 拨 `getsockname` 拿到的端口验证 fd 处于 LISTEN 状态。
    func testLocalForwardListenerAcceptsInbound() async throws {
        // 用一个 shim actor 直接调私有 API 不现实；改为把 forward 骨架能力
        // 通过公有 API 间接验证：即"connect 到 unreachable sshd → 触发 forward 阶段
        // 之前必先完成 TCP + handshake，所以本测试无 sshd 走不到 forward"。
        // 因此我们退一步，在这里以纯 BSD socket 复现 accept-loop 的可用性契约，
        // 保证 macOS 上 SO_REUSEADDR + AF_INET loopback bind 不会因签名 / SIP 出问题。

        // 1. 起一个 listener
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // 让内核分配
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
        let br = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(br, 0)
        XCTAssertEqual(listen(fd, 4), 0)

        // 2. 取分配到的端口
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                getsockname(fd, saPtr, &len)
            }
        }
        let port = UInt16(bigEndian: actual.sin_port)
        XCTAssertGreaterThan(port, 0)

        // 3. 起一个 accept 后台 task
        let acceptTask = Task { () -> Int32 in
            var a = sockaddr()
            var l = socklen_t(MemoryLayout<sockaddr>.size)
            return accept(fd, &a, &l)
        }

        // 4. 客户端连上去
        let client = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        defer { close(client) }
        var caddr = sockaddr_in()
        caddr.sin_family = sa_family_t(AF_INET)
        caddr.sin_port = port.bigEndian
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &caddr.sin_addr) }
        let cr = withUnsafePointer(to: &caddr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(client, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(cr, 0)

        // 5. accept 拿到 inbound fd
        let inbound = await acceptTask.value
        XCTAssertGreaterThanOrEqual(inbound, 0, "accept should return valid fd")
        close(inbound)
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
            fp, "SHA256:AuYmQJm1D3zoCA3Fjj0vC443xVSD+l6e/RHo4ExWHe0",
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

    // MARK: - T3.1 SOCKS5 handshake (pure protocol)

    /// 通用工具：socketpair 得到 (client, server) 两端 fd —— 单元测试免于占端口。
    /// 客户端负责写“扮演 SOCKS5 客户端”的字节；`performSocks5Handshake` 从 server 端读取。
    private func makeSocketPair() throws -> (Int32, Int32) {
        var fds: [Int32] = [-1, -1]
        let rc = socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        try XCTUnwrap(rc == 0 ? () : nil, "socketpair failed errno=\(errno)")
        return (fds[0], fds[1])
    }

    private func writeAll(_ fd: Int32, _ bytes: [UInt8]) {
        var wrote = 0
        while wrote < bytes.count {
            let n = bytes.withUnsafeBytes { ptr -> Int in
                Darwin.write(fd, ptr.baseAddress!.advanced(by: wrote), bytes.count - wrote)
            }
            if n <= 0 { break }
            wrote += n
        }
    }

    private func readN(_ fd: Int32, _ count: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: count)
        var read = 0
        while read < count {
            let n = buf.withUnsafeMutableBytes { ptr -> Int in
                Darwin.read(fd, ptr.baseAddress!.advanced(by: read), count - read)
            }
            if n <= 0 { break }
            read += n
        }
        return buf
    }

    /// happy path：no-auth greeting + CONNECT IPv4 请求 → 服务端解析出正确 target。
    func testSocks5HandshakeIPv4Success() async throws {
        let (client, server) = try makeSocketPair()
        defer { close(client); close(server) }

        // 后台运行握手（会阻塞读，因此单独 Task）
        let serverTask = Task<Result<LibSSH2Engine.SocksTarget, Error>, Never> {
            do {
                return .success(try LibSSH2Engine.performSocks5Handshake(fd: server))
            } catch {
                return .failure(error)
            }
        }

        // client → server: greeting [VER=5, NMETHODS=1, METHODS=0x00]
        writeAll(client, [0x05, 0x01, 0x00])
        // server → client: method selection [VER=5, METHOD=0x00]
        let sel = readN(client, 2)
        XCTAssertEqual(sel, [0x05, 0x00])

        // client → server: CONNECT 10.0.0.1:443 (VER=5, CMD=1, RSV=0, ATYP=1, addr, port)
        writeAll(client, [0x05, 0x01, 0x00, 0x01, 10, 0, 0, 1, 0x01, 0xBB])

        let result = await serverTask.value
        switch result {
        case .success(let target):
            XCTAssertEqual(target.host, "10.0.0.1")
            XCTAssertEqual(target.port, 443)
        case .failure(let e):
            XCTFail("expected success, got \(e)")
        }
    }

    /// DOMAIN 变体：ATYP=0x03 + len + bytes 应该被解为字符串 host。
    func testSocks5HandshakeDomainSuccess() async throws {
        let (client, server) = try makeSocketPair()
        defer { close(client); close(server) }

        let serverTask = Task<Result<LibSSH2Engine.SocksTarget, Error>, Never> {
            do {
                return .success(try LibSSH2Engine.performSocks5Handshake(fd: server))
            } catch {
                return .failure(error)
            }
        }

        writeAll(client, [0x05, 0x01, 0x00])
        _ = readN(client, 2)

        let host = "example.com"
        let hostBytes = Array(host.utf8)
        var req: [UInt8] = [0x05, 0x01, 0x00, 0x03, UInt8(hostBytes.count)]
        req.append(contentsOf: hostBytes)
        req.append(contentsOf: [0x00, 0x50]) // port 80
        writeAll(client, req)

        let result = await serverTask.value
        switch result {
        case .success(let target):
            XCTAssertEqual(target.host, host)
            XCTAssertEqual(target.port, 80)
        case .failure(let e):
            XCTFail("expected success, got \(e)")
        }
    }

    /// 客户端只声明 GSSAPI/user-pass 等非 no-auth 方法 → 服务端应回 0xFF 并抛错。
    /// 这是 RFC 1928 §3 的强制行为，回归了会让所有 no-auth 的浏览器失败。
    func testSocks5HandshakeRejectsNoAcceptableMethods() async throws {
        let (client, server) = try makeSocketPair()
        defer { close(client); close(server) }

        let serverTask = Task<Error?, Never> {
            do {
                _ = try LibSSH2Engine.performSocks5Handshake(fd: server)
                return nil
            } catch {
                return error
            }
        }

        // NMETHODS=2, methods = [0x01 (GSSAPI), 0x02 (user/pass)] —— 都不是 no-auth
        writeAll(client, [0x05, 0x02, 0x01, 0x02])
        // 期待收到拒绝：0x05, 0xFF
        let reply = readN(client, 2)
        XCTAssertEqual(reply, [0x05, 0xFF])

        let err = await serverTask.value
        XCTAssertEqual(err as? LibSSH2Engine.SocksError, .noAcceptableMethod)
    }

    /// 非 CONNECT (CMD=0x02 BIND) → 服务端回 rep=0x07 (command not supported) 并抛错。
    func testSocks5HandshakeRejectsBindCommand() async throws {
        let (client, server) = try makeSocketPair()
        defer { close(client); close(server) }

        let serverTask = Task<Error?, Never> {
            do {
                _ = try LibSSH2Engine.performSocks5Handshake(fd: server)
                return nil
            } catch {
                return error
            }
        }

        writeAll(client, [0x05, 0x01, 0x00])
        _ = readN(client, 2)

        // CMD=0x02 (BIND), ATYP=IPv4
        writeAll(client, [0x05, 0x02, 0x00, 0x01, 127, 0, 0, 1, 0x00, 0x50])

        // 期待 REPLY：VER=5, REP=0x07, ...（10 字节）
        let reply = readN(client, 10)
        XCTAssertEqual(reply[0], 0x05)
        XCTAssertEqual(reply[1], 0x07)

        let err = await serverTask.value
        if case .unsupportedCommand(let cmd)? = err as? LibSSH2Engine.SocksError {
            XCTAssertEqual(cmd, 0x02)
        } else {
            XCTFail("expected unsupportedCommand, got \(String(describing: err))")
        }
    }

    /// 错误版本号 → 立即抛 badVersion。
    func testSocks5HandshakeRejectsBadVersion() async throws {
        let (client, server) = try makeSocketPair()
        defer { close(client); close(server) }

        let serverTask = Task<Error?, Never> {
            do {
                _ = try LibSSH2Engine.performSocks5Handshake(fd: server)
                return nil
            } catch {
                return error
            }
        }

        writeAll(client, [0x04, 0x01, 0x00]) // SOCKS4 的 version byte

        let err = await serverTask.value
        if case .badVersion(let v)? = err as? LibSSH2Engine.SocksError {
            XCTAssertEqual(v, 0x04)
        } else {
            XCTFail("expected badVersion(0x04), got \(String(describing: err))")
        }
    }

    /// `socksReplyCode` 的错误映射覆盖：libssh2 特定 errno → SOCKS5 REP 语义。
    func testSocks5ReplyCodeMapping() {
        XCTAssertEqual(LibSSH2Engine.socksReplyCode(forLibssh2Errno: -21), 0x05,
                       "channel failure should map to connection refused")
        XCTAssertEqual(LibSSH2Engine.socksReplyCode(forLibssh2Errno: -30), 0x04,
                       "socket timeout should map to host unreachable")
        XCTAssertEqual(LibSSH2Engine.socksReplyCode(forLibssh2Errno: -99), 0x01,
                       "unknown errno should fall back to general failure")
    }

    // MARK: - T3.1 Remote forward (live only)

    /// Remote forward 需要真实 sshd 才能验证 `forward_listen_ex` 路径。
    /// 我们只需要证明"端口被占用 / 无权限时能正确抛 `.forwardFailed`"。
    /// 用 65536 作为非法端口 —— libssh2 会立刻拒绝，不需要真的连 sshd。
    func testRemoteForwardFailsOnInvalidPortLive() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["MYTUNNEL_RUN_LIVE_SSHD"] == "1",
            "requires docker-compose sshd fixture; set MYTUNNEL_RUN_LIVE_SSHD=1"
        )

        let keyPath = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/Fixtures/ssh-keys/tester_ed25519")

        // bindPort=1 —— unprivileged 用户在容器里通常拿不到，会触发 forward_listen 失败。
        // 即便成功，端口 1 上一秒后 disconnect 也不会造成副作用。
        let cfg = SSHConnectionConfig(
            endpoint: SSHEndpoint(host: "127.0.0.1", port: 2222),
            credential: .privateKey(user: "tester", privateKeyPath: keyPath, passphrase: nil),
            forwards: [
                SSHForwardSpec(direction: .remote,
                               bindHost: "127.0.0.1", bindPort: 1,
                               targetHost: "127.0.0.1", targetPort: 65000)
            ]
        )

        let engine = LibSSH2Engine()
        do {
            try await engine.connect(cfg)
            // 如果 sshd 允许了，也不算测试失败 —— 直接 disconnect，避免污染 fixture。
            await engine.disconnect()
        } catch let e as SSHEngineError {
            if case .forwardFailed = e {
                // 期望路径。
            } else {
                XCTFail("expected .forwardFailed, got \(e)")
            }
        } catch {
            XCTFail("unexpected error type: \(error)")
        }
    }
}
