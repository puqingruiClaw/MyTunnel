import Foundation

// MARK: - Value types

/// SSH 服务端目标：主机 + 端口。
public struct SSHEndpoint: Equatable, Hashable, Sendable {
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16 = 22) {
        self.host = host
        self.port = port
    }
}

/// 认证凭据。S1 Spike 阶段先支持密码 + 私钥两种；MVP 起补 Keychain 引用。
///
/// **T5.5 新增** `.agent(user)`：走 ssh-agent 拿身份签名，不需要用户在 keychain 里放私钥/passphrase。
/// - 前置：环境变量 `SSH_AUTH_SOCK` 必须指向可连的 agent socket（`ssh-add -l` 能列出身份即可）；
/// - 实现在 [LibSSH2Engine.authenticate](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/LibSSH2Engine.swift)：init → connect → list → iterate userauth；
/// - 引擎 B（[SystemSSHEngine](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SystemSSHEngine.swift)）天然读 `SSH_AUTH_SOCK`，无需额外分支。
public enum SSHCredential: Sendable {
    case password(user: String, password: String)
    case privateKey(user: String, privateKeyPath: URL, passphrase: String?)
    case agent(user: String)
}

/// 转发方向 —— 与 OpenSSH -L / -R / -D 一一对应。
public enum SSHForwardDirection: String, Sendable {
    case local
    case remote
    case dynamic
}

/// 单条端口转发规则。
///
/// - `local`  : bind `bindHost:bindPort` on client → 出隧道到 `targetHost:targetPort`
/// - `remote` : bind `bindHost:bindPort` on server → 回本机 `targetHost:targetPort`
/// - `dynamic`: SOCKS5 出口，`targetHost/Port` 忽略
public struct SSHForwardSpec: Equatable, Hashable, Sendable {
    public let direction: SSHForwardDirection
    public let bindHost: String
    public let bindPort: UInt16
    public let targetHost: String
    public let targetPort: UInt16

    public init(
        direction: SSHForwardDirection,
        bindHost: String,
        bindPort: UInt16,
        targetHost: String = "",
        targetPort: UInt16 = 0
    ) {
        self.direction = direction
        self.bindHost = bindHost
        self.bindPort = bindPort
        self.targetHost = targetHost
        self.targetPort = targetPort
    }
}

/// Host key 校验策略。T2.5 只在协议层预留 hook，具体 known_hosts 存储比对
/// 由 T3+ 的 supervisor 层实现；默认策略 `.allowAny` 保持向后兼容。
public enum HostKeyPolicy: Sendable {
    case allowAny
    case custom(@Sendable (_ fingerprintSHA256: String, _ endpoint: SSHEndpoint) -> HostKeyDecision)
}

/// 消歧义别名：Domain 层也有一个 `HostKeyPolicy`（`enum String`，用户配置策略），
/// 名字冲突导致 `MyTunnelSSH.HostKeyPolicy` 会被解析为模块内嵌 enum `MyTunnelSSH` 的成员而失败。
/// Domain / UI / 其它模块跨模块引用引擎侧策略时，请用此别名。
public typealias SSHHostKeyPolicy = HostKeyPolicy

public enum HostKeyDecision: Sendable, Equatable {
    case accept
    case reject(reason: String)
}

/// 单次连接的完整参数。
public struct SSHConnectionConfig: Sendable {
    public let endpoint: SSHEndpoint
    public let credential: SSHCredential
    public let forwards: [SSHForwardSpec]
    public let connectTimeout: TimeInterval
    public let keepAliveInterval: TimeInterval
    public let hostKeyPolicy: HostKeyPolicy

    /// **T4.3 ProxyJump 链**：从**离目标最近**（首跳）到**离客户端最近**的顺序 —— 与 OpenSSH `-J h1,h2,h3` 语义一致：
    /// 客户端 → h1 → h2 → h3 → endpoint。
    ///
    /// 每个 `SSHJumpHost` 描述一个跳板的 endpoint + credential（跳板可以有独立的用户名/私钥）。
    /// 引擎 A（libssh2）通过嵌套 direct-tcpip channel 实现；引擎 B（system ssh）拼装 `-J` 参数。
    public let jumpChain: [SSHJumpHost]

    public init(
        endpoint: SSHEndpoint,
        credential: SSHCredential,
        forwards: [SSHForwardSpec] = [],
        connectTimeout: TimeInterval = 10,
        keepAliveInterval: TimeInterval = 30,
        hostKeyPolicy: HostKeyPolicy = .allowAny,
        jumpChain: [SSHJumpHost] = []
    ) {
        self.endpoint = endpoint
        self.credential = credential
        self.forwards = forwards
        self.connectTimeout = connectTimeout
        self.keepAliveInterval = keepAliveInterval
        self.hostKeyPolicy = hostKeyPolicy
        self.jumpChain = jumpChain
    }
}

/// **T4.3** ProxyJump 单跳描述。
///
/// **设计取舍**：跳板可能与目标使用**不同的凭证**（比如公司要求跳板机走硬件 token、目标走密码）。
/// 我们不复用 `SSHConnectionConfig.credential` 而是每跳独立带 credential。
public struct SSHJumpHost: Sendable, Equatable {
    public let endpoint: SSHEndpoint
    public let credential: SSHCredential

    public init(endpoint: SSHEndpoint, credential: SSHCredential) {
        self.endpoint = endpoint
        self.credential = credential
    }
}

// SSHCredential 手工 Equatable —— privateKey 里 URL 已 Equatable，password 也一样，
// enum 关联值都 Equatable 时可直接合成，但 Swift 6.0 之前 enum 有多种 case 时 synth
// 不够可靠 —— 显式实现避免踩坑。
extension SSHCredential: Equatable {
    public static func == (lhs: SSHCredential, rhs: SSHCredential) -> Bool {
        switch (lhs, rhs) {
        case let (.password(u1, p1), .password(u2, p2)):
            return u1 == u2 && p1 == p2
        case let (.privateKey(u1, k1, pp1), .privateKey(u2, k2, pp2)):
            return u1 == u2 && k1 == k2 && pp1 == pp2
        case let (.agent(u1), .agent(u2)):
            return u1 == u2
        default:
            return false
        }
    }
}

/// 引擎向上层广播的事件（生命周期 + 数据面观测点）。
public enum SSHEngineEvent: Sendable, Equatable {
    case connecting(SSHEndpoint)
    case handshakeCompleted(hostKeyFingerprintSHA256: String)
    case authenticated(user: String)
    case forwardEstablished(SSHForwardSpec)
    case forwardClosed(SSHForwardSpec, reason: String?)
    case disconnected(reason: String?)
    case failed(SSHEngineError)
}

/// 引擎错误码 —— 从 libssh2 / 系统 ssh 的原始错误归一化到统一枚举。
public enum SSHEngineError: Error, Equatable, Sendable {
    case invalidEndpoint(String)
    case connectFailed(underlying: String)
    case handshakeFailed(underlying: String)
    case authenticationFailed(underlying: String)
    case hostKeyMismatch(expected: String, actual: String)
    case forwardFailed(SSHForwardSpec, underlying: String)
    case libraryNotAvailable(String)
    case notImplemented(String)
    /// 引擎 B 专用：`/usr/bin/ssh` 进程异常退出（非 0）或提前终止。
    case processFailed(exitCode: Int32, tail: String)
    case unexpected(String)
}

// MARK: - Protocol

/// SSH 引擎抽象 —— 引擎 A（libssh2）与引擎 B（系统 ssh）都实现该协议。
///
/// 设计要点：
/// - **无 UI 依赖**：本协议只吐 `SSHEngineEvent`，UI 层订阅后自行 diff。
/// - **单连接单实例**：一条 SSH 会话对应一个 `SSHEngine` 实例；并发多条 = 多个实例。
/// - **状态机由实现方持有**：外部只能观察事件、发起 `connect/disconnect`。
public protocol SSHEngine: AnyObject, Sendable {
    /// 引擎标识（用于日志与遥测），例如 "libssh2/1.11.0" 或 "system/openssh-10.0"。
    var identifier: String { get }

    /// 建立连接并按 `config.forwards` 建立所有端口转发。
    /// - 期望语义：`try await` 返回成功即代表 handshake + auth + forwards 全部就绪。
    /// - 失败时抛 `SSHEngineError`。
    func connect(_ config: SSHConnectionConfig) async throws

    /// 主动断开。
    func disconnect() async

    /// 事件流；主 actor / UI 应该只订阅一次。
    var events: AsyncStream<SSHEngineEvent> { get }
}

// MARK: - Convenience

extension SSHEndpoint: CustomStringConvertible {
    public var description: String { "\(host):\(port)" }
}

extension SSHForwardSpec: CustomStringConvertible {
    public var description: String {
        switch direction {
        case .local:
            return "-L \(bindHost):\(bindPort):\(targetHost):\(targetPort)"
        case .remote:
            return "-R \(bindHost):\(bindPort):\(targetHost):\(targetPort)"
        case .dynamic:
            return "-D \(bindHost):\(bindPort)"
        }
    }
}
