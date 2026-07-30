import SwiftUI
import AppKit
import MyTunnelDomain

/// 菜单栏弹出面板。
///
/// **本 sprint 范围**：与主窗口共用 [TunnelListViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift) —— 显示活动数量 +
/// 隧道列表（只读概览）。完整的菜单栏交互（快速 toggle、退出）在 [T4.1](file:///Users/puqingrui/workspace/Projects/MyTunnel/PLAN.md#L170-L170) 展开。
public struct MenuBarContentView: View {
    @EnvironmentObject private var viewModel: TunnelListViewModel

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            body_content
            Divider()
            footer
        }
        .frame(width: 300)
    }

    private var header: some View {
        HStack {
            Image(systemName: "network")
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

    @ViewBuilder
    private var body_content: some View {
        if viewModel.items.isEmpty {
            Text("No tunnels")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(12)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(viewModel.items) { item in
                    HStack {
                        Circle()
                            .fill(color(for: item.state))
                            .frame(width: 8, height: 8)
                        Text(item.name)
                            .lineLimit(1)
                        Spacer()
                        Text(item.kind.rawValue.uppercased())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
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
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.title == "MyTunnel" {
            window.makeKeyAndOrderFront(nil)
            return
        }
    }
}
