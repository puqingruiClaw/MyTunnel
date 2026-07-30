import Foundation

// MARK: - TunnelKind

/// 隧道方向。与 [SSHForwardDirection](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift#L23-L27) 语义一致，
/// 但 `TunnelKind` 属于领域层（持久化 / UI 展示），后者属于引擎入参 —— 两层不共用，避免 SSH 引擎细节泄漏到存储。
public enum TunnelKind: String, Codable, Sendable, CaseIterable {
    case local
    case remote
    case dynamic
}

// MARK: - HostKeyPolicy

/// Host key 验证策略。语义参考 OpenSSH `StrictHostKeyChecking` 选项。
public enum HostKeyPolicy: String, Codable, Sendable, CaseIterable {
    /// 首次弹窗确认，之后严格 —— 对应 OpenSSH `ask`。
    case ask
    /// 严格：未在 known_hosts 内则拒绝 —— 对应 OpenSSH `yes`。
    case strict
    /// 首次自动接受并写入 —— 对应 OpenSSH `accept-new`。
    case acceptNew
}

// MARK: - AuthMethod

/// 认证方式。敏感字段（密码 / passphrase）**永不**直接存 SwiftData；
/// 只保留 Keychain 引用（`keychainRef`）与 identity file 路径。
public enum AuthMethod: Codable, Sendable, Equatable {
    case password
    case publicKey(passphraseInKeychain: Bool)
    case agent
    case keyboardInteractive
}

public extension AuthMethod {
    /// `true` iff `.publicKey(...)`。UI 与 backend 层做字段显隐时避免重复展开。
    var isPublicKey: Bool {
        if case .publicKey = self { return true }
        return false
    }
}

// MARK: - ForwardBinding

/// 单条端口转发规则（值类型 / Codable）。
///
/// 决策：不建独立 `@Model`，而以 `[ForwardBinding]` 编码为 JSON `Data`
/// 存在 `Tunnel.bindingsData` —— 三点理由：
/// 1. `ForwardBinding` 生命周期严格附属于 `Tunnel`，无独立查询需求；
/// 2. `[ForwardBinding]` 一次写一次读，走关系表反而多一次 join；
/// 3. 与 [DESIGN.md §5.1](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L286-L291) 里 `struct ForwardBinding: Codable` 的定义一致。
public struct ForwardBinding: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var listenHost: String
    /// 0 表示由 OS 分配随机端口。
    public var listenPort: Int
    /// 仅 `.local` / `.remote` 有意义；`.dynamic` 忽略此字段。
    public var targetHost: String
    public var targetPort: Int

    public init(
        id: UUID = UUID(),
        listenHost: String,
        listenPort: Int,
        targetHost: String = "",
        targetPort: Int = 0
    ) {
        self.id = id
        self.listenHost = listenHost
        self.listenPort = listenPort
        self.targetHost = targetHost
        self.targetPort = targetPort
    }
}

// MARK: - ForwardBinding codec

/// `[ForwardBinding]` 与 `Data` 之间的编解码 —— 与 `Tunnel.bindings` 计算属性共享。
///
/// 抽出来独立测试，避免把 `JSONEncoder/Decoder` 直接嵌到 `@Model` 里
/// （SwiftData 宏生成的代码对属性访问器有诸多约束，业务逻辑集中在这里更好维护）。
public enum ForwardBindingCodec {
    public static func encode(_ bindings: [ForwardBinding]) -> Data {
        // 稳定顺序 → 便于 diff 与 Git 友好导出；失败落到空数组，绝不 crash。
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(bindings)) ?? Data("[]".utf8)
    }

    public static func decode(_ data: Data) -> [ForwardBinding] {
        guard !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([ForwardBinding].self, from: data)) ?? []
    }
}
