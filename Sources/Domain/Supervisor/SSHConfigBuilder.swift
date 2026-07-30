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
    /// **校验**：
    /// 1. 每跳的 hostname 必须非空、port 必须在 1...65535，否则抛 `.invalidEndpoint`；
    /// 2. **Sprint 4 review #4**：若任一跳板机的 `auth` / `identityFile` 与主 host 存在异构，
    ///    抛 `.invalidBinding` —— 引擎 B（`SystemSSHEngine`）的 `-J` 参数无法透传 per-hop
    ///    `IdentityFile`，命令行只能带一个 `-i`；若允许配置分歧却静默复用主 credential 会造成
    ///    "用户以为改了跳板私钥但实际没生效" 的严重误导。宁可拒绝执行也不做隐式回退。
    private static func makeJumpChain(
        tunnel: Tunnel,
        defaultCredential: SSHCredential
    ) throws -> [SSHJumpHost] {
        let ordered = tunnel.orderedJumpChain
        guard !ordered.isEmpty else { return [] }

        // 异构校验：以 tunnel.host 的 (auth, identityFile) 为基准，逐跳比对
        try validateHomogeneousCredentials(host: tunnel.host, jumpChain: ordered)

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

    /// **Sprint 4 review #4**：拒绝跨跳异构 credential。
    ///
    /// 判定规则（宽松同构 = 都通过）：
    /// - 所有跳板机的 `AuthMethod` **kind** 必须与主 host 一致（都 password、都 publicKey、都 agent…）；
    ///   `.publicKey(passphraseInKeychain:)` 内的 flag 差异不算异构（Keychain 存不存 passphrase 属于用户偏好，不影响 `-i`）；
    /// - 若主 host 为 `.publicKey`，所有跳板机的 `identityFile` 要么全 `nil`（沿用主 key），
    ///   要么全等于主 host 的 `identityFile`；出现分歧即抛错。
    ///
    /// 抛出的 `.invalidBinding` message 明示"哪一跳、什么冲突" —— 便于 UI 提示用户改配置或简化为同构。
    private static func validateHomogeneousCredentials(
        host: HostAlias?,
        jumpChain: [HostAlias]
    ) throws {
        guard let host else { return } // hostMissing 已在上游拦截，此处防御
        let hostKind = authKind(host.auth)
        let hostIdentity = host.identityFile

        for hop in jumpChain {
            let hopKind = authKind(hop.auth)
            if hopKind != hostKind {
                throw SSHConfigBuildError.invalidBinding(
                    reason: "jump host \(hop.hostname) 的认证方式 (\(hopKind)) 与主 host (\(hostKind)) 不同 —— " +
                            "引擎 B 的 ProxyJump 无法为每跳单独指定认证；请统一为同一种 AuthMethod"
                )
            }
            // publicKey 情形下进一步比对 identityFile
            if hostKind == "publicKey" {
                if let hopIdentity = hop.identityFile, hopIdentity != hostIdentity {
                    throw SSHConfigBuildError.invalidBinding(
                        reason: "jump host \(hop.hostname) 的私钥 (\(hopIdentity.path)) 与主 host 私钥 " +
                                "(\(hostIdentity?.path ?? "<nil>")) 不同 —— 命令行 `-J` 不支持 per-hop `-i`；" +
                                "请让跳板机复用主 identityFile，或改用系统 `~/.ssh/config` 的 Host 段落"
                    )
                }
            }
        }
    }

    /// 把 `AuthMethod` 归一化到"kind 字符串"用作异构比对。
    /// `.publicKey(passphraseInKeychain:)` 的 associated value 差异不算 kind 不同。
    private static func authKind(_ auth: AuthMethod) -> String {
        switch auth {
        case .password:            return "password"
        case .publicKey:           return "publicKey"
        case .agent:               return "agent"
        case .keyboardInteractive: return "keyboardInteractive"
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
        case .agent:
            return .agent(user: user)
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
