import Foundation
import Security
import Logging

// MARK: - KeychainError

/// [KeychainStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/KeychainStore.swift) 向外暴露的归一化错误。
///
/// 只覆盖 Security framework 的"业务相关"错误码；其它（-34018 缺 entitlement、-25291 无 keychain 等）
/// 一律走 `.unhandled(status:)` 让上层从日志 / OSStatusName 里定位。
public enum KeychainError: Error, LocalizedError, Sendable, Equatable {
    /// `SecItemCopyMatching` / `SecItemUpdate` / `SecItemDelete` 返回 `errSecItemNotFound`。
    case notFound
    /// 保留给上层 API 兼容的 duplicate 错误码。`set` 已会自动收敛正常的
    /// update/add 并发竞态，不再对该情形抛出此 case。
    case duplicateItem
    /// 其它 OSStatus。`status` 是原始返回，`message` 是 `SecCopyErrorMessageString` 展开的英文描述。
    case unhandled(status: OSStatus, message: String)

    public var errorDescription: String? {
        switch self {
        case .notFound:
            return "Keychain 中未找到对应 item"
        case .duplicateItem:
            return "Keychain 中已存在同名 item（并发写入或状态污染）"
        case .unhandled(let status, let message):
            return "Keychain 操作失败（OSStatus \(status)）：\(message)"
        }
    }
}

// MARK: - KeychainStore

/// 通用密码型 Keychain 门面（`kSecClassGenericPassword`）。
///
/// **设计要点**（对应 [DESIGN §5.2](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L316-L319) 与 [§9 安全](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L447-L451)）：
/// - 用 `struct` 而不是 `actor`：Security framework 的 `SecItem*` 是同步阻塞 API 且内部自带锁；
///   套 `actor` 只会把同步调用点强行 `async` 化，没有实际收益。
/// - `set` = upsert：先 `SecItemUpdate` 失败再 `SecItemAdd`；若并发 writer 抢先 add，
///   会再做一次 update 收敛到最新值。
/// - `service` 默认 `com.mytunnel.app`（DESIGN §5.2）；构造时可覆盖，方便测试用 UUID 前缀隔离。
/// - **不接 Touch ID / SecAccessControl**：那是 T6.1 的活；本层只保证 CRUD 语义。
///
/// **关于 file-based vs Data Protection Keychain**（这是本类**唯一**需要注意的历史包袱）：
/// - Data Protection Keychain（`kSecUseDataProtectionKeychain: true`）是 Apple 现代推荐值，
///   语义与 iOS 一致，支持 access group 隔离；但**要求可执行文件带 keychain-access-groups
///   entitlement**（默认从 team-id 前缀组自动生成）；否则 `SecItem*` 全部返回 `-34018 errSecMissingEntitlement`。
/// - 命令行 `swift test` 产出的 `xctest` bundle 是**未签名**的可执行，无法带 entitlement；
///   本 MVP 阶段（Sprint S2 T2.3）**必须**支持 `swift test` 直接跑通，故选择 file-based Keychain
///   （不设 `kSecUseDataProtectionKeychain`，落到 login.keychain）。
/// - **TODO(T7.1)**：Developer ID 签名 + Hardened Runtime 落地后，重新评估是否切到 Data Protection Keychain
///   以获得 access group 隔离等好处；届时需要同步给测试 target 也加签或改门控。
public struct KeychainStore: Sendable {

    /// Keychain service 名。生产走 [DESIGN §5.2](file:///Users/puqingrui/workspace/Projects/MyTunnel/DESIGN.md#L319-L319) 约定的 `com.mytunnel.app`；
    /// 测试传入随机前缀实现用例间隔离。
    public let service: String

    private let logger: Logger

    public init(
        service: String = "com.mytunnel.app",
        logger: Logger = Logger(label: "com.mytunnel.keychain")
    ) {
        self.service = service
        self.logger = logger
    }

    // MARK: - CRUD

    /// upsert 一份密码到 Keychain。
    /// - Parameter password: 二进制安全，允许包含 `\0` / 非 UTF-8 序列。
    public func set(_ password: Data, account: String) throws {
        // 先尝试 update；miss 再 add。update 语义避免了 duplicate 分支。
        let query: [String: Any] = baseQuery(account: account)
        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: password
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var addQuery = query
            addQuery[kSecValueData as String] = password
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            switch addStatus {
            case errSecSuccess:
                return
            case errSecDuplicateItem:
                // update miss 与 add 之间，另一 writer 可能抢先插入。
                // set 的契约是 upsert，因此在已存 item 上重试 update，而不是把正常竞态暴露给上层。
                let retryStatus = SecItemUpdate(
                    query as CFDictionary,
                    attributesToUpdate as CFDictionary
                )
                guard retryStatus == errSecSuccess else {
                    throw unhandled(retryStatus, op: "SecItemUpdate.retry(\(account))")
                }
                return
            default:
                throw unhandled(addStatus, op: "SecItemAdd(\(account))")
            }
        default:
            throw unhandled(updateStatus, op: "SecItemUpdate(\(account))")
        }
    }

    /// 读取一份密码。**miss 时抛 `.notFound`**（不是返回 nil）—— 保持与 [SwiftDataStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Persistence/SwiftDataStore.swift) 一致的错误分支语义。
    public func get(account: String) throws -> Data {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                // 极不常见：Security 返回 success 但 payload 不是 Data
                throw KeychainError.unhandled(status: status, message: "SecItemCopyMatching returned non-Data payload")
            }
            return data
        case errSecItemNotFound:
            throw KeychainError.notFound
        default:
            throw unhandled(status, op: "SecItemCopyMatching(\(account))")
        }
    }

    /// 删除一份密码。**miss 时抛 `.notFound`**（幂等语义留给上层决定）。
    public func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            throw KeychainError.notFound
        default:
            throw unhandled(status, op: "SecItemDelete(\(account))")
        }
    }

    /// 幂等存在性判断 —— 不返回 payload，性能优于 `get`。
    public func exists(account: String) throws -> Bool {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = false
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return true
        case errSecItemNotFound:
            return false
        default:
            throw unhandled(status, op: "SecItemCopyMatching.exists(\(account))")
        }
    }

    // MARK: - Convenience: String

    /// 便捷方法：字符串密码（内部 UTF-8 编码）。**二进制安全场景请用 `set(_:account:)`。**
    public func setString(_ password: String, account: String) throws {
        try set(Data(password.utf8), account: account)
    }

    /// 便捷方法：读回字符串。若存的是非 UTF-8 二进制会抛 `.unhandled(status: 0, ...)`；
    /// 二进制场景请用 `get(account:)`。
    public func getString(account: String) throws -> String {
        let data = try get(account: account)
        guard let str = String(data: data, encoding: .utf8) else {
            throw KeychainError.unhandled(status: 0, message: "payload is not valid UTF-8")
        }
        return str
    }

    // MARK: - Internals

    private func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
            // 有意**不设** kSecUseDataProtectionKeychain —— 见类头注释关于 file-based 的说明。
        ]
    }

    private func unhandled(_ status: OSStatus, op: String) -> KeychainError {
        let message = (SecCopyErrorMessageString(status, nil) as String?) ?? "unknown"
        logger.error("\(op) failed: OSStatus \(status) — \(message)")
        return .unhandled(status: status, message: message)
    }
}
