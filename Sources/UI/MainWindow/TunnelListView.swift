import SwiftUI
import MyTunnelDomain

/// 主窗口中间列 —— 隧道条目表格。
///
/// **对应** [DESIGN §6.2 UI 草图](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L379-L394) 中间列：
/// `● Prod MySQL      Local   127.0.0.1:3307`
///
/// **本 sprint 交互**：
/// - 顶栏：标题 + 搜索框 + "New" 按钮（disabled，T2.9 编辑器接入）；
/// - 行：状态灯 · 名称 · kind + 绑定摘要 · 电源按钮；
/// - 选中：单击行 `viewModel.selection = id`，右侧 Detail 面板同步；
/// - 电源按钮：调用 `viewModel.toggle(tunnelID:)`，语义见 [TunnelListViewModel.toggle](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift)。
public struct TunnelListView: View {
    @EnvironmentObject private var viewModel: TunnelListViewModel

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            if viewModel.filteredItems.isEmpty {
                emptyState
            } else {
                List(selection: $viewModel.selection) {
                    ForEach(viewModel.filteredItems) { item in
                        TunnelRow(item: item)
                            .tag(item.id)
                    }
                }
                .listStyle(.inset)
            }

            if let err = viewModel.lastError {
                errorBanner(err)
            }
        }
        .frame(minWidth: 360)
        .task { await viewModel.bootstrap() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Tunnels")
                .font(.title2.bold())

            TextField("Search", text: $viewModel.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)

            Spacer()

            Button {
                // T2.9：打开编辑器 sheet
            } label: {
                Label("New", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(true)
            .help("Tunnel editor coming in T2.9")
        }
        .padding()
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "tray")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(viewModel.items.isEmpty ? "No tunnels yet" : "No matches for current filter")
                .font(.headline)
                .foregroundStyle(.secondary)
            if viewModel.items.isEmpty {
                Text("Click + New to create your first tunnel (available in T2.9)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
        }
        .padding(8)
        .background(.quaternary)
    }
}

// MARK: - Row

private struct TunnelRow: View {
    @EnvironmentObject private var viewModel: TunnelListViewModel
    let item: TunnelListItem

    var body: some View {
        HStack(spacing: 12) {
            StatusIndicator(state: item.state)
                .help(item.state.label)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                viewModel.toggle(tunnelID: item.id)
            } label: {
                Image(systemName: powerIcon)
                    .foregroundStyle(powerColor)
            }
            .buttonStyle(.borderless)
            .help(powerHelp)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        let kindLabel = item.kind.rawValue.uppercased()
        switch item.kind {
        case .dynamic:
            return "\(kindLabel)  \(item.listenSummary)"
        case .local, .remote:
            return "\(kindLabel)  \(item.listenSummary) → \(item.targetSummary)"
        }
    }

    private var powerIcon: String {
        switch item.state {
        case .disconnected: return "play.circle"
        case .connecting, .reconnecting: return "hourglass"
        case .connected: return "stop.circle"
        case .failed: return "arrow.clockwise.circle"
        }
    }

    private var powerColor: Color {
        switch item.state {
        case .disconnected: return .accentColor
        case .connecting, .reconnecting: return .yellow
        case .connected: return .green
        case .failed: return .red
        }
    }

    private var powerHelp: String {
        switch item.state {
        case .disconnected: return "Connect"
        case .connecting: return "Connecting… (click to cancel)"
        case .reconnecting: return "Reconnecting… (click to cancel)"
        case .connected: return "Disconnect"
        case .failed: return "Retry now"
        }
    }
}

// MARK: - Status indicator

/// 状态灯：`● / ○ / ⏳`，颜色遵循 [DESIGN §6.4 视觉规范](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L404-L409)。
struct StatusIndicator: View {
    let state: TunnelRuntimeState

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 10, height: 10)
            .overlay(
                Circle()
                    .strokeBorder(color.opacity(0.5), lineWidth: 1)
                    .scaleEffect(pulse ? 1.6 : 1.0)
                    .opacity(pulse ? 0 : 1)
                    .animation(pulse ? .easeOut(duration: 1.2).repeatForever(autoreverses: false) : .default, value: pulse)
            )
    }

    private var color: Color {
        switch state {
        case .connected: return .green
        case .connecting, .reconnecting: return .yellow
        case .failed: return .red
        case .disconnected: return .secondary
        }
    }

    private var pulse: Bool {
        switch state {
        case .connecting, .reconnecting: return true
        default: return false
        }
    }
}
