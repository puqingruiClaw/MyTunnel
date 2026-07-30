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
/// 明确保留待办（对齐 [PLAN.md](../../PLAN.md)）：
/// - SOCKS5 (dynamic) / Remote forward → T3.1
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
                case .remote, .dynamic:
                    // 明确对齐 PLAN T3.1 —— 这两种转发 Sprint 3 才做。
                    throw SSHEngineError.notImplemented(
                        "Forward direction \(spec.direction) will be delivered in T3.1"
                    )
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
        for f in activeForwards {
            f.stop()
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
        }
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

/// 单条 local forward 的可关闭句柄。listener + 所有 pump task 的元数据聚合。
final class ActiveForward: @unchecked Sendable {
    let spec: SSHForwardSpec
    let listenFD: Int32
    var acceptTask: Task<Void, Never>?
    var pumpTasks: [Task<Void, Never>] = []

    init(spec: SSHForwardSpec, listenFD: Int32) {
        self.spec = spec
        self.listenFD = listenFD
    }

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
        }
    }
}
