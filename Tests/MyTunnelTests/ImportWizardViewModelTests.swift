import Foundation
import XCTest
@testable import MyTunnelDomain
@testable import MyTunnelUI

/// **T5.2 · Sprint 5** —— [ImportWizardViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/Import/ImportWizardViewModel.swift) 的单元测试。
///
/// **策略**：全部走 `FakeImportBackend`；解析走 inline `parse(text:)`，不碰真实
/// `~/.ssh/config`。生产实现 [ImportWizardStoreBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/Import/ImportWizardViewModel.swift) 的 round-trip 由
/// [SwiftDataStoreTests](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/SwiftDataStoreTests.swift) 的 host CRUD 已经覆盖。
@MainActor
final class ImportWizardViewModelTests: XCTestCase {

    // MARK: - Row assembly

    func testBuildRowsMapsBasicFields() {
        let host = SSHConfigParser.ParsedHost(
            patterns: ["prod"],
            hostname: "prod.example.com",
            port: 2222,
            user: "deploy",
            identityFile: URL(fileURLWithPath: "/tmp/id_ed25519"),
            proxyJump: [.init(user: "ops", host: "bastion", port: 22)]
        )
        let rows = ImportWizardViewModel.buildRows(from: [host])
        XCTAssertEqual(rows.count, 1)
        let r = rows[0]
        XCTAssertEqual(r.displayName, "prod")
        XCTAssertEqual(r.hostname, "prod.example.com")
        XCTAssertEqual(r.port, 2222)
        XCTAssertEqual(r.user, "deploy")
        XCTAssertEqual(r.identityFile?.path, "/tmp/id_ed25519")
        XCTAssertEqual(r.jumpChainSummary, "ops@bastion:22")
        XCTAssertTrue(r.isImportable)
        XCTAssertTrue(r.isSelected, "可导入行默认勾选")
        XCTAssertNil(r.disabledReason)
    }

    func testBuildRowsFillsDefaults() {
        let host = SSHConfigParser.ParsedHost(patterns: ["staging"], hostname: "staging.example.com")
        let rows = ImportWizardViewModel.buildRows(from: [host])
        XCTAssertEqual(rows.first?.port, 22)
        XCTAssertEqual(rows.first?.user, NSUserName())
        XCTAssertEqual(rows.first?.jumpChainSummary, "")
    }

    func testBuildRowsMarksWildcardBlockAsDisabled() {
        let host = SSHConfigParser.ParsedHost(patterns: ["*"], hostname: nil)
        let rows = ImportWizardViewModel.buildRows(from: [host])
        XCTAssertEqual(rows.count, 1)
        XCTAssertFalse(rows[0].isImportable)
        XCTAssertFalse(rows[0].isSelected)
        XCTAssertNotNil(rows[0].disabledReason)
    }

    func testBuildRowsMarksMissingHostnameAsDisabled() {
        let host = SSHConfigParser.ParsedHost(patterns: ["broken"], hostname: nil)
        let rows = ImportWizardViewModel.buildRows(from: [host])
        // hostname==nil → 回退到 patterns.first="broken"，不算空。
        // 但如果 pattern 也空则应该 disable。
        let empty = SSHConfigParser.ParsedHost(patterns: [""], hostname: nil)
        let emptyRows = ImportWizardViewModel.buildRows(from: [empty])
        XCTAssertFalse(emptyRows[0].isImportable)
        XCTAssertEqual(emptyRows[0].disabledReason, "缺少 HostName")

        XCTAssertTrue(rows[0].isImportable)
    }

    // MARK: - loadConfig(text:)

    func testLoadConfigTextEntersPreviewPhase() async {
        let vm = ImportWizardViewModel(backend: FakeImportBackend())
        let text = """
        Host prod
            HostName prod.example.com
            User deploy
        """
        await vm.loadConfig(text: text)
        XCTAssertEqual(vm.phase, .preview)
        XCTAssertEqual(vm.rows.count, 1)
        XCTAssertEqual(vm.rows.first?.hostname, "prod.example.com")
    }

    func testLoadConfigTextRecordsUnknownKeywords() async {
        let vm = ImportWizardViewModel(backend: FakeImportBackend())
        let text = """
        Host prod
            HostName prod.example.com
            Compression yes
            Ciphers aes256-gcm@openssh.com
        """
        await vm.loadConfig(text: text)
        // unknownKeywords 已经去重排序
        XCTAssertTrue(vm.unknownKeywords.contains("Compression"))
        XCTAssertTrue(vm.unknownKeywords.contains("Ciphers"))
    }

    // MARK: - Toggle / select all

    func testToggleFlipsImportableRow() async {
        let vm = ImportWizardViewModel(backend: FakeImportBackend())
        await vm.loadConfig(text: "Host prod\nHostName prod.example.com")
        let id = try? XCTUnwrap(vm.rows.first?.id)
        vm.toggle(rowID: id!)
        XCTAssertFalse(vm.rows.first!.isSelected)
        vm.toggle(rowID: id!)
        XCTAssertTrue(vm.rows.first!.isSelected)
    }

    func testToggleDoesNothingForDisabledRow() async {
        let vm = ImportWizardViewModel(backend: FakeImportBackend())
        await vm.loadConfig(text: "Host *\n")
        let id = try? XCTUnwrap(vm.rows.first?.id)
        XCTAssertFalse(vm.rows[0].isImportable)
        XCTAssertFalse(vm.rows[0].isSelected)
        vm.toggle(rowID: id!)
        XCTAssertFalse(vm.rows[0].isSelected, "禁用行 toggle 无效")
    }

    func testSelectAllAndDeselectAll() async {
        let vm = ImportWizardViewModel(backend: FakeImportBackend())
        await vm.loadConfig(text: """
        Host a
        HostName a.example.com
        Host b
        HostName b.example.com
        Host *
        """)
        vm.deselectAll()
        XCTAssertEqual(vm.rows.filter(\.isSelected).count, 0)
        vm.selectAll()
        // 只有可导入行会被 selected
        let importableCount = vm.rows.filter(\.isImportable).count
        XCTAssertEqual(vm.rows.filter(\.isSelected).count, importableCount)
    }

    // MARK: - importSelected

    func testImportSelectedPersistsRowsToBackend() async {
        let backend = FakeImportBackend()
        let vm = ImportWizardViewModel(backend: backend)
        await vm.loadConfig(text: """
        Host a
        HostName a.example.com
        Host b
        HostName b.example.com
        """)
        await vm.importSelected()
        if case .done(let count) = vm.phase {
            XCTAssertEqual(count, 2)
        } else {
            XCTFail("expected .done, got \(vm.phase)")
        }
        let saved = await backend.savedRows()
        XCTAssertEqual(saved.count, 2)
        XCTAssertNil(vm.lastError)
    }

    func testImportSelectedRecordsPartialFailure() async {
        let backend = FakeImportBackend()
        await backend.failOnHostname("b.example.com")
        let vm = ImportWizardViewModel(backend: backend)
        await vm.loadConfig(text: """
        Host a
        HostName a.example.com
        Host b
        HostName b.example.com
        Host c
        HostName c.example.com
        """)
        await vm.importSelected()
        if case .done(let count) = vm.phase {
            XCTAssertEqual(count, 2, "3 条勾选，其中 b.example.com 失败 → 2 条成功")
        } else {
            XCTFail("expected .done, got \(vm.phase)")
        }
        XCTAssertNotNil(vm.lastError)
        XCTAssertTrue(vm.lastError?.contains("部分导入失败") == true)
    }

    func testImportSelectedNoOpWhenNothingSelected() async {
        let backend = FakeImportBackend()
        let vm = ImportWizardViewModel(backend: backend)
        await vm.loadConfig(text: "Host prod\nHostName prod.example.com")
        vm.deselectAll()
        await vm.importSelected()
        // 无勾选 → 不进入 saving/done
        XCTAssertEqual(vm.phase, .preview)
        let saved = await backend.savedRows()
        XCTAssertEqual(saved.count, 0)
    }

    // MARK: - reset

    func testResetClearsAllState() async {
        let vm = ImportWizardViewModel(backend: FakeImportBackend())
        await vm.loadConfig(text: "Host prod\nHostName prod.example.com")
        vm.reset()
        XCTAssertEqual(vm.phase, .idle)
        XCTAssertTrue(vm.rows.isEmpty)
        XCTAssertTrue(vm.unknownKeywords.isEmpty)
        XCTAssertNil(vm.lastError)
        XCTAssertNil(vm.sourcePath)
    }

    // MARK: - loadConfig(url:)

    func testLoadConfigFromURLReadsFile() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("mytunnel-import-test-\(UUID().uuidString).cfg")
        let text = """
        Host prod
            HostName prod.example.com
            User deploy
        """
        try text.write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let vm = ImportWizardViewModel(backend: FakeImportBackend())
        await vm.loadConfig(from: tmp)
        XCTAssertEqual(vm.phase, .preview)
        XCTAssertEqual(vm.rows.count, 1)
        XCTAssertEqual(vm.sourcePath, tmp.path)
    }

    func testLoadConfigFromMissingURLShowsError() async {
        let vm = ImportWizardViewModel(backend: FakeImportBackend())
        let missing = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")
        await vm.loadConfig(from: missing)
        XCTAssertEqual(vm.phase, .idle)
        XCTAssertNotNil(vm.lastError)
    }
}

// MARK: - FakeImportBackend

/// 单测用假 backend —— 记录 saveHost 调用，可指定某个 hostname 抛错模拟部分失败。
///
/// 用 actor 保护内部状态，跨线程调用安全（`ImportWizardBackend` 契约 `Sendable`）。
private actor FakeImportBackend: ImportWizardBackend {
    private var saved: [ImportWizardViewModel.Row] = []
    private var failingHostname: String?

    func failOnHostname(_ h: String) { self.failingHostname = h }
    func savedRows() -> [ImportWizardViewModel.Row] { saved }

    func saveHost(fromRow row: ImportWizardViewModel.Row) async throws {
        if let f = failingHostname, row.hostname == f {
            throw NSError(domain: "FakeImportBackend", code: 1, userInfo: [NSLocalizedDescriptionKey: "forced fail"])
        }
        saved.append(row)
    }
}
