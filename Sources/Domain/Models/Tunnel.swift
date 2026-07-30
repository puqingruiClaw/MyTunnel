import Foundation
import SwiftData

// MARK: - Tunnel

/// 一条完整的端口转发配置。
///
/// 字段与 [DESIGN.md §5.1](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L256-L271) 严格对应；下列几项与 §5.1 的 struct/字段是**存储技巧上的等价映射**：
/// - `bindings: [ForwardBinding]` 用 `bindingsData: Data` + `bindings` 计算属性对外暴露 —— 见 [ForwardBindingCodec](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/TunnelValueTypes.swift)。
/// - `host: HostAlias` / `jumpChain: [HostAlias]` / `tags: [Tag]` 走 `@Relationship`，反向定义在 [HostAlias](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/HostAlias.swift) / [Tag](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tag.swift)。
/// - `kind` 存原始 `String`（`TunnelKind.rawValue`）—— SwiftData 对 `RawRepresentable` 支持不完美，用字符串更稳。
@available(macOS 14, *)
@Model
public final class Tunnel {
    @Attribute(.unique) public var id: UUID
    public var name: String

    /// 存原始字符串；对外暴露 [kind](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 计算属性。
    public var kindRaw: String

    /// SSH 目标主机。**必须**指向一个 HostAlias（业务层校验；SwiftData 允许 nil，但语义上 nil = 未配完成的草稿）。
    @Relationship(deleteRule: .nullify)
    public var host: HostAlias?

    /// ProxyJump 链 —— 语义上"顺序敏感"（第 0 项是第一跳），但 SwiftData 的 `to-many`
    /// 关系底层是**集合**：即便同一 context 内 insert + save 也不保证读回来的数组顺序与写入一致。
    ///
    /// ⚠️ 已知局限（T2.1 遗留 → 待 T2.3 状态机集成时解决）：
    /// - 当前实现只保证"元素集合正确"，不保证顺序稳定；
    /// - 修复方案（二选一，留给 T2.3 决策）：
    ///   1) 引入独立 `TunnelJumpStep(order: Int, host: HostAlias)` 中间实体，按 `order` 排序；
    ///   2) 增加 `jumpChainOrderData: Data`（存有序 UUID 列表），持久化时以此为准，
    ///      读取时按 UUID 从 `jumpChain` 里排序（用 O(n) map 查表）。
    /// - 依赖顺序的调用方（如 [SystemSSHEngine.buildArguments](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SystemSSHEngine.swift) 未来接入 ProxyJump 时）
    ///   **必须**先经过上述修复；否则会随机把 `gw1 -> gw2 -> gw3` 写成 `gw1 -> gw3 -> gw2`。
    @Relationship(deleteRule: .nullify)
    public var jumpChain: [HostAlias] = []

    /// 端口转发规则的序列化载荷。**不要**直接读写，用 [bindings](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 计算属性。
    @Attribute(.externalStorage) public var bindingsData: Data

    @Relationship(deleteRule: .nullify)
    public var tags: [Tag] = []

    public var autoStart: Bool
    public var autoReconnect: Bool
    /// 0 表示无限重试。
    public var maxRetries: Int

    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        kind: TunnelKind,
        host: HostAlias? = nil,
        jumpChain: [HostAlias] = [],
        bindings: [ForwardBinding] = [],
        tags: [Tag] = [],
        autoStart: Bool = false,
        autoReconnect: Bool = true,
        maxRetries: Int = 0,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.kindRaw = kind.rawValue
        self.host = host
        self.jumpChain = jumpChain
        self.bindingsData = ForwardBindingCodec.encode(bindings)
        self.tags = tags
        self.autoStart = autoStart
        self.autoReconnect = autoReconnect
        self.maxRetries = maxRetries
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - Typed accessors

@available(macOS 14, *)
public extension Tunnel {
    /// 强类型化的 `kind`。若历史数据里 `kindRaw` 被外部污染（脏数据 / 手工改 DB），回落 `.local`。
    var kind: TunnelKind {
        get { TunnelKind(rawValue: kindRaw) ?? .local }
        set {
            kindRaw = newValue.rawValue
            updatedAt = .now
        }
    }

    /// 端口转发规则的强类型视图。写入时同步刷 `updatedAt`。
    var bindings: [ForwardBinding] {
        get { ForwardBindingCodec.decode(bindingsData) }
        set {
            bindingsData = ForwardBindingCodec.encode(newValue)
            updatedAt = .now
        }
    }
}
