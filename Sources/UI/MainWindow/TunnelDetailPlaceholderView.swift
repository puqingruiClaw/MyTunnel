import SwiftUI

struct TunnelDetailPlaceholderView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "network")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text("Select a tunnel")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Detail view will be implemented in Sprint 2")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
