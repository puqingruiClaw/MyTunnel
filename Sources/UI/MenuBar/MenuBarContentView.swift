import SwiftUI
import AppKit
import MyTunnelDomain

public struct MenuBarContentView: View {
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "network")
                Text("MyTunnel")
                    .font(.headline)
                Spacer()
                Text("0 active")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                ForEach(TunnelStub.sample) { tunnel in
                    HStack {
                        Circle().fill(Color.secondary).frame(width: 8, height: 8)
                        Text(tunnel.name)
                        Spacer()
                        Text(tunnel.kind.rawValue.uppercased())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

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
        .frame(width: 280)
    }

    private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.title == "MyTunnel" {
            window.makeKeyAndOrderFront(nil)
            return
        }
    }
}
