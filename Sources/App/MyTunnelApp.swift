import SwiftUI
import Logging
import MyTunnelUI
import MyTunnelDomain
import MyTunnelPlatform

@main
struct MyTunnelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    init() {
        // T5.4：把 SwiftLog 汇入 AppState 的 [LogRingBuffer](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Logging/LogRingBuffer.swift)，
        // 顺带保留 stderr 以便开发时 Xcode console 也能看到。
        //
        // **为什么在 init 里直接 install**：SwiftLog `bootstrap` 必须尽早调用，且只能一次；
        // 拖到 `bootstrap()` 会错过 App 早期的日志。`LogSystemBootstrap.install` 内部做了
        // once 保护，多次调用无副作用。
        let buffer = LogRingBuffer(capacity: 2000)
        _appState = StateObject(wrappedValue: AppState(logBuffer: buffer))
        LogSystemBootstrap.install(buffer: buffer) { label in
            var handler = StreamLogHandler.standardError(label: label)
            handler.logLevel = .debug
            return handler
        }
    }

    var body: some Scene {
        // **Sprint 4 review #6**：显式 `id: "main"` —— 让菜单栏的 openMainWindow 通过
        // `@Environment(\.openWindow) openWindow(id:)` 精确定位，摆脱依赖 title 字符串遍历
        // `NSApp.windows` 的脆弱做法（本地化 / title 修改都会静默失效）。
        WindowGroup("MyTunnel", id: "main") {
            MainWindowView(
                editorBackendProvider: { [appState] in appState.editorBackend },
                importBackendProvider: { [appState] in appState.importBackend }
            )
                .environmentObject(appState)
                .environmentObject(appState.viewModel)
                .environmentObject(appState.networkStatus)
                .frame(minWidth: 820, minHeight: 520)
                .task {
                    // 把 appState 注入给 AppDelegate —— 供 applicationShouldTerminate 调
                    // shutdown() 使用（Sprint 4 review #2 修复：由 delegate 驱动异步退出）。
                    appDelegate.appState = appState
                    await appState.bootstrap()
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) { }
        }

        // T5.4：日志窗口 Scene。用户从菜单 Window > MyTunnel Log 打开；
        // 也可以通过菜单栏"打开日志"按钮走 `openWindow(id: "log")` 触发。
        Window("MyTunnel 日志", id: "log") {
            LogWindowView(buffer: appState.logBuffer)
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarContentView()
                .environmentObject(appState)
                .environmentObject(appState.viewModel)
                .environmentObject(appState.networkStatus)
        } label: {
            // **T4.2** 状态图标：
            //  - 有网络离线   → wifi.exclamationmark
            //  - 有任意活动    → network.badge.shield.half.filled（绿色感）
            //  - 有失败        → exclamationmark.triangle
            //  - 全部空闲      → network（默认）
            MenuBarLabel(
                viewModel: appState.viewModel,
                networkStatus: appState.networkStatus
            )
        }
        .menuBarExtraStyle(.window)
    }
}

/// **T4.2** 菜单栏标签 —— 观察 `viewModel.items` + 网络状态动态切换 SF Symbol。
///
/// **为什么单独抽 View**：`MenuBarExtra.label` 直接内联 `Image(...)` 无法响应 `ObservableObject`
/// 的变化 —— SwiftUI 必须能在其中订阅 `@EnvironmentObject` 或 `@ObservedObject`。
/// 抽成 View 后就能拿到 `@ObservedObject` 的重绘触发。
private struct MenuBarLabel: View {
    @ObservedObject var viewModel: TunnelListViewModel
    @ObservedObject var networkStatus: NetworkStatusStore

    var body: some View {
        Image(systemName: symbol)
    }

    private var symbol: String {
        if networkStatus.isOffline { return "wifi.exclamationmark" }
        let items = viewModel.items
        let hasFailed = items.contains { if case .failed = $0.state { return true } else { return false } }
        if hasFailed { return "exclamationmark.triangle" }
        let hasActive = items.contains { $0.state.isActive }
        if hasActive { return "network.badge.shield.half.filled" }
        return "network"
    }
}
