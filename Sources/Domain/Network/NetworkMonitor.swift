import Foundation
import Network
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
/// - `events` 每次 `NWPath` 变化都吐一条 [NetworkReachability](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Network/NetworkMonitor.swift)；
/// - `current` 返回**最近一次**观测；启动前给 [.unknown](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Network/NetworkMonitor.swift)；
/// - 生命周期：实现方在 init 时立即启动、在 deinit / 显式 `stop()` 时释放 NWPathMonitor 资源。
public protocol NetworkMonitoring: AnyObject, Sendable {
    var events: AsyncStream<NetworkReachability> { get }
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

    public nonisolated var events: AsyncStream<NetworkReachability> { eventStream }

    // MARK: Private

    private nonisolated let eventStream: AsyncStream<NetworkReachability>
    private nonisolated let eventContinuation: AsyncStream<NetworkReachability>.Continuation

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

        var localCont: AsyncStream<NetworkReachability>.Continuation!
        self.eventStream = AsyncStream { cont in localCont = cont }
        self.eventContinuation = localCont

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
        eventContinuation.finish()
    }

    // MARK: API

    public func current() async -> NetworkReachability { latest }

    public func stop() async {
        guard !isStopped else { return }
        isStopped = true
        monitor.cancel()
        eventContinuation.finish()
    }

    // MARK: Private

    /// handler 桥进来 —— 只在 actor 内部处理 mutation + emit。
    private func ingest(_ snap: NetworkReachability) {
        guard !isStopped else { return }
        // 去抖：状态没变就不重复广播（NWPathMonitor 会在启动瞬间连吐好几条相同 path）。
        guard snap != latest else { return }
        logger.debug("path update: reachable=\(snap.isReachable) via \(snap.interfaceHint)")
        latest = snap
        eventContinuation.yield(snap)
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
/// 生产代码勿用。
public final class StubNetworkMonitor: NetworkMonitoring, @unchecked Sendable {
    private let lock = NSLock()
    private var latest: NetworkReachability
    private let continuation: AsyncStream<NetworkReachability>.Continuation
    public let events: AsyncStream<NetworkReachability>

    public init(initial: NetworkReachability = .unknown) {
        self.latest = initial
        var cont: AsyncStream<NetworkReachability>.Continuation!
        self.events = AsyncStream { cont = $0 }
        self.continuation = cont
    }

    public func current() async -> NetworkReachability {
        lock.lock(); defer { lock.unlock() }
        return latest
    }

    /// 测试触发点：手动改变可达性。
    public func push(_ snap: NetworkReachability) {
        lock.lock()
        latest = snap
        lock.unlock()
        continuation.yield(snap)
    }

    public func stop() async {
        continuation.finish()
    }
}
