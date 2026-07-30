import SwiftUI
import MyTunnelDomain

/// 主窗口左侧的分组导航栏。
///
/// **信息层级**（对应 [DESIGN §6.2 UI 草图](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L379-L394) 里 "▸ All (12) / ▸ Dev (4) / ▸ Prod (5)" 一列）：
/// - "Groups" 区块：All / Active / Failed 三个筛选入口，带徽章计数；
/// - 每个入口点击后 `viewModel.groupFilter` 变更，中间列自动过滤；
/// - Tags 区块本 sprint 先给静态占位（真正的 Tag CRUD 是 T2.9 编辑器的事）。
public struct SidebarView: View {
    @EnvironmentObject private var viewModel: TunnelListViewModel

    public init() {}

    public var body: some View {
        List(selection: Binding(
            get: { viewModel.groupFilter },
            set: { if let new = $0 { viewModel.groupFilter = new } }
        )) {
            Section("Groups") {
                ForEach(TunnelGroupFilter.allCases) { group in
                    Label {
                        HStack {
                            Text(group.displayName)
                            Spacer()
                            Text("\(viewModel.groupCounts[group, default: 0])")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: group.systemImage)
                    }
                    .tag(group)
                }
            }

            Section("Tags") {
                Label("dev", systemImage: "tag")
                    .foregroundStyle(.secondary)
                Label("prod", systemImage: "tag")
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 180)
        .navigationTitle("MyTunnel")
    }
}
