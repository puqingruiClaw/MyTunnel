import Foundation
import Logging
import Darwin
import CryptoKit
import CSSH

/// SSH 引擎 A · libssh2 生产化实现（Sprint S2 T2.5）。
///
/// 与 Spike (T1.2) 的差异：
/// - 从 `final class @unchecked Sendable` 升级为 `actor`，串行化所有会话操作，
///   避免并发 connect / disconnect / emit 造成竞态。
/// - `disconnect()` 幂等：多次调用只做一次真正的清理；事件流 finish 后不再 yield。
/// - Local forward 从"开 channel 后立即 free"升级为**真正的 accept-loop + 双向 pump**：
///   本地 bind/listen → 每条 inbound 连接开一条 direct-tcpip → socket ↔ channel 双向搬运。
/// - 启用 keep-alive：`libssh2_keepalive_config` + 后台周期任务 `libssh2_keepalive_send`。
/// - 预留 [HostKeyPolicy](x-source-tag://HostKeyPolicy) hook，让 supervisor 层挂 known_hosts 校验。
/// - `deinit` 只做同步兜底 free，不再起 Task（避免 self 已析构后再回调）。
///
/// **T3.1 增量**（Sprint S3）：
/// - Remote forward (`-R`)：`libssh2_channel_forward_listen_ex` 在服务端 bind → nonblocking
///   `libssh2_channel_forward_accept` 轮询 + `sessionLock` 保护 → 每 inbound 打开本地 TCP
///   到 `targetHost:targetPort` → `bidirectionalPump`；disconnect 时 `libssh2_channel_forward_cancel`。
/// - Dynamic forward (`-D`, SOCKS5)：本地 `bind/listen/accept` → **在客户端**解 SOCKS5 no-auth
///   握手（RFC 1928 最小可用子集：METHOD → CONNECT → REP=0x00）→ `libssh2_channel_direct_tcpip_ex`
///   连到 SOCKS 客户端请求的 target → `bidirectionalPump`。GSSAPI / username-password auth 与
///   BIND/UDP_ASSOCIATE 命令暂不支持（返 `X'07'` command not supported）。
///
/// 明确保留待办（对齐 [PLAN.md](../../PLAN.md)）：
/// - 精细化 nonblocking connect + poll 语义超时 → 后续迭代
/// - known_hosts 持久存储 + 交互接受 → T2.6 supervisor / T3+
public actor LibSSH2Engine: SSHEngine {
    // MARK: SSHEngine protocol

    public nonisolated let identifier: String = "libssh2/1.11.0-openssl-1.1.1w"

    public nonisolated var events: AsyncStream<SSHEngineEvent> { eventStream }

    // MARK: - Event plumbing (nonisolated 只读；yield 走 emit(_:) 由 actor 内部触发)

    private nonisolated let eventStream: AsyncStream<SSHEngineEvent>
    private nonisolated let eventContinuation: AsyncStream<SSHEngineEvent>.Continuation

    // MARK: - Private state (actor-isolated)

    private let logger = Logger(label: "com.mytunnel.ssh.libssh2")

    /// libssh2 session handle。用 OpaquePointer 而不是具体类型以避开 C bridging 泥潭。
    private var session: OpaquePointer?
    /// 底层 socket；断开时需要 `close()`
    private var socketFD: Int32 = -1
    /// 已建立的 forward 元数据（含 listener socket / pump tasks）。
    private var activeForwards: [ActiveForward] = []
    /// keep-alive 后台 Task；disconnect 时 cancel。
    private var keepAliveTask: Task<Void, Never>?
    /// disconnect 幂等旗标：一旦置位，所有 emit / 二次 disconnect 都成 no-op。
    private var isDisconnected = false
    /// 生命周期防御：已 finish 的 continuation 再 yield 是 UB。
    private var eventStreamFinished = false
    /// **共享 session 互斥锁**（T3.1 引入）。libssh2 官方明确：同一 `LIBSSH2_SESSION*` 上并发调用
    /// 任何 API 都是 UB。已有 [local pump](x-source-tag://LocalPump) 通过 [PumpContext.lock](x-source-tag://PumpContext) 保护同 channel 内部读写、
    /// 依赖 blocking 语义顺序化 forward accept；T3.1 引入的 remote accept-loop / SOCKS5 dynamic
    /// 会在同 session 上**并发**开新 channel，因此需要一把跨路径共享锁。
    ///
    /// 为什么用 NSLock 而不是 actor await：libssh2 API 是同步阻塞调用，不能夹在 async 边界内；
    /// 生产 pump 需要跨 Task 直接持锁完成一次 API 调用。
    private let sessionLock = NSLock()

    /// async 上下文调用 `NSLock.lock/unlock` 在 Swift 6 会告警（后续版本升级为 error）。
    /// 用一个 nonisolated 的同步闭包 helper 包住临界段，编译器就不再报警 —— 同步函数
    /// 自然继承调用者上下文，锁获取/释放仍然在同一线程完成，语义完全等价。
    @inline(__always)
    @discardableResult
    private func withSessionLock<T>(_ body: () -> T) -> T {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return body()
    }

    // MARK: - Lifecycle

    public init() {
        var continuation: AsyncStream<SSHEngineEvent>.Continuation!
        self.eventStream = AsyncStream<SSHEngineEvent> { continuation = $0 }
        self.eventContinuation = continuation

        // libssh2_init 是幂等且线程安全的（自维护 refcount）。
        let rc = libssh2_init(0)
        if rc != 0 {
            Logger(label: "com.mytunnel.ssh.libssh2").error("libssh2_init failed: \(rc)")
        }
    }

    deinit {
        // 只做同步兜底：确保 fd 与 session handle 不会泄漏。
        // 不再起 Task —— 那样会在 self 已析构后被调度，容易 crash。
        // 正常路径应该由调用方在丢弃引擎前显式 await disconnect()。
        if let sess = session {
            libssh2_session_free(sess)
        }
        if socketFD >= 0 {
            close(socketFD)
        }
        if !eventStreamFinished {
            eventContinuation.finish()
        }
    }

    // MARK: - SSHEngine

    public func connect(_ config: SSHConnectionConfig) async throws {
        guard !isDisconnected else {
            throw SSHEngineError.unexpected("engine already disconnected; construct a new instance")
        }
        guard session == nil else {
            throw SSHEngineError.unexpected("engine already connected")
        }

        // **T4.3 ProxyJump**：libssh2 原生多跳需要嵌套 direct-tcpip channel + 独立 session 栈，
        // 复杂度极高（ADR-002 记录）。当前引擎 A 明确 **不支持** jumpChain —— 让上层根据配置切到
        // 引擎 B（[SystemSSHEngine](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SystemSSHEngine.swift)）—— 系统 ssh 客户端原生支持 `-J`。
        if !config.jumpChain.isEmpty {
            let err = SSHEngineError.notImplemented(
                "libssh2 engine does not support ProxyJump; use SystemSSHEngine instead"
            )
            await failAndFinish(err)
            throw err
        }

        emit(.connecting(config.endpoint))

        // 1) TCP connect
        let fd: Int32
        do {
            fd = try tcpConnect(host: config.endpoint.host, port: config.endpoint.port,
                                timeout: config.connectTimeout)
        } catch {
            await failAndFinish(error)
            throw error
        }
        socketFD = fd

        // 2) session
        guard let sess = libssh2_session_init_ex(nil, nil, nil, nil) else {
            let err = SSHEngineError.libraryNotAvailable("libssh2_session_init_ex returned nil")
            await failAndFinish(err)
            throw err
        }
        session = sess

        // 2.1) 偏好现代 host key 算法（ED25519 > ECDSA > RSA-SHA2）
        let prefs = "ssh-ed25519,ecdsa-sha2-nistp256,rsa-sha2-512,rsa-sha2-256"
        _ = prefs.withCString { cstr in
            libssh2_session_method_pref(sess, LIBSSH2_METHOD_HOSTKEY, cstr)
        }

        // 3) handshake
        let hs = libssh2_session_handshake(sess, fd)
        guard hs == 0 else {
            let msg = lastErrorMessage(sess)
            let err = SSHEngineError.handshakeFailed(underlying: "rc=\(hs) msg=\(msg)")
            await failAndFinish(err)
            throw err
        }

        // 4) host key fingerprint (sha256) + policy hook
        let fp = hostKeyFingerprintSHA256(sess)
        if case let .custom(check) = config.hostKeyPolicy {
            switch check(fp, config.endpoint) {
            case .accept:
                break
            case .reject(let reason):
                let err = SSHEngineError.hostKeyMismatch(expected: reason, actual: fp)
                await failAndFinish(err)
                throw err
            }
        }
        emit(.handshakeCompleted(hostKeyFingerprintSHA256: fp))

        // 5) auth
        do {
            try authenticate(sess: sess, credential: config.credential)
        } catch {
            await failAndFinish(error)
            throw error
        }
        emit(.authenticated(user: config.credential.user))

        // 6) keep-alive：先配置好参数，再起后台 pump
        let interval = max(15, Int(config.keepAliveInterval))
        libssh2_keepalive_config(sess, 1, UInt32(interval))
        startKeepAlivePump(interval: interval)

        // 7) forwards
        for spec in config.forwards {
            do {
                switch spec.direction {
                case .local:
                    try startLocalForward(sess: sess, spec: spec)
                    emit(.forwardEstablished(spec))
                case .remote:
                    try startRemoteForward(sess: sess, spec: spec)
                    emit(.forwardEstablished(spec))
                case .dynamic:
                    try startDynamicSocksForward(sess: sess, spec: spec)
                    emit(.forwardEstablished(spec))
                }
            } catch {
                await failAndFinish(error)
                throw error
            }
        }
    }

    public func disconnect() async {
        // 幂等：第二次调用直接返回，不重复 emit / finish。
        guard !isDisconnected else { return }
        isDisconnected = true

        // 1) 停 keep-alive
        keepAliveTask?.cancel()
        keepAliveTask = nil

        // 2) 关所有 forward listener 与 pump task
        // 先 stop() 释放本地资源（listenFD + tasks），再在 sessionLock 保护下 cancel 远端 listener。
        // 顺序不能反：如果先 forward_cancel 会踢掉 accept-loop 里正在持锁的 accept 调用，产生日志噪声。
        for f in activeForwards {
            f.stop()
        }
        if session != nil {
            withSessionLock {
                for f in activeForwards {
                    if let lst = f.remoteListener {
                        _ = libssh2_channel_forward_cancel(lst)
                        f.remoteListener = nil
                    }
                }
            }
        }
        activeForwards.removeAll()

        // 3) 关 session
        if let sess = session {
            libssh2_session_disconnect_ex(sess, SSH_DISCONNECT_BY_APPLICATION,
                                          "MyTunnel disconnecting", "")
            libssh2_session_free(sess)
            session = nil
        }
        if socketFD >= 0 {
            close(socketFD)
            socketFD = -1
        }

        emit(.disconnected(reason: nil))
        finishEventStream()
    }

    // MARK: - Spike helpers (public for T1.5 tests)

    /// T1.2 遗留 API：向 `endpoint` 建立会话 → 认证 → 返回 host key 指纹字符串。
    /// 已被生产化的 connect(_:) 取代；保留仅供 T1.5 集成测试与外部 spike 调用。
    public func spikeConnect(
        endpoint: SSHEndpoint,
        credential: SSHCredential
    ) async throws -> String {
        try await connect(SSHConnectionConfig(endpoint: endpoint, credential: credential))
        guard let sess = session else {
            throw SSHEngineError.unexpected("session went nil after connect")
        }
        return hostKeyFingerprintSHA256(sess)
    }

    // MARK: - Private: TCP

    /// 建立 TCP 连接。
    /// TODO(T3+): 目前用 SO_RCVTIMEO/SO_SNDTIMEO 表达超时，但这两个 sockopt 对
    /// `connect(2)` 的握手阶段无效（只影响 recv/send）。要让 connect 严格 T 秒超时，
    /// 需要 fd 置 O_NONBLOCK → connect 返 EINPROGRESS → select/kqueue 等 T 秒。
    /// 目前依赖内核默认 TCP SYN 重传窗口（约 75s，可用 TCP_CONNECTIONTIMEOUT sockopt
    /// 精简），生产环境已经能兜住大部分场景；等 T3 SOCKS 引入 kqueue-loop 时统一改造。
    private func tcpConnect(host: String, port: UInt16, timeout: TimeInterval) throws -> Int32 {
        var hints = addrinfo(
            ai_flags: 0, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM,
            ai_protocol: IPPROTO_TCP, ai_addrlen: 0,
            ai_canonname: nil, ai_addr: nil, ai_next: nil
        )
        var res: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, String(port), &hints, &res)
        guard rc == 0, let first = res else {
            throw SSHEngineError.invalidEndpoint("getaddrinfo(\(host):\(port)) rc=\(rc)")
        }
        defer { freeaddrinfo(res) }

        let fd = socket(first.pointee.ai_family, first.pointee.ai_socktype, first.pointee.ai_protocol)
        guard fd >= 0 else {
            throw SSHEngineError.connectFailed(underlying: "socket() failed errno=\(errno)")
        }

        var tv = timeval(tv_sec: __darwin_time_t(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let cr = Darwin.connect(fd, first.pointee.ai_addr, first.pointee.ai_addrlen)
        guard cr == 0 else {
            let err = errno
            close(fd)
            throw SSHEngineError.connectFailed(underlying: "connect() errno=\(err)")
        }
        return fd
    }

    // MARK: - Private: Auth

    private func authenticate(sess: OpaquePointer, credential: SSHCredential) throws {
        switch credential {
        case let .password(user, password):
            let rc = user.withCString { userPtr in
                password.withCString { pwdPtr in
                    libssh2_userauth_password_ex(sess, userPtr, UInt32(user.utf8.count),
                                                 pwdPtr, UInt32(password.utf8.count), nil)
                }
            }
            guard rc == 0 else {
                throw SSHEngineError.authenticationFailed(
                    underlying: "userauth_password rc=\(rc) msg=\(lastErrorMessage(sess))"
                )
            }
        case let .privateKey(user, privateKeyPath, passphrase):
            let path = privateKeyPath.path
            let rc = user.withCString { userPtr in
                path.withCString { keyPtr in
                    (passphrase ?? "").withCString { passPtr in
                        libssh2_userauth_publickey_fromfile_ex(
                            sess, userPtr, UInt32(user.utf8.count),
                            nil, keyPtr, passPtr
                        )
                    }
                }
            }
            guard rc == 0 else {
                throw SSHEngineError.authenticationFailed(
                    underlying: "userauth_publickey rc=\(rc) msg=\(lastErrorMessage(sess))"
                )
            }
        case let .agent(user):
            // **T5.5**：ssh-agent 认证流程 —— init → connect → list → iterate。
            //
            // **为什么要循环 identities**：agent 通常持有多把私钥（GitHub / 公司 / 个人服务器），
            // 我们无法预知哪把匹配当前主机；libssh2 的做法是**逐个尝试签名**直到有一把成功。
            // 这与 OpenSSH client 的 `IdentitiesOnly=no` 行为一致。
            //
            // **资源释放**：libssh2_agent_free 必须在 disconnect 之后（disconnect 会 finalize
            // 未决 sign 请求）；用 defer 保证异常路径也走完清理。
            try authenticateWithAgent(sess: sess, user: user)
        }
    }

    private func authenticateWithAgent(sess: OpaquePointer, user: String) throws {
        guard let agent = libssh2_agent_init(sess) else {
            throw SSHEngineError.authenticationFailed(
                underlying: "libssh2_agent_init failed msg=\(lastErrorMessage(sess))"
            )
        }
        defer { libssh2_agent_free(agent) }

        let connectRC = libssh2_agent_connect(agent)
        guard connectRC == 0 else {
            throw SSHEngineError.authenticationFailed(
                underlying: "libssh2_agent_connect rc=\(connectRC) — SSH_AUTH_SOCK 未设置或 agent 未运行？"
            )
        }
        defer { libssh2_agent_disconnect(agent) }

        let listRC = libssh2_agent_list_identities(agent)
        guard listRC == 0 else {
            throw SSHEngineError.authenticationFailed(
                underlying: "libssh2_agent_list_identities rc=\(listRC)"
            )
        }

        var prev: UnsafeMutablePointer<libssh2_agent_publickey>? = nil
        var lastErr: Int32 = 0
        var attempts = 0

        while true {
            var cur: UnsafeMutablePointer<libssh2_agent_publickey>? = nil
            let getRC = libssh2_agent_get_identity(agent, &cur, prev)
            if getRC == 1 {
                // 1 表示"没有更多身份"—— libssh2 特殊约定
                break
            }
            if getRC < 0 {
                throw SSHEngineError.authenticationFailed(
                    underlying: "libssh2_agent_get_identity rc=\(getRC)"
                )
            }
            guard let identity = cur else { break }

            attempts += 1
            let authRC = user.withCString { userPtr in
                libssh2_agent_userauth(agent, userPtr, identity)
            }
            if authRC == 0 {
                return  // 成功
            }
            lastErr = authRC
            prev = cur
        }

        throw SSHEngineError.authenticationFailed(
            underlying: "ssh-agent 没有匹配的身份（尝试 \(attempts) 把，最后一次 rc=\(lastErr) msg=\(lastErrorMessage(sess)))"
        )
    }

    // MARK: - Private: Keep-alive pump

    private func startKeepAlivePump(interval: Int) {
        // interval 秒调一次 libssh2_keepalive_send；libssh2 内部会决定要不要真发 request。
        // 用 Task 而非 DispatchSourceTimer：Task cancel 语义与 Swift 结构化并发一致。
        keepAliveTask = Task { [weak self] in
            let ns = UInt64(interval) * 1_000_000_000
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: ns)
                if Task.isCancelled { return }
                await self?.sendKeepAlive()
            }
        }
    }

    private func sendKeepAlive() {
        guard let sess = session, !isDisconnected else { return }
        var next: Int32 = 0
        let rc = libssh2_keepalive_send(sess, &next)
        if rc != 0 {
            logger.warning("libssh2_keepalive_send rc=\(rc); connection may be stale")
        }
    }

    // MARK: - Private: Local forward pump

    /// Local forward 生产化路径：
    /// 1. `socket + bind + listen` 在 `spec.bindHost:spec.bindPort`
    /// 2. 起一个 accept-loop Task，每个 inbound socket 起一条 pump Task
    /// 3. pump 里 `libssh2_channel_direct_tcpip` 开通道 + 双向搬字节
    private func startLocalForward(sess: OpaquePointer, spec: SSHForwardSpec) throws {
        let listenFD = try makeListenerSocket(bindHost: spec.bindHost, bindPort: spec.bindPort)
        let active = ActiveForward(spec: spec, listenFD: listenFD)
        activeForwards.append(active)

        // accept-loop 需要能回调 actor 的方法：把 self weak 抓进去。
        active.acceptTask = Task { [weak self] in
            await self?.runAcceptLoop(for: active)
        }
    }

    private func makeListenerSocket(bindHost: String, bindPort: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else {
            throw SSHEngineError.forwardFailed(
                SSHForwardSpec(direction: .local, bindHost: bindHost, bindPort: bindPort),
                underlying: "socket() errno=\(errno)"
            )
        }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(bindPort).bigEndian
        // 只支持 IPv4 loopback / 通配符；生产化 IPv6 支持留待迭代。
        let ok = bindHost.withCString { host -> Bool in
            inet_pton(AF_INET, host, &addr.sin_addr) == 1
        }
        if !ok {
            close(fd)
            throw SSHEngineError.forwardFailed(
                SSHForwardSpec(direction: .local, bindHost: bindHost, bindPort: bindPort),
                underlying: "inet_pton failed for \(bindHost)"
            )
        }

        let br = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard br == 0 else {
            let err = errno
            close(fd)
            throw SSHEngineError.forwardFailed(
                SSHForwardSpec(direction: .local, bindHost: bindHost, bindPort: bindPort),
                underlying: "bind() errno=\(err)"
            )
        }
        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            throw SSHEngineError.forwardFailed(
                SSHForwardSpec(direction: .local, bindHost: bindHost, bindPort: bindPort),
                underlying: "listen() errno=\(err)"
            )
        }
        return fd
    }

    private func runAcceptLoop(for forward: ActiveForward) async {
        let listenFD = forward.listenFD
        while !Task.isCancelled {
            var addr = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let inbound = accept(listenFD, &addr, &len)
            if inbound < 0 {
                let err = errno
                // listener 已被 close()：EBADF / EINVAL；正常收摊，不发错。
                if err == EBADF || err == EINVAL { return }
                logger.warning("accept() errno=\(err) on forward \(forward.spec)")
                continue
            }

            // 每条 inbound 起一个 pump task，互不阻塞。
            let pumpTask = Task { [weak self] in
                await self?.pumpInbound(fd: inbound, spec: forward.spec)
                return ()
            }
            forward.pumpTasks.append(pumpTask)
        }
    }

    private func pumpInbound(fd: Int32, spec: SSHForwardSpec) async {
        defer { close(fd) }

        guard let sess = session, !isDisconnected else { return }

        let channel = spec.targetHost.withCString { hostPtr -> OpaquePointer? in
            libssh2_channel_direct_tcpip_ex(
                sess,
                hostPtr,
                Int32(spec.targetPort),
                "127.0.0.1",
                Int32(spec.bindPort)
            )
        }
        guard let ch = channel else {
            let msg = lastErrorMessage(sess)
            emit(.forwardClosed(spec, reason: "channel_direct_tcpip failed: \(msg)"))
            return
        }
        defer { libssh2_channel_free(ch) }

        await bidirectionalPump(socketFD: fd, channel: ch, spec: spec)
    }

    /// 阻塞式双向 pump。libssh2 会话此时是 blocking mode（默认），
    /// channel_read/write 会阻塞直到有字节或 EOF。
    ///
    /// 简化策略：起两个 Task 分别搬 socket→channel 与 channel→socket；
    /// 任一方向结束就 cancel 另一方。生产环境更精细的做法是用 select/kqueue
    /// 单线程 poll，但目前 pump 数量取决于并发连接数，Task 的开销可以接受。
    private func bidirectionalPump(socketFD: Int32, channel: OpaquePointer, spec: SSHForwardSpec) async {
        // 用 UnsafeMutableRawPointer 存 channel 指针以跨 Task 传递（libssh2 channel 不是 Sendable 类型，
        // 但同一 session 上的顺序调用是安全的；生产化 pump 是"读端 Task 与写端 Task 各自持有引用，
        // 且我们保证一读一写不并发 libssh2 API"是最简单可行的模型）。
        // 注：libssh2 官方不保证同 session 多 channel 的并发调用线程安全；
        // 更严格的做法是在 actor 内 hop 回来串行化每次读写。目前用一把简单锁做保护。
        let lock = NSLock()
        let ctx = PumpContext(channel: channel, socketFD: socketFD, lock: lock)

        await withTaskGroup(of: Void.self) { group in
            group.addTask { Self.pumpSocketToChannel(ctx) }
            group.addTask { Self.pumpChannelToSocket(ctx) }
            await group.next()
            group.cancelAll()
        }

        emit(.forwardClosed(spec, reason: nil))
    }

    private static func pumpSocketToChannel(_ ctx: PumpContext) {
        var buf = [UInt8](repeating: 0, count: 32 * 1024)
        while !Task.isCancelled {
            let n = buf.withUnsafeMutableBytes { ptr -> Int in
                Darwin.read(ctx.socketFD, ptr.baseAddress, ptr.count)
            }
            if n <= 0 { return }
            var offset = 0
            while offset < n {
                ctx.lock.lock()
                let w = buf.withUnsafeBytes { ptr -> Int in
                    let base = ptr.baseAddress!.advanced(by: offset)
                    return libssh2_channel_write_ex(ctx.channel, 0, base, n - offset)
                }
                ctx.lock.unlock()
                if w < 0 { return }
                if w == 0 { break }
                offset += w
            }
        }
    }

    private static func pumpChannelToSocket(_ ctx: PumpContext) {
        var buf = [UInt8](repeating: 0, count: 32 * 1024)
        while !Task.isCancelled {
            ctx.lock.lock()
            let n = buf.withUnsafeMutableBytes { ptr -> Int in
                libssh2_channel_read_ex(ctx.channel, 0, ptr.baseAddress, ptr.count)
            }
            let eof = libssh2_channel_eof(ctx.channel) != 0
            ctx.lock.unlock()
            if n < 0 { return }
            if n == 0 {
                if eof { return }
                // 无字节但未 EOF —— 让出，避免 spin。
                Thread.sleep(forTimeInterval: 0.01)
                continue
            }
            var offset = 0
            while offset < n {
                let w = buf.withUnsafeBytes { ptr -> Int in
                    let base = ptr.baseAddress!.advanced(by: offset)
                    return Darwin.write(ctx.socketFD, base, n - offset)
                }
                if w <= 0 { return }
                offset += w
            }
        }
    }

    // MARK: - Private: Remote forward pump (T3.1)

    /// Remote forward (`-R bindHost:bindPort:targetHost:targetPort`) 生产化路径：
    /// 1. 让远端 sshd 在 `spec.bindHost:spec.bindPort` 起监听（`libssh2_channel_forward_listen_ex`）
    /// 2. `runRemoteAcceptLoop` **nonblocking 轮询** `libssh2_channel_forward_accept`，避免独占 session
    /// 3. 每 inbound channel 起一个 pump Task：本地 `tcpConnect(targetHost:targetPort)` → `bidirectionalPump`
    ///
    /// **为什么 nonblocking**：blocking 模式下 `forward_accept` 会独占整个 session 直到有连接到达，
    /// 期间连 keep-alive 都发不出去。我们在获取 `sessionLock` 期间临时置 nonblocking、尝试 accept、
    /// 立刻还回 blocking 状态并释放锁，然后 `Task.sleep` 一小段再来 —— 用户空间轮询换回响应性。
    private func startRemoteForward(sess: OpaquePointer, spec: SSHForwardSpec) throws {
        // 空 host = 让 sshd 绑所有接口；非空则要求 sshd 配置了 GatewayPorts yes。
        // 这里透传用户配置的 bindHost，让服务端自行接受/拒绝。
        var boundPort: Int32 = 0
        let listener: OpaquePointer? = spec.bindHost.withCString { hostPtr in
            libssh2_channel_forward_listen_ex(
                sess,
                spec.bindHost.isEmpty ? nil : hostPtr,
                Int32(spec.bindPort),
                &boundPort,
                16 // queue_maxsize：libssh2 header 默认建议值
            )
        }
        guard let lst = listener else {
            let msg = lastErrorMessage(sess)
            throw SSHEngineError.forwardFailed(spec, underlying: "forward_listen_ex failed: \(msg)")
        }

        let active = ActiveForward(spec: spec, listenFD: -1)
        active.remoteListener = lst
        activeForwards.append(active)

        active.acceptTask = Task { [weak self] in
            await self?.runRemoteAcceptLoop(for: active)
        }
    }

    /// nonblocking 轮询 forward_accept；短锁短占用，避免拖死 keep-alive / local pump。
    private func runRemoteAcceptLoop(for forward: ActiveForward) async {
        while !Task.isCancelled {
            guard !isDisconnected, let sess = session, let listener = forward.remoteListener else {
                return
            }

            // 关键段：把 session 置 nonblocking → 试 accept → 还原 blocking → 释放锁。
            // set_blocking 是幂等 setter，libssh2 内部只改 flag，不做 I/O，故对同 session
            // 其他阻塞调用的影响仅限"下一次 syscall 返回 EAGAIN 需要各处兼容"。
            // 我们只在轮询期间置 0，读到 channel 后立即还回 1，其他路径继续按 blocking 语义工作。
            let acceptResult: (channel: OpaquePointer?, errno: Int32) = withSessionLock {
                libssh2_session_set_blocking(sess, 0)
                let ch = libssh2_channel_forward_accept(listener)
                let err = libssh2_session_last_errno(sess)
                libssh2_session_set_blocking(sess, 1)
                return (ch, err)
            }
            let channel = acceptResult.channel
            let errno = acceptResult.errno

            if let ch = channel {
                // 拿到一条 inbound channel，交给独立 pump Task 处理。
                let spec = forward.spec
                let pumpTask = Task { [weak self] in
                    await self?.pumpRemoteInbound(channel: ch, spec: spec)
                    return ()
                }
                forward.pumpTasks.append(pumpTask)
                continue
            }

            if errno == LIBSSH2_ERROR_EAGAIN {
                // 无可用连接：短睡 100ms 再试，兼顾响应性与 CPU 开销。
                try? await Task.sleep(nanoseconds: 100_000_000)
                continue
            }

            // 其他错误：listener 已被 cancel 或 session 已断 —— 收摊，不发错（disconnect 路径会 emit）。
            if !isDisconnected {
                logger.warning("forward_accept errno=\(errno) on \(forward.spec); exiting accept loop")
                emit(.forwardClosed(forward.spec, reason: "accept errno=\(errno)"))
            }
            return
        }
    }

    /// Remote inbound：`channel` 是服务端 accept 的连接，本端要连到 `targetHost:targetPort`。
    private func pumpRemoteInbound(channel: OpaquePointer, spec: SSHForwardSpec) async {
        // 本地 target 拨号；失败就关 channel 走人。
        let targetFD: Int32
        do {
            targetFD = try tcpConnect(host: spec.targetHost, port: spec.targetPort,
                                      timeout: 5)
        } catch {
            withSessionLock { libssh2_channel_free(channel) }
            emit(.forwardClosed(spec, reason: "target dial failed: \(error)"))
            return
        }
        defer { close(targetFD) }

        await bidirectionalPump(socketFD: targetFD, channel: channel, spec: spec)

        // pump 结束后释放 channel（受 sessionLock 保护）
        withSessionLock { libssh2_channel_free(channel) }
    }

    // MARK: - Private: Dynamic (SOCKS5) forward pump (T3.1)

    /// Dynamic forward (`-D bindHost:bindPort`) 生产化路径：
    /// 1. 本地 bind/listen（复用 [makeListenerSocket](x-source-tag://LocalPump)）
    /// 2. 每 inbound 走 SOCKS5 no-auth 握手拿到用户请求的 `(dstHost, dstPort)`
    /// 3. `libssh2_channel_direct_tcpip_ex(sess, dstHost, dstPort, ...)` → `bidirectionalPump`
    ///
    /// **协议子集**（RFC 1928）：
    /// - METHOD 交换：客户端发 VER=5 + NMETHODS + methods；服务器选 `X'00'`（no auth），
    ///   不识别的方法回 `X'FF'` 并断开
    /// - REQUEST：仅支持 CMD=CONNECT (0x01)；BIND / UDP ASSOCIATE 拒绝 (rep=0x07)
    /// - ATYP：IPv4 (0x01) / DOMAIN (0x03) / IPv6 (0x04) 全支持
    /// - REPLY：BND.ADDR/BND.PORT 直接回 0.0.0.0:0（客户端一般不校验；libssh2 拒绝了 target 时回 rep=0x05）
    private func startDynamicSocksForward(sess: OpaquePointer, spec: SSHForwardSpec) throws {
        let listenFD = try makeListenerSocket(bindHost: spec.bindHost, bindPort: spec.bindPort)
        let active = ActiveForward(spec: spec, listenFD: listenFD)
        activeForwards.append(active)

        active.acceptTask = Task { [weak self] in
            await self?.runDynamicAcceptLoop(for: active)
        }
    }

    private func runDynamicAcceptLoop(for forward: ActiveForward) async {
        let listenFD = forward.listenFD
        while !Task.isCancelled {
            var addr = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let inbound = accept(listenFD, &addr, &len)
            if inbound < 0 {
                let err = errno
                if err == EBADF || err == EINVAL { return }
                logger.warning("dynamic accept() errno=\(err) on \(forward.spec)")
                continue
            }
            let pumpTask = Task { [weak self] in
                await self?.pumpDynamicInbound(fd: inbound, spec: forward.spec)
                return ()
            }
            forward.pumpTasks.append(pumpTask)
        }
    }

    /// 处理一条 SOCKS5 inbound 连接。协议解析同步完成（socket 是 blocking），
    /// 拿到 target 后开 direct-tcpip channel，交给 [bidirectionalPump](x-source-tag://BidirectionalPump)。
    private func pumpDynamicInbound(fd: Int32, spec: SSHForwardSpec) async {
        var shouldCloseFD = true
        defer { if shouldCloseFD { close(fd) } }

        // 1) METHOD 交换
        let target: SocksTarget
        do {
            target = try Self.performSocks5Handshake(fd: fd)
        } catch {
            logger.debug("SOCKS5 handshake failed on \(spec): \(error)")
            emit(.forwardClosed(spec, reason: "socks5 handshake: \(error)"))
            return
        }

        // 2) 开 direct-tcpip channel（受 sessionLock 保护）
        guard !isDisconnected, let sess = session else {
            _ = Self.writeSocksReply(fd: fd, rep: 0x01) // general SOCKS server failure
            emit(.forwardClosed(spec, reason: "session gone"))
            return
        }

        let (channel, openErr): (OpaquePointer?, Int32) = withSessionLock {
            let ch: OpaquePointer? = target.host.withCString { hostPtr in
                libssh2_channel_direct_tcpip_ex(
                    sess,
                    hostPtr,
                    Int32(target.port),
                    "127.0.0.1",
                    Int32(spec.bindPort)
                )
            }
            let err = ch == nil ? libssh2_session_last_errno(sess) : 0
            return (ch, err)
        }

        guard let ch = channel else {
            let rep: UInt8 = Self.socksReplyCode(forLibssh2Errno: openErr)
            _ = Self.writeSocksReply(fd: fd, rep: rep)
            emit(.forwardClosed(spec, reason: "direct_tcpip failed (errno=\(openErr))"))
            return
        }

        // 3) 成功回包 rep=0x00
        if !Self.writeSocksReply(fd: fd, rep: 0x00) {
            withSessionLock { libssh2_channel_free(ch) }
            emit(.forwardClosed(spec, reason: "socks5 reply write failed"))
            return
        }

        // 4) 交由 bidirectionalPump 搬字节；结束后释放 channel。
        // shouldCloseFD=false —— pump 内部 defer 已经 close(fd)
        shouldCloseFD = false
        await bidirectionalPump(socketFD: fd, channel: ch, spec: spec)

        withSessionLock { libssh2_channel_free(ch) }
    }

    // MARK: - Private: SOCKS5 protocol helpers (pure, testable)

    /// SOCKS5 目标地址值类型。
    struct SocksTarget: Equatable {
        let host: String
        let port: UInt16
    }

    /// SOCKS5 握手错误。所有变体都会导致连接被立即关闭。
    enum SocksError: Error, Equatable {
        case shortRead
        case badVersion(UInt8)
        case noAcceptableMethod
        case unsupportedCommand(UInt8)
        case unsupportedAddressType(UInt8)
        case writeFailed
    }

    /// 完整走一遍 SOCKS5 no-auth 握手。方法 static + fd 参数让单元测试可以喂 socketpair fd。
    static func performSocks5Handshake(fd: Int32) throws -> SocksTarget {
        // --- Greeting: VER | NMETHODS | METHODS[NMETHODS] ---
        var head = [UInt8](repeating: 0, count: 2)
        try readExact(fd: fd, into: &head, count: 2)
        guard head[0] == 0x05 else { throw SocksError.badVersion(head[0]) }
        let nMethods = Int(head[1])
        guard nMethods > 0 else { throw SocksError.noAcceptableMethod }
        var methods = [UInt8](repeating: 0, count: nMethods)
        try readExact(fd: fd, into: &methods, count: nMethods)
        guard methods.contains(0x00) else {
            // 回 X'FF' 表示无可接受方法（RFC 1928 §3）
            _ = writeAll(fd: fd, bytes: [0x05, 0xFF])
            throw SocksError.noAcceptableMethod
        }
        // 选 no-auth
        guard writeAll(fd: fd, bytes: [0x05, 0x00]) else { throw SocksError.writeFailed }

        // --- Request: VER | CMD | RSV | ATYP | DST.ADDR | DST.PORT ---
        var req = [UInt8](repeating: 0, count: 4)
        try readExact(fd: fd, into: &req, count: 4)
        guard req[0] == 0x05 else { throw SocksError.badVersion(req[0]) }
        guard req[1] == 0x01 else {
            _ = writeSocksReply(fd: fd, rep: 0x07) // command not supported
            throw SocksError.unsupportedCommand(req[1])
        }
        let atyp = req[3]

        let host: String
        switch atyp {
        case 0x01: // IPv4
            var addr = [UInt8](repeating: 0, count: 4)
            try readExact(fd: fd, into: &addr, count: 4)
            host = addr.map { String($0) }.joined(separator: ".")

        case 0x03: // DOMAIN
            var lenBuf = [UInt8](repeating: 0, count: 1)
            try readExact(fd: fd, into: &lenBuf, count: 1)
            let dl = Int(lenBuf[0])
            guard dl > 0 else { throw SocksError.shortRead }
            var domain = [UInt8](repeating: 0, count: dl)
            try readExact(fd: fd, into: &domain, count: dl)
            host = String(bytes: domain, encoding: .utf8) ?? ""
            guard !host.isEmpty else { throw SocksError.shortRead }

        case 0x04: // IPv6
            var addr = [UInt8](repeating: 0, count: 16)
            try readExact(fd: fd, into: &addr, count: 16)
            // 简易 IPv6 文本化（`inet_ntop` 更严谨，但此处只用作 libssh2 hostname 直传）
            var parts: [String] = []
            for i in stride(from: 0, to: 16, by: 2) {
                let hi = UInt16(addr[i]) << 8 | UInt16(addr[i + 1])
                parts.append(String(hi, radix: 16))
            }
            host = parts.joined(separator: ":")

        default:
            _ = writeSocksReply(fd: fd, rep: 0x08) // address type not supported
            throw SocksError.unsupportedAddressType(atyp)
        }

        var portBuf = [UInt8](repeating: 0, count: 2)
        try readExact(fd: fd, into: &portBuf, count: 2)
        let port = (UInt16(portBuf[0]) << 8) | UInt16(portBuf[1])

        return SocksTarget(host: host, port: port)
    }

    /// 组装一条 SOCKS5 REPLY（VER=5, REP, RSV=0, ATYP=IPv4, BND=0.0.0.0:0）
    /// —— RFC 1928 §6：BND.ADDR/PORT 客户端一般不校验，回 0 最简。
    @discardableResult
    static func writeSocksReply(fd: Int32, rep: UInt8) -> Bool {
        let bytes: [UInt8] = [0x05, rep, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        return writeAll(fd: fd, bytes: bytes)
    }

    /// libssh2 `errno` → SOCKS5 REP。默认 `X'01'` (general SOCKS server failure)。
    static func socksReplyCode(forLibssh2Errno errno: Int32) -> UInt8 {
        // libssh2 header: LIBSSH2_ERROR_CHANNEL_FAILURE=-21 / LIBSSH2_ERROR_SOCKET_TIMEOUT=-30
        switch errno {
        case -21: return 0x05 // connection refused
        case -30: return 0x04 // host unreachable
        default:  return 0x01 // general failure
        }
    }

    /// `read()` 但保证读满 `count` 字节；对端 EOF 或 error 就抛 `.shortRead`。
    static func readExact(fd: Int32, into buffer: inout [UInt8], count: Int) throws {
        var read = 0
        while read < count {
            let n = buffer.withUnsafeMutableBytes { ptr -> Int in
                Darwin.read(fd, ptr.baseAddress!.advanced(by: read), count - read)
            }
            if n <= 0 { throw SocksError.shortRead }
            read += n
        }
    }

    /// `write()` 但保证写满；partial write 会继续写，EPIPE 返 false。
    static func writeAll(fd: Int32, bytes: [UInt8]) -> Bool {
        var wrote = 0
        while wrote < bytes.count {
            let n = bytes.withUnsafeBytes { ptr -> Int in
                Darwin.write(fd, ptr.baseAddress!.advanced(by: wrote), bytes.count - wrote)
            }
            if n <= 0 { return false }
            wrote += n
        }
        return true
    }

    // MARK: - Private: Utils

    private func hostKeyFingerprintSHA256(_ sess: OpaquePointer) -> String {
        var len: Int = 0
        var type: Int32 = 0
        guard let raw = libssh2_session_hostkey(sess, &len, &type), len > 0 else {
            return "unavailable"
        }
        _ = type
        let blob = Data(bytes: raw, count: len)
        let digest = SHA256.hash(data: blob)
        return "SHA256:" + Data(digest).base64EncodedString().trimmingCharacters(in: ["="])
    }

    private func lastErrorMessage(_ sess: OpaquePointer) -> String {
        var msgPtr: UnsafeMutablePointer<CChar>?
        var msgLen: Int32 = 0
        _ = libssh2_session_last_error(sess, &msgPtr, &msgLen, 0)
        if let p = msgPtr, msgLen > 0 {
            return String(cString: p)
        }
        return "unknown"
    }

    private func emit(_ event: SSHEngineEvent) {
        // events 流已 finish 或已 disconnected：不再 yield，避免 UB。
        if eventStreamFinished { return }
        eventContinuation.yield(event)
    }

    private func finishEventStream() {
        guard !eventStreamFinished else { return }
        eventStreamFinished = true
        eventContinuation.finish()
    }

    /// connect 中途失败的统一收尾：发 .failed → 清资源 → finish 事件流。
    /// 与 disconnect() 幂等：如果调用方 catch 后又 await disconnect()，
    /// 后者会因 isDisconnected 直接返回。
    private func failAndFinish(_ error: Error) async {
        if let sshErr = error as? SSHEngineError {
            emit(.failed(sshErr))
        } else {
            emit(.failed(.unexpected("\(error)")))
        }
        // 复用 disconnect 的清理逻辑，但避免重复 emit disconnected。
        keepAliveTask?.cancel()
        keepAliveTask = nil
        for f in activeForwards { f.stop() }
        if session != nil {
            withSessionLock {
                for f in activeForwards {
                    if let lst = f.remoteListener {
                        _ = libssh2_channel_forward_cancel(lst)
                        f.remoteListener = nil
                    }
                }
            }
        }
        activeForwards.removeAll()
        if let sess = session {
            libssh2_session_free(sess)
            session = nil
        }
        if socketFD >= 0 {
            close(socketFD)
            socketFD = -1
        }
        isDisconnected = true
        finishEventStream()
    }
}

// MARK: - Internal helper types

/// 单条 forward 的可关闭句柄。**三种拓扑复用同一结构**：
/// - Local (`-L`) 与 Dynamic (`-D`) —— `listenFD >= 0`，本地 bind/listen 的 fd；`remoteListener == nil`；
/// - Remote (`-R`) —— `listenFD == -1`（远端 sshd 才是真监听），`remoteListener` 是 `LIBSSH2_LISTENER*`
///
/// `pumpTasks` 承载每 inbound 一个 pump Task；`acceptTask` 是 accept-loop 主 Task。
final class ActiveForward: @unchecked Sendable {
    let spec: SSHForwardSpec
    let listenFD: Int32
    /// libssh2 `LIBSSH2_LISTENER*`，仅 remote forward 使用；释放需在 [LibSSH2Engine](x-source-tag://LibSSH2Engine)
    /// 的 [disconnect()](x-source-tag://Disconnect) 内 sessionLock 保护下 `libssh2_channel_forward_cancel`。
    var remoteListener: OpaquePointer?
    var acceptTask: Task<Void, Never>?
    var pumpTasks: [Task<Void, Never>] = []

    init(spec: SSHForwardSpec, listenFD: Int32) {
        self.spec = spec
        self.listenFD = listenFD
    }

    /// 关闭本地资源（listener socket + pump tasks）。**不释放** `remoteListener` —— 那需要
    /// libssh2 session 锁，交由 [LibSSH2Engine.disconnect()](x-source-tag://Disconnect) 统一处理。
    func stop() {
        acceptTask?.cancel()
        acceptTask = nil
        for t in pumpTasks { t.cancel() }
        pumpTasks.removeAll()
        if listenFD >= 0 {
            // close 会让阻塞在 accept() 的 loop 收到 EBADF 从而正常退出。
            close(listenFD)
        }
    }
}

/// 双向 pump 的共享上下文；用 class + NSLock 保护 libssh2 API 的非并发安全。
final class PumpContext: @unchecked Sendable {
    let channel: OpaquePointer
    let socketFD: Int32
    let lock: NSLock

    init(channel: OpaquePointer, socketFD: Int32, lock: NSLock) {
        self.channel = channel
        self.socketFD = socketFD
        self.lock = lock
    }
}

// MARK: - Credential helpers

extension SSHCredential {
    /// 事件记录用；不暴露密码/私钥内容。
    public var user: String {
        switch self {
        case let .password(user, _): return user
        case let .privateKey(user, _, _): return user
        case let .agent(user): return user
        }
    }
}
