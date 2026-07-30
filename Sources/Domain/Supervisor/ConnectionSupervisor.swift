import Foundation
import Logging
import MyTunnelSSH

// MARK: - Engine factory

/// SSH 引擎工厂 —— 每次连接尝试都需要**新建**一个引擎实例。
///
/// **为什么每次新建**：与 [LibSSH2Engine T2.5 契约](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/LibSSH2Engine.swift) 对齐 ——
/// `connect-after-disconnect` 被强制拒绝，避免 half-open state 的诊断困难。
///
/// **Sendable 闭包**：Supervisor 是 actor，工厂闭包会被跨 isolation 调用 —— 编译期就要求 Sendable。
public typealias SSHEngineFactory = @Sendable () -> any SSHEngine

// MARK: - ConnectionSupervisor

/// 单条隧道的生命周期管家。
///
/// **职责**：
/// 1. 消费 [Tunnel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 配置 + [CredentialService](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 凭证 + [SSHEngine](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift) 引擎，运行 [DESIGN §4.4 状态机](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L230-L248)；
/// 2. 失败时按 [ReconnectPolicy](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/ReconnectPolicy.swift) 决定重连 or 放弃；
/// 3. 向外广播 [SupervisorEvent](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/TunnelRuntimeState.swift) 给 UI 层与遥测。
///
/// **不做的事**：
/// - CRUD Tunnel（走 [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift)）；
/// - UI 弹窗（走 [CredentialPromptProviding](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift)）；
/// - 多隧道协调（走 T2.7 `TunnelManager`）。
///
/// **为什么是 actor**：
/// - `start / stop / retryNow / currentState` 天然需要串行化 —— 用户可能在同一时刻并发点击"启动"和"停止"；
/// - 内部维护的可变状态（`state / attemptCount / runTask / engine / policy`）都必须 actor-isolated；
/// - 后台重连循环是长跑 `Task { }`，只有 actor 边界能安全地让它 mutate 状态。
public actor ConnectionSupervisor {

    // MARK: Public read-only view

    public nonisolated let tunnelID: UUID

    public nonisolated var events: AsyncStream<SupervisorEvent> { eventStream }

    /// 当前状态快照。外部只能观察，不能直接改。
    public private(set) var state: TunnelRuntimeState = .disconnected

    // MARK: Dependencies

    private let credentialService: CredentialService
    private let store: SwiftDataStore
    private let engineFactory: SSHEngineFactory
    private let policy: ReconnectPolicy
    private let logger: Logger
    private let hostKeyPolicy: SSHHostKeyPolicy

    // MARK: Event stream

    private nonisolated let eventStream: AsyncStream<SupervisorEvent>
    private nonisolated let eventContinuation: AsyncStream<SupervisorEvent>.Continuation

    // MARK: Runtime state

    /// 主循环 task。`start()` 后持有；`stop()` cancel 它。
    /// 让主循环 own 一切内部资源（engine、engineEventForwarder），
    /// 保证 cancel 一次 = 清理一次，不会漏 leak。
    private var runTask: Task<Void, Never>?

    /// 当前正在运行的引擎实例。仅在 `.connecting` / `.connected` 阶段非空。
    /// 每次 runOnce 都换新（配合 T2.5 connect-after-disconnect 强拒绝）。
    private var engine: (any SSHEngine)?

    /// 事件转发 Task —— 把 engine.events 桥到 supervisor.events 的中转。
    private var engineEventForwarder: Task<Void, Never>?

    /// 用于 `retryNow()` 打断 backoff sleep 的 continuation。
    /// nil = 当前不在 sleeping；非 nil = 主循环正卡在 `withCheckedContinuation`。
    private var backoffWaker: CheckedContinuation<Void, Never>?

    /// 累计尝试次数（跨多次 runOnce）。首次 start 时归零。
    private var attemptCount: Int = 0

    /// 若为 true，本轮 backoff 是被 retryNow() 打断而非到时间。
    /// 用于区分"主动触发"vs"到点自然唤醒"，避免 retryNow 冗余进入 giveUp 分支。
    private var wokenByRetryNow: Bool = false

    // MARK: Init

    public init(
        tunnelID: UUID,
        credentialService: CredentialService,
        store: SwiftDataStore,
        engineFactory: @escaping SSHEngineFactory,
        policy: ReconnectPolicy = ExponentialBackoffPolicy(),
        hostKeyPolicy: SSHHostKeyPolicy = .allowAny,
        logger: Logger = Logger(label: "com.mytunnel.supervisor")
    ) {
        self.tunnelID = tunnelID
        self.credentialService = credentialService
        self.store = store
        self.engineFactory = engineFactory
        self.policy = policy
        self.hostKeyPolicy = hostKeyPolicy
        self.logger = logger

        var localCont: AsyncStream<SupervisorEvent>.Continuation!
        self.eventStream = AsyncStream { cont in localCont = cont }
        self.eventContinuation = localCont
    }

    deinit {
        // 同步兜底 —— 与 T2.5 [LibSSH2Engine.deinit](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/LibSSH2Engine.swift) 同款思路：
        // 只做同步能做的（cancel task + finish continuation）；async 清理由调用方 stop() 负责。
        runTask?.cancel()
        engineEventForwarder?.cancel()
        eventContinuation.finish()
    }

    // MARK: - Public API

    /// 启动（幂等）。已在跑就直接返回；否则从 `.disconnected` / `.failed` 转到 `.connecting` 并开跑。
    public func start() {
        guard runTask == nil else {
            logger.debug("start() ignored: already running (state=\(state.label))")
            return
        }
        attemptCount = 0
        runTask = Task { [weak self] in
            await self?.runLoop()
        }
    }

    /// 停止（幂等）。cancel 主循环、断开引擎、状态转 `.disconnected`。
    ///
    /// **await 直到清理完成**：调用方可以 `await stop()` 后立即 `start()`，
    /// 不会有 half-open state（老 engine 还在跑 keep-alive 之类的）。
    public func stop() async {
        // 幂等：已经停了直接返回
        guard runTask != nil || engine != nil else {
            logger.debug("stop() ignored: nothing running")
            // 保底：即使 runTask == nil，state 若停在 .failed 也保持不动 —— stop 只处理"活着的"
            return
        }

        logger.debug("stop() invoked (state=\(state.label))")
        let previous = state
        // 先把 waker 唤醒（若在 backoff 里）—— 让主循环走到 cancel 检查点
        wakeBackoff()
        runTask?.cancel()
        // 等主循环退出。runTask 里 runOnce 的 do/catch 会 await cleanupEngine，
        // 因此 await runTask.value 返回时，前一次尝试的引擎必已完成 disconnect。
        _ = await runTask?.value
        runTask = nil

        // 防御性兜底：正常路径下 runOnce 已经清完 engine（置 nil）；
        // 保留此分支以防将来重构漏清引擎。
        if let e = engine {
            await e.disconnect()
            engine = nil
        }
        engineEventForwarder?.cancel()
        engineEventForwarder = nil

        // 明确迁移到 .disconnected（stop 是用户明确意图，不该留在 .failed 或 .reconnecting）
        transition(to: .disconnected, from: previous)
    }

    /// 从 `.failed` 或 `.reconnecting` 立即触发下一次连接尝试。
    /// - 在 `.reconnecting`：打断 backoff，立刻重连。
    /// - 在 `.failed`：重启主循环。
    /// - 其他状态：no-op。
    public func retryNow() {
        switch state {
        case .reconnecting:
            logger.debug("retryNow(): waking backoff")
            wokenByRetryNow = true
            wakeBackoff()

        case .failed:
            logger.debug("retryNow(): restarting from .failed")
            // 相当于一次 fresh start，不清 attemptCount —— 用户明确知道自己在重试
            runTask = Task { [weak self] in
                await self?.runLoop()
            }

        case .disconnected, .connecting, .connected:
            logger.debug("retryNow() ignored: state=\(state.label)")
        }
    }

    // MARK: - Main run loop

    /// 主循环：一直尝试连接，直到 `.connected` 后停在事件监听里，
    /// 或者被 `stop()` cancel、或被策略判定 `.giveUp`。
    private func runLoop() async {
        while !Task.isCancelled {
            // 1) 单次尝试
            let outcome: RunOutcome
            do {
                try await runOnce()
                outcome = .connectedThenExited  // engine 主动断开或 forward 全关
            } catch is CancellationError {
                logger.debug("runLoop: cancelled")
                return
            } catch let err as SSHEngineError {
                outcome = .engineError(err)
            } catch let err as CredentialServiceError {
                outcome = .engineError(.unexpected("credential: \(err.localizedDescription)"))
            } catch let err as SSHConfigBuildError {
                outcome = .engineError(.unexpected("config: \(err.localizedDescription)"))
            } catch {
                outcome = .engineError(.unexpected(String(describing: error)))
            }

            if Task.isCancelled { return }

            // 2) 决策
            let (autoReconnect, maxRetries) = await loadRetryConfig()
            let error: SSHEngineError
            switch outcome {
            case .connectedThenExited:
                // 引擎自然结束（远端断开 / 网络断） —— 也当"失败"处理，走策略
                error = .unexpected("engine disconnected")
            case .engineError(let e):
                error = e
            }

            attemptCount += 1
            let decision = policy.nextDecision(
                attempt: attemptCount,
                error: error,
                autoReconnect: autoReconnect,
                maxRetries: maxRetries
            )

            switch decision {
            case .giveUp:
                let prev = state
                transition(to: .failed(error, attempts: attemptCount), from: prev)
                emit(.gaveUp(lastError: error, totalAttempts: attemptCount))
                return

            case .retry(let delay):
                let waitUntil = Date().addingTimeInterval(delay)
                let prev = state
                transition(
                    to: .reconnecting(attempt: attemptCount, nextAttemptAt: waitUntil, lastError: error),
                    from: prev
                )
                emit(.reconnectScheduled(attempt: attemptCount, delay: delay))
                await sleepWithWaker(seconds: delay)
                if Task.isCancelled { return }
                // 循环回顶继续下一次 runOnce
            }
        }
    }

    /// 单次连接尝试。抛错交给 runLoop 处理策略。
    ///
    /// **清理契约**：无论 connect / awaitEngineTermination 走哪条分支，
    /// 本函数返回前必定完成引擎 disconnect —— 这样 `stop()` 的 `await runTask?.value`
    /// 一旦返回，就保证不会有孤儿引擎在后台跑（对齐 T2.5 connect-after-disconnect 强拒绝的语义）。
    private func runOnce() async throws {
        let previous = state
        transition(to: .connecting, from: previous)

        // 1) 凭证
        let credential = try await credentialService.fetchCredential(tunnelID: tunnelID)

        // 2) Tunnel + config
        let tunnel = try await store.fetchTunnel(id: tunnelID)
        let config = try SSHConfigBuilder.build(
            tunnel: tunnel,
            credential: credential,
            hostKeyPolicy: hostKeyPolicy
        )

        // 3) 引擎新建 —— 与 T2.5 契约配套
        let e = engineFactory()
        engine = e

        // 4) 桥接事件流 —— engine.events 是 nonisolated，直接 iterate
        let stream = e.events
        engineEventForwarder = Task { [weak self] in
            for await ev in stream {
                await self?.forwardEngineEvent(ev)
            }
        }

        // 5) 连接 + 监听生命周期；不管抛不抛错，最终都要 await 引擎 disconnect。
        //    不能用 `defer` —— defer 内无法 await，之前用 detached Task 做 disconnect
        //    会绕过 runTask 的 await 屏障，让 stop() 提前返回而引擎仍在异步 tear down。
        do {
            try await e.connect(config)

            // 6) 连接成功 → .connected
            let preConnected = state
            transition(to: .connected, from: preConnected)
            attemptCount = 0  // 成功后重置尝试计数，为下次断线重连做准备

            // 7) 停在这里监听引擎生命周期 —— 等引擎的 disconnected 事件或 cancel
            try await awaitEngineTermination()
        } catch {
            await cleanupEngine(e)
            throw error
        }

        await cleanupEngine(e)
    }

    /// 同步清理引擎与事件转发器 —— runOnce 主体在成功/失败两条路径末尾都会调用。
    /// **不吞异常**：disconnect 本身不 throws（`any SSHEngine` 协议约束），
    /// 内部实现若失败会通过 engine.events 广播 `.failed`，与本函数职责分离。
    private func cleanupEngine(_ e: any SSHEngine) async {
        engineEventForwarder?.cancel()
        engineEventForwarder = nil
        await e.disconnect()
        // 仅当仍指向同一实例时才置 nil —— 极端并发下（理论上被 actor 隔离，实际很难触发）
        // 避免误清后来 runOnce 已经装填的新引擎引用。
        if engine === e {
            engine = nil
        }
    }

    // MARK: - Engine event bridge

    /// engine.events 每来一条就调用此处；主要工作：
    /// 1. 透传广播 `.engineEvent`；
    /// 2. 若是 `.disconnected` / `.failed` 则唤醒 `awaitEngineTermination`。
    private func forwardEngineEvent(_ ev: SSHEngineEvent) {
        emit(.engineEvent(ev))
        switch ev {
        case .disconnected, .failed:
            wakeEngineTermination()
        default:
            break
        }
    }

    /// engine 结束（disconnected/failed）时的唤醒器。
    private var terminationWaker: CheckedContinuation<Void, Error>?

    private func awaitEngineTermination() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.terminationWaker = cont
            }
        } onCancel: {
            // Task cancel → 让 waiter 抛 CancellationError
            Task { [weak self] in await self?.abortEngineTermination() }
        }
    }

    private func wakeEngineTermination() {
        guard let w = terminationWaker else { return }
        terminationWaker = nil
        w.resume()
    }

    private func abortEngineTermination() {
        guard let w = terminationWaker else { return }
        terminationWaker = nil
        w.resume(throwing: CancellationError())
    }

    // MARK: - Backoff sleep with wake support

    /// 睡指定时长，但可被 `retryNow()` 或 Task cancel 提前唤醒。
    private func sleepWithWaker(seconds: TimeInterval) async {
        wokenByRetryNow = false
        // 起一个定时器 Task —— 到点自己唤醒 waker
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            await self?.wakeBackoff()
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                self.backoffWaker = cont
            }
        } onCancel: {
            Task { [weak self] in await self?.wakeBackoff() }
        }
        timer.cancel()
    }

    private func wakeBackoff() {
        guard let w = backoffWaker else { return }
        backoffWaker = nil
        w.resume()
    }

    // MARK: - Helpers

    /// 从 store 拿 autoReconnect / maxRetries；出错就当保守值（不自动重连）。
    private func loadRetryConfig() async -> (autoReconnect: Bool, maxRetries: Int) {
        do {
            let t = try await store.fetchTunnel(id: tunnelID)
            return (t.autoReconnect, t.maxRetries)
        } catch {
            logger.warning("loadRetryConfig failed: \(error) — falling back to no-retry")
            return (false, 0)
        }
    }

    private func transition(to next: TunnelRuntimeState, from previous: TunnelRuntimeState) {
        guard next != previous else { return }
        state = next
        logger.debug("state: \(previous.label) → \(next.label)")
        emit(.stateChanged(from: previous, to: next))
    }

    private func emit(_ event: SupervisorEvent) {
        eventContinuation.yield(event)
    }

    // MARK: - Nested

    private enum RunOutcome {
        case connectedThenExited
        case engineError(SSHEngineError)
    }
}
