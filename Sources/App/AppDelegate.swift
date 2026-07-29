import AppKit
import Logging

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(label: "com.mytunnel.app.delegate")

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.info("MyTunnel launched")
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
