import Foundation
import SwiftData
import Logging

// MARK: - StoreError

/// `SwiftDataStore` 向外暴露的归一化错误。原始 SwiftData 抛错走 `underlying`。
public enum StoreError: Error, LocalizedError, Sendable {
    /// 请求的 UUID 在库里找不到。
    case notFound(id: UUID)
    /// 无法创建 / 访问 store 路径（磁盘满 / 无权限 / 用户手动删了 Application Support 等）。
    case invalidPath(URL, underlying: String)
    /// 底层 SwiftData 抛错（`insert` / `save` / `fetch`）。
    case persistenceFailed(operation: String, underlying: String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let id):
            return "记录不存在：\(id.uuidString)"
        case .invalidPath(let url, let underlying):
            return "无法访问存储路径 \(url.path)：\(underlying)"
        case .persistenceFailed(let op, let underlying):
            return "\(op) 失败：\(underlying)"
        }
    }
}

// MARK: - SwiftDataStore

/// 隧道 / 主机 / 标签的持久化门面。
///
/// **设计要点**（对应 [DESIGN §4.1 分层图](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L170-L182) 与 [§5.2 存储位置](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L316-L319)）：
/// - 用 `actor` 隔离，所有写路径串行化；避免多个 `ConnectionSupervisor` 或 UI 并发保存时的竞态。
/// - 全部 API 为 `async` —— 与 T2.3+ 的 `ConnectionSupervisor(actor)` / SwiftUI Task 同构；
///   拒绝暴露内部 `ModelContext`（否则调用方可以绕过 actor 直接写，隔离就形同虚设）。
/// - `@Model` 实体在 [Sources/Domain/Models/](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/) 已定义；本类只做 CRUD 编排。
@available(macOS 14, *)
public actor SwiftDataStore {

    // MARK: - Storage location

    /// 默认 store 位置：`~/Library/Application Support/MyTunnel/store.sqlite`。
    public static func defaultStoreURL(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base.appendingPathComponent("MyTunnel", isDirectory: true)
        // 存在即视为成功；`.applicationSupportDirectory` 顶层的 create:true 只保证父目录，
        // MyTunnel 子目录仍需自己确保。
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("store.sqlite")
    }

    // MARK: - Internal state

    private let logger: Logger
    private let container: ModelContainer

    /// 后台 context —— 所有写操作在此进行，与 UI 的 `mainContext` 隔离。
    /// SwiftData 允许 actor 直接 own 一个 context；跨 actor 边界不会共享。
    private let context: ModelContext

    // MARK: - Init

    /// 使用**磁盘** store 初始化；未提供路径时走 [defaultStoreURL](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift)。
    public init(
        storeURL: URL? = nil,
        logger: Logger = Logger(label: "com.mytunnel.store")
    ) throws {
        self.logger = logger

        let url: URL
        do {
            url = try storeURL ?? Self.defaultStoreURL()
        } catch {
            throw StoreError.invalidPath(
                storeURL ?? URL(fileURLWithPath: "~/Library/Application Support/MyTunnel"),
                underlying: String(describing: error)
            )
        }

        let config = ModelConfiguration(url: url)
        do {
            self.container = try ModelContainer(
                for: TunnelSchema.makeSchema(),
                configurations: [config]
            )
        } catch {
            throw StoreError.persistenceFailed(
                operation: "openContainer(\(url.lastPathComponent))",
                underlying: String(describing: error)
            )
        }
        self.context = ModelContext(container)
        logger.info("SwiftDataStore opened at \(url.path)")
    }

    /// 内存模式；测试与预览用。**不落盘、不跨实例可见**。
    public static func inMemory(
        logger: Logger = Logger(label: "com.mytunnel.store.memory")
    ) throws -> SwiftDataStore {
        try SwiftDataStore(config: ModelConfiguration(isStoredInMemoryOnly: true), logger: logger)
    }

    private init(config: ModelConfiguration, logger: Logger) throws {
        self.logger = logger
        do {
            self.container = try ModelContainer(
                for: TunnelSchema.makeSchema(),
                configurations: [config]
            )
        } catch {
            throw StoreError.persistenceFailed(
                operation: "openContainer(inMemory)",
                underlying: String(describing: error)
            )
        }
        self.context = ModelContext(container)
    }

    // MARK: - CRUD · Tunnel

    /// 保存新 Tunnel（含其 `host` / `jumpChain` / `tags` 关联）。
    /// 关联实体若尚未被 `insert`，会由 SwiftData 级联挂入 context。
    @discardableResult
    public func createTunnel(_ tunnel: Tunnel) throws -> Tunnel {
        context.insert(tunnel)
        try saveOrThrow(op: "createTunnel(\(tunnel.name))")
        return tunnel
    }

    /// 按 UUID 查询单个 Tunnel。
    public func fetchTunnel(id: UUID) throws -> Tunnel {
        let predicate = #Predicate<Tunnel> { $0.id == id }
        var descriptor = FetchDescriptor<Tunnel>(predicate: predicate)
        descriptor.fetchLimit = 1
        let results = try fetchOrThrow(descriptor, op: "fetchTunnel(\(id))")
        guard let hit = results.first else { throw StoreError.notFound(id: id) }
        return hit
    }

    /// 列出所有 Tunnel；默认按 `updatedAt` 降序 —— 与 UI 侧"最近使用置顶"约定一致。
    public func fetchTunnels() throws -> [Tunnel] {
        let descriptor = FetchDescriptor<Tunnel>(
            sortBy: [SortDescriptor(\Tunnel.updatedAt, order: .reverse)]
        )
        return try fetchOrThrow(descriptor, op: "fetchTunnels()")
    }

    /// 更新 Tunnel：闭包内直接改属性（`@Model` 会自动追踪）。写入后同步刷 `updatedAt`。
    /// 闭包可返回一份 `Sendable` 值快照，让调用方不需从 store actor 内部
    /// 去 mutation 一个外层 captured var。
    @discardableResult
    public func updateTunnel<Result: Sendable>(
        id: UUID,
        mutate: (Tunnel) -> Result
    ) throws -> Result {
        let tunnel = try fetchTunnel(id: id)
        let result = mutate(tunnel)
        tunnel.updatedAt = .now
        try saveOrThrow(op: "updateTunnel(\(id))")
        return result
    }

    /// 删除单条 Tunnel。若 UUID 不存在则抛 `.notFound`（幂等语义留给上层决定）。
    public func deleteTunnel(id: UUID) throws {
        let tunnel = try fetchTunnel(id: id)
        context.delete(tunnel)
        try saveOrThrow(op: "deleteTunnel(\(id))")
    }

    /// 设置指定 Tunnel 的 ProxyJump 链（**顺序敏感**入口）。
    ///
    /// 直接改 `tunnel.jumpChain = [...]` 会**只**更新关系集合，把 [Tunnel.jumpChainOrderData](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift)
    /// 撂下，读回来顺序就会飘。本方法把两处更新合并在**一个事务**里，避免调用方漏一处。
    ///
    /// 关联 HostAlias 若尚未挂入 context，SwiftData 会级联挂入；调用方**无需**手动 `createHost`。
    /// 传入数组内出现的重复 UUID 会被去重（保留第一次出现的位置，见 [Tunnel.setJumpChain](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift)）。
    public func setJumpChain(tunnelID: UUID, hosts: [HostAlias]) throws {
        let tunnel = try fetchTunnel(id: tunnelID)
        tunnel.setJumpChain(hosts)
        try saveOrThrow(op: "setJumpChain(\(tunnelID), n=\(hosts.count))")
    }

    // MARK: - CRUD · HostAlias

    @discardableResult
    public func createHost(_ host: HostAlias) throws -> HostAlias {
        context.insert(host)
        try saveOrThrow(op: "createHost(\(host.hostname))")
        return host
    }

    public func fetchHosts() throws -> [HostAlias] {
        try fetchOrThrow(FetchDescriptor<HostAlias>(
            sortBy: [SortDescriptor(\HostAlias.hostname)]
        ), op: "fetchHosts()")
    }

    public func deleteHost(id: UUID) throws {
        let predicate = #Predicate<HostAlias> { $0.id == id }
        var descriptor = FetchDescriptor<HostAlias>(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let host = try fetchOrThrow(descriptor, op: "deleteHost.locate(\(id))").first else {
            throw StoreError.notFound(id: id)
        }
        context.delete(host)
        try saveOrThrow(op: "deleteHost(\(id))")
    }

    // MARK: - CRUD · Tag

    /// 幂等创建 Tag：同名视为同一个（`Tag.name` 已 `@Attribute(.unique)`）。
    @discardableResult
    public func upsertTag(name: String, color: String = "#8E8E93") throws -> Tag {
        let predicate = #Predicate<Tag> { $0.name == name }
        var descriptor = FetchDescriptor<Tag>(predicate: predicate)
        descriptor.fetchLimit = 1
        if let existing = try fetchOrThrow(descriptor, op: "upsertTag.locate(\(name))").first {
            existing.color = color
            try saveOrThrow(op: "upsertTag.update(\(name))")
            return existing
        }
        let tag = Tag(name: name, color: color)
        context.insert(tag)
        try saveOrThrow(op: "upsertTag.insert(\(name))")
        return tag
    }

    public func fetchTags() throws -> [Tag] {
        try fetchOrThrow(FetchDescriptor<Tag>(
            sortBy: [SortDescriptor(\Tag.name)]
        ), op: "fetchTags()")
    }

    public func deleteTag(id: UUID) throws {
        let predicate = #Predicate<Tag> { $0.id == id }
        var descriptor = FetchDescriptor<Tag>(predicate: predicate)
        descriptor.fetchLimit = 1
        guard let tag = try fetchOrThrow(descriptor, op: "deleteTag.locate(\(id))").first else {
            throw StoreError.notFound(id: id)
        }

        // SwiftData 1.0 can leave an already-loaded to-many relationship stale
        // after applying a nullify delete rule. Remove the association explicitly
        // so callers observing this context see the same state that is persisted.
        let tunnels = try fetchOrThrow(FetchDescriptor<Tunnel>(), op: "deleteTag.resolveTunnels(\(id))")
        for tunnel in tunnels where tunnel.tags.contains(where: { $0.id == id }) {
            tunnel.tags.removeAll { $0.id == id }
        }

        context.delete(tag)
        try saveOrThrow(op: "deleteTag(\(id))")
    }

    // MARK: - Aggregate helpers

    /// 汇总统计 —— 侧边栏 badge / 首屏空状态判断用。
    public func counts() throws -> (tunnels: Int, hosts: Int, tags: Int) {
        try (
            context.fetchCount(FetchDescriptor<Tunnel>()),
            context.fetchCount(FetchDescriptor<HostAlias>()),
            context.fetchCount(FetchDescriptor<Tag>())
        )
    }

    // MARK: - Internals

    private func saveOrThrow(op: String) throws {
        do {
            try context.save()
        } catch {
            logger.error("\(op) failed: \(error)")
            throw StoreError.persistenceFailed(operation: op, underlying: String(describing: error))
        }
    }

    private func fetchOrThrow<T>(_ descriptor: FetchDescriptor<T>, op: String) throws -> [T] {
        do {
            return try context.fetch(descriptor)
        } catch {
            logger.error("\(op) failed: \(error)")
            throw StoreError.persistenceFailed(operation: op, underlying: String(describing: error))
        }
    }
}
