import Foundation
import SwiftData

// MARK: - TunnelSchema

/// 聚合本模块下所有 `@Model` 实体，供 T2.2 `SwiftDataStore` 与测试双端一致引用。
///
/// **实体清单**（每加一个新 `@Model` 都必须回来更新 [models](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/TunnelSchema.swift) 数组，否则 `ModelContainer` 建表时会漏表）：
/// - [Tunnel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift)
/// - [HostAlias](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/HostAlias.swift)
/// - [Tag](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tag.swift)
///
/// **版本策略**：本地存储层遵循 [DESIGN.md §5.1](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L254-L314) 与 §5.3 导出 JSON 里的 `"version": 1`。
/// 未来 schema 迁移时用 SwiftData `VersionedSchema` + `SchemaMigrationPlan` 落地，MVP 阶段先只留常量 [currentVersion](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/TunnelSchema.swift)。
@available(macOS 14, *)
public enum TunnelSchema {
    public static let currentVersion: Schema.Version = .init(1, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [Tunnel.self, HostAlias.self, Tag.self]
    }

    /// 构造统一的 `Schema` 实例；T2.2 与测试的 `ModelContainer(for:configurations:)` 都走这里。
    public static func makeSchema() -> Schema {
        Schema(models, version: currentVersion)
    }
}
