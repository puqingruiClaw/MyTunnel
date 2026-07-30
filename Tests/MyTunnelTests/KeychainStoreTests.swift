import Foundation
import Security
import XCTest
@testable import MyTunnelPlatform

/// [KeychainStore](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Platform/KeychainStore.swift) 集成测试。
///
/// **隔离策略**：每条测试在 `setUp` 里生成一个 UUID 前缀作为 `service`，走完 `tearDown` 后清扫。
/// 与生产 service `com.mytunnel.app` 完全不冲突；就算测试意外崩溃留下垃圾也不影响真环境。
///
/// **门控**：若 `MYTUNNEL_SKIP_KEYCHAIN=1`（CI 上如遇 keychain 权限不足），整个 suite 跳过。
/// 本地 macOS 上默认全部跑，无需额外配置。
final class KeychainStoreTests: XCTestCase {

    private var store: KeychainStore!
    private var testService: String!

    override func setUpWithError() throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["MYTUNNEL_SKIP_KEYCHAIN"] == "1",
            "MYTUNNEL_SKIP_KEYCHAIN=1：跳过 Keychain 集成测试（CI 权限不足时可用）"
        )
        // 每条测试独立 service，防止用例间相互污染。
        testService = "com.mytunnel.tests.\(UUID().uuidString)"
        store = KeychainStore(service: testService)
    }

    override func tearDownWithError() throws {
        guard testService != nil else { return }
        // 清扫本 service 下所有 item（不指定 account 即全 service 匹配）。
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: testService as Any
        ]
        _ = SecItemDelete(query as CFDictionary)
        store = nil
        testService = nil
    }

    // MARK: - 基础 CRUD 往返

    func testSetThenGetRoundTrip() throws {
        let account = "user@bastion.prod"
        let secret = Data("hunter2".utf8)

        try store.set(secret, account: account)
        let got = try store.get(account: account)

        XCTAssertEqual(got, secret, "set/get 必须无损往返")
    }

    // MARK: - set 是 upsert（不是 duplicate）

    func testSetIsUpsertNotDuplicate() throws {
        let account = "upsert-account"
        try store.set(Data("v1".utf8), account: account)
        // 第二次写入必须成功（走 SecItemUpdate 分支），不能抛 duplicate。
        try store.set(Data("v2".utf8), account: account)

        XCTAssertEqual(try store.get(account: account), Data("v2".utf8),
                       "同一 account 再 set 必须覆盖旧值")
    }

    // MARK: - miss 语义：get / delete 抛 .notFound

    func testGetMissingThrowsNotFound() {
        do {
            _ = try store.get(account: "ghost-account")
            XCTFail("get 不存在的 account 必须抛 .notFound")
        } catch KeychainError.notFound {
            // ok
        } catch {
            XCTFail("期望 .notFound，实际 \(error)")
        }
    }

    func testDeleteMissingThrowsNotFound() {
        do {
            try store.delete(account: "ghost-account")
            XCTFail("delete 不存在的 account 必须抛 .notFound")
        } catch KeychainError.notFound {
            // ok
        } catch {
            XCTFail("期望 .notFound，实际 \(error)")
        }
    }

    // MARK: - delete 后 get 应 miss

    func testSetDeleteThenGetIsNotFound() throws {
        let account = "transient"
        try store.set(Data("bye".utf8), account: account)
        try store.delete(account: account)

        do {
            _ = try store.get(account: account)
            XCTFail("删除后 get 必须抛 .notFound")
        } catch KeychainError.notFound {
            // ok
        } catch {
            XCTFail("期望 .notFound，实际 \(error)")
        }
    }

    // MARK: - exists 幂等语义

    func testExistsReflectsPresence() throws {
        let account = "presence"
        XCTAssertFalse(try store.exists(account: account), "空 Keychain 中应返回 false")

        try store.set(Data("x".utf8), account: account)
        XCTAssertTrue(try store.exists(account: account), "set 后应返回 true")

        try store.delete(account: account)
        XCTAssertFalse(try store.exists(account: account), "delete 后应返回 false")
    }

    // MARK: - 二进制安全（含 \0、非 UTF-8 序列）

    func testBinarySafePayload() throws {
        let account = "binary"
        var raw = Data([0x00, 0xFF, 0xC3, 0x28, 0x00, 0xDE, 0xAD, 0xBE, 0xEF]) // 含 NUL + 非法 UTF-8
        raw.append(Data(count: 32)) // 追加零字节段
        try store.set(raw, account: account)

        XCTAssertEqual(try store.get(account: account), raw,
                       "含 NUL 与非法 UTF-8 字节的二进制载荷必须无损")
    }

    // MARK: - 大 payload（模拟 PEM 私钥 passphrase 场景，不用于存整个私钥）

    func testLargePayload() throws {
        let account = "large"
        // 4 KiB — 比常见 passphrase 大很多，仍应无损。
        let payload = Data(count: 4 * 1024).map { _ in UInt8.random(in: 0...255) }
        let data = Data(payload)
        try store.set(data, account: account)
        XCTAssertEqual(try store.get(account: account), data)
    }

    // MARK: - String 便捷方法

    func testStringConvenience() throws {
        let account = "with-unicode"
        let pw = "口令🔐@中文"
        try store.setString(pw, account: account)
        XCTAssertEqual(try store.getString(account: account), pw,
                       "UTF-8 便捷方法必须无损，含 emoji 与中文")
    }

    // MARK: - 独立 account 互不干扰

    func testDistinctAccountsAreIndependent() throws {
        try store.set(Data("A".utf8), account: "acct-a")
        try store.set(Data("B".utf8), account: "acct-b")

        XCTAssertEqual(try store.get(account: "acct-a"), Data("A".utf8))
        XCTAssertEqual(try store.get(account: "acct-b"), Data("B".utf8))

        try store.delete(account: "acct-a")
        XCTAssertFalse(try store.exists(account: "acct-a"))
        XCTAssertTrue(try store.exists(account: "acct-b"), "删 A 不应影响 B")
    }

    // MARK: - service 隔离验证

    func testDistinctServicesAreIsolated() throws {
        let other = KeychainStore(service: "com.mytunnel.tests.\(UUID().uuidString)")
        defer {
            let cleanup: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: other.service
            ]
            _ = SecItemDelete(cleanup as CFDictionary)
        }

        try store.set(Data("mine".utf8), account: "shared-account")
        // other 有相同 account 但不同 service —— 必须看不见 store 的值。
        XCTAssertFalse(try other.exists(account: "shared-account"),
                       "不同 service 的同名 account 应完全隔离")
    }
}
