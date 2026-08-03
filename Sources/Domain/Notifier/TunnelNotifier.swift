import Foundation
import Logging
import MyTunnelPlatform
import MyTunnelSSH

// MARK: - TunnelNotifier

/// **T5.3** —— 订阅 [TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) 的全局事件流，
/// 把"隧道状态迁移"翻译成用户可见的系统通知。
///
/// **为什么住在 Domain 层而不是 Platform 层**：
/// - 需要理解 `TunnelManagerEvent / SupervisorEvent / TunnelRuntimeState` 这些领域概念；
/// - 决策规则（"什么时候发通知"）是业务策略，Platform 层只该做"怎么发通知"的机械转换。
///
/// **为什么把 [UserNotificationCenter](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/NotificationService.swift) 注入而不是内联**：
/// - 测试用 FakeCenter 直接断言 payload，不必真弹通知；
/// - Headless / CLI 场景注入 no-op 实现；
/// - Platform 层的 `UserNotificationsBridge` 依赖 UserNotifications framework，Domain 层保持无 UI 副作用。
///
/// **策略**（对应 [PLAN §T5.3](file:///Users/puqingrui/workspace/Projects/MyTunnel/PLAN.md)）：
/// - `.disconnected → .connected`：发 "已连接"；
/// - `.connecting/.connected/.reconnecting → .failed`：发 "连接失败"；
/// - `.connecting/.connected → .reconnecting`：发 "正在重连"（仅首次进入，避免每次退避都提醒）；
/// - 其他迁移：静默。
///
/// **去重**：`identifier = "mytunnel.<tunnelID>.<kindTag>"` —— 同一条隧道同类通知只保留最新的一条。
/// 系统会自动替换，用户不会被"连断连断"刷屏。
@available(macOS 14, *)
public actor TunnelNotifier {
    private let manager: TunnelManager
    private let center: UserNotificationCenter
    private let logger: Logger

    /// 隧道名字缓存：用于构造通知文案（"Tunnel <name> 已连接"）。
    /// - 为什么缓存：event 流里只有 tunnelID，每次去 store 查会引入 async 依赖；
    /// - 什么时候刷：`bootstrap()` 时一次性拉取；`.tunnelRegistered` 事件到达时补拉。
    private var nameCache: [UUID: String] = [:]
    private let store: SwiftDataStore

    /// 事件订阅循环 Task。`start()` 幂等：多次调用先取消旧的再挂新的。
    private var task: Task<Void, Never>?

    public init(
        manager: TunnelManager,
        store: SwiftDataStore,
        center: UserNotificationCenter,
        logger: Logger = Logger(label: "com.mytunnel.notifier")
    ) {
        self.manager = manager
        self.store = store
        self.center = center
        self.logger = logger
    }

    deinit {
        task?.cancel()
    }

    /// 启动订阅。首次调用会：
    /// 1. 请求通知权限（用户拒绝时后续 `deliver` 会静默失败，本组件不再做二次弹窗）；
    /// 2. 拉一次隧道名列表进缓存；
    /// 3. 起后台 Task 消费 `manager.subscribe()`。
    ///
    /// **幂等**：重复调用会取消旧订阅重建，防止 leak。
    public func start() async {
        task?.cancel()

        _ = await center.requestAuthorization()
        await refreshNameCache()

        let stream = manager.subscribe()
        task = Task { [weak self] in
            for await ev in stream {
                await self?.handle(ev)
            }
        }
        logger.info("tunnel notifier started")
    }

    /// 停止订阅。调用后可以再 `start()` 复用同一 notifier 实例。
    public func stop() {
        task?.cancel()
        task = nil
    }

    // MARK: - Event handling

    private func handle(_ event: TunnelManagerEvent) async {
        switch event {
        case .tunnelRegistered(let id):
            // 新增隧道：补一次名字（编辑器保存后 reload 的场景）。
            await refreshName(for: id)

        case .tunnelRemoved(let id):
            nameCache.removeValue(forKey: id)

        case .tunnelEvent(let id, let sup):
            guard case .stateChanged(let from, let to) = sup else { return }
            if let payload = decide(id: id, from: from, to: to) {
                do {
                    try await center.deliver(payload)
                } catch {
                    logger.warning("deliver notification failed: \(error)")
                }
            }
        }
    }

    private func decide(
        id: UUID,
        from: TunnelRuntimeState,
        to: TunnelRuntimeState
    ) -> NotificationPayload? {
        let name = nameCache[id] ?? id.uuidString.prefix(8).description

        switch (from, to) {
        // 建连成功：`.disconnected/.connecting/.reconnecting → .connected`
        case (_, .connected):
            guard !from.isConnected else { return nil }
            return NotificationPayload(
                identifier: "mytunnel.\(id.uuidString).connected",
                title: "隧道已连接",
                body: "\(name) 已成功建立连接。",
                kind: .tunnelConnected
            )

        // 首次进入 reconnecting：`.connecting/.connected → .reconnecting`
        // 忽略 `.reconnecting → .reconnecting`（退避内多次尝试都不再打扰用户）
        case (.connecting, .reconnecting(let attempt, _, _)),
             (.connected, .reconnecting(let attempt, _, _)):
            return NotificationPayload(
                identifier: "mytunnel.\(id.uuidString).reconnecting",
                title: "正在重连隧道",
                body: "\(name) 已断开，正在尝试重连（第 \(attempt) 次）。",
                kind: .tunnelReconnecting(attempt: attempt)
            )

        // 终态失败
        case (_, .failed(let err, _)):
            let reason = String(describing: err)
            return NotificationPayload(
                identifier: "mytunnel.\(id.uuidString).failed",
                title: "隧道连接失败",
                body: "\(name)：\(reason)",
                kind: .tunnelFailed(reason: reason)
            )

        default:
            return nil
        }
    }

    // MARK: - Name cache

    private func refreshNameCache() async {
        do {
            let tunnels = try await store.fetchTunnels()
            for t in tunnels { nameCache[t.id] = t.name }
        } catch {
            logger.warning("refresh name cache failed: \(error)")
        }
    }

    private func refreshName(for id: UUID) async {
        do {
            let t = try await store.fetchTunnel(id: id)
            nameCache[id] = t.name
        } catch {
            // 拿不到就算了，通知会 fallback 到 UUID 前缀
            logger.debug("refresh name for \(id) failed: \(error)")
        }
    }
}

// MARK: - TunnelRuntimeState helpers (fileprivate)

private extension TunnelRuntimeState {
    /// 判断"当前是否已连"—— 用于避免在 `.connected → .connected`（不会真发生，但防御性）
    /// 或者其它状态里已经 connected 时重复推送 connected 通知。
    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}
