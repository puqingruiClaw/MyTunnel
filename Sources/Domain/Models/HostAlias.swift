import Foundation
import SwiftData

// MARK: - HostAlias

/// SSH 目标主机（可能来自 `~/.ssh/config` 的 `Host` 别名，也可能是手工新建）。
///
/// 与 [Tunnel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 的关系：
/// - `Tunnel.host` **一对多** 反向 —— 一个 `HostAlias` 可被多个隧道复用（例如同一台跳板机上开 3 个 forwarding）。
/// - `Tunnel.jumpChain` **多对多有序** —— ProxyJump 链，元素顺序敏感。
///
/// 删除规则：`Tunnel` 被删时不主动清 `HostAlias`（多个隧道可能仍在引用）；
/// 反过来删 `HostAlias` 前必须先清干净关联 Tunnel（业务层保证，SwiftData 层不做级联）。
@available(macOS 14, *)
@Model
public final class HostAlias {
    @Attribute(.unique) public var id: UUID

    /// 来自 `~/.ssh/config` 的 `Host` 别名；手工创建时为 `nil`。
    public var alias: String?

    public var hostname: String
    public var port: Int
    public var user: String

    /// 认证方式（值类型，SwiftData 用 Codable 自动持久化）。
    public var auth: AuthMethod

    /// Keychain item name —— 敏感数据（密码 / passphrase）真身在 Keychain。
    public var keychainRef: String?

    /// 私钥文件路径（`~/.ssh/id_ed25519` 等），走 security-scoped bookmark 序列化前先落 URL。
    public var identityFile: URL?

    public var strictHostKeyChecking: HostKeyPolicy

    /// 反向关系：所有以本 HostAlias 为 SSH 目标的 Tunnel。
    @Relationship(deleteRule: .nullify, inverse: \Tunnel.host)
    public var tunnelsUsingAsHost: [Tunnel] = []

    /// 反向关系：所有以本 HostAlias 作为 ProxyJump 跳板的 Tunnel。
    @Relationship(deleteRule: .nullify, inverse: \Tunnel.jumpChain)
    public var tunnelsUsingAsJump: [Tunnel] = []

    public init(
        id: UUID = UUID(),
        alias: String? = nil,
        hostname: String,
        port: Int = 22,
        user: String,
        auth: AuthMethod = .agent,
        keychainRef: String? = nil,
        identityFile: URL? = nil,
        strictHostKeyChecking: HostKeyPolicy = .ask
    ) {
        self.id = id
        self.alias = alias
        self.hostname = hostname
        self.port = port
        self.user = user
        self.auth = auth
        self.keychainRef = keychainRef
        self.identityFile = identityFile
        self.strictHostKeyChecking = strictHostKeyChecking
    }
}
