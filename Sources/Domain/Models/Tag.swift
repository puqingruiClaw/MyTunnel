import Foundation
import SwiftData

// MARK: - Tag

/// 用户自定义标签，用于侧边栏分组（如 "prod" / "staging" / "database"）。
///
/// 与 [Tunnel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 是多对多关系；`nullify` 删除规则保证删 tag 不会牵连 tunnel。
@available(macOS 14, *)
@Model
public final class Tag {
    @Attribute(.unique) public var id: UUID
    @Attribute(.unique) public var name: String
    /// 十六进制颜色（`#RRGGBB` 或 `#RRGGBBAA`），UI 层再解析成 `Color`。
    public var color: String

    @Relationship(deleteRule: .nullify, inverse: \Tunnel.tags)
    public var tunnels: [Tunnel] = []

    public init(id: UUID = UUID(), name: String, color: String = "#8E8E93") {
        self.id = id
        self.name = name
        self.color = color
    }
}
