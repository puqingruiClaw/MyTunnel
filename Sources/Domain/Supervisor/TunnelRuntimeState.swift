import Foundation
import MyTunnelSSH

// MARK: - TunnelRuntimeState

/// 单条隧道的运行时状态。与 [DESIGN §4.4 状态机](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L230-L248) 严格 1:1。
///
/// **为什么 5 态而非 4 态**：DESIGN 原图里 `Idle → Connecting → Connected → Reconnecting/Failed`
/// 已经收敛过；我们把 `Idle` 精确命名为 `disconnected`（与 `SSHEngineEvent.disconnected`
/// 对齐），去掉"是否运行过"的隐式区别 —— 状态迁移只关心"此刻在哪儿"，不关心"来自哪儿"。
///
/// **`Equatable` 的语义**：`.failed(error)` 与 `.reconnecting(attempt, ...)` 里的 associated value
/// 参与相等比较；单测断言状态迁移序列时会用到。`SSHEngineError` 已 `Equatable`，`Date` 天然 `Equatable`。
public enum TunnelRuntimeState: Equatable, Sendable {
    /// 未在运行 —— 初始态 / `stop()` 后 / `failed` 之后用户点了"重置"。
    case disconnected

    /// 正在建立连接（fetch credential → resolve endpoint → engine.connect）。
    case connecting

    /// SSH 会话已建立、所有 forwarding 已 listen。
    case connected

    /// 上一次运行失败但**仍在自动重连窗口内**。
    /// - `attempt`: 已尝试次数（从 1 开始，1 = 首次失败后开始的第一次重连）
    /// - `nextAttemptAt`: 下一次重连预定时间（UI 可显示倒计时）
    /// - `lastError`: 触发本次进入 reconnecting 的错误
    case reconnecting(attempt: Int, nextAttemptAt: Date, lastError: SSHEngineError)

    /// 终态失败：`maxRetries` 用尽 / `.hostKeyMismatch` 等**不重试**类错误 / `retryNow()` 前的等待。
    /// 需要用户显式 `retryNow()` 或 `stop()` 才能离开。
    case failed(SSHEngineError, attempts: Int)
}

public extension TunnelRuntimeState {
    /// 便于 UI 层做 switch 时快速拿"当前是否在跑"。
    var isActive: Bool {
        switch self {
        case .connecting, .connected, .reconnecting:
            return true
        case .disconnected, .failed:
            return false
        }
    }

    /// 便于日志与断言。
    var label: String {
        switch self {
        case .disconnected: return "disconnected"
        case .connecting: return "connecting"
        case .connected: return "connected"
        case .reconnecting(let n, _, _): return "reconnecting(attempt=\(n))"
        case .failed(_, let n): return "failed(attempts=\(n))"
        }
    }
}

// MARK: - SupervisorEvent

/// [ConnectionSupervisor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/ConnectionSupervisor.swift) 对外广播的事件流。
///
/// **为什么再套一层 event 而不是直接暴露 SSHEngineEvent**：
/// - `SSHEngineEvent` 只描述"这一次尝试内部发生了什么"；`SupervisorEvent` 描述"这条隧道整体
///   经历了什么"（含跨尝试的重连、退避、最终 give up）。
/// - UI 只想知道"状态灯该显示什么颜色"—— `stateChanged` 是它唯一必订的事件；其他事件是诊断辅助。
/// - 保留 `.engineEvent` 透传保证需要精细排查的场景（日志、遥测）不丢信息。
public enum SupervisorEvent: Sendable, Equatable {
    /// 状态迁移。这是 UI 主要订阅的事件。
    case stateChanged(from: TunnelRuntimeState, to: TunnelRuntimeState)

    /// 底层引擎事件透传（诊断 / 遥测用）。UI 层可以忽略。
    case engineEvent(SSHEngineEvent)

    /// 计划下一次重连（进入 `.reconnecting` 之后立即发一次，配合 UI 显示倒计时）。
    case reconnectScheduled(attempt: Int, delay: TimeInterval)

    /// 到达 `maxRetries` 上限或遇到不可重试错误，放弃自动重连（此时状态已经是 `.failed`）。
    case gaveUp(lastError: SSHEngineError, totalAttempts: Int)

    /// **T4.1** 网络不可达，主循环停在 pause-gate。状态**不变**（通常保持 `.reconnecting`）。
    /// UI 侧可显示"离线，等待网络恢复"的横幅。
    case networkPaused

    /// **T4.1** 网络恢复，主循环从 pause-gate 释放，即将开始下一次 runOnce。
    case networkResumed
}
