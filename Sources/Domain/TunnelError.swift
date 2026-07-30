import Foundation
import MyTunnelSSH

// MARK: - TunnelError

/// 面向用户的错误归一化视图。
///
/// **为什么再套一层**：
/// - [SSHEngineError](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift#L111-L122) / [SSHConfigBuildError](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/SSHConfigBuilder.swift#L8-L17) /
///   [CredentialServiceError](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) / [TunnelManagerError](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift#L66-L80) 描述"哪一层出了什么错"，
///   —— 那是**开发者视角**；
/// - UI 层想显示的是"这是不是可重试？要不要提示用户去改密码？可不可以复制诊断信息？"，
///   —— 那是**用户视角**。
///
/// 分类维度（[category](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelError.swift)）：
/// - `.auth`：用户凭证问题（换密码 / 换密钥可修复）；
/// - `.network`：DNS / TCP / SSH 握手层（重试或换网络可修复）；
/// - `.hostKey`：host key 不匹配（人工介入 —— 换 fingerprint 或强制信任）；
/// - `.config`：本地配置层错误（editor 应挡在保存前，运行时出现说明是脏数据）；
/// - `.forward`：某条 forwarding rule 建立失败（端口占用 / 权限）；
/// - `.internalError`：其余"不该发生"的场景（日志诊断）。
public struct TunnelError: Error, Equatable, Sendable, Identifiable, LocalizedError {
    public enum Category: String, Sendable, Equatable, CaseIterable {
        case auth
        case network
        case hostKey
        case config
        case forward
        case internalError
    }

    /// 稳定 ID：用于 SwiftUI toast 队列去重 & 生命周期跟踪。
    public let id: UUID
    public let category: Category
    /// 面向用户的一句话摘要（≤ 60 字），Toast 首行。
    public let title: String
    /// 具体说明，Toast 副标题 / 详情面板正文。
    public let message: String
    /// 可选修复提示（"检查密码" / "确认远端端口未被占用"…）。
    public let hint: String?
    /// 是否值得建议用户"稍后重试"（区别于 `.auth` / `.hostKey` 需要人工介入的场景）。
    public let isRetryable: Bool

    public init(
        id: UUID = UUID(),
        category: Category,
        title: String,
        message: String,
        hint: String? = nil,
        isRetryable: Bool
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.message = message
        self.hint = hint
        self.isRetryable = isRetryable
    }

    public var errorDescription: String? { title }
}

// MARK: - Mapping from underlying errors

public extension TunnelError {

    /// 从 [SSHEngineError](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift#L111-L122) 归一化。
    static func from(_ e: SSHEngineError) -> TunnelError {
        switch e {
        case .invalidEndpoint(let msg):
            return .init(
                category: .config,
                title: "SSH 端点无效",
                message: msg,
                hint: "在编辑器中检查主机地址与端口",
                isRetryable: false
            )
        case .connectFailed(let u):
            return .init(
                category: .network,
                title: "无法连接到 SSH 服务",
                message: u,
                hint: "检查网络连通性与主机是否在线",
                isRetryable: true
            )
        case .handshakeFailed(let u):
            return .init(
                category: .network,
                title: "SSH 握手失败",
                message: u,
                hint: "可能是服务端版本 / 算法不兼容",
                isRetryable: true
            )
        case .authenticationFailed(let u):
            return .init(
                category: .auth,
                title: "认证失败",
                message: u,
                hint: "确认用户名、密码或私钥 / passphrase 是否正确",
                isRetryable: false
            )
        case .hostKeyMismatch(let expected, let actual):
            return .init(
                category: .hostKey,
                title: "Host key 不匹配",
                message: "expected=\(expected)\nactual=\(actual)",
                hint: "服务端指纹已变更；确认无中间人后再重新信任",
                isRetryable: false
            )
        case .forwardFailed(let spec, let u):
            return .init(
                category: .forward,
                title: "端口转发失败：\(spec.direction.rawValue) \(spec.bindPort)",
                message: u,
                hint: "检查监听端口是否被占用或需要 root 权限",
                isRetryable: true
            )
        case .libraryNotAvailable(let msg):
            return .init(
                category: .internalError,
                title: "SSH 库不可用",
                message: msg,
                hint: nil,
                isRetryable: false
            )
        case .notImplemented(let msg):
            return .init(
                category: .internalError,
                title: "尚未实现",
                message: msg,
                hint: nil,
                isRetryable: false
            )
        case .processFailed(let code, let tail):
            return .init(
                category: .internalError,
                title: "子进程失败（exit=\(code)）",
                message: tail,
                hint: nil,
                isRetryable: true
            )
        case .unexpected(let msg):
            return .init(
                category: .internalError,
                title: "未预期错误",
                message: msg,
                hint: nil,
                isRetryable: true
            )
        }
    }

    /// 从 [SSHConfigBuildError](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/SSHConfigBuilder.swift#L8-L27) 归一化。
    static func from(_ e: SSHConfigBuildError) -> TunnelError {
        .init(
            category: .config,
            title: "隧道配置无效",
            message: e.errorDescription ?? String(describing: e),
            hint: "打开编辑器并保存以修复配置",
            isRetryable: false
        )
    }

    /// 从 [CredentialServiceError](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/CredentialService.swift) 归一化。
    static func from(_ e: CredentialServiceError) -> TunnelError {
        switch e {
        case .hostMissing(let id):
            return .init(
                category: .config,
                title: "隧道缺少主机配置",
                message: "tunnel(\(id.uuidString)) 未绑定 HostAlias。",
                hint: "编辑器中重新配置 SSH 主机",
                isRetryable: false
            )
        case .configurationInvalid(let reason):
            return .init(
                category: .config,
                title: "凭证配置不完整",
                message: reason,
                hint: "编辑器中重新保存密码 / 选择私钥",
                isRetryable: false
            )
        case .userCancelled:
            return .init(
                category: .auth,
                title: "已取消凭证输入",
                message: "用户取消了密码 / passphrase 输入。",
                hint: nil,
                isRetryable: true
            )
        case .underlying(let inner):
            return .init(
                category: .internalError,
                title: "凭证访问失败",
                message: (inner as NSError).localizedDescription,
                hint: "确认系统 Keychain 服务可用",
                isRetryable: true
            )
        }
    }

    /// 从 [TunnelManagerError](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelManager.swift#L66-L80) 归一化。
    static func from(_ e: TunnelManagerError) -> TunnelError {
        switch e {
        case .tunnelNotFound(let id):
            return .init(
                category: .internalError,
                title: "隧道不存在",
                message: "tunnel(\(id.uuidString)) 未在 manager 中注册。",
                hint: "尝试刷新列表",
                isRetryable: false
            )
        case .storeUnavailable(let u):
            return .init(
                category: .internalError,
                title: "本地存储不可用",
                message: u,
                hint: "重启应用或检查磁盘权限",
                isRetryable: true
            )
        }
    }

    /// 兜底：任何 `Error` 都能被这里吸收 —— 保证 UI 层永远拿到 TunnelError，永不裸露 `Error`。
    static func fromAny(_ error: Error) -> TunnelError {
        if let e = error as? TunnelError { return e }
        if let e = error as? SSHEngineError { return .from(e) }
        if let e = error as? SSHConfigBuildError { return .from(e) }
        if let e = error as? CredentialServiceError { return .from(e) }
        if let e = error as? TunnelManagerError { return .from(e) }
        return .init(
            category: .internalError,
            title: "未知错误",
            message: (error as NSError).localizedDescription,
            hint: nil,
            isRetryable: true
        )
    }
}
