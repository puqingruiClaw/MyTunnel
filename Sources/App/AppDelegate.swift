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
/// 把清理放到 detached Task 里跑，完成后调 `NSApp.reply(toApplicationShouldTerminate: true)`。
/// 期间主线程处于事件循环，AppKit 会自动 defer 真正退出。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(label: "com.mytunnel.app.delegate")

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
    /// 我们起 detached Task（**非 @MainActor 绑定**）异步 await shutdown()，其内部会切回
    /// MainActor 做实际清理；主线程可继续跑事件循环，因此没有死锁。
    ///
    /// **兜底**：给 5s 超时，防止 store / supervisor 卡住时无限期阻塞退出流程。
    /// 超时后按 `true` 放行，同 Sprint 4 前的行为一致，只不过现在是真的异步兜底而非死锁兜底。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let appState else {
            // AppState 未注入 —— 直接放行（极少见，通常是启动失败）。
            return .terminateNow
        }
        // Capture AppState strongly for the bounded shutdown operation. A weak
        // capture is backed by mutable storage; reading that storage from a
        // child task is rejected by strict concurrency checking as a race.
        Task.detached { [logger, appState] in
            // 5s 超时保险：与 stopAll 的实际耗时相比通常远超；只作为防卡死兜底。
            let deadline = Date().addingTimeInterval(5)
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await appState.shutdown()
                }
                group.addTask {
                    // Timer-based 兜底：即便 shutdown 卡住，也在 5s 后放行进程退出。
                    // 用 sleep 而非 dispatch queue：sleep 会响应外部 cancel。
                    let ns = UInt64(max(0, deadline.timeIntervalSinceNow) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: ns)
                }
                // 任一先完成即可（TaskGroup 允许取消其它任务）
                await group.next()
                group.cancelAll()
            }
            logger.info("shutdown complete, replying to AppKit terminate")
            // 必须回到主线程通知 AppKit 继续退出流程
            await MainActor.run {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}
