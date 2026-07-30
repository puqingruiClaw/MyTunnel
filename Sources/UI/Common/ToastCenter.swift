import SwiftUI
import MyTunnelDomain

// MARK: - ToastCenter

/// 全局 Toast 队列。**MainActor**，UI 层直接 `@EnvironmentObject` 注入。
///
/// **为什么单独一层 VM 而非直接把错误塞到 [TunnelListViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift)**：
/// - Toast 是**横切关注点** —— 编辑器保存失败、列表启动失败、菜单栏批量停止失败都要冒泡；
/// - 独立 store 保证任意 view model 只需注入 `ToastCenter` 即可发通知，不产生跨 VM 依赖；
/// - Auto-dismiss 定时器集中在这里管理，避免每个 VM 都维护一份。
@MainActor
public final class ToastCenter: ObservableObject {
    /// 当前正在展示的 toast 队列。**FIFO**：新错误 append 到末尾；旧的先自动 dismiss。
    @Published public private(set) var toasts: [TunnelError] = []

    /// 自动关闭时长（秒）。0 = 永不自动关闭（仅 `.hostKey / .auth` 需要人工点确认）。
    public var autoDismissAfter: TimeInterval

    /// 同一 category 的 toast 是否折叠 —— 避免重连风暴同类错误堆积。
    public var coalesceByCategory: Bool

    public init(
        autoDismissAfter: TimeInterval = 6,
        coalesceByCategory: Bool = true
    ) {
        self.autoDismissAfter = autoDismissAfter
        self.coalesceByCategory = coalesceByCategory
    }

    // MARK: Public API

    /// 推入一条错误。分类为 `.auth / .hostKey` 时**不自动关闭**（需要用户显式处理）。
    public func present(_ err: TunnelError) {
        if coalesceByCategory, toasts.contains(where: { $0.category == err.category && $0.title == err.title }) {
            return
        }
        toasts.append(err)
        // 需要用户显式确认的类别不自动关闭
        guard err.isRetryable || err.category == .network || err.category == .forward else { return }
        let id = err.id
        let delay = autoDismissAfter
        guard delay > 0 else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            await MainActor.run { self?.dismiss(id: id) }
        }
    }

    /// 便利：`Error` 一步转 TunnelError 并入队。
    public func presentError(_ error: Error) {
        present(TunnelError.fromAny(error))
    }

    public func dismiss(id: UUID) {
        toasts.removeAll { $0.id == id }
    }

    public func dismissAll() {
        toasts.removeAll()
    }
}

// MARK: - ToastOverlayView

/// Overlay 组件：套在主窗口最外层，右下角浮层展示 [ToastCenter.toasts](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/Common/ToastCenter.swift)。
///
/// **动画**：`.transition(.move + opacity)`。同时受 `AnyTransition.asymmetric` 控制，让新 toast 从底部滑入，
/// 关闭时向右滑出——与 macOS Human Interface Guidelines 的"过渡应指向消失方向"一致。
public struct ToastOverlayView: View {
    @EnvironmentObject var center: ToastCenter

    public init() {}

    public var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(center.toasts) { toast in
                ToastRow(toast: toast) { center.dismiss(id: toast.id) }
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .move(edge: .trailing).combined(with: .opacity)
                        )
                    )
            }
        }
        .animation(.snappy, value: center.toasts.map { $0.id })
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .allowsHitTesting(!center.toasts.isEmpty)
    }
}

// MARK: - ToastRow

private struct ToastRow: View {
    let toast: TunnelError
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
                .imageScale(.large)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(toast.title)
                    .font(.headline)
                Text(toast.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
                if let hint = toast.hint {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 12)
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .imageScale(.medium)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(iconColor.opacity(0.35), lineWidth: 1)
        )
        .shadow(radius: 6, y: 2)
    }

    private var iconName: String {
        switch toast.category {
        case .auth: return "person.crop.circle.badge.exclamationmark"
        case .network: return "wifi.exclamationmark"
        case .hostKey: return "lock.trianglebadge.exclamationmark"
        case .config: return "gearshape.2"
        case .forward: return "arrow.left.arrow.right"
        case .internalError: return "exclamationmark.triangle.fill"
        }
    }

    private var iconColor: Color {
        switch toast.category {
        case .auth, .hostKey: return .red
        case .network, .forward: return .orange
        case .config: return .yellow
        case .internalError: return .pink
        }
    }
}
