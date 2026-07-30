import Foundation
import Combine
import Logging
import MyTunnelDomain
import MyTunnelPlatform

// MARK: - TunnelEditorDraft

/// [TunnelEditorView](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorView.swift) 的表单载荷。
///
/// **为什么单独建 struct 而非直接绑 [Tunnel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) `@Model`**：
/// - SwiftData `@Model` 实例的 mutation 是**立即持久化**的（context 追踪 + 后续 save），
///   与"用户点 Cancel 就丢弃"的表单语义冲突；
/// - `@Model` 属性跨 actor 传到 `@MainActor` view model 会踩到 Sendable 警告；
/// - 值类型 draft 可以 `Equatable` 判 dirty、可以 `Codable` 序列化用于崩溃恢复（T4.x 扩展）；
/// - 与 T2.8 [TunnelListItem](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift) 同款"UI 快照 vs. 持久化模型"分层策略。
///
/// **仅覆盖 Local Forward 字段**（对齐 [PLAN T2.9](file:///Users/puqingrui/workspace/Projects/MyTunnel/PLAN.md#L114-L114) "仅 Local Forward 字段" 边界）：
/// - `kind` 固定 `.local`；`.remote / .dynamic` 由后续 sprint 交付；
/// - 单条 [ForwardBinding](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/TunnelValueTypes.swift)（99% 用户场景足够）；
/// - `auth` 仅暴露 `.password / .publicKey`；`.agent / .keyboardInteractive` 走 T3.x。
public struct TunnelEditorDraft: Equatable, Sendable {

    // MARK: General
    public var name: String
    public var autoStart: Bool
    public var autoReconnect: Bool
    /// 0 = 无限次（与 [Tunnel.maxRetries](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift#L50-L51) 语义一致）。
    public var maxRetries: Int

    // MARK: Connection (host)
    public var hostname: String
    public var hostPort: Int
    public var user: String
    public var auth: AuthMethod
    /// 仅 `.password` 时显式录入；写入后走 Keychain。
    /// 编辑既有隧道时**永远为空**：Keychain 只读，UI 无需回显（`nil` = 保持原值）。
    public var password: String

    // MARK: Local Forward binding
    public var listenHost: String
    public var listenPort: Int
    public var targetHost: String
    public var targetPort: Int

    public static let empty = TunnelEditorDraft(
        name: "",
        autoStart: false,
        autoReconnect: true,
        maxRetries: 0,
        hostname: "",
        hostPort: 22,
        user: "",
        auth: .password,
        password: "",
        listenHost: "127.0.0.1",
        listenPort: 0,
        targetHost: "",
        targetPort: 0
    )
}

// MARK: - TunnelEditorError

/// 表单校验错误码。**枚举而非字符串**是关键：让 UI 层可以做 i18n / 高亮定位到具体字段。
public enum TunnelEditorError: Error, Equatable, LocalizedError, Sendable {
    case nameEmpty
    case hostnameEmpty
    case userEmpty
    case hostPortInvalid(Int)
    case listenHostEmpty
    case listenPortInvalid(Int)
    case targetHostEmpty
    case targetPortInvalid(Int)
    case passwordRequired
    /// 底层 store / keychain 抛错。
    case persistenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .nameEmpty: return "请输入隧道名"
        case .hostnameEmpty: return "请输入 SSH 主机地址"
        case .userEmpty: return "请输入用户名"
        case .hostPortInvalid(let p): return "SSH 端口不合法：\(p)（应为 1..65535）"
        case .listenHostEmpty: return "请输入本地监听地址"
        case .listenPortInvalid(let p): return "本地监听端口不合法：\(p)（应为 0..65535，0 = 随机）"
        case .targetHostEmpty: return "请输入目标主机"
        case .targetPortInvalid(let p): return "目标端口不合法：\(p)（应为 1..65535）"
        case .passwordRequired: return "使用密码认证时必须输入密码"
        case .persistenceFailed(let msg): return "保存失败：\(msg)"
        }
    }

    /// 精确定位到出错字段，便于 UI 高亮。
    public var field: TunnelEditorField? {
        switch self {
        case .nameEmpty: return .name
        case .hostnameEmpty: return .hostname
        case .userEmpty: return .user
        case .hostPortInvalid: return .hostPort
        case .listenHostEmpty: return .listenHost
        case .listenPortInvalid: return .listenPort
        case .targetHostEmpty: return .targetHost
        case .targetPortInvalid: return .targetPort
        case .passwordRequired: return .password
        case .persistenceFailed: return nil
        }
    }
}

public enum TunnelEditorField: String, Sendable {
    case name, hostname, hostPort, user, password
    case listenHost, listenPort, targetHost, targetPort
}

// MARK: - TunnelEditorBackend

/// 编辑器视图模型的后端契约。
///
/// **为什么抽协议**：view model 只关心"保存 draft / 加载既有 tunnel"这两个动作；
/// 不需要知道 [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift) + [KeychainStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/KeychainStore.swift) 的组合细节。
/// 测试用 [FakeEditorBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/TunnelEditorViewModelTests.swift) 就能覆盖 view model 的全部行为。
public protocol TunnelEditorBackend: Sendable {
    /// 新建：写 host + tunnel + 可选 keychain。返回新 tunnel 的 UUID。
    func saveNew(draft: TunnelEditorDraft) async throws -> UUID
    /// 编辑：按 UUID 更新既有 tunnel + 其 host + bindings；password 非空则同步 upsert Keychain。
    func saveExisting(id: UUID, draft: TunnelEditorDraft) async throws
    /// 加载既有 tunnel 到 draft（用于打开编辑器时预填）。
    func loadExisting(id: UUID) async throws -> TunnelEditorDraft
}

// MARK: - TunnelEditorStoreBackend

/// 生产实现：[SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift) + [KeychainStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/KeychainStore.swift) 组合。
///
/// **保存流程**：先建 [HostAlias](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/HostAlias.swift) → 建 [Tunnel](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/Tunnel.swift) 挂载它 → 可选写 Keychain。
/// **失败**任一步都会把已提交的 SwiftData 保留（`.password` 场景下 Keychain 失败**不回滚** tunnel），
/// 用户可以在编辑器里再点一次保存补上 —— 与 [CredentialService.storePassword](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 的"写失败只 warn"哲学一致。
@available(macOS 14, *)
public struct TunnelEditorStoreBackend: TunnelEditorBackend {
    private let store: SwiftDataStore
    private let keychain: KeychainStore

    public init(store: SwiftDataStore, keychain: KeychainStore = KeychainStore()) {
        self.store = store
        self.keychain = keychain
    }

    public func saveNew(draft: TunnelEditorDraft) async throws -> UUID {
        let keychainRef: String? = (draft.auth == .password) ? Self.makeKeychainRef(draft: draft) : nil
        let host = HostAlias(
            hostname: draft.hostname,
            port: draft.hostPort,
            user: draft.user,
            auth: draft.auth,
            keychainRef: keychainRef
        )
        let tunnel = Tunnel(
            name: draft.name,
            kind: .local,
            host: host,
            bindings: [Self.makeBinding(from: draft)],
            autoStart: draft.autoStart,
            autoReconnect: draft.autoReconnect,
            maxRetries: draft.maxRetries
        )
        do {
            try await store.createTunnel(tunnel)
        } catch {
            throw TunnelEditorError.persistenceFailed(error.localizedDescription)
        }
        if draft.auth == .password, !draft.password.isEmpty, let ref = keychainRef {
            do {
                try keychain.setString(draft.password, account: ref)
            } catch {
                throw TunnelEditorError.persistenceFailed("Keychain: \(error.localizedDescription)")
            }
        }
        return tunnel.id
    }

    public func saveExisting(id: UUID, draft: TunnelEditorDraft) async throws {
        var refForKeychainWrite: String?
        do {
            try await store.updateTunnel(id: id) { t in
                t.name = draft.name
                t.autoStart = draft.autoStart
                t.autoReconnect = draft.autoReconnect
                t.maxRetries = draft.maxRetries
                t.bindings = [Self.makeBinding(from: draft)]
                if let host = t.host {
                    host.hostname = draft.hostname
                    host.port = draft.hostPort
                    host.user = draft.user
                    host.auth = draft.auth
                    if draft.auth == .password {
                        if host.keychainRef == nil {
                            host.keychainRef = Self.makeKeychainRef(draft: draft)
                        }
                        refForKeychainWrite = host.keychainRef
                    }
                }
            }
        } catch {
            throw TunnelEditorError.persistenceFailed(error.localizedDescription)
        }
        if draft.auth == .password, !draft.password.isEmpty, let ref = refForKeychainWrite {
            do {
                try keychain.setString(draft.password, account: ref)
            } catch {
                throw TunnelEditorError.persistenceFailed("Keychain: \(error.localizedDescription)")
            }
        }
    }

    public func loadExisting(id: UUID) async throws -> TunnelEditorDraft {
        do {
            let t = try await store.fetchTunnel(id: id)
            let host = t.host
            let first = t.bindings.first
            return TunnelEditorDraft(
                name: t.name,
                autoStart: t.autoStart,
                autoReconnect: t.autoReconnect,
                maxRetries: t.maxRetries,
                hostname: host?.hostname ?? "",
                hostPort: host?.port ?? 22,
                user: host?.user ?? "",
                auth: host?.auth ?? .password,
                password: "", // 密码永远不回显
                listenHost: first?.listenHost ?? "127.0.0.1",
                listenPort: first?.listenPort ?? 0,
                targetHost: first?.targetHost ?? "",
                targetPort: first?.targetPort ?? 0
            )
        } catch {
            throw TunnelEditorError.persistenceFailed(error.localizedDescription)
        }
    }

    private static func makeBinding(from draft: TunnelEditorDraft) -> ForwardBinding {
        ForwardBinding(
            listenHost: draft.listenHost,
            listenPort: draft.listenPort,
            targetHost: draft.targetHost,
            targetPort: draft.targetPort
        )
    }

    /// 与 [CredentialAccountKey](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 保持形状：`ssh:<user>@<host>:<port>`。
    private static func makeKeychainRef(draft: TunnelEditorDraft) -> String {
        "ssh:\(draft.user)@\(draft.hostname):\(draft.hostPort)"
    }
}

// MARK: - TunnelEditorViewModel

/// 隧道编辑器视图模型。
///
/// **职责**：
/// 1. 持有可编辑的 [TunnelEditorDraft](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)；
/// 2. 表单校验（同步纯函数，见 [validate()](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)）；
/// 3. 保存转发到 [TunnelEditorBackend](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)；成功后调用 `onSaved` 回调（触发主窗口 reload）。
///
/// **失败恢复**：`lastError` 承载最近一次错误，UI 层可高亮 [TunnelEditorError.field](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) 对应控件。
@MainActor
public final class TunnelEditorViewModel: ObservableObject {

    // MARK: Published

    @Published public var draft: TunnelEditorDraft
    @Published public private(set) var lastError: TunnelEditorError?
    @Published public private(set) var isSaving: Bool = false
    @Published public private(set) var didSave: Bool = false

    // MARK: Deps

    private let backend: TunnelEditorBackend
    private let logger: Logger

    /// 编辑既有 tunnel 时的 id；`nil` = 新建。
    public let editingID: UUID?

    /// 保存成功后被调用（通常触发 [TunnelListViewModel.reloadFromStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/UI/MainWindow/TunnelListViewModel.swift)）。
    public var onSaved: (@MainActor (UUID) -> Void)?

    // MARK: Init

    public init(
        backend: TunnelEditorBackend,
        editingID: UUID? = nil,
        initialDraft: TunnelEditorDraft = .empty,
        logger: Logger = Logger(label: "com.mytunnel.ui.editor")
    ) {
        self.backend = backend
        self.editingID = editingID
        self.draft = initialDraft
        self.logger = logger
    }

    // MARK: Loading

    /// 打开编辑器时若是"编辑"模式，从 backend 加载既有 draft。
    public func loadIfNeeded() async {
        guard let id = editingID else { return }
        do {
            let loaded = try await backend.loadExisting(id: id)
            self.draft = loaded
        } catch let e as TunnelEditorError {
            self.lastError = e
        } catch {
            self.lastError = .persistenceFailed(error.localizedDescription)
        }
    }

    // MARK: Validation

    /// 纯函数校验；返回 `nil` 表示 draft 合法。
    ///
    /// **顺序敏感**：按用户从上往下填表的顺序返回**第一个**错误，
    /// 让 UI 逐字段引导用户修复，而不是一次性冒一堆红。
    public func validate() -> TunnelEditorError? {
        Self.validate(draft: draft)
    }

    public static func validate(draft: TunnelEditorDraft) -> TunnelEditorError? {
        if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .nameEmpty
        }
        if draft.hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .hostnameEmpty
        }
        if !(1...65_535).contains(draft.hostPort) {
            return .hostPortInvalid(draft.hostPort)
        }
        if draft.user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .userEmpty
        }
        if draft.listenHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .listenHostEmpty
        }
        // 0 = OS 分配随机端口（与 [ForwardBinding.listenPort](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Models/TunnelValueTypes.swift#L48-L49) 语义一致）
        if !(0...65_535).contains(draft.listenPort) {
            return .listenPortInvalid(draft.listenPort)
        }
        if draft.targetHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .targetHostEmpty
        }
        if !(1...65_535).contains(draft.targetPort) {
            return .targetPortInvalid(draft.targetPort)
        }
        return nil
    }

    // MARK: Save

    /// 保存。异步执行；结果写到 `lastError / didSave`。
    public func save() async {
        if let err = validate() {
            self.lastError = err
            return
        }
        self.isSaving = true
        defer { self.isSaving = false }

        do {
            let savedID: UUID
            if let id = editingID {
                try await backend.saveExisting(id: id, draft: draft)
                savedID = id
            } else {
                savedID = try await backend.saveNew(draft: draft)
            }
            self.lastError = nil
            self.didSave = true
            onSaved?(savedID)
        } catch let e as TunnelEditorError {
            self.lastError = e
            logger.error("save failed: \(String(describing: e))")
        } catch {
            self.lastError = .persistenceFailed(error.localizedDescription)
            logger.error("save failed: \(error)")
        }
    }
}
