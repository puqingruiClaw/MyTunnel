import Foundation
import MyTunnelSSH

// MARK: - SSHConfigBuildError

/// [SSHConfigBuilder](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/SSHConfigBuilder.swift) 抛出的错误。**故意**不复用 `SSHEngineError`
/// —— 那是引擎运行时错误，这里是配置层错误，语义不同：这里的所有错误在**引擎跑起来之前**就发生。
public enum SSHConfigBuildError: Error, LocalizedError, Sendable, Equatable {
    /// `Tunnel.host == nil` —— 半成品配置。
    case hostMissing
    /// HostAlias.hostname 为空或 port 越界 (0/65536+)。
    case invalidEndpoint(reason: String)
    /// [Tunnel.kind](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 与 [ForwardBinding](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/TunnelValueTypes.swift) 组合不合法
    /// （例如 `.local` 但 targetHost 空、`.dynamic` 但 listenPort 空）。
    case invalidBinding(reason: String)
    /// listenPort/targetPort 越界。
    case invalidPort(value: Int)

    public var errorDescription: String? {
        switch self {
        case .hostMissing: return "Tunnel 未绑定 HostAlias"
        case .invalidEndpoint(let r): return "endpoint 无效：\(r)"
        case .invalidBinding(let r): return "转发规则无效：\(r)"
        case .invalidPort(let v): return "端口 \(v) 越界（需在 0..65535）"
        }
    }
}

// MARK: - SSHConfigBuilder

/// 把 Domain 层的 [Tunnel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) + [HostAlias](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/HostAlias.swift) + [ForwardBinding](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/TunnelValueTypes.swift)
/// 映射成 SSH 引擎入参 [SSHConnectionConfig](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift#L69-L92)。
///
/// **为什么独立一个类型（而不是 Tunnel 上加 extension）**：
/// - 保持 `@Model` 类型纯净 —— SwiftData 宏对 extension 里的方法有诸多限制；
/// - 让映射可以被单测直接消费（无需 SwiftData 容器）；
/// - 单一职责：Model 描述数据、Builder 描述"如何把数据交给引擎"。
///
/// **纯函数**：`build(tunnel:credential:hostKeyPolicy:)` 不接触 Keychain、不异步 —— credential
/// 由 [CredentialService](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 提前 fetch 好传进来。这层分离让 Supervisor 主循环的顺序（先 fetch cred，
/// 再 build config，再 engine.connect）在代码里就一目了然。
public enum SSHConfigBuilder {

    public static func build(
        tunnel: Tunnel,
        credential: SSHCredential,
        hostKeyPolicy: SSHHostKeyPolicy = .allowAny,
        connectTimeout: TimeInterval = 10,
        keepAliveInterval: TimeInterval = 30
    ) throws -> SSHConnectionConfig {

        guard let host = tunnel.host else { throw SSHConfigBuildError.hostMissing }

        // 1) endpoint 校验
        let trimmedHost = host.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            throw SSHConfigBuildError.invalidEndpoint(reason: "hostname 为空")
        }
        guard (1...65535).contains(host.port) else {
            throw SSHConfigBuildError.invalidEndpoint(reason: "port \(host.port) 越界")
        }
        let endpoint = SSHEndpoint(host: trimmedHost, port: UInt16(host.port))

        // 2) forwards 映射 + 校验
        let forwards = try tunnel.bindings.map { binding in
            try makeForwardSpec(kind: tunnel.kind, binding: binding)
        }

        return SSHConnectionConfig(
            endpoint: endpoint,
            credential: credential,
            forwards: forwards,
            connectTimeout: connectTimeout,
            keepAliveInterval: keepAliveInterval,
            hostKeyPolicy: hostKeyPolicy
        )
    }

    // MARK: - Forward mapping

    private static func makeForwardSpec(
        kind: TunnelKind,
        binding: ForwardBinding
    ) throws -> SSHForwardSpec {
        guard (0...65535).contains(binding.listenPort) else {
            throw SSHConfigBuildError.invalidPort(value: binding.listenPort)
        }
        guard (0...65535).contains(binding.targetPort) else {
            throw SSHConfigBuildError.invalidPort(value: binding.targetPort)
        }

        switch kind {
        case .local, .remote:
            guard !binding.targetHost.isEmpty else {
                throw SSHConfigBuildError.invalidBinding(
                    reason: "\(kind.rawValue) forward 需要 targetHost"
                )
            }
            guard binding.targetPort > 0 else {
                throw SSHConfigBuildError.invalidBinding(
                    reason: "\(kind.rawValue) forward 的 targetPort 不能为 0"
                )
            }
            return SSHForwardSpec(
                direction: kind == .local ? .local : .remote,
                bindHost: binding.listenHost,
                bindPort: UInt16(binding.listenPort),
                targetHost: binding.targetHost,
                targetPort: UInt16(binding.targetPort)
            )

        case .dynamic:
            // SOCKS5 忽略 target*
            guard binding.listenPort > 0 else {
                throw SSHConfigBuildError.invalidBinding(
                    reason: "dynamic forward 的 listenPort 不能为 0（SOCKS 出口需固定端口）"
                )
            }
            return SSHForwardSpec(
                direction: .dynamic,
                bindHost: binding.listenHost,
                bindPort: UInt16(binding.listenPort),
                targetHost: "",
                targetPort: 0
            )
        }
    }
}
