import SwiftUI
import Logging
import MyTunnelUI
import MyTunnelDomain
import MyTunnelPlatform

@main
struct MyTunnelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    init() {
        LoggingSystem.bootstrap { label in
            var handler = StreamLogHandler.standardOutput(label: label)
            handler.logLevel = .debug
            return handler
        }
    }

    var body: some Scene {
        WindowGroup("MyTunnel") {
            MainWindowView(editorBackendProvider: { [appState] in appState.editorBackend })
                .environmentObject(appState)
                .environmentObject(appState.viewModel)
                .frame(minWidth: 820, minHeight: 520)
                .task { await appState.bootstrap() }
        }
        .commands {
            CommandGroup(replacing: .newItem) { }
        }

        MenuBarExtra {
            MenuBarContentView()
                .environmentObject(appState)
                .environmentObject(appState.viewModel)
        } label: {
            Image(systemName: "network")
        }
        .menuBarExtraStyle(.window)
    }
}
