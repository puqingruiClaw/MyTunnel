import Foundation
import Logging
import MyTunnelSSH
// 只精确导入 OSAllocatedUnfairLock，避免 os.Logger 与 swift-log 的 Logging.Logger 撞名。
import struct os.OSAllocatedUnfairLock

// MARK: - TunnelSnapshot / TunnelsSnapshot

/// 单条隧道对 UI 层的**只读快照**。
///
/// 为什么把 `ConnectionSupervisor` 的 `state` 快照单独建模：
/// - UI 层订阅到状态变化后拉全量快照做一次全部刷新（比按事件增量维护 state 更少 bug）；
/// - `Sendable + Equatable` 便于跨 actor 传递到 `@MainActor` view model 并做 diff。
public struct TunnelSnapshot: Sendable, Equatable {
    public let tunnelID: UUID
    public let state: TunnelRuntimeState

    public init(tunnelID: UUID, state: TunnelRuntimeState) {
        self.tunnelID = tunnelID
        self.state = state
    }
}

/// 全部隧道的运行时聚合视图。UI 侧边栏 "活动数量 / 失败数量" 徽章直接读取。
public struct TunnelsSnapshot: Sendable, Equatable {
    public let snapshots: [TunnelSnapshot]
    public let generatedAt: Date

    public init(snapshots: [TunnelSnapshot], generatedAt: Date = .now) {
        self.snapshots = snapshots
        self.generatedAt = generatedAt
    }

    /// 便捷派生：处于活动态（`.connecting / .connected / .reconnecting`）的隧道数。
    public var activeCount: Int {
        snapshots.reduce(0) { $0 + ($1.state.isActive ? 1 : 0) }
    }

    /// 便捷派生：处于 `.failed` 终态的隧道数。
    public var failedCount: Int {
        snapshots.reduce(0) { acc, s in
            if case .failed = s.state { return acc + 1 }
            return acc
        }
    }
}

// MARK: - TunnelManagerEvent

/// [TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) 对外广播的全局事件。
///
/// 为什么在 `SupervisorEvent` 外再套一层：
/// - `SupervisorEvent` 只对单条 supervisor 有意义；UI 层订阅 manager 时**必须**知道
///   事件属于哪条 tunnel（否则要维护 N 个订阅）。
/// - 增加 `.tunnelRegistered / .tunnelRemoved` 让 UI 感知 CRUD（reload 后新增或减少的隧道）。
public enum TunnelManagerEvent: Sendable, Equatable {
    /// 某条隧道内部发生了事件（透传 supervisor 事件 + 附加 tunnelID）。
    case tunnelEvent(tunnelID: UUID, event: SupervisorEvent)
    /// `reload()` / 显式 `register` 新增了一条隧道到 manager。
    case tunnelRegistered(tunnelID: UUID)
    /// `reload()` 检测到某条隧道已从 store 删除；manager 停止并释放对应 supervisor。
    case tunnelRemoved(tunnelID: UUID)
}

// MARK: - TunnelManagerError

/// [TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) 的归一化错误。
public enum TunnelManagerError: Error, LocalizedError, Sendable {
    /// 请求的 tunnelID 未在 manager 中注册（也不在 store 里）。
    case tunnelNotFound(UUID)
    /// 底层持久化错误透传。
    case storeUnavailable(underlying: String)

    public var errorDescription: String? {
        switch self {
        case .tunnelNotFound(let id):
            return "TunnelManager 找不到 tunnel(\(id.uuidString))"
        case .storeUnavailable(let u):
            return "TunnelManager 无法访问底层 store：\(u)"
        }
    }
}

// MARK: - TunnelManager

/// 全局隧道生命周期总控。
///
/// **职责**（对应 [DESIGN §4.3 关键组件职责](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L222-L227)）：
/// 1. 持有所有 [ConnectionSupervisor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/ConnectionSupervisor.swift) 实例，做懒创建；
/// 2. 提供 `start / stop / retryNow / stopAll` 批量与单条并存的 API；
/// 3. 聚合每条隧道的 `TunnelRuntimeState` 为 [TunnelsSnapshot](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) 供 UI 单点订阅；
/// 4. 把每条 supervisor 的事件流合并为一个全局 [TunnelManagerEvent](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) 流。
///
/// **不做的事**：
/// - CRUD 隧道（走 [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift)）；
/// - 加载凭证或做 UI 交互（走 [CredentialService](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift)）；
/// - SSH 网络行为（走 [SSHEngine](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift)）；
///
/// **为什么是 actor**：
/// - `supervisors: [UUID: ConnectionSupervisor]` 是可变字典 —— 多个 UI 并发点击"启动 A / 停止 B"
///   或 `reload()` 与 `start(id)` 交错时，只有 actor 边界能保证一致性；
/// - 每个 supervisor 的 forwarder Task 只能在 actor 上下文里注册/取消，避免生命周期泄漏。
@available(macOS 14, *)
public actor TunnelManager {

    // MARK: Public read-only view

    /// 全局事件流。UI 层订阅一次即可拿到所有隧道的所有事件。
    ///
    /// **兼容旧调用点**：老代码把它当作单一 AsyncStream 消费；实际背后走 [subscribe()](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift)
    /// 拿到一条独立流。**新代码请改用 `subscribe()`**，多消费者场景（view model + TunnelNotifier）
    /// 才不会互抢事件。
    public nonisolated var events: AsyncStream<TunnelManagerEvent> {
        makeSubscription()
    }

    /// **T5.3 引入**：显式拿一条独立的事件订阅流。
    ///
    /// **为什么需要**：v1.0 起会出现多个消费者（UI view model / TunnelNotifier / 日志收集器等），
    /// 单一 AsyncStream 会被首个 for-await 抢占，后来者拿到空流。与 [NetworkMonitor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Network/NetworkMonitor.swift)
    /// 的 fan-out 修复思路一致：内部维护 `[UUID: Continuation]`，`yield` 时逐个推。
    /// - 订阅生命周期由 AsyncStream 的 `onTermination` 管理（消费者停止 for-await → 自动清理）。
    /// - 不回放历史事件：调用方拿到订阅后错过的事件不会补发（v1.0 的隧道量下够用）。
    public nonisolated func subscribe() -> AsyncStream<TunnelManagerEvent> {
        makeSubscription()
    }

    private nonisolated func makeSubscription() -> AsyncStream<TunnelManagerEvent> {
        let id = UUID()
        var pendingCont: AsyncStream<TunnelManagerEvent>.Continuation!
        let stream = AsyncStream<TunnelManagerEvent>(bufferingPolicy: .unbounded) { cont in
            pendingCont = cont
        }
        let cont = pendingCont!
        cont.onTermination = { [weak self] _ in
            guard let self else { return }
            _ = self.subscribersLock.withLock { $0.removeValue(forKey: id) }
        }
        // **Review #2 修复**：早期实现只用 `Task { await registerSubscriber }` 异步落表，
        // `makeSubscription` 返回后到注册真正生效之间的事件会全部丢失（例如刚 subscribe
        // 完就 `start(id)` —— tunnelRegistered / connecting 都可能漏发）。
        //
        // 修复思路：把 subscribers 表挪到 nonisolated 的 `OSAllocatedUnfairLock` 里，
        // `makeSubscription` **同步注册**后再返回 stream；`emit()` 同样通过锁读取快照后
        // yield —— 与 [NetworkMonitor.FakeNetworkMonitor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Network/NetworkMonitor.swift)
        // 的 fan-out 模式一致。锁仅保护表本身；`yield` 不放锁内避免在消费者慢时阻塞 emit。
        subscribersLock.withLock { $0[id] = cont }
        return stream
    }

    // MARK: Dependencies

    private let store: SwiftDataStore
    private let credentialService: CredentialService
    private let engineFactory: SSHEngineFactory
    private let policyFactory: @Sendable () -> ReconnectPolicy
    private let hostKeyPolicy: SSHHostKeyPolicy
    private let logger: Logger

    /// **T4.1** 可选注入的网络监控。传入后 [attachNetworkMonitor()](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift)
    /// 会启动订阅循环，把可达性变化广播给**所有** supervisor。
    private var networkMonitor: NetworkMonitoring?
    private var networkTask: Task<Void, Never>?

    // MARK: Event stream

    /// fan-out 订阅表。key 是订阅者 UUID，value 是它独享的 continuation。
    ///
    /// **为什么用 nonisolated 锁而不是 actor 隔离状态**（Review #2）：
    /// - `subscribe()` 是 `nonisolated` 且**同步**返回 stream 的工厂方法；如果 subscribers
    ///   放在 actor 里，就只能 `Task { await register }` 异步落表，返回 stream 之后到落表
    ///   完成之间的事件会全部丢失。
    /// - 使用 `OSAllocatedUnfairLock` 后 `subscribe` 里可以**同步注册**，与 emit 侧的读锁
    ///   构成一致的临界区，不会漏事件。锁内只操作字典本身；`yield` 拿到快照后放到锁外
    ///   做，避免消费者慢时阻塞其他订阅者。
    private nonisolated let subscribersLock = OSAllocatedUnfairLock<[UUID: AsyncStream<TunnelManagerEvent>.Continuation]>(initialState: [:])

    // MARK: Runtime state

    /// 已注册的 supervisor 索引。
    ///
    /// **懒创建**：`start(id)` 首次调用时若 id 不在字典里，会先从 store 加载并创建 supervisor。
    /// `reload()` 会做一次全量对齐（追加新隧道 / 移除已删除隧道 / 保留已存在的活跃 supervisor）。
    private var supervisors: [UUID: ConnectionSupervisor] = [:]

    /// 每个 supervisor 对应一个事件转发 Task —— 把 SupervisorEvent 桥到 TunnelManagerEvent。
    /// key 与 `supervisors` 一致；`stop(id)` / `reload()` 删除 supervisor 时同步 cancel。
    private var forwarders: [UUID: Task<Void, Never>] = [:]

    // MARK: - Init

    public init(
        store: SwiftDataStore,
        credentialService: CredentialService,
        engineFactory: @escaping SSHEngineFactory,
        policyFactory: @escaping @Sendable () -> ReconnectPolicy = { ExponentialBackoffPolicy() },
        hostKeyPolicy: SSHHostKeyPolicy = .allowAny,
        logger: Logger = Logger(label: "com.mytunnel.manager")
    ) {
        self.store = store
        self.credentialService = credentialService
        self.engineFactory = engineFactory
        self.policyFactory = policyFactory
        self.hostKeyPolicy = hostKeyPolicy
        self.logger = logger
    }

    deinit {
        // 只做同步能做的：cancel 所有转发任务并 finish 每个订阅流。
        // supervisor.stop() 是 async 的，无法在 deinit 中调用；调用方必须显式 stopAll()。
        for task in forwarders.values { task.cancel() }
        networkTask?.cancel()
        // subscribers 表由 nonisolated 锁保护 —— deinit 里直接快照 finish。
        let conts = subscribersLock.withLock { table -> [AsyncStream<TunnelManagerEvent>.Continuation] in
            let values = Array(table.values)
            table.removeAll()
            return values
        }
        for cont in conts { cont.finish() }
    }

    // MARK: - Public API · CRUD alignment

    /// 从 store 读取全部 tunnel，与 manager 当前索引对齐：
    /// - 新增 tunnel 会**注册**（不会自动 start）；
    /// - 已删除 tunnel 会**移除**（先 stop 再从字典删除）。
    ///
    /// 已存在的 supervisor **不会**被替换 —— 保留其状态与运行中的连接。
    public func reload() async throws {
        let tunnels: [Tunnel]
        do {
            tunnels = try await store.fetchTunnels()
        } catch {
            throw TunnelManagerError.storeUnavailable(underlying: String(describing: error))
        }

        let latest = Set(tunnels.map(\.id))
        let existing = Set(supervisors.keys)

        // 新增
        for id in latest.subtracting(existing) {
            registerSupervisor(for: id)
            emit(.tunnelRegistered(tunnelID: id))
        }
        // 移除（先 stop 再 forget）
        for id in existing.subtracting(latest) {
            await stopSupervisorAndForget(id: id)
            emit(.tunnelRemoved(tunnelID: id))
        }
    }

    /// 显式注册一条 tunnel（用于测试或热添加）。已存在则 no-op。
    /// **不**校验 store 是否有对应记录 —— 让调用方决定 lazy vs eager。
    public func register(tunnelID: UUID) {
        guard supervisors[tunnelID] == nil else { return }
        registerSupervisor(for: tunnelID)
        emit(.tunnelRegistered(tunnelID: tunnelID))
    }

    // MARK: - Public API · Lifecycle

    /// 启动指定隧道（懒创建 supervisor）。
    ///
    /// **幂等**：已在 `.connecting / .connected` 直接沿用（supervisor.start 自己就是幂等的）。
    public func start(tunnelID: UUID) async throws {
        let sup = try await ensureSupervisor(for: tunnelID)
        await sup.start()
    }

    /// 停止指定隧道（保留 supervisor 实例以复用其事件订阅）。
    ///
    /// **幂等**：已停止直接返回。**不**从字典删除，方便 UI 一直能读到 `.disconnected`。
    public func stop(tunnelID: UUID) async {
        guard let sup = supervisors[tunnelID] else { return }
        await sup.stop()
    }

    /// 从 `.failed / .reconnecting` 主动触发一次重连。
    public func retryNow(tunnelID: UUID) async {
        guard let sup = supervisors[tunnelID] else { return }
        await sup.retryNow()
    }

    /// 批量停止所有 supervisor（应用即将退出时调用）。
    ///
    /// 并发触发 stop，但**串行 await** —— 保证退出时所有资源都清理完毕；
    /// UI 层可以直接 `await manager.stopAll()` 后继续退出流程。
    public func stopAll() async {
        // 用 TaskGroup 并发触发所有 stop，避免串行 N 条隧道时逐个等待各自的 backoff cancel。
        await withTaskGroup(of: Void.self) { group in
            for sup in supervisors.values {
                group.addTask { await sup.stop() }
            }
        }
        // T4.1：也顺带停止网络订阅循环，避免 leak
        networkTask?.cancel()
        networkTask = nil
        if let m = networkMonitor {
            await m.stop()
        }
        networkMonitor = nil
    }

    // MARK: - Public API · Network monitor (T4.1)

    /// 注入 [NetworkMonitor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Network/NetworkMonitor.swift) 并启动订阅。事件语义：
    /// - **不可达** → 调用所有 supervisor 的 `pauseForNetworkLoss()`；
    /// - **恢复**   → 调用所有 supervisor 的 `resumeForNetworkReturn()`。
    ///
    /// **只订阅"变化"**：NWPathMonitor 启动瞬间会补一条"当前状态"事件 —— 我们
    /// 在 monitor 内部已经做了去抖，此处直接消费。
    ///
    /// **重复调用**：会先 stop 旧订阅再挂新的，避免双份广播。
    public func attachNetworkMonitor(_ monitor: NetworkMonitoring) async {
        networkTask?.cancel()
        if let old = networkMonitor { await old.stop() }
        networkMonitor = monitor

        // 独立订阅一条 stream —— 与 AppState 那条互不抢事件（fan-out 语义）。
        let stream = await monitor.subscribe()
        networkTask = Task { [weak self] in
            for await snap in stream {
                await self?.handleNetworkChange(snap)
            }
        }
    }

    /// 分发网络变化到每个 supervisor。**注意**：这里对每个 supervisor 都 await，
    /// 是因为 supervisor 是 actor，pause/resume 会串行执行；数量少（<20）时可忽略延迟。
    private func handleNetworkChange(_ snap: NetworkReachability) async {
        logger.info("network change → reachable=\(snap.isReachable) via \(snap.interfaceHint)")
        if snap.isReachable {
            for sup in supervisors.values {
                await sup.resumeForNetworkReturn()
            }
        } else {
            for sup in supervisors.values {
                await sup.pauseForNetworkLoss()
            }
        }
    }

    // MARK: - Public API · Query

    /// 单条隧道的运行时快照；未注册则返回 nil。
    public func snapshot(tunnelID: UUID) async -> TunnelSnapshot? {
        guard let sup = supervisors[tunnelID] else { return nil }
        let state = await sup.state
        return TunnelSnapshot(tunnelID: tunnelID, state: state)
    }

    /// 全部已注册隧道的聚合快照。字典迭代顺序不稳定，输出按 UUID 排序保证可测试。
    public func snapshotAll() async -> TunnelsSnapshot {
        var items: [TunnelSnapshot] = []
        items.reserveCapacity(supervisors.count)
        for (id, sup) in supervisors {
            let state = await sup.state
            items.append(TunnelSnapshot(tunnelID: id, state: state))
        }
        items.sort { $0.tunnelID.uuidString < $1.tunnelID.uuidString }
        return TunnelsSnapshot(snapshots: items)
    }

    /// 已注册的隧道 ID 列表（调试 / 断言用）。
    public func registeredTunnelIDs() -> [UUID] {
        supervisors.keys.sorted { $0.uuidString < $1.uuidString }
    }

    // MARK: - Internal helpers

    /// 若不存在则加载并注册；返回 supervisor。
    private func ensureSupervisor(for tunnelID: UUID) async throws -> ConnectionSupervisor {
        if let existing = supervisors[tunnelID] { return existing }
        // 校验 store 里存在（避免用户误传一个已删除的 UUID）
        do {
            _ = try await store.fetchTunnel(id: tunnelID)
        } catch StoreError.notFound {
            throw TunnelManagerError.tunnelNotFound(tunnelID)
        } catch {
            throw TunnelManagerError.storeUnavailable(underlying: String(describing: error))
        }
        registerSupervisor(for: tunnelID)
        emit(.tunnelRegistered(tunnelID: tunnelID))
        // registerSupervisor 后字典必有值
        return supervisors[tunnelID]!
    }

    /// 新建 supervisor + 起转发 Task。**不**校验 store 是否存在。
    private func registerSupervisor(for tunnelID: UUID) {
        let sup = ConnectionSupervisor(
            tunnelID: tunnelID,
            credentialService: credentialService,
            store: store,
            engineFactory: engineFactory,
            policy: policyFactory(),
            hostKeyPolicy: hostKeyPolicy,
            logger: logger
        )
        supervisors[tunnelID] = sup
        forwarders[tunnelID] = Task { [weak self] in
            let stream = sup.events
            for await ev in stream {
                await self?.forward(tunnelID: tunnelID, event: ev)
            }
        }
        logger.debug("registered supervisor(\(tunnelID))")
    }

    /// 停止并从索引中移除；`reload()` 移除已删除的 tunnel 走这条。
    private func stopSupervisorAndForget(id: UUID) async {
        if let sup = supervisors[id] {
            await sup.stop()
        }
        forwarders[id]?.cancel()
        forwarders.removeValue(forKey: id)
        supervisors.removeValue(forKey: id)
        logger.debug("removed supervisor(\(id))")
    }

    private func forward(tunnelID: UUID, event: SupervisorEvent) {
        emit(.tunnelEvent(tunnelID: tunnelID, event: event))
    }

    private func emit(_ event: TunnelManagerEvent) {
        // 锁内只取快照，yield 放到锁外 —— 消费者慢时不阻塞其他 emit / register。
        let conts = subscribersLock.withLock { Array($0.values) }
        for cont in conts {
            cont.yield(event)
        }
    }
}
