import Foundation
import Combine
import Logging
import AppKit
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

    /// 装配失败时的错误消息，UI 层可以展示。
    @Published public private(set) var initError: String?

    /// **T4.2**：菜单栏 / 主窗口用来渲染离线横幅。由 [NetworkMonitor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Network/NetworkMonitor.swift) 更新。
    /// **共享实例** —— 主窗口 + MenuBarExtra 都通过 `.environmentObject(networkStatus)` 引用它。
    public let networkStatus: NetworkStatusStore = NetworkStatusStore()

    private let logger = Logger(label: "com.mytunnel.app.state")

    // 装配后填充；应用退出时用于 stopAll。
    private var manager: (any Sendable)?
    private var stopHook: (@Sendable () async -> Void)?

    /// **T4.2**：持有 monitor 以便 shutdown 时显式停止。
    private var networkMonitor: NetworkMonitoring?
    /// 用于把 monitor 的事件桥到 `@Published isNetworkOffline`。
    private var networkObserverTask: Task<Void, Never>?

    public init() {
        // 起步时给一个 no-op backend，避免视图在装配完成前崩溃。
        self.viewModel = TunnelListViewModel(backend: NullBackend())
        registerTerminationObserver()
    }

    private func registerTerminationObserver() {
        // 应用即将退出时同步等待 stopAll —— 避免留下 half-open 的 supervisor / socket。
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let sem = DispatchSemaphore(value: 0)
            Task { @MainActor in
                await self.shutdown()
                sem.signal()
            }
            // 给 5s 上限，避免退出时无限挂起
            _ = sem.wait(timeout: .now() + .seconds(5))
        }
    }

    /// 应用启动时调用（在 [MyTunnelApp](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/MyTunnelApp.swift) 的 `.task` 或 [AppDelegate](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/AppDelegate.swift) 里触发）。
    public func bootstrap() async {
        if #available(macOS 14, *) {
            await bootstrapReal()
        } else {
            self.initError = "MyTunnel requires macOS 14 or later"
        }
    }

    @available(macOS 14, *)
    private func bootstrapReal() async {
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
            await viewModel.bootstrap()
            self.manager = manager
            self.stopHook = { await manager.stopAll() }

            // T4.2：装配网络监控 —— 与 manager 挂钩后续所有 supervisor 都自动感知网络暂停/恢复
            let monitor = NetworkMonitor()
            await manager.attachNetworkMonitor(monitor)
            self.networkMonitor = monitor
            // 桥接：把 monitor 事件转成 @Published，供 MenuBar / 主窗口用
            let stream = monitor.events
            self.networkObserverTask = Task { [weak self] in
                for await snap in stream {
                    guard let self else { return }
                    await MainActor.run {
                        self.networkStatus.isOffline = !snap.isReachable
                    }
                }
            }

            self.initError = nil
        } catch {
            self.initError = "启动失败：\(error.localizedDescription)"
            logger.error("bootstrap failed: \(error)")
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
