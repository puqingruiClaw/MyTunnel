import Foundation
import Logging
import UserNotifications

// MARK: - Notification payload

/// **T5.3** —— 一条待递交的用户通知。UI/Platform 层只需要看到这些字段。
///
/// **不建模 category / thread-id / attachments**：v1.0 只需要"标题 + 副标题 + 唯一标识"三要素；
/// 若后续要支持"点击通知打开对应隧道详情"，再扩展 `userInfo` 字段。
public struct NotificationPayload: Sendable, Equatable {
    /// 语义类别 —— 供 UI 分组、去重、样式选择。
    public enum Kind: Sendable, Equatable {
        case tunnelConnected
        case tunnelDisconnected(reason: String?)
        case tunnelReconnecting(attempt: Int)
        case tunnelFailed(reason: String)
    }

    /// 系统通知的唯一 identifier —— 同一 identifier 后续投递会**替换**旧通知，
    /// 避免"隧道 A 断开 → 5 秒后重连成功"叠成 2 条通知刷屏。
    /// 命名规则：`mytunnel.<tunnelID>.<kindTag>` —— tunnelID 保证同一条隧道的通知归组，
    /// kindTag 让不同类型（connected / failed）不互相覆盖。
    public let identifier: String
    public let title: String
    public let body: String
    public let kind: Kind

    public init(identifier: String, title: String, body: String, kind: Kind) {
        self.identifier = identifier
        self.title = title
        self.body = body
        self.kind = kind
    }
}

// MARK: - Notification service protocol

/// 用户通知服务抽象。**为什么用协议**：
/// - 生产实现走 [UserNotificationsBridge](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/NotificationService.swift) 调 `UNUserNotificationCenter`；
/// - 测试注入 `FakeNotificationCenter` 直接断言 payload；
/// - Headless CLI 场景可以注入 no-op 实现避免弹出弹窗。
public protocol UserNotificationCenter: Sendable {
    /// 请求发通知权限。首次调用系统会弹权限窗；后续调用直接读缓存状态。
    /// - Returns: 用户是否授予。**不抛错** —— 权限被拒绝也是正常业务分支。
    func requestAuthorization() async -> Bool

    /// 递交一条通知。识别符相同的旧通知会被替换（系统语义）。
    /// - Throws: 底层递交失败（极少见 —— 通常是 payload 校验错）。
    func deliver(_ payload: NotificationPayload) async throws
}

// MARK: - UNUserNotificationCenter bridge

/// 生产实现 —— 桥接 `UNUserNotificationCenter`。
///
/// **为什么 actor 而不是 class**：`UNUserNotificationCenter.current()` 是 MainActor 敏感的（其内部
/// 有 delegate 主线程要求），我们把外部 API 全部标 async 让调用方看不到线程细节；actor 保证内部
/// 串行化 delivery 请求，避免并发调用同一 identifier 时的重排序。
public actor UserNotificationsBridge: UserNotificationCenter {
    private let center: UNUserNotificationCenter
    private let logger: Logger

    public init(
        center: UNUserNotificationCenter = .current(),
        logger: Logger = Logger(label: "com.mytunnel.notifications")
    ) {
        self.center = center
        self.logger = logger
    }

    public func requestAuthorization() async -> Bool {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            logger.info("notification authorization granted=\(granted)")
            return granted
        } catch {
            logger.warning("notification authorization request failed: \(error)")
            return false
        }
    }

    public func deliver(_ payload: NotificationPayload) async throws {
        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: payload.identifier,
            content: content,
            trigger: nil
        )
        try await center.add(request)
        logger.debug("delivered notification id=\(payload.identifier) kind=\(String(describing: payload.kind))")
    }
}
