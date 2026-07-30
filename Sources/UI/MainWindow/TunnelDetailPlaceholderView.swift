import SwiftUI
import MyTunnelDomain

/// 主窗口右侧 Detail 面板。
///
/// **对应** [DESIGN §6.2 UI 草图](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L379-L394)：
/// ```
/// ─── Detail ───
/// bastion.prod → jump.prod → mysql.internal
/// Status: Connected · Uptime 02:14:33
/// Traffic: ▲ 3.4 MB  ▼ 12.1 MB
/// [Log]
/// ```
///
/// **本 sprint 范围**：
/// - 无选中 → 空状态图；
/// - 有选中 → 显示 name / kind / 绑定 / 状态 + 主动作按钮（Connect/Disconnect/Retry）。
/// - Traffic / Uptime / Log 面板留待后续 sprint（T5.4 日志窗口 / T4 Beta 阶段）。
public struct TunnelDetailPlaceholderView: View {
    @EnvironmentObject private var viewModel: TunnelListViewModel

    public init() {}

    public var body: some View {
        if let item = selectedItem {
            detail(for: item)
        } else {
            placeholder
        }
    }

    private var selectedItem: TunnelListItem? {
        guard let id = viewModel.selection else { return nil }
        return viewModel.items.first(where: { $0.id == id })
    }

    private var placeholder: some View {
        VStack(spacing: 16) {
            Image(systemName: "network")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text("Select a tunnel")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Details will appear here")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func detail(for item: TunnelListItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            header(item: item)
            Divider()
            infoGrid(item: item)
            Divider()
            actions(item: item)
            Spacer()
            futurePanels
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(item: TunnelListItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            StatusIndicator(state: item.state)
            VStack(alignment: .leading) {
                Text(item.name).font(.title2.bold())
                Text(item.kind.rawValue.uppercased())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(item.state.label)
                .font(.caption)
                .foregroundStyle(stateColor(item.state))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(stateColor(item.state).opacity(0.15), in: Capsule())
        }
    }

    private func infoGrid(item: TunnelListItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            row(label: "Listen", value: item.listenSummary)
            row(label: "Target", value: item.targetSummary)
        }
    }

    private func row(label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            Text(value)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
        }
    }

    private func actions(item: TunnelListItem) -> some View {
        HStack {
            primaryButton(for: item)
            if case .failed = item.state {
                Button("Stop") { viewModel.stop(tunnelID: item.id) }
                    .buttonStyle(.bordered)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func primaryButton(for item: TunnelListItem) -> some View {
        switch item.state {
        case .disconnected:
            Button {
                viewModel.start(tunnelID: item.id)
            } label: {
                Label("Connect", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
        case .connecting, .reconnecting:
            Button {
                viewModel.stop(tunnelID: item.id)
            } label: {
                Label("Cancel", systemImage: "xmark.circle")
            }
            .buttonStyle(.bordered)
        case .connected:
            Button {
                viewModel.stop(tunnelID: item.id)
            } label: {
                Label("Disconnect", systemImage: "stop.fill")
            }
            .buttonStyle(.bordered)
        case .failed:
            Button {
                viewModel.retryNow(tunnelID: item.id)
            } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var futurePanels: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Traffic / Uptime / Log")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Coming in later sprints (T4.x / T5.4)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func stateColor(_ state: TunnelRuntimeState) -> Color {
        switch state {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .failed: return .red
        case .disconnected: return .secondary
        }
    }
}
