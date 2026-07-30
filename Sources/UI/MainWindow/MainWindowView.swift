import SwiftUI

/// 主窗口三栏布局：Sidebar / Content / Detail。
///
/// **对应** [DESIGN §6.2 UI 草图](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L379-L394) 与 [T2.8](file:///Users/puqingrui/workspace/Projects/MyTunnel/PLAN.md#L113-L113) 验收标准。
///
/// **数据流**：调用方（App / 测试）负责创建 [TunnelListViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift) 并通过
/// `.environmentObject` 注入；三个子视图共用同一 view model 实现"侧边栏筛选 → 中列过滤 → 详情联动"。
public struct MainWindowView: View {
    public init() {}

    public var body: some View {
        NavigationSplitView {
            SidebarView()
        } content: {
            TunnelListView()
        } detail: {
            TunnelDetailPlaceholderView()
        }
        .navigationTitle("MyTunnel")
    }
}
