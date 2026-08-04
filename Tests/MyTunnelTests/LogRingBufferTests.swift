import Foundation
import XCTest
import Logging
@testable import MyTunnelDomain

/// [LogRingBuffer](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Logging/LogRingBuffer.swift) 与 [LogRedactor](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Logging/LogRingBuffer.swift) 的单测。
///
/// **测试策略**：
/// - 环形缓冲：未满 / 恰满 / 已溢出三态；顺序保证；currentCount 语义；clear 复位；
/// - 脱敏器：`password=` / `passphrase:` / 引号包围 / token / API key；非敏感字段不改；
/// - Handler：抽取 metadata 里的 tunnelID；level 门限；对已泄漏的密码兜底脱敏。
final class LogRingBufferTests: XCTestCase {

    // MARK: - Ring buffer

    func testAppendUnderCapacityPreservesOrder() {
        let buf = LogRingBuffer(capacity: 5)
        for i in 1...3 {
            buf.append(entry("msg \(i)"))
        }
        let snap = buf.snapshot()
        XCTAssertEqual(snap.count, 3)
        XCTAssertEqual(snap.map(\.message), ["msg 1", "msg 2", "msg 3"])
        XCTAssertEqual(buf.currentCount, 3)
    }

    func testAppendExactCapacityFillsBuffer() {
        let buf = LogRingBuffer(capacity: 3)
        for i in 1...3 {
            buf.append(entry("msg \(i)"))
        }
        XCTAssertEqual(buf.currentCount, 3)
        XCTAssertEqual(buf.snapshot().map(\.message), ["msg 1", "msg 2", "msg 3"])
    }

    func testOverflowDropsOldest() {
        let buf = LogRingBuffer(capacity: 3)
        for i in 1...5 {
            buf.append(entry("msg \(i)"))
        }
        XCTAssertEqual(buf.currentCount, 3)
        // 只保留最新的 3 条，且顺序仍是"旧 → 新"
        XCTAssertEqual(buf.snapshot().map(\.message), ["msg 3", "msg 4", "msg 5"])
    }

    func testClearResetsBuffer() {
        let buf = LogRingBuffer(capacity: 3)
        buf.append(entry("a"))
        buf.append(entry("b"))
        buf.clear()
        XCTAssertEqual(buf.currentCount, 0)
        XCTAssertEqual(buf.snapshot(), [])
        // 清空后能重新写入
        buf.append(entry("c"))
        XCTAssertEqual(buf.snapshot().map(\.message), ["c"])
    }

    func testCurrentCountReflectsFullness() {
        let buf = LogRingBuffer(capacity: 10)
        XCTAssertEqual(buf.currentCount, 0)
        for i in 1...7 { buf.append(entry("m\(i)")) }
        XCTAssertEqual(buf.currentCount, 7)
        for i in 8...20 { buf.append(entry("m\(i)")) }
        XCTAssertEqual(buf.currentCount, 10, "溢出后 currentCount 卡在 capacity")
    }

    // MARK: - Redactor

    func testRedactsPasswordAssignment() {
        let input = "connecting user=deploy password=hunter2 host=example.com"
        let out = LogRedactor.redact(input)
        XCTAssertTrue(out.contains("password: ***"), "得到: \(out)")
        XCTAssertFalse(out.contains("hunter2"))
        XCTAssertTrue(out.contains("host=example.com"), "非敏感字段应保留")
    }

    func testRedactsPassphraseWithQuotes() {
        let input = #"config { "passphrase": "sec-1234" }"#
        let out = LogRedactor.redact(input)
        XCTAssertTrue(out.contains("passphrase: ***"))
        XCTAssertFalse(out.contains("sec-1234"))
    }

    func testRedactsTokenAndAPIKey() {
        let input = "headers: token=abcdef123 api_key=xyzzy something=harmless"
        let out = LogRedactor.redact(input)
        XCTAssertTrue(out.contains("token: ***"))
        XCTAssertTrue(out.contains("api_key: ***"))
        XCTAssertTrue(out.contains("something=harmless"))
    }

    func testLeavesNonSensitiveUntouched() {
        let input = "user=deploy host=example.com port=22"
        XCTAssertEqual(LogRedactor.redact(input), input)
    }

    // MARK: - LogRingHandler

    func testHandlerCapturesLogAndExtractsTunnelID() {
        let buf = LogRingBuffer(capacity: 10)
        var handler = LogRingHandler(label: "test", buffer: buf)
        handler.logLevel = .trace

        let id = UUID()
        #if compiler(>=6.2)
        handler.log(event: LogEvent(
            level: .info,
            message: "hello",
            metadata: ["tunnelID": .string(id.uuidString)],
            source: "test",
            file: #file,
            function: #function,
            line: #line
        ))
        #else
        handler.log(
            level: .info,
            message: "hello",
            metadata: ["tunnelID": .string(id.uuidString)],
            source: "test",
            file: #file,
            function: #function,
            line: #line
        )
        #endif

        let snap = buf.snapshot()
        XCTAssertEqual(snap.count, 1)
        XCTAssertEqual(snap[0].message, "hello")
        XCTAssertEqual(snap[0].tunnelID, id)
        XCTAssertEqual(snap[0].label, "test")
        XCTAssertEqual(snap[0].level, .info)
    }

    func testHandlerRedactsMessagesOnIngest() {
        let buf = LogRingBuffer(capacity: 10)
        var handler = LogRingHandler(label: "sec", buffer: buf)
        handler.logLevel = .trace

        #if compiler(>=6.2)
        handler.log(event: LogEvent(
            level: .info,
            message: "leaked password=hunter2 here",
            metadata: nil,
            source: "test",
            file: #file,
            function: #function,
            line: #line
        ))
        #else
        handler.log(
            level: .info,
            message: "leaked password=hunter2 here",
            metadata: nil,
            source: "test",
            file: #file,
            function: #function,
            line: #line
        )
        #endif

        let msg = buf.snapshot().first?.message ?? ""
        XCTAssertFalse(msg.contains("hunter2"), "缓冲里不应含明文密码：\(msg)")
        XCTAssertTrue(msg.contains("***"))
    }

    // MARK: - Helpers

    private func entry(_ message: String, level: Logger.Level = .info) -> LogEntry {
        LogEntry(level: level, label: "test", message: message)
    }
}
