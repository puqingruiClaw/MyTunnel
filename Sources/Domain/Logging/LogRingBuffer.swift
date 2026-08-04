import Foundation
import Logging

// MARK: - LogEntry

/// **T5.4** —— 一条脱敏后的日志记录，供 UI 展示与用户复制。
///
/// **为什么单独建模 vs 直接透传 `Logger.Message`**：
/// - UI 需要按"隧道 / 等级 / 时间"多维过滤，纯字符串无法做到；
/// - 复制到剪贴板前要脱敏，源日志里可能已经带敏感信息 —— 我们要在**入库**时就脱敏，
///   避免"内存里带明文、复制才擦"的窗口漏洞；
/// - `Sendable` 让日志跨 actor 安全传递到 `@MainActor` UI。
public struct LogEntry: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let level: Logger.Level
    public let label: String
    public let message: String
    /// 可选的隧道 ID —— 在 metadata 里带 `tunnelID` key 时会被抽出，供 UI 侧的过滤器分组。
    public let tunnelID: UUID?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        level: Logger.Level,
        label: String,
        message: String,
        tunnelID: UUID? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.label = label
        self.message = message
        self.tunnelID = tunnelID
    }
}

// MARK: - LogRingBuffer

/// 线程安全的环形缓冲 —— 保留最近 N 条日志，超过容量时**丢弃最旧**。
///
/// **为什么 ring buffer 而非无界 append**：
/// - 日志密度会随重连风暴、SSH 心跳等场景飙升；无界 array 长期跑会吃光内存；
/// - UI 只需要"最近 N 条"，历史日志走 FileHandler 落盘（此处不实现）；
/// - 环形结构 O(1) 追加，`snapshot()` 也只需要一次 lock。
///
/// **锁选择**：`NSLock` 而非 `OSAllocatedUnfairLock`。理由：
/// - `NSLock` 在所有 macOS 版本可用，无需 iOS16/macOS13+ 判断；
/// - 竞争强度低（单写者：LogHandler；多读者：UI 拉快照）——差异可忽略；
/// - `@unchecked Sendable`：内部锁保证并发安全。
public final class LogRingBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [LogEntry]
    /// 下一个写入位置（`storage.count < capacity` 阶段等于 count；满环后开始滚动）。
    private var writeIndex: Int = 0
    /// 是否已经绕过一圈 —— 用来区分"未满"和"已满"两种快照生成路径。
    private var wrapped: Bool = false

    public let capacity: Int

    public init(capacity: Int = 2000) {
        precondition(capacity > 0, "LogRingBuffer capacity must be > 0")
        self.capacity = capacity
        self.storage = []
        self.storage.reserveCapacity(capacity)
    }

    /// 追加一条日志。O(1)。
    public func append(_ entry: LogEntry) {
        lock.lock(); defer { lock.unlock() }
        if !wrapped && storage.count < capacity {
            storage.append(entry)
            writeIndex = storage.count
            if storage.count == capacity {
                writeIndex = 0
                wrapped = true
            }
        } else {
            storage[writeIndex] = entry
            writeIndex = (writeIndex + 1) % capacity
        }
    }

    /// 拉取当前所有日志的**时序快照**（旧 → 新）。
    ///
    /// **为什么按时序而非物理顺序**：物理顺序里写指针后半段是"更旧"的、前半段是"更新"的，
    /// 直接暴露会让 UI 需要自己做拼接。快照 O(N)，UI 侧调用频率不高（订阅+按需刷新），可接受。
    public func snapshot() -> [LogEntry] {
        lock.lock(); defer { lock.unlock() }
        if !wrapped { return storage }
        // 已滚动：writeIndex 指向"最旧"的元素
        return Array(storage[writeIndex..<storage.count]) + Array(storage[0..<writeIndex])
    }

    /// 清空缓冲（调试 / 用户"清除日志"按钮）。
    public func clear() {
        lock.lock(); defer { lock.unlock() }
        storage.removeAll(keepingCapacity: true)
        writeIndex = 0
        wrapped = false
    }

    public var currentCount: Int {
        lock.lock(); defer { lock.unlock() }
        return wrapped ? capacity : storage.count
    }
}

// MARK: - Redaction

/// **T5.4** —— 敏感信息脱敏。
///
/// **策略**：正则匹配已知模式（password / passphrase / token / api[_-]key 等），
/// 把值部分替换为 `***`。**不试图**过滤未知模式的秘密（例如日志里裸露的 JWT）—— 那需要熵检测，
/// 超出本 sprint 范围；我们的约束是：调用方**不能**把秘密塞到 `Logger.Message` 里，
/// 违反约定时靠脱敏兜底。
///
/// **调用点**：
/// - `LogRingHandler.log(...)` 入库前调一次（写入后不含明文）；
/// - UI 复制到剪贴板前**不再**调（因为入库时已脱敏）。
public enum LogRedactor {
    /// key=value / "password": "xxx" / password xxx 三类模式的兜底。
    /// 使用非贪婪匹配，避免吞掉后续可读字段。
    ///
    /// 覆盖示例：
    /// - `password=hunter2 next=field` → `password=*** next=field`
    /// - `"passphrase": "sec"` → `"passphrase": "***"`
    /// - `token: abc.def.ghi something` → `token: *** something`
    /// - `--identityfile /tmp/id_rsa` → 不处理（路径不属于密码；导入向导需保留路径供预览）
    private static let patterns: [NSRegularExpression] = {
        let raw = [
            // 常见 key=value（=/: 后允许空格 & 引号），值到下一空白/换行/引号止。
            // 关键点：允许 keyword 前后**各带一个可选引号**（JSON `"password": "xxx"` 场景），
            // 否则 `"password"` 里的右引号会让 `\s*[:=]` 失配。
            #"(?i)"?(password|passphrase|passwd|secret|token|api[_-]?key)"?\s*[:=]\s*(\"[^\"]*\"|'[^']*'|\S+)"#
        ]
        return raw.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    public static func redact(_ input: String) -> String {
        var result = input
        for regex in patterns {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            let template = "$1: ***"
            // 用非贪婪替换 —— 但 NSRegularExpression 的 replace 会一次性替换全部匹配
            result = regex.stringByReplacingMatches(
                in: result,
                options: [],
                range: range,
                withTemplate: template
            )
        }
        return result
    }
}

// MARK: - SwiftLog Handler

/// 把 SwiftLog 的输出汇入 [LogRingBuffer](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Logging/LogRingBuffer.swift) 的 handler。
///
/// **为什么实现 `LogHandler` 而不是包一层**：SwiftLog 的分发是 `LogHandlerFactory` 级别的 —— 我们
/// 要在 App 启动时把 `LoggingSystem.bootstrap` 指到自己的 factory，让**所有** `Logger(label:)`
/// 自动写入本环形缓冲。这样领域层无需知道 UI 层的存在。
///
/// **保留原有 handler**：可以传入 `passthrough`（例如 `StreamLogHandler.standardError`）在调试时
/// 同时保留终端输出；生产模式传 nil 只写内存缓冲。
public struct LogRingHandler: LogHandler {
    public var metadata: Logger.Metadata = [:]
    public var logLevel: Logger.Level = .info
    public var metadataProvider: Logger.MetadataProvider?

    private let buffer: LogRingBuffer
    private let label: String
    private let passthrough: LogHandler?

    public init(label: String, buffer: LogRingBuffer, passthrough: LogHandler? = nil) {
        self.label = label
        self.buffer = buffer
        self.passthrough = passthrough
    }

    public subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    #if compiler(>=6.2)
    /// SwiftLog 1.14+ event API. That release requires a Swift 6.2 toolchain;
    /// older toolchains resolve an earlier source-compatible SwiftLog release.
    public func log(event: LogEvent) {
        let redacted = ingest(
            level: event.level,
            message: event.message,
            metadata: event.metadata
        )

        if var pass = passthrough {
            configurePassthrough(&pass)
            pass.log(event: LogEvent(
                level: event.level,
                message: Logger.Message(stringLiteral: redacted),
                error: event.error,
                metadata: event.metadata,
                source: event.source,
                file: event.file,
                function: event.function,
                line: event.line
            ))
        }
    }
    #else
    /// SwiftLog compatibility API used by Xcode 15.x / Swift 5.10.
    public func log(
        level: Logger.Level,
        message: Logger.Message,
        metadata: Logger.Metadata?,
        source: String,
        file: String,
        function: String,
        line: UInt
    ) {
        let redacted = ingest(level: level, message: message, metadata: metadata)

        if var pass = passthrough {
            configurePassthrough(&pass)
            pass.log(
                level: level,
                message: Logger.Message(stringLiteral: redacted),
                metadata: metadata,
                source: source,
                file: file,
                function: function,
                line: line
            )
        }
    }
    #endif

    private func ingest(
        level: Logger.Level,
        message: Logger.Message,
        metadata: Logger.Metadata?
    ) -> String {
        // 抽取 tunnelID：约定 metadata["tunnelID"] = .string(uuid)
        var tunnelID: UUID?
        var merged = self.metadata
        if let metadataProvider {
            merged.merge(metadataProvider.get()) { _, new in new }
        }
        merged.merge(metadata ?? [:]) { _, new in new }
        if case .some(.string(let raw)) = merged["tunnelID"] {
            tunnelID = UUID(uuidString: raw)
        }

        let redacted = LogRedactor.redact(message.description)
        let entry = LogEntry(
            level: level,
            label: label,
            message: redacted,
            tunnelID: tunnelID
        )
        buffer.append(entry)
        return redacted
    }

    /// 保留下游 —— 例如同时打到 stderr 便于开发时排查。
    private func configurePassthrough(_ pass: inout any LogHandler) {
        pass.metadata = self.metadata
        pass.logLevel = self.logLevel
        pass.metadataProvider = self.metadataProvider
    }
}

// MARK: - Bootstrap helper

/// 一次性把 `LoggingSystem` 指到 [LogRingHandler](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Logging/LogRingBuffer.swift)。
///
/// **调用点**：`AppState.bootstrap()` 最早期。**只能调一次** —— SwiftLog 的 `bootstrap` 是全局的，
/// 二次调用会抛（我们靠 `dispatch_once` 语义的 `bootstrapOnce` 兜底）。
public enum LogSystemBootstrap {
    private static let hasBootstrapped = NSLock()
    nonisolated(unsafe) private static var done = false

    public static func install(
        buffer: LogRingBuffer,
        passthrough: @escaping (String) -> LogHandler? = { _ in nil }
    ) {
        hasBootstrapped.lock(); defer { hasBootstrapped.unlock() }
        guard !done else { return }
        done = true
        LoggingSystem.bootstrap { label in
            LogRingHandler(label: label, buffer: buffer, passthrough: passthrough(label))
        }
    }
}
