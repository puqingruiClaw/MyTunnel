import SwiftUI

struct SidebarView: View {
    var body: some View {
        List {
            Section("Groups") {
                Label("All", systemImage: "tray.full")
                Label("Connected", systemImage: "dot.radiowaves.left.and.right")
                Label("Favorites", systemImage: "star")
            }
            Section("Tags") {
                Label("dev", systemImage: "tag")
                Label("prod", systemImage: "tag")
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 160)
    }
}
