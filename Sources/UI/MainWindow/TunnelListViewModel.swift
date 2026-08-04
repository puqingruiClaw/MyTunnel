import Foundation
import Combine
import Logging
import MyTunnelDomain

// MARK: - TunnelListItem

/// [TunnelListView](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListView.swift) 使用的行模型。
///
/// **为什么不用 [Tunnel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 直接给 SwiftUI**：
/// - `Tunnel` 是 SwiftData `@Model`，实例绑定在 [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift) 的 `ModelContext` 里，
///   跨 actor 传递到 `@MainActor` 视图会踩到 context 隔离（Xcode 会有 Sendable 警告）；
/// - UI 只需要"展示 + 派发行为"的最小快照，不需要暴露完整领域模型；
/// - 保持 `Sendable + Equatable + Identifiable`，让 SwiftUI diff 与测试断言都直白。
public struct TunnelListItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let kind: TunnelKind
    /// 首个绑定的展示字符串，例如 `127.0.0.1:3307`；无绑定时给 `"—"`。
    public let listenSummary: String
    /// 首个绑定的目标展示，例如 `mysql.internal:3306`；`.dynamic` 或无绑定给 `"—"`。
    public let targetSummary: String
    /// 运行时状态，来自 [TunnelSnapshot](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift)。未注册时给 `.disconnected`。
    public let state: TunnelRuntimeState

    public init(
        id: UUID,
        name: String,
        kind: TunnelKind,
        listenSummary: String,
        targetSummary: String,
        state: TunnelRuntimeState
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.listenSummary = listenSummary
        self.targetSummary = targetSummary
        self.state = state
    }
}

// MARK: - TunnelGroupFilter

/// 侧边栏的分组筛选。对应 [DESIGN §6.2 UI 草图](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L379-L394) 里的分组入口。
public enum TunnelGroupFilter: String, CaseIterable, Sendable, Identifiable {
    case all
    case active
    case failed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "All"
        case .active: return "Active"
        case .failed: return "Failed"
        }
    }

    public var systemImage: String {
        switch self {
        case .all: return "tray.full"
        case .active: return "dot.radiowaves.left.and.right"
        case .failed: return "exclamationmark.triangle"
        }
    }
}

// MARK: - TunnelListBackend

/// [TunnelListViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift) 依赖的最小后端契约。
///
/// **为什么抽协议**：
/// - [TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) 有 `@available(macOS 14, *)` 与 actor 隔离，UI 层测试直接 mock actor 麻烦；
/// - 抽出 async 方法族，用 struct/actor 都能实现；[TunnelManagerBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift) 生产实现直接转发到 manager。
/// - 测试用 fake backend 即可覆盖 view model 行为。
public protocol TunnelListBackend: Sendable {
    /// 拉全部隧道条目（不含运行时状态）。
    func fetchTunnels() async throws -> [TunnelListItem]
    /// 拉聚合运行时快照。
    func snapshotAll() async -> TunnelsSnapshot
    /// 事件流。视图订阅后按需重刷。
    var events: AsyncStream<TunnelManagerEvent> { get }

    func start(tunnelID: UUID) async throws
    func stop(tunnelID: UUID) async
    func retryNow(tunnelID: UUID) async
    /// 与 store 同步（新增 / 移除隧道）。
    func reload() async throws
}

// MARK: - TunnelManagerBackend

/// 生产实现：把 [TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) + [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift) 打包成 UI 层可用的 backend。
///
/// **职责边界**：
/// - `fetchTunnels()` 走 store 拿"配置"（name / bindings / host）；
/// - `snapshotAll()` 走 manager 拿"运行时"（state）；
/// - 二者在 view model 里 zip 到 [TunnelListItem](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift)。这样 store 更新与 manager 更新独立触发都能正确刷新。
@available(macOS 14, *)
public struct TunnelManagerBackend: TunnelListBackend {
    private let manager: TunnelManager
    private let store: SwiftDataStore

    public init(manager: TunnelManager, store: SwiftDataStore) {
        self.manager = manager
        self.store = store
    }

    public var events: AsyncStream<TunnelManagerEvent> { manager.events }

    public func fetchTunnels() async throws -> [TunnelListItem] {
        let tunnels = try await store.fetchTunnels()
        return tunnels.map { t in
            let first = t.bindings.first
            let listen: String
            let target: String
            if let b = first {
                listen = "\(b.listenHost):\(b.listenPort)"
                switch t.kind {
                case .dynamic:
                    target = "—"
                case .local, .remote:
                    if b.targetHost.isEmpty && b.targetPort == 0 {
                        target = "—"
                    } else {
                        target = "\(b.targetHost):\(b.targetPort)"
                    }
                }
            } else {
                listen = "—"
                target = "—"
            }
            return TunnelListItem(
                id: t.id,
                name: t.name,
                kind: t.kind,
                listenSummary: listen,
                targetSummary: target,
                state: .disconnected
            )
        }
    }

    public func snapshotAll() async -> TunnelsSnapshot {
        await manager.snapshotAll()
    }

    public func start(tunnelID: UUID) async throws {
        try await manager.start(tunnelID: tunnelID)
    }

    public func stop(tunnelID: UUID) async {
        await manager.stop(tunnelID: tunnelID)
    }

    public func retryNow(tunnelID: UUID) async {
        await manager.retryNow(tunnelID: tunnelID)
    }

    public func reload() async throws {
        try await manager.reload()
    }
}

// MARK: - TunnelListViewModel

/// 主窗口的 ObservableObject 桥梁。
///
/// **职责**：
/// 1. 启动时拉一次 store 列表 + manager 快照，合并成 [items](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift)；
/// 2. 长期订阅 `manager.events`，对每个事件重新拉一次快照并刷新（简单可靠，避免自维护状态）；
/// 3. 暴露 `start / stop / retryNow` 供 UI 按钮调用；
/// 4. 派生 `filteredItems`（受 `searchText` + `groupFilter` 影响），供视图渲染。
///
/// **为什么用 ObservableObject 而不是 @Observable**：项目最低 macOS 14，`@Observable` 与
/// `@Published` 二选一；`ObservableObject` 与 `@EnvironmentObject` 组合在 SwiftUI 里更成熟，
/// 且与现有 [AppState](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/AppState.swift) 保持一致。
@MainActor
public final class TunnelListViewModel: ObservableObject {

    // MARK: Published

    @Published public private(set) var items: [TunnelListItem] = []
    @Published public var selection: UUID?
    @Published public var searchText: String = ""
    @Published public var groupFilter: TunnelGroupFilter = .all
    @Published public private(set) var lastError: String?
    /// **T3.3**：结构化错误流。UI 层 view 可以 `onReceive` 或 `.task` 订阅后转投 [ToastCenter](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/Common/ToastCenter.swift)。
    /// 每次赋值都会触发一次通知；view 层拿到后应立即清除（置 `nil`）。
    @Published public var lastToastError: TunnelError?

    // MARK: Deps

    private let backend: TunnelListBackend
    private let logger: Logger

    // MARK: Runtime

    private var eventTask: Task<Void, Never>?

    // MARK: - Init

    public init(
        backend: TunnelListBackend,
        logger: Logger = Logger(label: "com.mytunnel.ui.list")
    ) {
        self.backend = backend
        self.logger = logger
    }

    deinit {
        eventTask?.cancel()
    }

    // MARK: - Derived

    /// 供列表渲染的过滤后条目：先按 `groupFilter` 过滤运行态，再按 `searchText` 大小写不敏感匹配 `name`。
    public var filteredItems: [TunnelListItem] {
        let byGroup = items.filter { matchesGroup($0.state, filter: groupFilter) }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return byGroup }
        return byGroup.filter { $0.name.lowercased().contains(q) }
    }

    /// 侧边栏徽章：各组的数量。
    public var groupCounts: [TunnelGroupFilter: Int] {
        var out: [TunnelGroupFilter: Int] = [.all: items.count, .active: 0, .failed: 0]
        for it in items {
            if it.state.isActive { out[.active, default: 0] += 1 }
            if case .failed = it.state { out[.failed, default: 0] += 1 }
        }
        return out
    }

    // MARK: - Lifecycle

    /// 视图 `.task` 里调用。启动时：`订阅 events → reload → refresh → 每个事件重刷 items`。
    /// 必须先订阅：manager 不回放历史事件，先拉快照会在“最后一次 refresh”与
    /// “订阅真正注册”之间留出一个永久丢失状态变更的窗口。
    public func bootstrap() async {
        // 幂等：多次 bootstrap 只保留一条订阅
        eventTask?.cancel()
        let stream = backend.events
        eventTask = Task { [weak self] in
            for await ev in stream {
                guard let self else { return }
                // 每个事件都触发一次全量快照重取；实现简单、语义正确、
                // 对 T2.8 规模（≤ 数十条隧道）性能足够。
                await self.refresh()
                // T3.3：把终态失败事件冒到 toast —— 让用户在列表任意角落都能看到诊断。
                await self.forwardIfFailureToast(ev)
            }
        }
        await reloadFromStore()
        await refresh()
    }

    /// 把 [TunnelManagerEvent](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift#L54-L61) 里的**面向用户重要**的错误抽出来：
    /// - `.gaveUp` = 已放弃重连 —— 一定要冒；
    /// - `.stateChanged(_, .failed)` = 首次进入终态失败 —— 同样一定要冒。
    private func forwardIfFailureToast(_ event: TunnelManagerEvent) async {
        guard case .tunnelEvent(_, let inner) = event else { return }
        switch inner {
        case .gaveUp(let lastError, _):
            self.lastToastError = TunnelError.from(lastError)
        case .stateChanged(_, .failed(let e, _)):
            self.lastToastError = TunnelError.from(e)
        default:
            break
        }
    }

    /// 从 store 重新拉全部隧道（不影响运行态）。
    public func reloadFromStore() async {
        do {
            try await backend.reload()
            let fresh = try await backend.fetchTunnels()
            // 保留原有 state（如果 id 未变），减少 UI 闪烁
            var stateByID: [UUID: TunnelRuntimeState] = [:]
            for it in items { stateByID[it.id] = it.state }
            self.items = fresh.map { item in
                if let keep = stateByID[item.id] {
                    return TunnelListItem(
                        id: item.id,
                        name: item.name,
                        kind: item.kind,
                        listenSummary: item.listenSummary,
                        targetSummary: item.targetSummary,
                        state: keep
                    )
                }
                return item
            }
            // 清掉选中但已删除的
            if let sel = selection, !self.items.contains(where: { $0.id == sel }) {
                self.selection = nil
            }
            self.lastError = nil
        } catch {
            self.lastError = "reload store 失败：\(error)"
            logger.error("reloadFromStore: \(error)")
        }
    }

    /// 拉聚合快照，把 state 覆盖到 items 里。
    public func refresh() async {
        let snap = await backend.snapshotAll()
        var byID: [UUID: TunnelRuntimeState] = [:]
        byID.reserveCapacity(snap.snapshots.count)
        for s in snap.snapshots { byID[s.tunnelID] = s.state }
        self.items = items.map { item in
            let newState = byID[item.id] ?? .disconnected
            guard newState != item.state else { return item }
            return TunnelListItem(
                id: item.id,
                name: item.name,
                kind: item.kind,
                listenSummary: item.listenSummary,
                targetSummary: item.targetSummary,
                state: newState
            )
        }
    }

    // MARK: - Actions

    public func start(tunnelID: UUID) {
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.backend.start(tunnelID: tunnelID)
            } catch {
                self.logger.error("start(\(tunnelID)): \(error)")
                self.lastError = "启动失败：\(error.localizedDescription)"
                self.lastToastError = TunnelError.fromAny(error)
            }
            await self.refresh()
        }
    }

    public func stop(tunnelID: UUID) {
        Task { [weak self] in
            guard let self else { return }
            await self.backend.stop(tunnelID: tunnelID)
            await self.refresh()
        }
    }

    public func retryNow(tunnelID: UUID) {
        Task { [weak self] in
            guard let self else { return }
            await self.backend.retryNow(tunnelID: tunnelID)
            await self.refresh()
        }
    }

    /// 切换：若 state 是活动/失败则 stop，否则 start。UI "电源按钮" 语义。
    public func toggle(tunnelID: UUID) {
        guard let item = items.first(where: { $0.id == tunnelID }) else { return }
        switch item.state {
        case .connecting, .connected, .reconnecting:
            stop(tunnelID: tunnelID)
        case .disconnected:
            start(tunnelID: tunnelID)
        case .failed:
            retryNow(tunnelID: tunnelID)
        }
    }

    // MARK: - Helpers

    private func matchesGroup(_ state: TunnelRuntimeState, filter: TunnelGroupFilter) -> Bool {
        switch filter {
        case .all:
            return true
        case .active:
            return state.isActive
        case .failed:
            if case .failed = state { return true }
            return false
        }
    }
}
