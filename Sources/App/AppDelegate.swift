import AppKit
import Logging

/// AppKit 层入口。承担应用生命周期钩子，与 SwiftUI 的 `@NSApplicationDelegateAdaptor` 挂钩。
///
/// **为什么把 shutdown 放这里而不是 `AppState` 的 `willTerminateNotification` observer**：
/// 原实现（Sprint 4 review #2）在主线程用 `DispatchSemaphore.wait(timeout: 5s)` 等待
/// `Task { @MainActor in await shutdown() }` 完成 —— 是**结构性死锁**：
/// - `willTerminate` 回调在主线程执行；
/// - `Task { @MainActor in ... }` 也要主线程调度；
/// - 主线程被 sem.wait 占死，Task 永远无法执行 → 只能靠 5s timeout 兜底，shutdown 实际未跑完。
///
/// AppKit 标准做法：用 `applicationShouldTerminate(_:)` + `.terminateLater` 异步返回，
/// 清理完成后调 `NSApp.reply(toApplicationShouldTerminate: true)`。
/// 期间主线程处于事件循环，AppKit 会自动 defer 真正退出。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(label: "com.mytunnel.app.delegate")

    /// shutdown 与 timeout 必须是两个独立 Task。`withTaskGroup` 在离开作用域前
    /// 会等待所有 child task 真正结束；若 shutdown 忽略取消，所谓的 5s 超时
    /// 仍会无限等待。独立 Task + MainActor 上的 one-shot gate 才能确保硬截止。
    private var shutdownTask: Task<Void, Never>?
    private var terminationTimeoutTask: Task<Void, Never>?
    private var isTerminationPending = false

    /// 由 `MyTunnelApp` 在启动时注入 —— 供 `applicationShouldTerminate` 调用 `shutdown()`。
    /// weak 引用避免与 `@StateObject` 的所有权环。
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.info("MyTunnel launched")
        NSApp.setActivationPolicy(.regular)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 应用即将退出。**异步**等待 [AppState.shutdown()](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/AppState.swift) 完成再放行。
    ///
    /// **契约**：返回 `.terminateLater` 后必须在某个点调用 `NSApp.reply(toApplicationShouldTerminate: true/false)`。
    /// 我们起 Task 异步 await shutdown()；主线程可继续跑事件循环，
    /// 因此没有死锁。
    ///
    /// **兜底**：给 5s 超时，防止 store / supervisor 卡住时无限期阻塞退出流程。
    /// 超时后按 `true` 放行，同 Sprint 4 前的行为一致，只不过现在是真的异步兜底而非死锁兜底。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState else {
            // AppState 未注入 —— 直接放行（极少见，通常是启动失败）。
            return .terminateNow
        }
        guard !isTerminationPending else {
            return .terminateLater
        }

        isTerminationPending = true
        shutdownTask = Task { [weak self, appState] in
            await appState.shutdown()
            self?.finishTermination(timedOut: false)
        }
        terminationTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                return
            }
            self?.finishTermination(timedOut: true)
        }
        return .terminateLater
    }

    /// MainActor 即 one-shot gate：shutdown / timeout 两路只有第一个能回复 AppKit。
    private func finishTermination(timedOut: Bool) {
        guard isTerminationPending else { return }
        isTerminationPending = false

        let shutdown = shutdownTask
        let timeout = terminationTimeoutTask
        shutdownTask = nil
        terminationTimeoutTask = nil
        shutdown?.cancel()
        timeout?.cancel()

        if timedOut {
            logger.warning("shutdown timed out after 5s; allowing AppKit to terminate")
        } else {
            logger.info("shutdown complete, replying to AppKit terminate")
        }
        NSApp.reply(toApplicationShouldTerminate: true)
    }
}
