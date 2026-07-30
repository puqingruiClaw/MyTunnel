import Foundation
import Logging

/// SSH 引擎 B · 系统 `/usr/bin/ssh` 子进程（Sprint S1 T1.3 Spike）。
///
/// 定位（对齐 [DESIGN.md §引擎 B](../../DESIGN.md)）：
/// - 承接引擎 A（libssh2）不支持的场景：GSSAPI、复杂 `Match Host` / `ProxyCommand`、
///   ssh-agent 转发、`~/.ssh/config` 深度语义。
/// - 通过 `Process` 拉起 `ssh`，全程无 TTY、无远程命令（`-N -T`），
///   通过 stderr 逐行解析生成 `SSHEngineEvent`。
///
/// Spike 阶段范围（对齐 [PLAN.md T1.3](../../PLAN.md) 验收标准）：
/// - `spikeDynamic()` 能起 SOCKS（`-D`）并返回监听端口。
/// - 支持 `.local` / `.remote` / `.dynamic` 三种方向的**参数拼装**。
/// - 支持从 stderr 识别 `authenticated / forward established / permission denied /
///   connect refused / host key verification failed`。
public final class SystemSSHEngine: SSHEngine, @unchecked Sendable {
    // MARK: SSHEngine protocol

    public let identifier: String

    public var events: AsyncStream<SSHEngineEvent> { eventStream }

    // MARK: - Configuration

    /// 允许注入自定义 ssh 路径 / 环境（便于测试与将来 sandbox 定位）。
    public struct Options: Sendable {
        public var sshBinaryURL: URL
        public var strictHostKeyChecking: String
        public var extraOptions: [String]

        public init(
            sshBinaryURL: URL = URL(fileURLWithPath: "/usr/bin/ssh"),
            strictHostKeyChecking: String = "accept-new",
            extraOptions: [String] = []
        ) {
            self.sshBinaryURL = sshBinaryURL
            self.strictHostKeyChecking = strictHostKeyChecking
            self.extraOptions = extraOptions
        }
    }

    // MARK: - State

    private let logger = Logger(label: "com.mytunnel.ssh.system")
    private let options: Options

    private let eventStream: AsyncStream<SSHEngineEvent>
    private let eventContinuation: AsyncStream<SSHEngineEvent>.Continuation

    private var process: Process?
    private var stderrPipe: Pipe?

    // MARK: - Init

    public init(options: Options = Options()) {
        self.options = options
        self.identifier = "system/openssh (\(options.sshBinaryURL.lastPathComponent))"
        var continuation: AsyncStream<SSHEngineEvent>.Continuation!
        self.eventStream = AsyncStream<SSHEngineEvent> { continuation = $0 }
        self.eventContinuation = continuation
    }

    deinit {
        // 保证子进程不会成孤儿；用一次 fire-and-forget。
        if let p = process, p.isRunning { p.terminate() }
    }

    // MARK: - SSHEngine

    public func connect(_ config: SSHConnectionConfig) async throws {
        emit(.connecting(config.endpoint))

        // Spike：只允许公钥/agent（BatchMode=yes 会拒绝密码）；密码走引擎 A。
        if case .password = config.credential {
            throw SSHEngineError.notImplemented(
                "SystemSSHEngine spike enforces BatchMode; use privateKey/agent instead"
            )
        }

        let args = Self.buildArguments(config: config, options: options)
        logger.info("spawn: \(options.sshBinaryURL.path) \(args.joined(separator: " "))")

        let proc = Process()
        proc.executableURL = options.sshBinaryURL
        proc.arguments = args

        // stderr 全部走 pipe 供解析；stdout 无用可 discard 但为清晰保留。
        let stderrPipe = Pipe()
        let stdoutPipe = Pipe()
        proc.standardError = stderrPipe
        proc.standardOutput = stdoutPipe

        self.process = proc
        self.stderrPipe = stderrPipe

        // 开跑
        do {
            try proc.run()
        } catch {
            throw SSHEngineError.processFailed(exitCode: -1, tail: "run() failed: \(error)")
        }

        // 后台泵 stderr，转化为事件
        Task.detached { [weak self] in
            await self?.pumpStderr(stderrPipe.fileHandleForReading)
        }

        // Spike 阶段 connect 不等待 "forward listening"，让上层通过 events 感知；
        // 但若进程立即挂掉，我们希望马上把错误报出去 —— 简单 poll 一小段。
        try await waitForEarlyFailure(proc, timeout: 1.0)
    }

    public func disconnect() async {
        if let proc = process, proc.isRunning {
            proc.terminate()
            // 给 ssh 一个 SIGTERM 收尾窗口
            _ = try? await Task.sleep(nanoseconds: 200_000_000)
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
        }
        process = nil
        stderrPipe = nil
        emit(.disconnected(reason: nil))
        eventContinuation.finish()
    }

    // MARK: - Spike helpers

    /// T1.3 验收：起一条 `-D <port>` 动态转发，返回本机监听端口。
    /// 不等待完整 "forward established" 事件（若网络不好会拖秒级）；
    /// 由调用方订阅 events 判定就绪。
    @discardableResult
    public func spikeDynamic(
        endpoint: SSHEndpoint,
        credential: SSHCredential,
        bindPort: UInt16 = 1080
    ) async throws -> UInt16 {
        let cfg = SSHConnectionConfig(
            endpoint: endpoint,
            credential: credential,
            forwards: [
                SSHForwardSpec(direction: .dynamic, bindHost: "127.0.0.1", bindPort: bindPort)
            ]
        )
        try await connect(cfg)
        return bindPort
    }

    // MARK: - Static: argument builder (pure, testable)

    /// 参数拼装 —— 纯函数便于单测。生成的顺序：
    /// `-N -T -o BatchMode=yes -o ExitOnForwardFailure=yes -o StrictHostKeyChecking=… -p <port>`
    /// `[-i keyPath] -L/-R/-D … user@host`
    public static func buildArguments(
        config: SSHConnectionConfig,
        options: Options = Options()
    ) -> [String] {
        var args: [String] = ["-N", "-T"]

        // 通用 -o
        args += ["-o", "BatchMode=yes"]
        args += ["-o", "ExitOnForwardFailure=yes"]
        args += ["-o", "ServerAliveInterval=30"]
        args += ["-o", "StrictHostKeyChecking=\(options.strictHostKeyChecking)"]
        for extra in options.extraOptions {
            args += ["-o", extra]
        }

        // 端口
        args += ["-p", String(config.endpoint.port)]

        // **T4.3 ProxyJump**：非空则拼装 -J h1,h2,h3。
        //
        // OpenSSH `-J` 语义：`ssh -J user1@host1:port1,user2@host2:port2 target` 会依次
        // 经过 host1、host2 到达 target。我们的 [SSHConnectionConfig.jumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift)
        // 已经是这个顺序（首元素 = 客户端连的第一跳）。
        //
        // **凭证**：`-J` 参数里可以带 `user@host:port`，但**私钥**必须走 `~/.ssh/config` 的
        // `IdentityFile` 或本进程的 `-i` —— 我们统一让所有跳板机用主 `-i`（[SSHConfigBuilder](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/SSHConfigBuilder.swift) 保证
        // 主 credential 是 privateKey 时所有 hop 都是同一把 key）。
        if !config.jumpChain.isEmpty {
            let hops = config.jumpChain.map { hop in
                "\(hop.credential.user)@\(hop.endpoint.host):\(hop.endpoint.port)"
            }
            args += ["-J", hops.joined(separator: ",")]
        }

        // 私钥
        if case let .privateKey(_, path, _) = config.credential {
            args += ["-i", path.path]
            // 保险起见禁用其他身份，避免 agent 拿别的 key 顶替
            args += ["-o", "IdentitiesOnly=yes"]
        }

        // Forwards
        for spec in config.forwards {
            switch spec.direction {
            case .local:
                args += ["-L", "\(spec.bindHost):\(spec.bindPort):\(spec.targetHost):\(spec.targetPort)"]
            case .remote:
                args += ["-R", "\(spec.bindHost):\(spec.bindPort):\(spec.targetHost):\(spec.targetPort)"]
            case .dynamic:
                args += ["-D", "\(spec.bindHost):\(spec.bindPort)"]
            }
        }

        // 目标：user@host
        args += ["\(config.credential.user)@\(config.endpoint.host)"]
        return args
    }

    // MARK: - Static: stderr line parser (pure, testable)

    /// 把一行 stderr 转换为 0..1 个事件。
    /// 覆盖 OpenSSH 常见提示；未匹配的行返回 `nil`（调用方仍会 debug-log）。
    public static func parseStderrLine(
        _ line: String,
        pendingForwards: [SSHForwardSpec]
    ) -> SSHEngineEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        // 认证成功
        if trimmed.hasPrefix("Authenticated to ") {
            return .authenticated(user: "unknown")
        }

        // Host key 首次记入 known_hosts
        if trimmed.hasPrefix("Warning: Permanently added") {
            return .handshakeCompleted(hostKeyFingerprintSHA256: "unknown")
        }

        // Local / Remote forward 已就绪 —— OpenSSH 在 -v 下才详说，
        // 但 ExitOnForwardFailure=yes + 进程持续运行本身就是"就绪"信号；
        // 这里对 verbose 情形也做识别。
        if trimmed.range(of: "forwarding listening", options: .caseInsensitive) != nil {
            if let first = pendingForwards.first {
                return .forwardEstablished(first)
            }
        }

        // 失败类
        if trimmed.contains("Permission denied") {
            return .failed(.authenticationFailed(underlying: trimmed))
        }
        if trimmed.contains("Host key verification failed") {
            return .failed(.hostKeyMismatch(expected: "known_hosts", actual: "server"))
        }
        if trimmed.contains("Connection refused")
            || trimmed.contains("No route to host")
            || trimmed.contains("Could not resolve hostname")
            || trimmed.contains("Connection timed out")
        {
            return .failed(.connectFailed(underlying: trimmed))
        }
        if trimmed.contains("bind: Address already in use")
            || trimmed.contains("cannot listen to port") {
            return .failed(.forwardFailed(
                pendingForwards.first ?? SSHForwardSpec(direction: .local, bindHost: "?", bindPort: 0),
                underlying: trimmed
            ))
        }
        return nil
    }

    // MARK: - Private

    private func pumpStderr(_ handle: FileHandle) async {
        var buffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)

            while let nl = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                let line = String(data: lineData, encoding: .utf8) ?? ""
                logger.debug("ssh: \(line)")
                if let evt = Self.parseStderrLine(line, pendingForwards: []) {
                    emit(evt)
                }
            }
        }
        // 进程结束后 flush 剩余
        if !buffer.isEmpty,
           let line = String(data: buffer, encoding: .utf8),
           let evt = Self.parseStderrLine(line, pendingForwards: []) {
            emit(evt)
        }
    }

    private func waitForEarlyFailure(_ proc: Process, timeout: TimeInterval) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !proc.isRunning {
                let tail = readStderrTail()
                throw SSHEngineError.processFailed(
                    exitCode: proc.terminationStatus, tail: tail
                )
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func readStderrTail() -> String {
        guard let pipe = stderrPipe else { return "" }
        let data = pipe.fileHandleForReading.availableData
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func emit(_ event: SSHEngineEvent) {
        eventContinuation.yield(event)
    }
}
