import SwiftUI
import AppKit
import MyTunnelDomain

/// **T4.2**：轻量网络状态桥。App 层用 [NetworkMonitor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Network/NetworkMonitor.swift) 更新 `isOffline`；
/// UI 层通过 `@EnvironmentObject` 读取。
///
/// **为什么不直接依赖 AppState**：AppState 在 App target 里，UI target 无法反向依赖；
/// 引入本轻量 store 让菜单栏 / 主窗口都能显示离线横幅。
@MainActor
public final class NetworkStatusStore: ObservableObject {
    @Published public var isOffline: Bool = false
    public init(isOffline: Bool = false) {
        self.isOffline = isOffline
    }
}

/// 菜单栏弹出面板。
///
/// **T4.2 增强**：
/// - 每行加**快速启停按钮**（🟢play / 🔴stop），底层复用 [TunnelListViewModel.toggle](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift#L358-L368)；
/// - Header 显示活动数量徽章 + 网络离线提示（通过 [NetworkStatusStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MenuBar/MenuBarContentView.swift)）；
/// - Footer 提供"打开主窗口"/"Quit"（菜单栏常驻的最小交互闭环）。
///
/// **数据同步策略**：与主窗口**共享**同一 `TunnelListViewModel` 实例 —— 通过
/// `.environmentObject(viewModel)` 从 [MyTunnelApp](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/MyTunnelApp.swift) 注入。
/// 这样任一入口触发的 start/stop 都会经 view model 事件循环推给两处 UI。
public struct MenuBarContentView: View {
    @EnvironmentObject private var viewModel: TunnelListViewModel
    /// **T4.2**：从环境读取网络状态。若未注入（预览、单测），不显示离线横幅。
    @EnvironmentObject private var networkStatus: NetworkStatusStore

    /// **Sprint 4 review #6**：用 SwiftUI 原生 `openWindow(id:)` 打开主窗口，
    /// 替代原先遍历 `NSApp.windows` 匹配 title 字符串的脆弱做法（本地化 / title 修改都会失效）。
    /// 主窗口 Scene 已在 [MyTunnelApp](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/MyTunnelApp.swift) 声明为 `WindowGroup("MyTunnel", id: "main")`。
    @Environment(\.openWindow) private var openWindow

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if networkStatus.isOffline {
                networkBanner
            }
            Divider()
            body_content
            Divider()
            footer
        }
        .frame(width: 320)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "network")
                .foregroundStyle(headerIconTint)
            Text("MyTunnel")
                .font(.headline)
            Spacer()
            Text("\(viewModel.groupCounts[.active, default: 0]) active")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    /// **T4.2**：网络离线时的横幅（黄色警告）。
    private var networkBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(.orange)
            Text("离线，等待网络恢复")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.1))
    }

    /// **T4.2**：header 图标颜色 —— 有任意活动则绿色，全部空闲则次要色。
    private var headerIconTint: Color {
        let hasActive = viewModel.items.contains { $0.state.isActive }
        return hasActive ? .green : .secondary
    }

    @ViewBuilder
    private var body_content: some View {
        if viewModel.items.isEmpty {
            Text("No tunnels")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(12)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(viewModel.items) { item in
                    row(for: item)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
        }
    }

    /// 单行：状态灯 + 名称 + 类型徽章 + 快速启停按钮。
    private func row(for item: TunnelListItem) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color(for: item.state))
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name)
                    .lineLimit(1)
                Text(item.listenSummary)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(item.kind.rawValue.uppercased())
                .font(.caption2)
                .foregroundStyle(.secondary)
            toggleButton(for: item)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    /// **T4.2**：快速启停按钮。语义与主窗口的 [toggle](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift#L358-L368) 完全一致。
    private func toggleButton(for item: TunnelListItem) -> some View {
        Button {
            viewModel.toggle(tunnelID: item.id)
        } label: {
            Image(systemName: toggleIcon(for: item.state))
                .foregroundStyle(toggleTint(for: item.state))
        }
        .buttonStyle(.plain)
        .help(toggleHint(for: item.state))
    }

    private func toggleIcon(for state: TunnelRuntimeState) -> String {
        switch state {
        case .connecting, .connected, .reconnecting: return "stop.circle.fill"
        case .disconnected:                          return "play.circle.fill"
        case .failed:                                return "arrow.clockwise.circle.fill"
        }
    }

    private func toggleTint(for state: TunnelRuntimeState) -> Color {
        switch state {
        case .connected: return .red
        case .connecting, .reconnecting: return .yellow
        case .disconnected: return .green
        case .failed: return .orange
        }
    }

    private func toggleHint(for state: TunnelRuntimeState) -> String {
        switch state {
        case .connecting, .connected, .reconnecting: return "停止"
        case .disconnected: return "启动"
        case .failed: return "重试"
        }
    }

    private var footer: some View {
        VStack(spacing: 4) {
            Button {
                openMainWindow()
            } label: {
                Label("Open MyTunnel", systemImage: "macwindow")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                NSApp.terminate(nil)
            } label: {
                Label("Quit", systemImage: "power")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .keyboardShortcut("q")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func color(for state: TunnelRuntimeState) -> Color {
        switch state {
        case .connected: return .green
        case .connecting, .reconnecting: return .yellow
        case .failed: return .red
        case .disconnected: return .secondary
        }
    }

    private func openMainWindow() {
        // 先激活 App（保证从菜单栏点击时 App 从后台切前台）；然后用 openWindow(id:)
        // 让 SwiftUI 自己找到 WindowGroup("main") 的实例 —— 若窗口已关闭会自动重开、若最小化会还原。
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}
