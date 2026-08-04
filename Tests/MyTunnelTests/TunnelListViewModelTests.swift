import XCTest
@testable import MyTunnelDomain
@testable import MyTunnelSSH
@testable import MyTunnelUI

/// 覆盖 [TunnelListViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift) 的行为契约。
///
/// **测试策略**：注入一个内存 mock backend（[FakeBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/TunnelListViewModelTests.swift)），
/// 直接控制 items 与 snapshots，验证 view model 的派生属性、bootstrap、事件订阅、过滤、动作。
/// 不接 [TunnelManager](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift) 与 [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift) —— 那些交互已在 T2.7 单测覆盖。
@MainActor
final class TunnelListViewModelTests: XCTestCase {

    // MARK: - Bootstrap & data flow

    func testBootstrapLoadsItemsAndMergesStates() async throws {
        let idA = UUID()
        let idB = UUID()
        let backend = FakeBackend()
        backend.tunnels = [
            .init(id: idA, name: "MySQL", kind: .local, listenSummary: "127.0.0.1:3307", targetSummary: "mysql:3306", state: .disconnected),
            .init(id: idB, name: "SOCKS", kind: .dynamic, listenSummary: "127.0.0.1:1080", targetSummary: "—", state: .disconnected)
        ]
        backend.snapshotStates = [idA: .connected]

        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()

        XCTAssertEqual(vm.items.count, 2)
        XCTAssertEqual(vm.items.first(where: { $0.id == idA })?.state, .connected)
        XCTAssertEqual(vm.items.first(where: { $0.id == idB })?.state, .disconnected)
    }

    func testBootstrapSubscribesBeforeReloading() async {
        let backend = FakeBackend()
        let vm = TunnelListViewModel(backend: backend)

        await vm.bootstrap()

        XCTAssertTrue(backend.eventsWereAccessedBeforeFirstReload,
                      "manager 不回放事件，bootstrap 必须先注册订阅再拉初始快照")
    }

    func testRefreshUpdatesStatesFromSnapshot() async throws {
        let id = UUID()
        let backend = FakeBackend()
        backend.tunnels = [
            .init(id: id, name: "Redis", kind: .local, listenSummary: "127.0.0.1:6380", targetSummary: "r:6379", state: .disconnected)
        ]
        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()
        XCTAssertEqual(vm.items.first?.state, .disconnected)

        backend.snapshotStates = [id: .connecting]
        await vm.refresh()
        XCTAssertEqual(vm.items.first?.state, .connecting)
    }

    func testEventStreamTriggersRefresh() async throws {
        let id = UUID()
        let (stream, cont) = AsyncStream<TunnelManagerEvent>.makeStream()
        let backend = FakeBackend(events: stream)
        backend.tunnels = [
            .init(id: id, name: "K8s", kind: .local, listenSummary: "127.0.0.1:6443", targetSummary: "k:6443", state: .disconnected)
        ]

        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()
        XCTAssertEqual(vm.items.first?.state, .disconnected)

        // 事件到达 → view model 会重刷 snapshot；此时把 snapshot 改成 .connected
        backend.snapshotStates = [id: .connected]
        cont.yield(.tunnelEvent(tunnelID: id, event: .stateChanged(from: .disconnected, to: .connected)))

        try await waitUntil(timeout: 2.0) {
            await MainActor.run { vm.items.first?.state == .connected }
        }
    }

    // MARK: - Group filter & search

    func testGroupFilterActiveAndFailed() async throws {
        let a = UUID(), b = UUID(), c = UUID()
        let sampleErr = SSHEngineError.hostKeyMismatch(expected: "a", actual: "b")
        let backend = FakeBackend()
        backend.tunnels = [
            .init(id: a, name: "A", kind: .local, listenSummary: "-", targetSummary: "-", state: .connected),
            .init(id: b, name: "B", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected),
            .init(id: c, name: "C", kind: .local, listenSummary: "-", targetSummary: "-", state: .failed(sampleErr, attempts: 3))
        ]
        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()

        vm.groupFilter = .all
        XCTAssertEqual(vm.filteredItems.map(\.id), [a, b, c])

        vm.groupFilter = .active
        XCTAssertEqual(vm.filteredItems.map(\.id), [a])

        vm.groupFilter = .failed
        XCTAssertEqual(vm.filteredItems.map(\.id), [c])

        // groupCounts 徽章
        vm.groupFilter = .all
        XCTAssertEqual(vm.groupCounts[.all], 3)
        XCTAssertEqual(vm.groupCounts[.active], 1)
        XCTAssertEqual(vm.groupCounts[.failed], 1)
    }

    func testSearchFiltersByNameCaseInsensitive() async throws {
        let a = UUID(), b = UUID()
        let backend = FakeBackend()
        backend.tunnels = [
            .init(id: a, name: "Prod MySQL", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected),
            .init(id: b, name: "Staging Redis", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected)
        ]
        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()

        vm.searchText = "MYSQL"
        XCTAssertEqual(vm.filteredItems.map(\.id), [a])

        vm.searchText = "  redis  " // trim
        XCTAssertEqual(vm.filteredItems.map(\.id), [b])

        vm.searchText = ""
        XCTAssertEqual(vm.filteredItems.count, 2)
    }

    // MARK: - Actions

    func testStartInvokesBackendAndRefreshes() async throws {
        let id = UUID()
        let backend = FakeBackend()
        backend.tunnels = [
            .init(id: id, name: "T", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected)
        ]
        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()

        backend.snapshotStates = [id: .connecting]
        vm.start(tunnelID: id)

        try await waitUntil(timeout: 2.0) {
            await MainActor.run {
                backend.startCalls == [id] && vm.items.first?.state == .connecting
            }
        }
    }

    func testStopInvokesBackendAndRefreshes() async throws {
        let id = UUID()
        let backend = FakeBackend()
        backend.tunnels = [
            .init(id: id, name: "T", kind: .local, listenSummary: "-", targetSummary: "-", state: .connected)
        ]
        backend.snapshotStates = [id: .connected]
        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()

        backend.snapshotStates = [id: .disconnected]
        vm.stop(tunnelID: id)

        try await waitUntil(timeout: 2.0) {
            await MainActor.run {
                backend.stopCalls == [id] && vm.items.first?.state == .disconnected
            }
        }
    }

    func testToggleRoutesToStartStopRetry() async throws {
        let id = UUID()
        let backend = FakeBackend()
        let err = SSHEngineError.hostKeyMismatch(expected: "a", actual: "b")
        backend.tunnels = [
            .init(id: id, name: "T", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected)
        ]
        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()

        // disconnected → start
        vm.toggle(tunnelID: id)
        try await waitUntil(timeout: 2.0) {
            await MainActor.run { backend.startCalls == [id] }
        }

        // 直接把 UI 层 items 换到 .connected，然后 toggle 应走 stop
        backend.snapshotStates = [id: .connected]
        await vm.refresh()
        vm.toggle(tunnelID: id)
        try await waitUntil(timeout: 2.0) {
            await MainActor.run { backend.stopCalls == [id] }
        }

        // 切到 .failed，toggle 应走 retryNow
        backend.snapshotStates = [id: .failed(err, attempts: 3)]
        await vm.refresh()
        vm.toggle(tunnelID: id)
        try await waitUntil(timeout: 2.0) {
            await MainActor.run { backend.retryCalls == [id] }
        }
    }

    func testStartErrorSetsLastErrorMessage() async throws {
        let id = UUID()
        let backend = FakeBackend()
        backend.tunnels = [
            .init(id: id, name: "T", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected)
        ]
        backend.startError = FakeError.boom
        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()
        vm.start(tunnelID: id)

        try await waitUntil(timeout: 2.0) {
            await MainActor.run { vm.lastError != nil }
        }
        XCTAssertTrue(vm.lastError?.contains("启动失败") == true)
    }

    // MARK: - Reload preserves state and clears stale selection

    func testReloadPreservesRuntimeStateForSameIDs() async throws {
        let id = UUID()
        let backend = FakeBackend()
        backend.tunnels = [
            .init(id: id, name: "Old Name", kind: .local, listenSummary: "-", targetSummary: "-", state: .connected)
        ]
        backend.snapshotStates = [id: .connected]
        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()
        XCTAssertEqual(vm.items.first?.state, .connected)

        // Store 侧改名（列表被重建），但运行时 state 应被保留
        backend.tunnels = [
            .init(id: id, name: "New Name", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected)
        ]
        // 注意：snapshotStates 保持 .connected 才反映"运行时未变"；
        // 但 reloadFromStore 会用 store 侧 .disconnected 初始化 —— view model 主动保留上一轮 items 的 state
        await vm.reloadFromStore()
        XCTAssertEqual(vm.items.first?.name, "New Name")
        XCTAssertEqual(vm.items.first?.state, .connected)
    }

    func testReloadClearsSelectionIfDeleted() async throws {
        let a = UUID(), b = UUID()
        let backend = FakeBackend()
        backend.tunnels = [
            .init(id: a, name: "A", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected),
            .init(id: b, name: "B", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected)
        ]
        let vm = TunnelListViewModel(backend: backend)
        await vm.bootstrap()
        vm.selection = a
        XCTAssertEqual(vm.selection, a)

        backend.tunnels = [
            .init(id: b, name: "B", kind: .local, listenSummary: "-", targetSummary: "-", state: .disconnected)
        ]
        await vm.reloadFromStore()
        XCTAssertNil(vm.selection)
    }
}

// MARK: - Helpers

private enum FakeError: Error { case boom }

/// 轻量 backend mock。用 `NSLock` 手动同步，标记为 `@unchecked Sendable` 满足
/// [TunnelListBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift) 的 `Sendable` 约束。
/// 测试内所有断言在 MainActor 上进行；backend 只是数据源，不做 UI 决策。
private final class FakeBackend: TunnelListBackend, @unchecked Sendable {
    private let lock = NSLock()

    private var _tunnels: [TunnelListItem] = []
    private var _snapshotStates: [UUID: TunnelRuntimeState] = [:]
    private var _startCalls: [UUID] = []
    private var _stopCalls: [UUID] = []
    private var _retryCalls: [UUID] = []
    private var _reloadCalls: Int = 0
    private var _startError: Error?
    private var _eventsWereAccessed = false
    private var _eventsWereAccessedBeforeFirstReload = false

    private let stream: AsyncStream<TunnelManagerEvent>

    var events: AsyncStream<TunnelManagerEvent> {
        lock.lock()
        _eventsWereAccessed = true
        lock.unlock()
        return stream
    }

    init(events: AsyncStream<TunnelManagerEvent>? = nil) {
        self.stream = events ?? AsyncStream { $0.finish() }
    }

    // MARK: Test accessors

    var tunnels: [TunnelListItem] {
        get { lock.lock(); defer { lock.unlock() }; return _tunnels }
        set { lock.lock(); _tunnels = newValue; lock.unlock() }
    }
    var snapshotStates: [UUID: TunnelRuntimeState] {
        get { lock.lock(); defer { lock.unlock() }; return _snapshotStates }
        set { lock.lock(); _snapshotStates = newValue; lock.unlock() }
    }
    var startCalls: [UUID] {
        lock.lock(); defer { lock.unlock() }; return _startCalls
    }
    var stopCalls: [UUID] {
        lock.lock(); defer { lock.unlock() }; return _stopCalls
    }
    var retryCalls: [UUID] {
        lock.lock(); defer { lock.unlock() }; return _retryCalls
    }
    var startError: Error? {
        get { lock.lock(); defer { lock.unlock() }; return _startError }
        set { lock.lock(); _startError = newValue; lock.unlock() }
    }
    var eventsWereAccessedBeforeFirstReload: Bool {
        lock.lock(); defer { lock.unlock() }; return _eventsWereAccessedBeforeFirstReload
    }

    // MARK: TunnelListBackend

    func fetchTunnels() async throws -> [TunnelListItem] { tunnels }

    func snapshotAll() async -> TunnelsSnapshot {
        let snap = locked {
            _tunnels.map {
                TunnelSnapshot(tunnelID: $0.id, state: _snapshotStates[$0.id] ?? $0.state)
            }
        }
        return TunnelsSnapshot(snapshots: snap)
    }

    func start(tunnelID: UUID) async throws {
        let err = locked {
            _startCalls.append(tunnelID)
            return _startError
        }
        if let err { throw err }
    }

    func stop(tunnelID: UUID) async {
        locked { _stopCalls.append(tunnelID) }
    }

    func retryNow(tunnelID: UUID) async {
        locked { _retryCalls.append(tunnelID) }
    }

    func reload() async throws {
        locked {
            if _reloadCalls == 0 {
                _eventsWereAccessedBeforeFirstReload = _eventsWereAccessed
            }
            _reloadCalls += 1
        }
    }

    /// Keep blocking lock calls in a synchronous scope. Calling `lock()/unlock()` directly
    /// from an async requirement is unavailable in Swift 6 even when no await occurs inside.
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

/// 轮询等待条件成立；避免为 async 事件写死 sleep。
@MainActor
private func waitUntil(timeout: TimeInterval, _ predicate: @escaping () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await predicate() { return }
        try await Task.sleep(nanoseconds: 20_000_000) // 20 ms
    }
    XCTFail("waitUntil timed out after \(timeout)s")
}
