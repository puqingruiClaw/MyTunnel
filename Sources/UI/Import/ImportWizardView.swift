import SwiftUI
import UniformTypeIdentifiers
import MyTunnelDomain

/// **T5.2 · Sprint 5** —— `~/.ssh/config` 导入向导 UI。
///
/// **交互流**（对应 [ImportWizardViewModel.Phase](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/Import/ImportWizardViewModel.swift)）：
///
/// ```
/// idle:     [Pick file] / [Use ~/.ssh/config] / [Cancel]
/// parsing:  ProgressView("解析中…")
/// preview:  [Select all] [Deselect all]  |  Table rows (checkbox + name + host:port + user + jumpChain)  |  [Import]
/// saving:   ProgressView("导入中…")
/// done:     "已导入 N 条主机记录" + [Done]
/// ```
///
/// **为什么把 fileImporter 挂在这里而不是让上层控制**：
/// SwiftUI `.fileImporter` 是**声明式** modifier —— 挂在 root view 上最容易保证生命周期与 sheet 一致，
/// 关闭 sheet 时 modifier 一并被拆掉；上层若管着 `Bool` state，容易漏关。
public struct ImportWizardView: View {
    /// **Review #1 修复**：view model 由本 View 用 `@StateObject` 持有，配合 init 里的
    /// `@autoclosure @escaping` 让工厂闭包只在**首次装配**时被 SwiftUI 求值一次。
    /// 之前用 `@ObservedObject` + 外部每次 body 都 new 一个 vm 的写法，会让父视图重绘时
    /// vm 被替换，已解析的 rows / 勾选 / phase 全部丢失。
    @StateObject private var viewModel: ImportWizardViewModel
    private let onDismiss: () -> Void

    @State private var isPresentingFileImporter: Bool = false

    public init(
        viewModel: @autoclosure @escaping () -> ImportWizardViewModel,
        onDismiss: @escaping () -> Void
    ) {
        _viewModel = StateObject(wrappedValue: viewModel())
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            content
            if let err = viewModel.lastError {
                errorBanner(err)
            }
            Divider()
            footer
        }
        .padding()
        .frame(minWidth: 640, minHeight: 480)
        .fileImporter(
            isPresented: $isPresentingFileImporter,
            allowedContentTypes: [.plainText, .data, .item],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await viewModel.loadConfig(from: url) }
            case .failure(let error):
                // 用户取消也会走 failure —— 这里静默忽略，与系统对话框行为一致
                _ = error
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.and.arrow.down")
                .foregroundStyle(.tint)
            Text("导入 SSH Config")
                .font(.title2.bold())
            Spacer()
            if let path = viewModel.sourcePath {
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
            }
        }
    }

    // MARK: - Content by phase

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .idle:
            idleContent
        case .parsing:
            centeredProgress("解析中…")
        case .preview:
            previewContent
        case .saving:
            centeredProgress("导入中…")
        case .done(let importedCount):
            doneContent(importedCount: importedCount)
        }
    }

    private var idleContent: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)
            Text("选择要导入的 SSH 配置文件")
                .font(.headline)
            Text("解析 Host / HostName / Port / User / IdentityFile / ProxyJump，勾选后批量入库。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 8) {
                Button {
                    isPresentingFileImporter = true
                } label: {
                    Label("选择文件…", systemImage: "folder")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    let url = URL(fileURLWithPath: NSString(string: "~/.ssh/config").expandingTildeInPath)
                    Task { await viewModel.loadConfig(from: url) }
                } label: {
                    Label("使用 ~/.ssh/config", systemImage: "house")
                }
                .buttonStyle(.bordered)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var previewContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("发现 \(viewModel.rows.count) 个 Host 段落，已勾选 \(selectedCount) 个可导入")
                    .font(.subheadline)
                Spacer()
                Button("全选可导入") { viewModel.selectAll() }
                    .disabled(viewModel.rows.allSatisfy { !$0.isImportable })
                Button("取消全选") { viewModel.deselectAll() }
                    .disabled(selectedCount == 0)
            }

            if !viewModel.unknownKeywords.isEmpty {
                unknownBanner
            }

            previewTable
        }
    }

    private var previewTable: some View {
        Table(viewModel.rows) {
            TableColumn("") { row in
                Toggle(isOn: bindingForSelection(rowID: row.id)) { EmptyView() }
                    .labelsHidden()
                    .disabled(!row.isImportable)
                    .help(row.disabledReason ?? "点击勾选")
            }
            .width(30)

            TableColumn("别名") { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.displayName)
                        .font(.body)
                        .foregroundStyle(row.isImportable ? .primary : .secondary)
                    if let reason = row.disabledReason {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .width(min: 120, ideal: 160)

            TableColumn("Host") { row in
                Text("\(row.hostname):\(row.port)")
                    .font(.caption.monospaced())
            }
            .width(min: 140, ideal: 180)

            TableColumn("User") { row in
                Text(row.user)
                    .font(.caption)
            }
            .width(min: 80, ideal: 100)

            TableColumn("Identity") { row in
                Text(row.identityFile?.lastPathComponent ?? "—")
                    .font(.caption)
                    .foregroundStyle(row.identityFile == nil ? .tertiary : .secondary)
            }
            .width(min: 100, ideal: 140)

            TableColumn("ProxyJump") { row in
                Text(row.jumpChainSummary.isEmpty ? "—" : row.jumpChainSummary)
                    .font(.caption)
                    .foregroundStyle(row.jumpChainSummary.isEmpty ? .tertiary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(minHeight: 200)
    }

    private var unknownBanner: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("以下 keyword 暂未支持，将被忽略：")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(viewModel.unknownKeywords.joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
            Spacer()
        }
        .padding(8)
        .background(.quaternary.opacity(0.6))
        .cornerRadius(6)
    }

    private func doneContent(importedCount: Int) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: importedCount > 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(importedCount > 0 ? .green : .orange)
            Text(importedCount > 0 ? "已导入 \(importedCount) 条主机记录" : "没有成功导入任何主机")
                .font(.title3)
            if viewModel.lastError == nil, importedCount > 0 {
                Text("你可以在 New Tunnel 时从下拉框选择这些 host 作为连接目标或跳板机。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Reusable

    private func centeredProgress(_ label: String) -> some View {
        VStack(spacing: 8) {
            Spacer()
            ProgressView()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .lineLimit(3)
            Spacer()
        }
        .padding(8)
        .background(Color.orange.opacity(0.12))
        .cornerRadius(6)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Spacer()
            switch viewModel.phase {
            case .idle, .parsing:
                Button("关闭") {
                    viewModel.reset()
                    onDismiss()
                }
                .keyboardShortcut(.escape)
            case .preview:
                Button("取消") {
                    viewModel.reset()
                    onDismiss()
                }
                .keyboardShortcut(.escape)

                Button {
                    Task { await viewModel.importSelected() }
                } label: {
                    Label("导入 \(selectedCount) 条", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedCount == 0)
                .keyboardShortcut(.return)
            case .saving:
                Button("请稍候…") { }
                    .disabled(true)
            case .done:
                Button("完成") {
                    viewModel.reset()
                    onDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return)
            }
        }
    }

    // MARK: - Helpers

    private var selectedCount: Int {
        viewModel.rows.reduce(0) { $0 + ($1.isSelected && $1.isImportable ? 1 : 0) }
    }

    /// 生成 Toggle 的 Binding —— 因为 [Row](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/Import/ImportWizardViewModel.swift) 的 `isSelected` 由 view model 内部数组保管，
    /// 我们只能通过 `toggle(rowID:)` 侧信道去改，Binding.set 里直接调它即可。
    private func bindingForSelection(rowID: UUID) -> Binding<Bool> {
        Binding<Bool>(
            get: { viewModel.rows.first(where: { $0.id == rowID })?.isSelected ?? false },
            set: { _ in viewModel.toggle(rowID: rowID) }
        )
    }
}
