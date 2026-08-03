import SwiftUI
import MyTunnelDomain
import Logging

// MARK: - LogWindowView

/// **T5.4** —— 日志窗口。
///
/// **数据流**：LogRingBuffer → 定时 snapshot → 应用过滤器（隧道 / 等级 / 关键字）→ 表格渲染。
///
/// **为什么定时 snapshot 而不是订阅推送**：环形缓冲不广播事件（那会引入循环依赖 —— LogHandler 又是
/// 缓冲的写者，广播会污染日志流本身）。UI 侧 1 秒轮询足够，日志量再大也就每秒刷一次，无感知。
///
/// **复制到剪贴板**：日志已经在**入库时**脱敏（[LogRedactor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Logging/LogRingBuffer.swift)），
/// UI 复制时不再做二次处理，避免"内存明文、复制才擦"的窗口漏洞。
public struct LogWindowView: View {
    @StateObject private var vm: LogWindowViewModel

    public init(buffer: LogRingBuffer) {
        _vm = StateObject(wrappedValue: LogWindowViewModel(buffer: buffer))
    }

    public var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            table
        }
        .frame(minWidth: 700, minHeight: 400)
        .onAppear { vm.startPolling() }
        .onDisappear { vm.stopPolling() }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker("等级", selection: $vm.minLevel) {
                Text("Trace").tag(Logger.Level.trace)
                Text("Debug").tag(Logger.Level.debug)
                Text("Info").tag(Logger.Level.info)
                Text("Warning").tag(Logger.Level.warning)
                Text("Error").tag(Logger.Level.error)
            }
            .pickerStyle(.menu)
            .frame(width: 140)

            TextField("搜索", text: $vm.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)

            Toggle("仅错误/警告", isOn: $vm.onlyErrors)

            Spacer()

            Button("复制所选") { vm.copySelected() }
                .disabled(vm.selection.isEmpty)
            Button("清空") { vm.clear() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var table: some View {
        Table(vm.filteredEntries, selection: $vm.selection) {
            TableColumn("时间") { e in
                Text(e.timestamp, format: .dateTime.hour().minute().second())
                    .font(.system(.body, design: .monospaced))
            }
            .width(80)
            TableColumn("等级") { e in
                Text(e.level.label)
                    .font(.caption)
                    .foregroundStyle(e.level.color)
            }
            .width(60)
            TableColumn("标签") { e in
                Text(e.label).font(.caption).foregroundStyle(.secondary)
            }
            .width(180)
            TableColumn("消息") { e in
                Text(e.message)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - View Model

@MainActor
public final class LogWindowViewModel: ObservableObject {
    @Published public var minLevel: Logger.Level = .debug
    @Published public var searchText: String = ""
    @Published public var onlyErrors: Bool = false
    @Published public var selection: Set<UUID> = []
    @Published public private(set) var entries: [LogEntry] = []

    private let buffer: LogRingBuffer
    private var pollTask: Task<Void, Never>?

    public init(buffer: LogRingBuffer) {
        self.buffer = buffer
        self.entries = buffer.snapshot()
    }

    public var filteredEntries: [LogEntry] {
        let base = entries
        let level = minLevel
        let onlyErr = onlyErrors
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        return base.filter { e in
            guard e.level >= level else { return false }
            if onlyErr, e.level < .warning { return false }
            if !q.isEmpty {
                if !e.message.lowercased().contains(q) &&
                    !e.label.lowercased().contains(q) {
                    return false
                }
            }
            return true
        }
    }

    public func startPolling() {
        pollTask?.cancel()
        // **Review #3 修复**：LogWindowViewModel 已经是 `@MainActor` 类型，
        // 在其成员方法里 `Task { ... }` 会**继承 MainActor 隔离**，
        // 内部再 `await MainActor.run { ... }` 只是白白多一次调度切换。
        // 因此这里直接在 Task 内同步更新 `entries`。
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.entries = self?.buffer.snapshot() ?? []
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    public func copySelected() {
        let picked = filteredEntries.filter { selection.contains($0.id) }
        let text = picked.map(Self.format).joined(separator: "\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    public func clear() {
        buffer.clear()
        entries = []
        selection = []
    }

    static func format(_ e: LogEntry) -> String {
        let ts = ISO8601DateFormatter().string(from: e.timestamp)
        return "\(ts) [\(e.level.label)] \(e.label): \(e.message)"
    }
}

// MARK: - Level helpers

private extension Logger.Level {
    var label: String {
        switch self {
        case .trace: return "TRACE"
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .notice: return "NOTICE"
        case .warning: return "WARN"
        case .error: return "ERROR"
        case .critical: return "CRIT"
        }
    }

    var color: Color {
        switch self {
        case .trace, .debug: return .secondary
        case .info, .notice: return .primary
        case .warning: return .orange
        case .error, .critical: return .red
        }
    }
}
