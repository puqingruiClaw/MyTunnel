import Foundation
import Combine
import Logging
import MyTunnelDomain

/// **T5.2 · Sprint 5** —— `~/.ssh/config` 导入向导的视图模型。
///
/// 状态机（简化）：
///
/// ```
/// idle ──选文件──▶ parsing ──成功──▶ preview ──保存──▶ done
///                       │
///                       └──失败──▶ error（UI 展示 lastError）
/// ```
///
/// **为什么放 UI 模块**：解析（[SSHConfigParser](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/SSHConfig/SSHConfigParser.swift)）与持久化（[ImportWizardBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/Import/ImportWizardViewModel.swift)）
/// 都在 Domain / App 层；本 view model 只负责"点文件 → 展示条目 → 勾选 → 触发保存"这条 UI 流。
///
/// **可测试性**：backend 抽象为协议；测试用 [FakeImportBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/ImportWizardViewModelTests.swift)
/// 覆盖成功 / 部分失败 / 跳过通配段落等分支。
@MainActor
public final class ImportWizardViewModel: ObservableObject {

    // MARK: - Presentation state

    public enum Phase: Equatable {
        case idle
        case parsing
        case preview
        case saving
        case done(importedCount: Int)
    }

    /// 预览行——每条对应一个 `ParsedHost`，附带勾选状态与是否可导入。
    public struct Row: Identifiable, Equatable {
        public let id: UUID
        public let displayName: String
        public let hostname: String
        public let port: Int
        public let user: String
        public let identityFile: URL?
        public let jumpChainSummary: String
        public let isImportable: Bool
        public var isSelected: Bool
        public let disabledReason: String?
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var rows: [Row] = []
    @Published public private(set) var unknownKeywords: [String] = []
    @Published public private(set) var lastError: String?
    @Published public private(set) var sourcePath: String?

    // MARK: - Dependencies

    private let parser: SSHConfigParser
    private let backend: any ImportWizardBackend
    private let logger: Logger

    public init(
        parser: SSHConfigParser = SSHConfigParser(),
        backend: any ImportWizardBackend,
        logger: Logger = Logger(label: "com.mytunnel.import.wizard")
    ) {
        self.parser = parser
        self.backend = backend
        self.logger = logger
    }

    // MARK: - Actions

    /// 解析给定的文件；成功后进入 `.preview` 阶段。
    public func loadConfig(from url: URL) async {
        phase = .parsing
        lastError = nil
        sourcePath = url.path
        do {
            let parsed = try await Task.detached(priority: .userInitiated) { [parser] in
                try parser.parse(url: url)
            }.value
            self.rows = Self.buildRows(from: parsed.hosts)
            self.unknownKeywords = Array(Set(parsed.unknownKeywords)).sorted()
            self.phase = .preview
            logger.info("parsed \(parsed.hosts.count) hosts from \(url.path)")
        } catch {
            self.lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            self.phase = .idle
            logger.warning("parse failed: \(error)")
        }
    }

    /// 直接喂 config 文本 —— 供预览 / 单测使用。
    public func loadConfig(text: String, sourceHint: String? = nil) async {
        phase = .parsing
        lastError = nil
        sourcePath = sourceHint
        let parsed = parser.parse(text: text)
        self.rows = Self.buildRows(from: parsed.hosts)
        self.unknownKeywords = Array(Set(parsed.unknownKeywords)).sorted()
        self.phase = .preview
        logger.info("parsed \(parsed.hosts.count) hosts from inline text")
    }

    /// 切换某一行的勾选状态。仅在 `isImportable == true` 时生效。
    public func toggle(rowID: UUID) {
        guard let idx = rows.firstIndex(where: { $0.id == rowID }) else { return }
        guard rows[idx].isImportable else { return }
        rows[idx].isSelected.toggle()
    }

    /// 一键全选（仅可导入行）。
    public func selectAll() {
        for i in rows.indices where rows[i].isImportable {
            rows[i].isSelected = true
        }
    }

    /// 一键取消全选。
    public func deselectAll() {
        for i in rows.indices {
            rows[i].isSelected = false
        }
    }

    /// 把当前勾选的行落库。
    ///
    /// **策略**：每一行独立 `try/catch` —— 单条失败不影响其它成功保存，
    /// 汇总失败数量到 `lastError`（不阻塞流程）。这是"批量导入"语义的常见约定：
    /// 用户宁可拿到"9/10 成功、1 失败"也不愿意"一处坏全部回滚"。
    public func importSelected() async {
        let picks = rows.filter { $0.isSelected && $0.isImportable }
        guard !picks.isEmpty else { return }
        phase = .saving
        lastError = nil

        var successCount = 0
        var failed: [String] = []
        for row in picks {
            do {
                try await backend.saveHost(fromRow: row)
                successCount += 1
            } catch {
                failed.append("\(row.displayName): \(error.localizedDescription)")
                logger.warning("import failed for \(row.displayName): \(error)")
            }
        }
        if !failed.isEmpty {
            self.lastError = "部分导入失败（\(failed.count)/\(picks.count)）：" + failed.joined(separator: "；")
        }
        self.phase = .done(importedCount: successCount)
    }

    /// 用户取消 / 关闭：把状态复位，供下次打开。
    public func reset() {
        rows = []
        unknownKeywords = []
        lastError = nil
        sourcePath = nil
        phase = .idle
    }

    // MARK: - Row assembly

    static func buildRows(from hosts: [SSHConfigParser.ParsedHost]) -> [Row] {
        hosts.map { host in
            let primary = host.patterns.first ?? ""
            let hostname = host.hostname ?? primary
            let user = host.user ?? NSUserName()
            let port = host.port ?? 22
            let jumpSummary = host.proxyJump.map { hop in
                let u = hop.user.map { "\($0)@" } ?? ""
                let p = hop.port.map { ":\($0)" } ?? ""
                return "\(u)\(hop.host)\(p)"
            }.joined(separator: " → ")

            let isWildcard = host.isWildcardOnly
            let hostnameEmpty = hostname.trimmingCharacters(in: .whitespaces).isEmpty
            let importable = !isWildcard && !hostnameEmpty

            let disabledReason: String?
            if isWildcard {
                disabledReason = "通配符段落（\(primary)）"
            } else if hostnameEmpty {
                disabledReason = "缺少 HostName"
            } else {
                disabledReason = nil
            }

            return Row(
                id: UUID(),
                displayName: primary.isEmpty ? hostname : primary,
                hostname: hostname,
                port: port,
                user: user,
                identityFile: host.identityFile,
                jumpChainSummary: jumpSummary,
                isImportable: importable,
                isSelected: importable, // 默认全选可导入行
                disabledReason: disabledReason
            )
        }
    }
}

// MARK: - ImportWizardBackend

/// 导入向导的后端契约 —— 抽象是为了单测。
///
/// **职责**：把预览行（`ImportWizardViewModel.Row`）落成 [HostAlias](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/HostAlias.swift)；
/// **不建 Tunnel** —— 导入只是把主机记录搬进来，用户随后可以在 [TunnelEditorView](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorView.swift) 里挑一个 host 建隧道。
public protocol ImportWizardBackend: Sendable {
    func saveHost(fromRow row: ImportWizardViewModel.Row) async throws
}

// MARK: - ImportWizardStoreBackend

/// 生产实现：把 preview [Row](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/Import/ImportWizardViewModel.swift) 落成 [HostAlias](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/HostAlias.swift) 并写进 [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift)。
///
/// **auth 推断规则**：
/// - `identityFile != nil` → `.publicKey(passphraseInKeychain: false)`；
/// - 否则 → `.agent`（假定用户走 ssh-agent，符合 macOS 常见配置）。
///
/// 用户后续可以在 [TunnelEditorView](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorView.swift) 里改成密码 / 加 passphrase。
/// 我们**不**从 `~/.ssh/config` 里推密码 —— OpenSSH 从来不把密码存在 config 里，做这个假设只会误导用户。
///
/// **alias**：使用 preview 行的 `displayName`（= Host pattern，例如 `prod-db`），便于 UI 里通过别名快速识别。
@available(macOS 14, *)
public struct ImportWizardStoreBackend: ImportWizardBackend {
    private let store: SwiftDataStore

    public init(store: SwiftDataStore) {
        self.store = store
    }

    public func saveHost(fromRow row: ImportWizardViewModel.Row) async throws {
        let auth: AuthMethod
        if row.identityFile != nil {
            auth = .publicKey(passphraseInKeychain: false)
        } else {
            auth = .agent
        }
        let host = HostAlias(
            alias: row.displayName.isEmpty ? nil : row.displayName,
            hostname: row.hostname,
            port: row.port,
            user: row.user,
            auth: auth,
            keychainRef: nil,
            identityFile: row.identityFile,
            strictHostKeyChecking: .ask
        )
        try await store.createHost(host)
    }
}
