import SwiftUI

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
