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

    /// ProxyJump 链的**底层集合**（顺序不可信，见下方 `orderedJumpChain`）。
    ///
    /// **为什么需要它**：SwiftData 的 `@Relationship` 反向（[HostAlias.tunnelsUsingAsJump](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/HostAlias.swift#L41-L43)）
    /// 与 `.nullify` 删除规则**只**能建在 `to-many` 关系上；这个字段就是那个关系。
    ///
    /// **为什么不能直接读**：SwiftData `to-many` 底层是集合，`insert + save` 后回读顺序与写入不保证一致。
    /// T2.3（本任务）通过 [jumpChainOrderData](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) + [orderedJumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 计算属性
    /// 补齐顺序稳定性；调用方**必须**走 [orderedJumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 读、[setJumpChain(_:)](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 写。
    @Relationship(deleteRule: .nullify)
    public var jumpChain: [HostAlias] = []

    /// ProxyJump 链的**有序 UUID 列表**（JSON 数组）。与 [jumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 配对：
    /// 前者定顺序，后者提供 UUID→HostAlias 的映射（一次 O(n) 建 map）。
    ///
    /// **不要**直接读写；用 [orderedJumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) / [setJumpChain(_:)](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 计算属性。
    @Attribute(.externalStorage) public var jumpChainOrderData: Data = Data("[]".utf8)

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
        // 与 [orderedJumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 契约：init 时按传入数组顺序落盘一份 UUID 列表；
        // 后续如需变更必须走 [setJumpChain(_:)](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift)。
        self.jumpChainOrderData = JumpChainOrderCodec.encode(jumpChain.map(\.id))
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

    /// ProxyJump 链的**规范有序视图** —— 全项目**唯一**允许被消费顺序的入口。
    ///
    /// 语义（读侧宽容策略，锁定"永不 crash / 尽量把用户能看到的东西还给用户"）：
    /// 1. 以 [jumpChainOrderData](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 里的 UUID 顺序为准，用 [jumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 建 O(n) map 查表；
    /// 2. **悬空 UUID**（order 里有但 jumpChain 里没有 —— 比如 HostAlias 被独立删除、`.nullify` 触发反向清理）：**直接丢弃**；
    /// 3. **孤立元素**（jumpChain 里有但 order 里没有 —— 老数据 / 外部脏写 / init 前 setJumpChain 未走过）：**追加到尾部**（按底层集合出现顺序）；
    /// 4. 若 [jumpChainOrderData](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 完全损坏，回落到 [jumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 原样返回（不 crash，与 [ForwardBindingCodec](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/TunnelValueTypes.swift) 同款降级策略）。
    var orderedJumpChain: [HostAlias] {
        let members = jumpChain
        let order = JumpChainOrderCodec.decode(jumpChainOrderData)
        // 损坏或空 order：直接原样返回底层集合
        guard !order.isEmpty else { return members }

        // O(n) map: UUID → HostAlias
        var byID: [UUID: HostAlias] = Dictionary(minimumCapacity: members.count)
        for h in members { byID[h.id] = h }

        var ordered: [HostAlias] = []
        ordered.reserveCapacity(members.count)
        var consumed: Set<UUID> = []
        // 步骤 1+2：按 order 遍历，丢弃悬空 UUID
        for id in order {
            if let hit = byID[id] {
                ordered.append(hit)
                consumed.insert(id)
            }
        }
        // 步骤 3：追加"没被 order 覆盖的"孤立成员到尾部
        for h in members where !consumed.contains(h.id) {
            ordered.append(h)
        }
        return ordered
    }

    /// ProxyJump 链的**唯一写入口** —— 保证 [jumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 与 [jumpChainOrderData](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 一致。
    ///
    /// 调用方**必须**用此方法而不是直接赋值 `tunnel.jumpChain = [...]`，否则顺序信息会缺失。
    /// 传入数组内出现的重复 UUID 会被去重（保留第一次出现的位置）。
    /// 写入后自动刷 `updatedAt`。
    func setJumpChain(_ hosts: [HostAlias]) {
        // 去重（保留首次出现）—— 顺序敏感 struct 不允许同一跳板出现两次
        var seen: Set<UUID> = []
        var deduped: [HostAlias] = []
        deduped.reserveCapacity(hosts.count)
        for h in hosts where seen.insert(h.id).inserted {
            deduped.append(h)
        }
        self.jumpChain = deduped
        self.jumpChainOrderData = JumpChainOrderCodec.encode(deduped.map(\.id))
        self.updatedAt = .now
    }
}

// MARK: - JumpChainOrderCodec

/// [Tunnel.jumpChainOrderData](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 的 JSON 编解码器。
///
/// 与 [ForwardBindingCodec](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/TunnelValueTypes.swift) 同款：
/// - 空数组编码为 `"[]"`（便于 diff/导出）；
/// - 解码失败一律降级为空数组，**绝不 crash**（DB 里的 blob 可能被外部污染）。
public enum JumpChainOrderCodec {
    public static func encode(_ ids: [UUID]) -> Data {
        (try? JSONEncoder().encode(ids)) ?? Data("[]".utf8)
    }

    public static func decode(_ data: Data) -> [UUID] {
        guard !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([UUID].self, from: data)) ?? []
    }
}
