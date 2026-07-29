import Foundation
import Logging
import Darwin
import CryptoKit
import CSSH

/// SSH 引擎 A · libssh2 Spike 实现（Sprint S1 T1.2）。
///
/// ⚠️ 本文件为 Spike 骨架，目标是证明 [ADR-001](../../docs/adr/001-ssh-wrapper.md) 的
///    技术路径通：*init → handshake → auth → direct-tcpip channel*。
///    完整的错误恢复、并发 forward、known_hosts 校验等留到 T2.x 迭代。
public final class LibSSH2Engine: SSHEngine, @unchecked Sendable {
    // MARK: SSHEngine protocol

    public let identifier: String = "libssh2/1.11.0-openssl-1.1.1w"

    public var events: AsyncStream<SSHEngineEvent> { eventStream }

    // MARK: private state

    private let logger = Logger(label: "com.mytunnel.ssh.libssh2")

    private let eventStream: AsyncStream<SSHEngineEvent>
    private let eventContinuation: AsyncStream<SSHEngineEvent>.Continuation

    /// libssh2 session handle。用 OpaquePointer 而不是具体类型以避开 C bridging 泥潭。
    private var session: OpaquePointer?
    /// 底层 socket；断开时需要 `close()`
    private var socketFD: Int32 = -1
    /// 已建立的 forward listeners / channels。Spike 阶段只用最简 array。
    private var openForwards: [SSHForwardSpec] = []

    // MARK: - Lifecycle

    public init() {
        var continuation: AsyncStream<SSHEngineEvent>.Continuation!
        self.eventStream = AsyncStream<SSHEngineEvent> { continuation = $0 }
        self.eventContinuation = continuation

        // libssh2_init 是幂等且线程安全的（自维护 refcount），
        // 在每个引擎实例里调用一次最简单，退出时 exit() 会兜底 free。
        let rc = libssh2_init(0)
        if rc != 0 {
            logger.error("libssh2_init failed: \(rc)")
        }
    }

    deinit {
        Task { [weak self] in await self?.disconnect() }
    }

    // MARK: - SSHEngine

    public func connect(_ config: SSHConnectionConfig) async throws {
        emit(.connecting(config.endpoint))

        // 1) TCP connect
        let fd = try tcpConnect(host: config.endpoint.host, port: config.endpoint.port,
                                timeout: config.connectTimeout)
        socketFD = fd

        // 2) session
        guard let sess = libssh2_session_init_ex(nil, nil, nil, nil) else {
            throw SSHEngineError.libraryNotAvailable("libssh2_session_init_ex returned nil")
        }
        session = sess

        // 2.1) 偏好现代 host key 算法（ED25519 > ECDSA > RSA-SHA2）；
        //      这样握手协商到的 host key 与 fixtures/known_hosts 的首选条目一致。
        let prefs = "ssh-ed25519,ecdsa-sha2-nistp256,rsa-sha2-512,rsa-sha2-256"
        _ = prefs.withCString { cstr in
            libssh2_session_method_pref(sess, LIBSSH2_METHOD_HOSTKEY, cstr)
        }

        // 3) handshake
        let hs = libssh2_session_handshake(sess, fd)
        guard hs == 0 else {
            let msg = lastErrorMessage(sess)
            throw SSHEngineError.handshakeFailed(underlying: "rc=\(hs) msg=\(msg)")
        }

        // 4) host key fingerprint (sha256)
        let fp = hostKeyFingerprintSHA256(sess)
        emit(.handshakeCompleted(hostKeyFingerprintSHA256: fp))

        // 5) auth
        try authenticate(sess: sess, credential: config.credential)
        emit(.authenticated(user: config.credential.user))

        // 6) forwards (Spike 只实现 Local Forward)
        for spec in config.forwards {
            switch spec.direction {
            case .local:
                try openLocalForward(sess: sess, spec: spec)
                openForwards.append(spec)
                emit(.forwardEstablished(spec))
            case .remote, .dynamic:
                throw SSHEngineError.notImplemented("Forward direction \(spec.direction) not in Spike scope")
            }
        }
    }

    public func disconnect() async {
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
        eventContinuation.finish()
    }

    // MARK: - Spike helpers (public for T1.5 tests)

    /// T1.2 验收：向 `endpoint` 建立会话 → 认证 → 返回 host key 指纹字符串。
    /// 成功即认为 Spike 目标达成（对应 [PLAN.md T1.2](../../PLAN.md) "输出 OK"）。
    public func spikeConnect(
        endpoint: SSHEndpoint,
        credential: SSHCredential
    ) async throws -> String {
        try await connect(SSHConnectionConfig(endpoint: endpoint, credential: credential))
        // handshake 事件里已经带了 fingerprint；再次拿一次给调用方直接可用。
        guard let sess = session else {
            throw SSHEngineError.unexpected("session went nil after connect")
        }
        return hostKeyFingerprintSHA256(sess)
    }

    // MARK: - Private: TCP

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

        // 简化处理：使用阻塞 connect + SO_RCVTIMEO/SO_SNDTIMEO 作为超时。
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
                        // 用 publickey_fromfile 走磁盘私钥路径。
                        // 第 3 参 pubkey path 传 nil 让 libssh2 从私钥推导。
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

    // MARK: - Private: Forwards

    private func openLocalForward(sess: OpaquePointer, spec: SSHForwardSpec) throws {
        // Spike 阶段：只打开 direct-tcpip channel 证明能通，不接管本地 socket 转发循环。
        // 真正的 accept-loop + bidirectional pump 属于 T2.x（TunnelSupervisor）。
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
            throw SSHEngineError.forwardFailed(
                spec, underlying: "channel_direct_tcpip failed msg=\(lastErrorMessage(sess))"
            )
        }
        // 关掉；本 Spike 只验证 "能开" 这一步。
        libssh2_channel_free(ch)
    }

    // MARK: - Private: Utils

    private func hostKeyFingerprintSHA256(_ sess: OpaquePointer) -> String {
        // 使用 libssh2_session_hostkey 拿到 SSH 有线格式的完整 host key blob
        // （string(algo) || string(key)），再对整个 blob 做 SHA256，才能
        // 与 OpenSSH `ssh-keygen -lf` / known_hosts 的指纹保持一致。
        // 注意：libssh2_hostkey_hash(SHA256) 摘要的是内部裸 key，与 OpenSSH 不一致。
        var len: Int = 0
        var type: Int32 = 0
        guard let raw = libssh2_session_hostkey(sess, &len, &type), len > 0 else {
            return "unavailable"
        }
        _ = type // 保留出参占位；后续可根据 type 输出 "SHA256:<b64> (ED25519)" 之类的附注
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
        eventContinuation.yield(event)
    }
}

// MARK: - Credential helpers

extension SSHCredential {
    /// Spike 中记录事件时使用；不暴露密码/私钥内容。
    public var user: String {
        switch self {
        case let .password(user, _): return user
        case let .privateKey(user, _, _): return user
        }
    }
}
