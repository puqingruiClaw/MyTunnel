import Foundation
import Logging
import MyTunnelPlatform
import MyTunnelSSH

// MARK: - Errors

/// [CredentialService](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 向外暴露的归一化错误。
///
/// 语义边界：**只**覆盖"凭证组装本身"的失败；Keychain / SwiftData 的底层错误
/// 用 `.underlying` 携带原始 error，避免调用方拆多层。
public enum CredentialServiceError: Error, LocalizedError, Sendable {
    /// 目标 `Tunnel` 的 `host` 关系为空 —— 半成品配置，业务未完成。
    case hostMissing(tunnelID: UUID)
    /// `AuthMethod` 要求 Keychain 引用（如 password / publicKey+passphraseInKeychain），
    /// 但 `HostAlias.keychainRef` 为空。
    case configurationInvalid(reason: String)
    /// 用户在 prompt 弹窗里主动取消。**不是**错误路径的常态，但必须建模成可捕获。
    case userCancelled
    /// 底层 Keychain / SwiftData / prompt provider 抛出的错误透传。
    case underlying(Error)

    public var errorDescription: String? {
        switch self {
        case .hostMissing(let id):
            return "Tunnel(\(id)) 未绑定 HostAlias，无法读取凭证"
        case .configurationInvalid(let reason):
            return "凭证配置不完整：\(reason)"
        case .userCancelled:
            return "用户已取消凭证输入"
        case .underlying(let e):
            return "凭证读写失败：\(e.localizedDescription)"
        }
    }
}

// MARK: - Prompt provider protocol

/// 缺凭证时向上层（UI）**请求**输入。
///
/// **为什么用协议而不是闭包**：
/// - 语义清晰：一个协议实例代表一套完整的"密码/passphrase 输入器"，UI 层可以在 SwiftUI/AppKit
///   两种实现之间切换而不影响 Service；
/// - 便于测试：测试注入一个 stub 实现，直接返回预设值或抛 `.userCancelled`；
/// - `Sendable` 约束保证 provider 可以在 actor 边界之间安全传递。
///
/// **契约**：
/// - 实现方**必须**在 UI 主线程展示弹窗；协议本身不做线程假设。
/// - 用户取消 → 抛 [CredentialServiceError.userCancelled](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift)（**不是**返回空字符串）。
/// - 返回的密码字符串不做长度校验；Service 会照原样存 Keychain。
public protocol CredentialPromptProviding: Sendable {
    /// 请求一个密码短语（用于 SSH 用户密码 / 私钥 passphrase）。
    /// - Parameter reason: 展示给用户的上下文（"user@host 的 SSH 密码" / "私钥 id_ed25519 的 passphrase"）。
    /// - Returns: 用户输入的原文；取消抛 `CredentialServiceError.userCancelled`。
    func requestSecret(reason: String) async throws -> String
}

// MARK: - Account key

/// Keychain account 命名规则（对应 [DESIGN §5.2](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L316-L319)）。
///
/// **为什么单独提出来**：
/// - 保证读、写、删三处走同一份键；
/// - 便于测试直接断言键的形状（否则要读源码猜格式）；
/// - 未来若要迁移命名（例如引入 tunnelID 维度），只改这一处。
///
/// **格式设计**：
/// - `ssh:<user>@<host>:<port>` —— SSH 用户密码，粒度按 endpoint × 用户，
///   同一台机器不同用户可以各存各的；
/// - `passphrase:<host>@<keychainRef>` —— 私钥 passphrase，用 `keychainRef`
///   （HostAlias 已定义的 Keychain 引用名）确保多把私钥共享同一路径也不冲突。
public enum CredentialAccountKey {
    public static func password(user: String, host: String, port: Int) -> String {
        "ssh:\(user)@\(host):\(port)"
    }

    public static func passphrase(host: String, ref: String) -> String {
        "passphrase:\(host)@\(ref)"
    }
}

// MARK: - CredentialService

/// 凭证服务 —— Domain 层门面，把"Tunnel 想连出去需要什么凭证"这个问题
/// 从 SSH 引擎与 UI 之间抽出来。
///
/// **职责**：
/// 1. 组合 [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift)（读 Tunnel/HostAlias/AuthMethod）+ [KeychainStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/KeychainStore.swift)（读密码/passphrase），产出 [SSHCredential](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift)；
/// 2. 当 Keychain 里没有凭证（首次连接 / 用户改了密码）时，通过
///    [CredentialPromptProviding](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 请求上层输入，输入后**顺手写回 Keychain**；
/// 3. 提供 store/delete API 供 UI 层显式管理凭证（例如"忘记密码"按钮）。
///
/// **不做的事**：
/// - UI 弹窗渲染（协议注入）；
/// - Touch ID / SecAccessControl（T6.1）；
/// - 私钥文件本身的读取（引擎那边直接从 `identityFile` 路径读）；
/// - `.agent` / `.keyboardInteractive` 分支的实际认证协商（前者由 SSH 引擎透传给 agent，
///   后者本 MVP 未支持——见 [SSHCredential](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift) 目前只有两个 case）。
///
/// **为什么是 actor**：
/// - 同一个 Tunnel 可能被多个 supervisor 同时触发 [fetchCredential(tunnelID:)](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift)（并行重连），
///   actor 保证同一时刻只有一个调用在弹窗，避免 UI 层被 3 个"输入密码"叠成一片；
/// - 内部对 SwiftDataStore（actor）与 prompt provider 的调用天然是 async，
///   actor 允许 `await` 而不引入锁。
public actor CredentialService {

    // MARK: Dependencies

    private let store: SwiftDataStore
    private let keychain: KeychainStore
    private let logger: Logger
    /// 可空 —— 允许在 headless（CLI / 首次批量导入）场景不注入 prompt；
    /// 此时缺凭证会直接抛 [CredentialServiceError.configurationInvalid](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift)，而不是挂起等 UI。
    private let promptProvider: (any CredentialPromptProviding)?

    // MARK: Init

    public init(
        store: SwiftDataStore,
        keychain: KeychainStore = KeychainStore(),
        promptProvider: (any CredentialPromptProviding)? = nil,
        logger: Logger = Logger(label: "com.mytunnel.credential")
    ) {
        self.store = store
        self.keychain = keychain
        self.logger = logger
        self.promptProvider = promptProvider
    }

    // MARK: - Read

    /// 主入口：给一个 `tunnelID`，拿到 SSH 引擎能直接用的 [SSHCredential](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift)。
    ///
    /// 语义：
    /// - `.agent` → 抛 `.configurationInvalid`（**当前 [SSHCredential](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift) 只支持 password/privateKey**，
    ///   等 Sprint S3 引擎补 agent case 后再放行；这条路径给出**清晰**的错误比默默 fallback 到 password 好）；
    /// - `.password` → 先读 Keychain，miss 则 prompt，输入后写回 Keychain，再返回 `.password(user, secret)`；
    /// - `.publicKey(passphraseInKeychain: false)` → `.privateKey(user, path, passphrase: nil)`；
    /// - `.publicKey(passphraseInKeychain: true)` → 读 Keychain 拿 passphrase（同样 miss-then-prompt）；
    /// - `.keyboardInteractive` → 抛 `.configurationInvalid`（引擎侧未实现，避免误配置）。
    public func fetchCredential(tunnelID: UUID) async throws -> SSHCredential {
        let tunnel = try await loadTunnel(tunnelID)
        guard let host = tunnel.host else {
            throw CredentialServiceError.hostMissing(tunnelID: tunnelID)
        }
        logger.debug("fetchCredential(tunnel=\(tunnelID), host=\(host.hostname):\(host.port), auth=\(host.auth))")

        switch host.auth {
        case .password:
            let account = CredentialAccountKey.password(
                user: host.user, host: host.hostname, port: host.port
            )
            let secret = try await ensureSecret(
                account: account,
                promptReason: "\(host.user)@\(host.hostname):\(host.port) 的 SSH 密码"
            )
            return .password(user: host.user, password: secret)

        case .publicKey(let passphraseInKeychain):
            guard let identity = host.identityFile else {
                throw CredentialServiceError.configurationInvalid(
                    reason: "publicKey 认证但 HostAlias.identityFile 为空"
                )
            }
            var passphrase: String? = nil
            if passphraseInKeychain {
                guard let ref = host.keychainRef, !ref.isEmpty else {
                    throw CredentialServiceError.configurationInvalid(
                        reason: "passphraseInKeychain=true 但 HostAlias.keychainRef 为空"
                    )
                }
                let account = CredentialAccountKey.passphrase(host: host.hostname, ref: ref)
                passphrase = try await ensureSecret(
                    account: account,
                    promptReason: "私钥 \(identity.lastPathComponent) 的 passphrase"
                )
            }
            return .privateKey(user: host.user, privateKeyPath: identity, passphrase: passphrase)

        case .agent:
            throw CredentialServiceError.configurationInvalid(
                reason: ".agent 认证方式暂未由 SSHCredential 建模（Sprint S3 补齐）"
            )

        case .keyboardInteractive:
            throw CredentialServiceError.configurationInvalid(
                reason: ".keyboardInteractive 认证方式暂未支持"
            )
        }
    }

    // MARK: - Write (explicit)

    /// 显式存密码到 Keychain。用于 UI 的"记住我"表单，或首次连接前预填。
    /// 语义：**upsert**（覆盖旧值，与 [KeychainStore.set](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/KeychainStore.swift) 一致）。
    public func storePassword(_ password: String, user: String, host: String, port: Int) throws {
        let account = CredentialAccountKey.password(user: user, host: host, port: port)
        do {
            try keychain.setString(password, account: account)
            logger.info("stored password (account=\(account))")
        } catch {
            throw CredentialServiceError.underlying(error)
        }
    }

    /// 显式存私钥 passphrase。
    public func storePassphrase(_ passphrase: String, host: String, ref: String) throws {
        let account = CredentialAccountKey.passphrase(host: host, ref: ref)
        do {
            try keychain.setString(passphrase, account: account)
            logger.info("stored passphrase (account=\(account))")
        } catch {
            throw CredentialServiceError.underlying(error)
        }
    }

    /// 幂等删除（miss 不抛）—— 用于"忘记密码"按钮。
    ///
    /// **为什么吞掉 notFound**：调用方语义是"确保没有" —— 如果本来就没有，任务已完成；
    /// 抛错反而让 UI 层要写一层 catch 来同一化处理。其它错误照常透传。
    public func forgetSecret(account: String) throws {
        do {
            try keychain.delete(account: account)
            logger.info("forgotten secret (account=\(account))")
        } catch KeychainError.notFound {
            logger.debug("forgetSecret: account=\(account) already absent")
        } catch {
            throw CredentialServiceError.underlying(error)
        }
    }

    // MARK: - Internals

    /// 从 Keychain 读；miss 则走 prompt 并回写。**这是本 Service 的核心策略**。
    private func ensureSecret(account: String, promptReason: String) async throws -> String {
        // 1) fast path: Keychain 命中
        do {
            let secret = try keychain.getString(account: account)
            logger.debug("secret hit in keychain (account=\(account))")
            return secret
        } catch KeychainError.notFound {
            // fall through to prompt
        } catch {
            throw CredentialServiceError.underlying(error)
        }

        // 2) slow path: 请求上层输入
        guard let provider = promptProvider else {
            throw CredentialServiceError.configurationInvalid(
                reason: "缺 Keychain 记录且未注入 promptProvider（account=\(account)）"
            )
        }
        let entered: String
        do {
            entered = try await provider.requestSecret(reason: promptReason)
        } catch let e as CredentialServiceError {
            // provider 直接抛出的 canonical 错误原样透传（尤其是 .userCancelled）
            throw e
        } catch {
            throw CredentialServiceError.underlying(error)
        }

        // 3) 写回 Keychain —— 下次直接命中。
        //    写失败不影响本次连接（用户已经拿到密码），仅记 warn。
        do {
            try keychain.setString(entered, account: account)
            logger.info("prompted secret persisted (account=\(account))")
        } catch {
            logger.warning("failed to persist prompted secret (account=\(account)): \(error)")
        }
        return entered
    }

    /// 用 SwiftDataStore 拿 Tunnel；错误归一化。
    private func loadTunnel(_ id: UUID) async throws -> Tunnel {
        do {
            return try await store.fetchTunnel(id: id)
        } catch {
            throw CredentialServiceError.underlying(error)
        }
    }
}
