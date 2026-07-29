import SwiftUI
import MyTunnelDomain

struct TunnelListView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Tunnels")
                    .font(.title2.bold())
                Spacer()
                Button {
                    // S0 stub - editor coming in Sprint 2
                } label: {
                    Label("New", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(true)
                .help("Coming in Sprint 2")
            }
            .padding()

            Divider()

            List(TunnelStub.sample) { tunnel in
                TunnelRow(tunnel: tunnel)
            }
            .listStyle(.inset)
        }
        .frame(minWidth: 320)
    }
}

private struct TunnelRow: View {
    let tunnel: TunnelStub

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(statusColor)
                .frame(width: 10, height: 10)

            VStack(alignment: .leading) {
                Text(tunnel.name).font(.headline)
                Text("\(tunnel.kind.rawValue.uppercased())  \(tunnel.listen) → \(tunnel.target)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private var statusColor: Color {
        switch tunnel.status {
        case .connected: return .green
        case .connecting, .reconnecting: return .yellow
        case .failed: return .red
        case .idle: return .secondary
        }
    }
}
