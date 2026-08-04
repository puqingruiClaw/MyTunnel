import Foundation
import XCTest
@testable import MyTunnelDomain
@testable import MyTunnelPlatform
@testable import MyTunnelUI

/// [TunnelEditorViewModel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) 的单元测试。
///
/// **策略**：全部走 `FakeEditorBackend`；不碰 SwiftData / Keychain 真实层。
/// 那两条链路的 round-trip 分别有 [SwiftDataStoreTests](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/SwiftDataStoreTests.swift)
/// 与 [KeychainStoreTests](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/KeychainStoreTests.swift) 已经覆盖，
/// 本 suite 关注 view model 自身的 draft/validation/save 编排。
@MainActor
final class TunnelEditorViewModelTests: XCTestCase {

    // MARK: - Validation

    func testValidationRejectsEmptyName() {
        var draft = TunnelEditorDraft.empty
        draft.hostname = "h"
        draft.user = "u"
        draft.targetHost = "t"
        draft.targetPort = 3306
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .nameEmpty)
    }

    func testValidationRejectsEmptyHostname() {
        var draft = validDraft()
        draft.hostname = "  "
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .hostnameEmpty)
    }

    func testValidationRejectsInvalidHostPort() {
        var draft = validDraft()
        draft.hostPort = 0
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .hostPortInvalid(0))

        draft.hostPort = 70_000
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .hostPortInvalid(70_000))
    }

    func testValidationRejectsEmptyUser() {
        var draft = validDraft()
        draft.user = ""
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .userEmpty)
    }

    func testValidationAllowsListenPortZeroForRandom() {
        var draft = validDraft()
        draft.listenPort = 0
        XCTAssertNil(TunnelEditorViewModel.validate(draft: draft),
                     "listenPort = 0 表示随机端口，属于合法值")
    }

    func testValidationRejectsInvalidListenPort() {
        var draft = validDraft()
        draft.listenPort = -1
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .listenPortInvalid(-1))

        draft.listenPort = 65_536
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .listenPortInvalid(65_536))
    }

    func testValidationRejectsEmptyTargetHost() {
        var draft = validDraft()
        draft.targetHost = ""
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .targetHostEmpty)
    }

    func testValidationRejectsInvalidTargetPort() {
        var draft = validDraft()
        draft.targetPort = 0
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .targetPortInvalid(0))
    }

    func testValidationErrorFieldMappingIsExhaustive() {
        // 每种 error case 必须能定位到具体字段（除 persistenceFailed）。
        let cases: [TunnelEditorError] = [
            .nameEmpty, .hostnameEmpty, .userEmpty, .hostPortInvalid(0),
            .listenHostEmpty, .listenPortInvalid(0), .targetHostEmpty, .targetPortInvalid(0),
            .passwordRequired, .passphraseRequired, .identityFileRequired
        ]
        for c in cases {
            XCTAssertNotNil(c.field, "\(c) 应能映射到具体字段")
        }
        XCTAssertNil(TunnelEditorError.persistenceFailed("x").field,
                     "持久化错误没有明确字段归属")
    }

    // MARK: - T3.4 Dynamic form validation

    func testValidationSkipsTargetForDynamicKind() {
        var draft = validDraft()
        draft.kind = .dynamic
        draft.targetHost = ""
        draft.targetPort = 0
        XCTAssertNil(TunnelEditorViewModel.validate(draft: draft),
                     "dynamic 转发忽略 target 字段")
    }

    func testValidationRequiresPositiveListenPortForDynamicKind() {
        var draft = validDraft()
        draft.kind = .dynamic
        draft.listenPort = 0
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft),
                       .listenPortInvalid(0),
                       "dynamic (SOCKS5) 出口需要固定端口，不能是 0")
    }

    func testValidationRemoteKindStillRequiresTarget() {
        var draft = validDraft()
        draft.kind = .remote
        draft.targetHost = ""
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .targetHostEmpty)
    }

    // MARK: - T3.2 Public-key validation

    func testValidationRejectsPublicKeyWithoutIdentityFile() {
        var draft = validDraft()
        draft.auth = .publicKey(passphraseInKeychain: false)
        draft.identityFile = nil
        XCTAssertEqual(TunnelEditorViewModel.validate(draft: draft), .identityFileRequired)
    }

    func testValidationAcceptsPublicKeyWithIdentityFile() {
        var draft = validDraft()
        draft.auth = .publicKey(passphraseInKeychain: true)
        draft.identityFile = URL(fileURLWithPath: "/tmp/id_ed25519")
        draft.usePassphrase = true
        draft.passphrase = "hunter2"
        XCTAssertNil(TunnelEditorViewModel.validate(draft: draft))
    }

    func testNewPasswordTunnelRequiresPassword() {
        var draft = validDraft()
        draft.password = ""
        let vm = TunnelEditorViewModel(backend: FakeEditorBackend(), initialDraft: draft)

        XCTAssertEqual(vm.validate(), .passwordRequired)
    }

    func testExistingPasswordTunnelAllowsBlankPassword() {
        var draft = validDraft()
        draft.password = ""
        let vm = TunnelEditorViewModel(
            backend: FakeEditorBackend(),
            editingID: UUID(),
            initialDraft: draft
        )

        XCTAssertNil(vm.validate(), "编辑时留空表示保留 Keychain 旧值")
    }

    func testNewProtectedPrivateKeyRequiresPassphrase() {
        var draft = validDraft()
        draft.auth = .publicKey(passphraseInKeychain: true)
        draft.identityFile = URL(fileURLWithPath: "/tmp/id_ed25519")
        draft.usePassphrase = true
        draft.passphrase = ""
        let vm = TunnelEditorViewModel(backend: FakeEditorBackend(), initialDraft: draft)

        XCTAssertEqual(vm.validate(), .passphraseRequired)
    }

    // MARK: - Save · new

    func testSaveNewRoundTrip() async {
        let backend = FakeEditorBackend()
        let vm = TunnelEditorViewModel(backend: backend, editingID: nil, initialDraft: validDraft())

        var savedID: UUID?
        vm.onSaved = { id in savedID = id }
        await vm.save()

        XCTAssertNil(vm.lastError, "合法 draft 保存不应报错")
        XCTAssertTrue(vm.didSave)
        XCTAssertEqual(backend.savedNew.count, 1)
        XCTAssertEqual(backend.savedNew.first?.name, "test-tunnel")
        XCTAssertNotNil(savedID)
    }

    func testSaveNewSurfacesValidationErrorAndSkipsBackend() async {
        let backend = FakeEditorBackend()
        var draft = validDraft()
        draft.name = ""
        let vm = TunnelEditorViewModel(backend: backend, editingID: nil, initialDraft: draft)

        await vm.save()
        XCTAssertEqual(vm.lastError, .nameEmpty)
        XCTAssertFalse(vm.didSave, "校验失败时不应触发 didSave")
        XCTAssertTrue(backend.savedNew.isEmpty, "校验失败时不应调用 backend")
    }

    // MARK: - Save · existing

    func testLoadExistingPrefillsDraft() async {
        let backend = FakeEditorBackend()
        let id = UUID()
        backend.stubExisting[id] = existingDraft(name: "prod-mysql")
        let vm = TunnelEditorViewModel(backend: backend, editingID: id)

        await vm.loadIfNeeded()
        XCTAssertEqual(vm.draft.name, "prod-mysql")
        XCTAssertEqual(vm.draft.hostname, "bastion.prod")
        XCTAssertEqual(vm.draft.listenPort, 3307)
    }

    func testSaveExistingCallsSaveExistingNotSaveNew() async {
        let backend = FakeEditorBackend()
        let id = UUID()
        backend.stubExisting[id] = existingDraft(name: "prod-mysql")
        let vm = TunnelEditorViewModel(backend: backend, editingID: id)

        await vm.loadIfNeeded()
        vm.draft.name = "prod-mysql-v2"
        await vm.save()

        XCTAssertEqual(backend.savedExisting.count, 1)
        XCTAssertEqual(backend.savedExisting.first?.id, id)
        XCTAssertEqual(backend.savedExisting.first?.draft.name, "prod-mysql-v2")
        XCTAssertTrue(backend.savedNew.isEmpty, "编辑模式不应走新建分支")
    }

    // MARK: - Save · error surface

    func testSaveSurfacesBackendPersistenceError() async {
        let backend = FakeEditorBackend()
        backend.injectSaveNewError = .persistenceFailed("disk full")
        let vm = TunnelEditorViewModel(backend: backend, editingID: nil, initialDraft: validDraft())

        await vm.save()
        XCTAssertEqual(vm.lastError, .persistenceFailed("disk full"))
        XCTAssertFalse(vm.didSave)
    }

    // MARK: - Helpers

    private func validDraft() -> TunnelEditorDraft {
        TunnelEditorDraft(
            name: "test-tunnel",
            autoStart: false,
            autoReconnect: true,
            maxRetries: 0,
            hostname: "bastion.prod",
            hostPort: 22,
            user: "deploy",
            auth: .password,
            password: "hunter2",
            identityFile: nil,
            usePassphrase: false,
            passphrase: "",
            kind: .local,
            listenHost: "127.0.0.1",
            listenPort: 3307,
            targetHost: "mysql.internal",
            targetPort: 3306
        )
    }

    private func existingDraft(name: String) -> TunnelEditorDraft {
        TunnelEditorDraft(
            name: name,
            autoStart: false,
            autoReconnect: true,
            maxRetries: 3,
            hostname: "bastion.prod",
            hostPort: 22,
            user: "deploy",
            auth: .password,
            password: "",
            identityFile: nil,
            usePassphrase: false,
            passphrase: "",
            kind: .local,
            listenHost: "127.0.0.1",
            listenPort: 3307,
            targetHost: "mysql.internal",
            targetPort: 3306
        )
    }
}

// MARK: - FakeEditorBackend

/// [TunnelEditorBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) 的可控测试替身。
///
/// **线程安全**：所有可变字段用 @unchecked Sendable + NSLock；测试用例都在 MainActor，
/// 但协议本身是 async / Sendable，编译器要求。
final class FakeEditorBackend: TunnelEditorBackend, @unchecked Sendable {
    private let lock = NSLock()

    // Stub inputs
    var stubExisting: [UUID: TunnelEditorDraft] = [:]
    var injectSaveNewError: TunnelEditorError?
    var injectSaveExistingError: TunnelEditorError?
    var injectLoadError: TunnelEditorError?

    // Captured outputs
    private(set) var savedNew: [TunnelEditorDraft] = []
    private(set) var savedExisting: [(id: UUID, draft: TunnelEditorDraft)] = []
    private(set) var loadCalls: [UUID] = []

    func saveNew(draft: TunnelEditorDraft) async throws -> UUID {
        try lock.withLock {
            if let e = injectSaveNewError { throw e }
            let id = UUID()
            savedNew.append(draft)
            return id
        }
    }

    func saveExisting(id: UUID, draft: TunnelEditorDraft) async throws {
        try lock.withLock {
            if let e = injectSaveExistingError { throw e }
            savedExisting.append((id, draft))
        }
    }

    func loadExisting(id: UUID) async throws -> TunnelEditorDraft {
        try lock.withLock {
            loadCalls.append(id)
            if let e = injectLoadError { throw e }
            guard let d = stubExisting[id] else {
                throw TunnelEditorError.persistenceFailed("not found: \(id)")
            }
            return d
        }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
