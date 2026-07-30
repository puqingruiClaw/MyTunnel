import Foundation
import Network
// 只精确导入 OSAllocatedUnfairLock，避免 os.Logger 与 swift-log 的 Logging.Logger 撞名。
import struct os.OSAllocatedUnfairLock
import Logging

// MARK: - NetworkReachability

/// 网络可达性快照。
///
/// **为什么单独建 struct 而不是直接抛 `NWPath`**：`NWPath` 不 `Sendable`、生命周期绑定
/// `NWPathMonitor`，跨 actor 传递会踩隔离警告。把关心的字段拍平成值类型，
/// UI 与 supervisor 都能安全消费。
public struct NetworkReachability: Sendable, Equatable {
    /// `path.status == .satisfied` —— 至少有一条可用链路。
    public let isReachable: Bool
    /// 便捷派生：主要接口是否 WiFi / Wired / Cellular；诊断日志使用。
    public let interfaceHint: String

    public init(isReachable: Bool, interfaceHint: String) {
        self.isReachable = isReachable
        self.interfaceHint = interfaceHint
    }

    /// 系统启动前的默认值 —— 乐观假设有网，避免"启动的一瞬间 supervisor 把所有隧道暂停"。
    public static let unknown = NetworkReachability(isReachable: true, interfaceHint: "unknown")
}

// MARK: - NetworkMonitoring

/// 网络监控抽象 —— 为了让 [TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) 在单测里能注入 mock。
///
/// **契约**：
/// - `subscribe()` 每次调用返回一条**独立**的 AsyncStream —— fan-out 广播语义，
///   多个订阅者（AppState UI 桥、TunnelManager 网络分发）互不抢占事件；
/// - `current` 返回**最近一次**观测；启动前给 [.unknown](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Network/NetworkMonitor.swift)；
/// - 生命周期：实现方在 init 时立即启动、在 deinit / 显式 `stop()` 时释放 NWPathMonitor 资源。
///
/// **为什么不是 `var events`**：AsyncStream 是单播——同一条 stream 被两处 `for await`
/// 会互相抢事件（Sprint 4 review 发现的 critical 缺陷）。改成工厂方法后每个订阅者
/// 拿自己的 stream，NetworkMonitor 内部广播时依次 yield 到全部 continuation。
public protocol NetworkMonitoring: AnyObject, Sendable {
    func subscribe() async -> AsyncStream<NetworkReachability>
    func current() async -> NetworkReachability
    func stop() async
}

// MARK: - NetworkMonitor

/// 基于 [NWPathMonitor](https://developer.apple.com/documentation/network/nwpathmonitor) 的生产实现。
///
/// **为什么是 actor**：`NWPathMonitor.pathUpdateHandler` 会在后台 dispatch queue 里被调用，
/// 内部要更新 `current` + 向 event stream `yield` —— 都得在同一个隔离域里做才不会
/// 与外部 `stop()` / `current()` 并发冲突。
///
/// **为什么内部保留 NSLock**：`NWPathMonitor.start(queue:)` 的回调不能直接切到 actor
/// 上下文（它是 `@Sendable ((NWPath) -> Void)` 但触发点不在 actor 内部）；
/// 我们用一个内部同步锁来串行化 monitor 侧的 mutation，然后再通过 `Task` 转到 actor
/// 边界内做事件广播。
public actor NetworkMonitor: NetworkMonitoring {

    // MARK: Public

    /// 每次订阅返回一条**独立**的 AsyncStream；广播时会依次向所有订阅者 yield。
    ///
    /// **onTermination**：AsyncStream 的消费者（Task）被 cancel 时会触发 `.terminated`；
    /// 用它把自己从广播表移除，避免向已死掉的 continuation yield（虽然 yield 到已完成的
    /// continuation 是 no-op，但保留死条目会让广播开销和内存双双增长）。
    public func subscribe() -> AsyncStream<NetworkReachability> {
        let id = UUID()
        // AsyncStream 的构造闭包**同步**执行，因此可以捕获 pendingCont 出来。
        var pendingCont: AsyncStream<NetworkReachability>.Continuation!
        let stream = AsyncStream<NetworkReachability> { cont in
            pendingCont = cont
        }
        // 冻结为 let 后再让 @Sendable onTermination 闭包捕获 —— 满足 Swift 6 严格并发。
        let cont = pendingCont!
        // 已经在 actor 内部（此方法是 actor-isolated），可以直接安全 mutate 状态。
        cont.onTermination = { [weak self] _ in
            guard let self else { return }
            // onTermination 会在任意队列被调，跳回 actor 内做 cleanup。
            Task { await self.unregisterContinuation(id: id) }
        }
        registerContinuation(id: id, cont: cont)
        return stream
    }

    // MARK: Private

    /// 多播订阅表。key 为订阅 UUID，value 为该订阅的 continuation。
    /// 用字典而非数组：`onTermination` 里按 id 精准移除，避免 Continuation 无法比较相等的问题。
    private var subscribers: [UUID: AsyncStream<NetworkReachability>.Continuation] = [:]

    private let monitor: NWPathMonitor
    private let queue: DispatchQueue
    private let logger: Logger

    /// 最近一次快照。用 actor 隔离保证 `current()` 与内部更新同步。
    private var latest: NetworkReachability = .unknown
    /// deinit 幂等旗标 —— NWPathMonitor.cancel 只能调一次。
    private var isStopped = false

    // MARK: Init

    public init(
        queue: DispatchQueue = DispatchQueue(label: "com.mytunnel.network.monitor"),
        logger: Logger = Logger(label: "com.mytunnel.network.monitor")
    ) {
        self.queue = queue
        self.logger = logger
        self.monitor = NWPathMonitor()

        // NWPathMonitor 的 handler 在 `queue` 上调；我们只在这里桥到 actor。
        // `[weak self]` 关键：monitor 生命周期比 self 长时避免野引用。
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let snap = NetworkReachability(
                isReachable: path.status == .satisfied,
                interfaceHint: Self.describeInterface(path)
            )
            Task { await self.ingest(snap) }
        }
        monitor.start(queue: queue)
    }

    deinit {
        // 只做同步兜底 —— 与 [ConnectionSupervisor.deinit](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/ConnectionSupervisor.swift) 同款：async 清理交给显式 stop()。
        // NWPathMonitor.cancel() 本身线程安全（Apple docs），deinit 里直调 OK。
        monitor.cancel()
        // subscribers 里的 continuation 会在其消费者 Task cancel 时通过 onTermination
        // 触发自清理；deinit 阶段不再显式 finish（此时 actor 已不能再调 async 方法）。
    }

    // MARK: API

    public func current() async -> NetworkReachability { latest }

    public func stop() async {
        guard !isStopped else { return }
        isStopped = true
        monitor.cancel()
        // 通知所有订阅者流已结束
        for cont in subscribers.values {
            cont.finish()
        }
        subscribers.removeAll()
    }

    // MARK: Private

    private func registerContinuation(
        id: UUID,
        cont: AsyncStream<NetworkReachability>.Continuation
    ) {
        // 若在 stop 之后仍有人 subscribe，立即完成即可（保持契约：不 hang）。
        if isStopped {
            cont.finish()
            return
        }
        subscribers[id] = cont
        // 立即回放最近一次状态：让新订阅者不必等下一次 pathUpdate 就能拿到当前网络状况。
        // 若 latest 还是 .unknown（NWPathMonitor 尚未回调过），也一并 yield —— 消费者
        // 一般把 .unknown（isReachable=true）当乐观默认。
        cont.yield(latest)
    }

    private func unregisterContinuation(id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    /// handler 桥进来 —— 只在 actor 内部处理 mutation + emit。
    private func ingest(_ snap: NetworkReachability) {
        guard !isStopped else { return }
        // 去抖：状态没变就不重复广播（NWPathMonitor 会在启动瞬间连吐好几条相同 path）。
        guard snap != latest else { return }
        logger.debug("path update: reachable=\(snap.isReachable) via \(snap.interfaceHint)")
        latest = snap
        // Fan-out：向每个订阅者独立 yield。
        for cont in subscribers.values {
            cont.yield(snap)
        }
    }

    private static func describeInterface(_ path: NWPath) -> String {
        if path.usesInterfaceType(.wifi) { return "wifi" }
        if path.usesInterfaceType(.wiredEthernet) { return "wired" }
        if path.usesInterfaceType(.cellular) { return "cellular" }
        if path.usesInterfaceType(.loopback) { return "loopback" }
        if path.status != .satisfied { return "offline" }
        return "other"
    }
}

// MARK: - StubNetworkMonitor

/// 测试专用固定值 monitor —— 无 NWPathMonitor 依赖，可在测试里手动 push 事件。
///
/// **fan-out**：与 `NetworkMonitor` 契约一致，`subscribe()` 每次给一条独立 stream。
///
/// **为什么用 `OSAllocatedUnfairLock` 而非 `NSLock`**：`subscribe()` / `stop()` 是 `async`
/// 方法，`NSLock.lock()` 在 async 上下文里被标记 `noasync`（Swift 6 会直接报 error）。
/// `OSAllocatedUnfairLock.withLock` 是 Sendable / async-safe，同样满足互斥语义。
///
/// 生产代码勿用。
public final class StubNetworkMonitor: NetworkMonitoring, @unchecked Sendable {

    /// 内部可变状态整体加锁 —— 用一个 struct 一起锁掉，`withLock` 里可安全修改。
    ///
    /// 显式 `Sendable`：`AsyncStream.Continuation` 与 `NetworkReachability` 均已 Sendable。
    private struct State: Sendable {
        var latest: NetworkReachability
        var subscribers: [UUID: AsyncStream<NetworkReachability>.Continuation] = [:]
        var isStopped = false
    }
    private let state: OSAllocatedUnfairLock<State>

    public init(initial: NetworkReachability = .unknown) {
        self.state = OSAllocatedUnfairLock(initialState: State(latest: initial))
    }

    public func subscribe() async -> AsyncStream<NetworkReachability> {
        let id = UUID()
        var pendingCont: AsyncStream<NetworkReachability>.Continuation!
        let stream = AsyncStream<NetworkReachability> { cont in
            pendingCont = cont
        }
        // 把 var 冻结为 let 后再进入 Sendable 闭包 —— 满足 Swift 6 严格并发要求。
        let cont = pendingCont!
        cont.onTermination = { [weak self] _ in
            self?.unregister(id: id)
        }
        let outcome: (stopped: Bool, snapshot: NetworkReachability) = state.withLock { s in
            let snap = s.latest
            let stopped = s.isStopped
            if !stopped {
                s.subscribers[id] = cont
            }
            return (stopped, snap)
        }
        if outcome.stopped {
            cont.finish()
        } else {
            // 与生产实现对齐：新订阅立刻回放最近状态。
            cont.yield(outcome.snapshot)
        }
        return stream
    }

    public func current() async -> NetworkReachability {
        state.withLock { $0.latest }
    }

    /// 测试触发点：手动改变可达性。同状态不再重复广播（与生产端去抖一致）。
    public func push(_ snap: NetworkReachability) {
        let conts: [AsyncStream<NetworkReachability>.Continuation] = state.withLock { s in
            guard snap != s.latest, !s.isStopped else { return [] }
            s.latest = snap
            return Array(s.subscribers.values)
        }
        for cont in conts {
            cont.yield(snap)
        }
    }

    public func stop() async {
        let conts: [AsyncStream<NetworkReachability>.Continuation] = state.withLock { s in
            guard !s.isStopped else { return [] }
            s.isStopped = true
            let all = Array(s.subscribers.values)
            s.subscribers.removeAll()
            return all
        }
        for cont in conts {
            cont.finish()
        }
    }

    private func unregister(id: UUID) {
        _ = state.withLock { s in
            s.subscribers.removeValue(forKey: id)
        }
    }
}
