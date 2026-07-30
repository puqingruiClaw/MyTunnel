import Foundation
import MyTunnelSSH

// MARK: - ReconnectDecision

/// 单次失败后的重试决策。
///
/// **为什么设计成"策略对象返回决策 + Supervisor 消费决策"而不是"策略对象自己等**：
/// - 便于测试：单测传注入的策略可以立即返回 `.retry(delay: 0)`，避免真实等待；
/// - 单一职责：策略只回答"要不要重试 / 等多久 / 已计过多少次"；执行 sleep + cancel 由 Supervisor 掌控；
/// - 状态无关：策略是纯函数，同一 `(attempt, error)` 输入永远得同一输出（除非策略内部有 RNG，
///   见 [ExponentialBackoffPolicy](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/ReconnectPolicy.swift) 的 jitter 处理）。
public enum ReconnectDecision: Equatable, Sendable {
    /// 进入 `.reconnecting`，等待 `delay` 秒后重连。
    case retry(delay: TimeInterval)
    /// 放弃自动重连（Supervisor 会写 `.failed`，等用户手动 `retryNow()`）。
    case giveUp
}

// MARK: - ReconnectPolicy

/// 重连策略协议 —— Sprint S4 的 [ReconnectPolicy](file:///Users/puqingrui/workspace/Projects/MyTunnel/PLAN.md#L172-L172)
/// 会有更丰富的实现（网络可达性联动等）；T2.6 先立骨架 + 默认实现。
///
/// **契约**：
/// - `nextDecision(attempt:error:autoReconnect:maxRetries:)` 在**每次**失败后调用一次；
/// - `attempt` 从 1 开始（第一次失败后调用时 attempt=1）；
/// - 不可重试错误（`.hostKeyMismatch` / `.authenticationFailed` 等）由策略自己甄别，
///   建议返回 `.giveUp`；Supervisor 侧不做额外过滤，尊重策略决定；
/// - `maxRetries == 0` 语义**沿用** [Tunnel.maxRetries](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift#L50-L51) 注释：**无限**重试；
/// - `autoReconnect == false` 强制 `.giveUp`，不管其他参数。
public protocol ReconnectPolicy: Sendable {
    func nextDecision(
        attempt: Int,
        error: SSHEngineError,
        autoReconnect: Bool,
        maxRetries: Int
    ) -> ReconnectDecision
}

// MARK: - ExponentialBackoffPolicy

/// 指数退避 + jitter 的默认策略。参数与 [PLAN T4.3](file:///Users/puqingrui/workspace/Projects/MyTunnel/PLAN.md#L172-L172)
/// "指数退避 1s→60s，可配置" 对齐。
///
/// **算法**：
/// - `base * 2^(attempt-1)`，clamp 到 `[base, max]`；
/// - 叠 `[0, jitterRatio * delay]` 均匀 jitter，避免"雷群效应"（thundering herd —
///   同时断线的一堆隧道在同一时刻齐涌回重连）。
///
/// **不可重试错误名单**：直接返回 `.giveUp`。这些错误再重试也无意义：
/// - `.hostKeyMismatch` —— 密钥被替换，安全事件；
/// - `.authenticationFailed` —— 密码/私钥错，自动重试只会锁账户；
/// - `.libraryNotAvailable` —— 库都加载不了，重试同一次也起不来；
/// - `.notImplemented` —— 功能没做，永远都没做。
///
/// **可重试错误**：`.connectFailed / .handshakeFailed / .forwardFailed / .processFailed / .unexpected / .invalidEndpoint`
/// —— 都可能是瞬时网络问题、DNS 抖动、对端重启，值得再试。
public struct ExponentialBackoffPolicy: ReconnectPolicy {

    public let base: TimeInterval
    public let max: TimeInterval
    public let jitterRatio: Double

    /// 便于测试注入固定 RNG。生产用 `SystemRandomNumberGenerator`。
    /// 使用 `@Sendable () -> Double` 而非 `RandomNumberGenerator` 是因为
    /// `RandomNumberGenerator` 不是 `Sendable`（其 `next()` 是 mutating）。
    private let randomUnit: @Sendable () -> Double

    public init(
        base: TimeInterval = 1,
        max: TimeInterval = 60,
        jitterRatio: Double = 0.2,
        randomUnit: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) }
    ) {
        self.base = base
        self.max = max
        self.jitterRatio = jitterRatio
        self.randomUnit = randomUnit
    }

    public func nextDecision(
        attempt: Int,
        error: SSHEngineError,
        autoReconnect: Bool,
        maxRetries: Int
    ) -> ReconnectDecision {
        guard autoReconnect else { return .giveUp }
        if Self.isTerminal(error) { return .giveUp }
        // maxRetries == 0 → 无限；否则严格 attempt > maxRetries 才停
        if maxRetries > 0 && attempt > maxRetries { return .giveUp }

        let exp = base * pow(2.0, Double(attempt - 1))
        let clamped = Swift.min(Swift.max(exp, base), max)
        let jitter = clamped * jitterRatio * randomUnit()
        return .retry(delay: clamped + jitter)
    }

    /// 显式清单 —— 用 switch 强制 case 补全，加了新 case 编译期就会提示。
    static func isTerminal(_ error: SSHEngineError) -> Bool {
        switch error {
        case .hostKeyMismatch,
             .authenticationFailed,
             .libraryNotAvailable,
             .notImplemented:
            return true
        case .invalidEndpoint,
             .connectFailed,
             .handshakeFailed,
             .forwardFailed,
             .processFailed,
             .unexpected:
            return false
        }
    }
}
