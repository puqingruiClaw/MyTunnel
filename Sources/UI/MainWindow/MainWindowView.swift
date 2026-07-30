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

    public init(editorBackendProvider: @escaping () -> TunnelEditorBackend? = { nil }) {
        self.editorBackendProvider = editorBackendProvider
    }

    public var body: some View {
        NavigationSplitView {
            SidebarView()
        } content: {
            TunnelListView(editorBackendProvider: editorBackendProvider)
        } detail: {
            TunnelDetailPlaceholderView()
        }
        .navigationTitle("MyTunnel")
    }
}
