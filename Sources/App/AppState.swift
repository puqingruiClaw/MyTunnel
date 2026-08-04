import Foundation
import Combine
import Logging
import MyTunnelDomain
import MyTunnelPlatform
import MyTunnelSSH
import MyTunnelUI

/// 应用级根状态。
///
/// **组装职责**：把持久层（[SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift)）、Keychain
/// （[KeychainStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/KeychainStore.swift)）、凭证服务（[CredentialService](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift)）与
/// 隧道总控（[TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift)）串起来，
/// 再暴露一个 [TunnelListViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift) 供主窗口 / 菜单栏共享。
///
/// **可失败装配**：store 初始化会读磁盘（沙盒失败 / SwiftData 迁移失败），
/// 走 `bootstrap` 里 do/catch，失败时 `initError` 会展示到 UI。**不让主线程 fatalError**，
/// 保证用户看得到具体错误，而不是一个空白窗口。
@MainActor
public final class AppState: ObservableObject {

    /// 供 SwiftUI 视图订阅的 view model；bootstrap 完成前是 stub（空 backend）。
    @Published public private(set) var viewModel: TunnelListViewModel

    /// 编辑器后端；bootstrap 完成前为 nil，UI 层用 `guard let` 决定是否允许 New/Edit。
    @Published public private(set) var editorBackend: TunnelEditorBackend?

    /// **T5.2**：SSH 配置导入向导的后端；bootstrap 完成前为 nil。
    @Published public private(set) var importBackend: (any ImportWizardBackend)?

    /// 装配失败时的错误消息，UI 层可以展示。
    @Published public private(set) var initError: String?

    /// **T4.2**：菜单栏 / 主窗口用来渲染离线横幅。由 [NetworkMonitor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Network/NetworkMonitor.swift) 更新。
    /// **共享实例** —— 主窗口 + MenuBarExtra 都通过 `.environmentObject(networkStatus)` 引用它。
    public let networkStatus: NetworkStatusStore = NetworkStatusStore()

    /// **T5.4**：日志环形缓冲。App 启动最早期就 install 到 SwiftLog；
    /// 日志窗口的 [LogWindowView](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/LogWindow/LogWindowView.swift) 通过它拉快照。
    /// **共享实例** —— 由 [MyTunnelApp.init](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/MyTunnelApp.swift) 在最早期创建后注入进来，
    /// 保证 App 装配前的日志也不丢。
    public let logBuffer: LogRingBuffer

    private let logger = Logger(label: "com.mytunnel.app.state")

    /// `WindowGroup.task` 可能因多窗口或视图重建重复调用 bootstrap。
    /// 装配必须是幂等的，否则会同时存在多个 manager / monitor / notifier。
    private enum BootstrapState {
        case idle
        case inProgress
        case ready
    }
    private var bootstrapState: BootstrapState = .idle

    // 装配后填充；应用退出时用于 stopAll。
    private var manager: (any Sendable)?
    private var stopHook: (@Sendable () async -> Void)?

    /// **T4.2**：持有 monitor 以便 shutdown 时显式停止。
    private var networkMonitor: NetworkMonitoring?
    /// 用于把 monitor 的事件桥到 `@Published isNetworkOffline`。
    private var networkObserverTask: Task<Void, Never>?

    /// **T5.3**：持有通知服务 —— 让隧道 connected/failed/reconnecting 通过 macOS 系统通知呈现。
    /// bootstrap 完成前为 nil。
    private var tunnelNotifier: Any?

    public init(logBuffer: LogRingBuffer = LogRingBuffer(capacity: 2000)) {
        self.logBuffer = logBuffer
        // 起步时给一个 no-op backend，避免视图在装配完成前崩溃。
        self.viewModel = TunnelListViewModel(backend: NullBackend())
        // 注：不再注册 willTerminateNotification observer —— 那个实现在主线程用
        // DispatchSemaphore.wait 等待 @MainActor Task 会死锁（Sprint 4 review #2）。
        // 应用退出的清理改由 [AppDelegate.applicationShouldTerminate](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/AppDelegate.swift) 通过
        // `.terminateLater` + detached Task 驱动，见其 doc comment。
    }

    /// 应用启动时调用（在 [MyTunnelApp](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/MyTunnelApp.swift) 的 `.task` 或 [AppDelegate](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/AppDelegate.swift) 里触发）。
    public func bootstrap() async {
        guard bootstrapState == .idle else { return }
        bootstrapState = .inProgress

        let succeeded: Bool
        if #available(macOS 14, *) {
            succeeded = await bootstrapReal()
        } else {
            self.initError = "MyTunnel requires macOS 14 or later"
            succeeded = false
        }
        // 失败时允许后续显式重试；成功后所有重复调用都是 no-op。
        bootstrapState = succeeded ? .ready : .idle
    }

    @available(macOS 14, *)
    private func bootstrapReal() async -> Bool {
        do {
            let store = try SwiftDataStore()
            let credential = CredentialService(store: store)
            let manager = TunnelManager(
                store: store,
                credentialService: credential,
                engineFactory: { LibSSH2Engine() }
            )
            let backend = TunnelManagerBackend(manager: manager, store: store)
            self.viewModel = TunnelListViewModel(backend: backend)
            self.editorBackend = TunnelEditorStoreBackend(store: store)
            self.importBackend = ImportWizardStoreBackend(store: store)
            await viewModel.bootstrap()
            self.manager = manager
            self.stopHook = { await manager.stopAll() }

            // T4.2：装配网络监控 —— 与 manager 挂钩后续所有 supervisor 都自动感知网络暂停/恢复
            let monitor = NetworkMonitor()
            await manager.attachNetworkMonitor(monitor)
            self.networkMonitor = monitor
            // 桥接：**独立** subscribe 一条 stream，与 TunnelManager 内部的 subscribe 互不抢事件。
            // （Sprint 4 review #1 修复：原来两处消费同一 events stream，AsyncStream 单播
            // 会导致 UI 桥或 supervisor 分发丢事件。）
            let stream = await monitor.subscribe()
            self.networkObserverTask = Task { [weak self] in
                for await snap in stream {
                    guard let self else { return }
                    await MainActor.run {
                        self.networkStatus.isOffline = !snap.isReachable
                    }
                }
            }

            // T5.3：装配用户通知服务 —— 独立订阅 manager.subscribe()（fan-out），
            // 与 UI view model 互不抢事件。
            //
            // **Bundle guard**：`UNUserNotificationCenter.current()` 会读 mainBundle 的
            // `CFBundleIdentifier` 去和 `usernoted` 建立会话；从 `swift run` / 直接执行
            // `.build/.../MyTunnel` 这类**裸二进制**启动时进程不在 `.app` bundle 里，
            // 系统会 `NSInternalInconsistencyException: bundleProxyForCurrentProcess is nil`
            // 直接崩掉。此处检测：只有当 mainBundle 有 `bundleIdentifier`（= 已被 .app 包装）
            // 时才装配通知；否则跳过并 warning —— 其余功能不受影响，方便本地 `swift run`
            // 联调。Sprint 7 打成正规 `.app` + notarization 后这个分支不再命中。
            if Bundle.main.bundleIdentifier != nil {
                let center = UserNotificationsBridge()
                let notifier = TunnelNotifier(manager: manager, store: store, center: center)
                await notifier.start()
                self.tunnelNotifier = notifier
            } else {
                logger.warning("NotificationService skipped: running outside an .app bundle (no CFBundleIdentifier). Notifications disabled for this session.")
            }

            self.initError = nil
            return true
        } catch {
            self.initError = "启动失败：\(error.localizedDescription)"
            logger.error("bootstrap failed: \(error)")
            return false
        }
    }

    /// 应用退出时调用；确保所有 supervisor 被优雅停下。
    public func shutdown() async {
        networkObserverTask?.cancel()
        networkObserverTask = nil
        if let m = networkMonitor {
            await m.stop()
        }
        networkMonitor = nil
        if #available(macOS 14, *), let n = tunnelNotifier as? TunnelNotifier {
            await n.stop()
        }
        tunnelNotifier = nil
        if let hook = stopHook {
            await hook()
        }
    }
}

// MARK: - NullBackend

/// bootstrap 完成前给 view model 用的空实现；所有操作都是 no-op。
private struct NullBackend: TunnelListBackend {
    var events: AsyncStream<TunnelManagerEvent> {
        AsyncStream { continuation in continuation.finish() }
    }
    func fetchTunnels() async throws -> [TunnelListItem] { [] }
    func snapshotAll() async -> TunnelsSnapshot { TunnelsSnapshot(snapshots: []) }
    func start(tunnelID: UUID) async throws {}
    func stop(tunnelID: UUID) async {}
    func retryNow(tunnelID: UUID) async {}
    func reload() async throws {}
}
