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

        // 3) **T4.3** ProxyJump 链映射
        let jumpChain = try makeJumpChain(tunnel: tunnel, defaultCredential: credential)

        return SSHConnectionConfig(
            endpoint: endpoint,
            credential: credential,
            forwards: forwards,
            connectTimeout: connectTimeout,
            keepAliveInterval: keepAliveInterval,
            hostKeyPolicy: hostKeyPolicy,
            jumpChain: jumpChain
        )
    }

    // MARK: - Jump chain mapping (T4.3)

    /// 把 [Tunnel.orderedJumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 转成 [SSHJumpHost](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift) 数组，每跳复用主 credential。
    ///
    /// **为什么不做 per-host credential**：
    /// - [CredentialService](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 目前索引键是 tunnelID，不是 hostID —— 后续 Sprint
    ///   如果引入 per-host cred，需要新的存储结构；
    /// - 90% 的实际场景：用户对所有跳板机用同一把 SSH key（企业内部 CA 签发）—— 复用主 cred 就是最合适的默认；
    /// - 保留 [SSHJumpHost.credential](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift) 独立字段留出后续扩展空间。
    ///
    /// **校验**：每跳的 hostname 必须非空、port 必须在 1...65535，否则抛 `.invalidEndpoint`。
    private static func makeJumpChain(
        tunnel: Tunnel,
        defaultCredential: SSHCredential
    ) throws -> [SSHJumpHost] {
        let ordered = tunnel.orderedJumpChain
        guard !ordered.isEmpty else { return [] }
        return try ordered.map { alias in
            let name = alias.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                throw SSHConfigBuildError.invalidEndpoint(reason: "jump host hostname 为空")
            }
            guard (1...65535).contains(alias.port) else {
                throw SSHConfigBuildError.invalidEndpoint(
                    reason: "jump host \(name) port \(alias.port) 越界"
                )
            }
            // 若 [HostAlias.user](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/HostAlias.swift) 与主 credential 的用户名不一致，重写为跳板机指定的用户名；
            // 保留 auth method（password / privateKey）不变。
            let cred = rewriteUsername(defaultCredential, to: alias.user)
            return SSHJumpHost(
                endpoint: SSHEndpoint(host: name, port: UInt16(alias.port)),
                credential: cred
            )
        }
    }

    /// 把 credential 里的用户名替换为指定值 —— jumpChain 每跳可能有不同的登录用户名。
    private static func rewriteUsername(_ cred: SSHCredential, to newUser: String) -> SSHCredential {
        let user = newUser.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return cred }
        switch cred {
        case .password(_, let pw):
            return .password(user: user, password: pw)
        case .privateKey(_, let key, let pass):
            return .privateKey(user: user, privateKeyPath: key, passphrase: pass)
        }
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
