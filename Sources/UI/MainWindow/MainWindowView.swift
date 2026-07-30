import SwiftUI

/// 主窗口三栏布局：Sidebar / Content / Detail。
///
/// **对应** [DESIGN §6.2 UI 草图](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L379-L394) 与 [T2.8](file:///Users/puqingrui/workspace/Projects/MyTunnel/PLAN.md#L113-L113) 验收标准。
///
/// **数据流**：调用方（App / 测试）负责创建 [TunnelListViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift) 并通过
/// `.environmentObject` 注入；三个子视图共用同一 view model 实现"侧边栏筛选 → 中列过滤 → 详情联动"。
///
/// **T2.9**：`editorBackendProvider` 允许调用方（App）在 bootstrap 完成后暴露编辑器后端，
/// 通过闭包传入以避免 UI 层直接依赖 `AppState`（App target），保持模块边界干净。
public struct MainWindowView: View {
    private let editorBackendProvider: () -> TunnelEditorBackend?
    private let importBackendProvider: () -> (any ImportWizardBackend)?

    /// **T3.3**：Toast overlay 由主窗口托管。UI 层任意 view model 只需通过
    /// `@EnvironmentObject var toasts: ToastCenter` 即可发通知，避免跨 VM 直接引用。
    @StateObject private var toastCenter: ToastCenter

    public init(
        editorBackendProvider: @escaping () -> TunnelEditorBackend? = { nil },
        importBackendProvider: @escaping () -> (any ImportWizardBackend)? = { nil },
        toastCenter: ToastCenter? = nil
    ) {
        self.editorBackendProvider = editorBackendProvider
        self.importBackendProvider = importBackendProvider
        // 允许调用方注入自定义 ToastCenter（例如测试 / App 层预填错误）；缺省时本视图新建一份。
        self._toastCenter = StateObject(wrappedValue: toastCenter ?? ToastCenter())
    }

    public var body: some View {
        NavigationSplitView {
            SidebarView()
        } content: {
            TunnelListView(
                editorBackendProvider: editorBackendProvider,
                importBackendProvider: importBackendProvider
            )
        } detail: {
            TunnelDetailPlaceholderView()
        }
        .navigationTitle("MyTunnel")
        .environmentObject(toastCenter)
        .overlay(alignment: .bottomTrailing) {
            ToastOverlayView()
                .environmentObject(toastCenter)
        }
    }
}
