import SwiftUI
import MyTunnelDomain

/// 主窗口中间列 —— 隧道条目表格。
///
/// **对应** [DESIGN §6.2 UI 草图](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L379-L394) 中间列：
/// `● Prod MySQL      Local   127.0.0.1:3307`
///
/// **本 sprint 交互**：
/// - 顶栏：标题 + 搜索框 + "New" 按钮（挂 [TunnelEditorView](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorView.swift) sheet）；
/// - 行：状态灯 · 名称 · kind + 绑定摘要 · 电源按钮；contextMenu 提供 Edit / Delete；
/// - 选中：单击行 `viewModel.selection = id`，右侧 Detail 面板同步；
/// - 电源按钮：调用 `viewModel.toggle(tunnelID:)`，语义见 [TunnelListViewModel.toggle](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift)。
public struct TunnelListView: View {
    @EnvironmentObject private var viewModel: TunnelListViewModel
    /// **T3.3**：Toast overlay 全局注入。列表 view 只负责把 view model 的错误流转发过去。
    @EnvironmentObject private var toasts: ToastCenter
    /// 编辑器后端由 [AppState](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/App/AppState.swift) 装配；bootstrap 完成前是 nil，届时禁用 New/Edit。
    ///
    /// 用可选闭包解耦：view 层不直接引用 `AppState`，测试可以只注入这个闭包。
    var editorBackendProvider: () -> TunnelEditorBackend?

    /// **T5.2**：导入向导后端。`nil` 时"导入…"按钮禁用。
    var importBackendProvider: () -> (any ImportWizardBackend)?

    /// 打开中的编辑器上下文：`.new` 或 `.edit(id)`；`nil` = 未打开。
    @State private var editorTarget: EditorTarget?

    /// **T5.2**：导入向导 sheet 开关。
    @State private var isPresentingImportWizard: Bool = false

    public init(
        editorBackendProvider: @escaping () -> TunnelEditorBackend? = { nil },
        importBackendProvider: @escaping () -> (any ImportWizardBackend)? = { nil }
    ) {
        self.editorBackendProvider = editorBackendProvider
        self.importBackendProvider = importBackendProvider
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            if viewModel.filteredItems.isEmpty {
                emptyState
            } else {
                List(selection: $viewModel.selection) {
                    ForEach(viewModel.filteredItems) { item in
                        TunnelRow(item: item)
                            .tag(item.id)
                            .contextMenu {
                                Button("Edit…") { editorTarget = .edit(item.id) }
                                    .disabled(editorBackendProvider() == nil)
                            }
                    }
                }
                .listStyle(.inset)
            }

            if let err = viewModel.lastError {
                errorBanner(err)
            }
        }
        .frame(minWidth: 360)
        .task { await viewModel.bootstrap() }
        // 桥：view model 的结构化错误 → ToastCenter。设 nil 就跳过，避免自 dismiss 时死循环。
        .onChange(of: viewModel.lastToastError) { _, newValue in
            guard let err = newValue else { return }
            toasts.present(err)
            viewModel.lastToastError = nil
        }
        .sheet(item: $editorTarget) { target in
            editorSheet(for: target)
        }
        .sheet(isPresented: $isPresentingImportWizard) {
            importSheet
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Tunnels")
                .font(.title2.bold())

            TextField("Search", text: $viewModel.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)

            Spacer()

            Button {
                isPresentingImportWizard = true
            } label: {
                Label("导入…", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .disabled(importBackendProvider() == nil)
            .help(importBackendProvider() == nil
                  ? "等待应用装配完成…"
                  : "从 ~/.ssh/config 导入主机")

            Button {
                editorTarget = .new
            } label: {
                Label("New", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(editorBackendProvider() == nil)
            .help(editorBackendProvider() == nil
                  ? "等待应用装配完成…"
                  : "创建新隧道")
        }
        .padding()
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "tray")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(viewModel.items.isEmpty ? "No tunnels yet" : "No matches for current filter")
                .font(.headline)
                .foregroundStyle(.secondary)
            if viewModel.items.isEmpty {
                Text("点击 + New 创建你的第一个隧道")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
        }
        .padding(8)
        .background(.quaternary)
    }

    // MARK: - Import sheet

    /// **T5.2**：构造并装配导入向导 sheet。
    ///
    /// **为什么用 @autoclosure @escaping**：与 [editorSheet(for:)](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListView.swift) 同款招式 —— view model 只在 sheet 首次装配时构造一次，
    /// 避免父视图 body 重建时 vm 被重置、用户勾选丢失。
    @ViewBuilder
    private var importSheet: some View {
        if let backend = importBackendProvider() {
            ImportWizardView(
                viewModel: makeImportViewModel(backend: backend)
            ) {
                isPresentingImportWizard = false
            }
        } else {
            VStack {
                Text("导入向导不可用")
                    .font(.headline)
                Button("关闭") { isPresentingImportWizard = false }
            }
            .padding()
        }
    }

    private func makeImportViewModel(backend: any ImportWizardBackend) -> ImportWizardViewModel {
        // 仅本次 sheet 生命周期共享 —— 关闭 sheet 时随 @State isPresentingImportWizard 一并销毁
        ImportWizardViewModel(backend: backend)
    }

    // MARK: - Editor sheet

    @ViewBuilder
    private func editorSheet(for target: EditorTarget) -> some View {
        if let backend = editorBackendProvider() {
            // vm 通过 @autoclosure 传入 TunnelEditorView 内部的 @StateObject，
            // 只有 SwiftUI 首次装配 sheet 时才会真正构造，避免父视图 body 重建时 vm 被重置、用户输入丢失。
            // onSaved 在构造闭包内直接挂上，也随首次构造一次性生效；不再依赖易失的 .onAppear 赋值。
            TunnelEditorView(
                viewModel: makeEditorViewModel(target: target, backend: backend)
            ) {
                editorTarget = nil
            }
        } else {
            // 极端场景：sheet 打开瞬间 backend 变 nil（几乎不会发生）
            VStack {
                Text("编辑器不可用")
                    .font(.headline)
                Button("关闭") { editorTarget = nil }
            }
            .padding()
        }
    }

    /// 构造并配置一个 [TunnelEditorViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)。
    /// 独立成函数是为了让 [editorSheet(for:)](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListView.swift) 的 @ViewBuilder 保持整洁；
    /// 该函数返回值本身也会被 `@autoclosure` 惰性求值 —— 只在 sheet 首次装配时执行。
    private func makeEditorViewModel(
        target: EditorTarget,
        backend: TunnelEditorBackend
    ) -> TunnelEditorViewModel {
        let editingID: UUID?
        switch target {
        case .new: editingID = nil
        case .edit(let id): editingID = id
        }
        let vm = TunnelEditorViewModel(backend: backend, editingID: editingID)
        vm.onSaved = { [weak listVM = viewModel] _ in
            Task { await listVM?.reloadFromStore() }
        }
        return vm
    }
}

// MARK: - EditorTarget

/// TunnelListView 内部使用的 sheet 上下文。
///
/// **为什么单独枚举**：SwiftUI `sheet(item:)` 需要 `Identifiable`；
/// 用 UUID 直接绑会与"新建"语义冲突（新建没有 UUID），枚举各分支各自 ID 更干净。
enum EditorTarget: Identifiable, Hashable {
    case new
    case edit(UUID)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let id): return "edit-\(id.uuidString)"
        }
    }
}

// MARK: - Row

private struct TunnelRow: View {
    @EnvironmentObject private var viewModel: TunnelListViewModel
    let item: TunnelListItem

    var body: some View {
        HStack(spacing: 12) {
            StatusIndicator(state: item.state)
                .help(item.state.label)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                viewModel.toggle(tunnelID: item.id)
            } label: {
                Image(systemName: powerIcon)
                    .foregroundStyle(powerColor)
            }
            .buttonStyle(.borderless)
            .help(powerHelp)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var subtitle: String {
        let kindLabel = item.kind.rawValue.uppercased()
        switch item.kind {
        case .dynamic:
            return "\(kindLabel)  \(item.listenSummary)"
        case .local, .remote:
            return "\(kindLabel)  \(item.listenSummary) → \(item.targetSummary)"
        }
    }

    private var powerIcon: String {
        switch item.state {
        case .disconnected: return "play.circle"
        case .connecting, .reconnecting: return "hourglass"
        case .connected: return "stop.circle"
        case .failed: return "arrow.clockwise.circle"
        }
    }

    private var powerColor: Color {
        switch item.state {
        case .disconnected: return .accentColor
        case .connecting, .reconnecting: return .yellow
        case .connected: return .green
        case .failed: return .red
        }
    }

    private var powerHelp: String {
        switch item.state {
        case .disconnected: return "Connect"
        case .connecting: return "Connecting… (click to cancel)"
        case .reconnecting: return "Reconnecting… (click to cancel)"
        case .connected: return "Disconnect"
        case .failed: return "Retry now"
        }
    }
}

// MARK: - Status indicator

/// 状态灯：`● / ○ / ⏳`，颜色遵循 [DESIGN §6.4 视觉规范](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L404-L409)。
struct StatusIndicator: View {
    let state: TunnelRuntimeState

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 10, height: 10)
            .overlay(
                Circle()
                    .strokeBorder(color.opacity(0.5), lineWidth: 1)
                    .scaleEffect(pulse ? 1.6 : 1.0)
                    .opacity(pulse ? 0 : 1)
                    .animation(pulse ? .easeOut(duration: 1.2).repeatForever(autoreverses: false) : .default, value: pulse)
            )
    }

    private var color: Color {
        switch state {
        case .connected: return .green
        case .connecting, .reconnecting: return .yellow
        case .failed: return .red
        case .disconnected: return .secondary
        }
    }

    private var pulse: Bool {
        switch state {
        case .connecting, .reconnecting: return true
        default: return false
        }
    }
}
