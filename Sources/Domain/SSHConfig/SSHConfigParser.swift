import Foundation
import Logging

/// **T5.1 · Sprint 5** —— `~/.ssh/config` 解析器。
///
/// **能覆盖的 keyword 子集**（v1.0 目标，对齐 [PLAN T5.1](file:///Users/puqingrui/workspace/Projects/MyTunnel/PLAN.md)）：
///
/// | Keyword | 语义 | 存放到 [ParsedHost](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/SSHConfig/SSHConfigParser.swift) |
/// |---|---|---|
/// | `Host` | 段落起始，pattern list | `patterns` |
/// | `HostName` | 真实域名/IP | `hostname` |
/// | `Port` | 端口 | `port` |
/// | `User` | 登录用户 | `user` |
/// | `IdentityFile` | 私钥路径（支持 `~` / 相对） | `identityFile` |
/// | `ProxyJump` | 跳板链 `[user@]host[:port][,...]` | `proxyJump` |
/// | `Include` | 引入其它配置片段（支持相对路径 + glob） | 递归解析后合并 |
///
/// **明确不做**（v1.0 范围外）：
/// - `Match` block —— 需要评估 exec / originalhost 表达式，与我们静态"导入向导"的语义天然冲突；
///   遇到 `Match` 直接跳过整段（进入哨兵状态，直到下一 `Host`）；
/// - `SendEnv / LocalForward / RemoteForward / DynamicForward` —— 隧道方向由用户在 App 内选择而非
///   从 config 抄；抄了反而混淆权责（config 里若有 `LocalForward` 也不会在系统级 ssh -F ~/.ssh/config
///   之外被 MyTunnel 使用）；
/// - Token 展开 `%h %p %r` —— OpenSSH runtime 才有意义，config 层字面存原样即可；
/// - CanonicalizeHostname / HostKeyAlgorithms —— 高级项，Sprint 5 不涉及。
///
/// **大小写策略**：keyword 大小写不敏感（OpenSSH 规范），value 保持原样。
///
/// **失败策略**：任何**一行**语法错误只 `logger.warning` 跳过并继续；整个 parse **不会**因为一行错误抛出，
/// 因为用户的 `~/.ssh/config` 可能包含我们暂不理解的 keyword，那些应视为"忽略"而非"崩溃"。
/// 只有 IO 错误（文件读失败）才抛。
///
/// **循环 Include 防护**：内部维护 visited 绝对路径集合，重复的 Include 直接返回空。
///
/// **递归深度上限**：`maxIncludeDepth`（默认 10），超过就 warn + 返回空。
///
/// **线程模型**：无状态；`parse(url:)` / `parse(text:)` 都是纯函数。IO 走 `FileManager` 同步 API，
/// 大文件也不会 block —— 用户配置文件通常 KB 级；调用方自行决定放不放到后台 Task。
public struct SSHConfigParser {

    /// 解析结果：一个 config 文件展开后的所有 `Host` 段落。
    public struct ParsedFile: Sendable, Equatable {
        public let hosts: [ParsedHost]
        /// 遇到但**未支持**的 keyword，供 UI 提示"这些字段未被导入"。
        public let unknownKeywords: [String]
        public init(hosts: [ParsedHost], unknownKeywords: [String] = []) {
            self.hosts = hosts
            self.unknownKeywords = unknownKeywords
        }
    }

    /// 单个 `Host` 段落。
    ///
    /// **为什么用 struct 而不是 `HostAlias`**：解析层不应耦合持久化 model（后者带 `@Model` / SwiftData
    /// 上下文依赖）；导入向导拿到 `[ParsedHost]` 后由 UI 层负责勾选、再走 `SwiftDataStore.createHost`
    /// 组装为 `HostAlias`。分层清晰、单测友好（`ParsedHost` 是纯值类型 Equatable Sendable）。
    public struct ParsedHost: Sendable, Equatable {
        /// `Host` 后的 pattern 列表；`*` 通配段落不会作为独立 Host 展示到 UI，但字段会作为默认继承（v1.0 简化：
        /// 直接原样输出，UI 层看到 pattern 含 `*` 就跳过导入按钮）。
        public let patterns: [String]
        public let hostname: String?
        public let port: Int?
        public let user: String?
        public let identityFile: URL?
        /// `ProxyJump` 拆分后的跳板链，顺序 = 客户端 → hop1 → hop2 → ... → target。
        public let proxyJump: [ProxyJumpHop]

        public init(
            patterns: [String],
            hostname: String? = nil,
            port: Int? = nil,
            user: String? = nil,
            identityFile: URL? = nil,
            proxyJump: [ProxyJumpHop] = []
        ) {
            self.patterns = patterns
            self.hostname = hostname
            self.port = port
            self.user = user
            self.identityFile = identityFile
            self.proxyJump = proxyJump
        }

        /// 便捷：段落**是否只是通配符**（`*` 或 `?*` 等），UI 侧决定要不要展示到导入列表。
        public var isWildcardOnly: Bool {
            patterns.allSatisfy { $0.contains("*") || $0.contains("?") }
        }
    }

    /// `ProxyJump` 单跳。
    public struct ProxyJumpHop: Sendable, Equatable {
        public let user: String?
        public let host: String
        public let port: Int?
        public init(user: String? = nil, host: String, port: Int? = nil) {
            self.user = user
            self.host = host
            self.port = port
        }
    }

    /// 解析错误 —— 只有 IO 类问题会抛出；语法错误只 warn 跳过。
    public enum ParseError: Error, LocalizedError, Equatable {
        case ioFailed(path: String, underlying: String)
        public var errorDescription: String? {
            switch self {
            case .ioFailed(let p, let u):
                return "读取 \(p) 失败：\(u)"
            }
        }
    }

    // MARK: - Public entry points

    public let baseDirectory: URL
    public let maxIncludeDepth: Int
    public let logger: Logger

    /// - Parameters:
    ///   - baseDirectory: `Include` 里的相对路径解析基准（OpenSSH 语义：`~/.ssh/`）。
    ///   - maxIncludeDepth: 防御用户写出 `Include self` 之类的环。
    public init(
        baseDirectory: URL = URL(fileURLWithPath: NSString(string: "~/.ssh").expandingTildeInPath),
        maxIncludeDepth: Int = 10,
        logger: Logger = Logger(label: "com.mytunnel.sshconfig.parser")
    ) {
        self.baseDirectory = baseDirectory
        self.maxIncludeDepth = maxIncludeDepth
        self.logger = logger
    }

    /// 从文件读取并解析。递归处理 `Include`。
    public func parse(url: URL) throws -> ParsedFile {
        var visited: Set<String> = []
        return try parse(url: url, visited: &visited, depth: 0)
    }

    /// 从字符串直接解析（不处理相对 Include —— 相对 Include 需要一个 base URL；纯文本入口视为
    /// **inline snippet**，`Include` 若出现只支持绝对路径）。测试友好入口。
    public func parse(text: String) -> ParsedFile {
        var visited: Set<String> = []
        return parse(text: text, sourceURL: nil, visited: &visited, depth: 0)
    }

    // MARK: - Internal core

    private func parse(url: URL, visited: inout Set<String>, depth: Int) throws -> ParsedFile {
        let absolute = url.standardizedFileURL.path
        if visited.contains(absolute) {
            logger.debug("skipping already-visited include: \(absolute)")
            return ParsedFile(hosts: [])
        }
        visited.insert(absolute)

        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ParseError.ioFailed(path: absolute, underlying: error.localizedDescription)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw ParseError.ioFailed(path: absolute, underlying: "not valid UTF-8")
        }
        return parse(text: text, sourceURL: url, visited: &visited, depth: depth)
    }

    private func parse(
        text: String,
        sourceURL: URL?,
        visited: inout Set<String>,
        depth: Int
    ) -> ParsedFile {
        var hosts: [ParsedHost] = []
        var unknown: [String] = []
        var current: HostBuilder? = nil
        var inMatchBlock = false

        for (lineNumber, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = stripCommentAndTrim(String(rawLine))
            if line.isEmpty { continue }

            guard let (keyword, value) = splitKV(line) else {
                logger.warning("line \(lineNumber + 1): unparseable line: \(rawLine)")
                continue
            }

            switch keyword.lowercased() {
            case "host":
                // flush 上一段
                if let b = current { hosts.append(b.build()) }
                current = HostBuilder(patterns: tokenize(value))
                inMatchBlock = false

            case "match":
                // 进入 match 哨兵：flush 当前 host，忽略后续键直到下一个 Host
                if let b = current { hosts.append(b.build()) }
                current = nil
                inMatchBlock = true
                unknown.append("Match")

            case "include":
                guard !inMatchBlock else { continue }
                if depth >= maxIncludeDepth {
                    logger.warning("Include depth limit (\(maxIncludeDepth)) reached; skipping: \(value)")
                    continue
                }
                // **顺序契约**：`Include` 出现的位置决定其内容在 hosts[] 中的插入点 ——
                // 先 flush 当前正在积累的 HostBuilder（否则 root 段落会被 included 段落抢先入列表），
                // 再拉入 nested。这样 `[root, included]` 与文件里的书写顺序一致，符合 OpenSSH
                // 层叠语义（后一段可以看见前一段的效果）。
                if let b = current {
                    hosts.append(b.build())
                    current = nil
                }
                let includedFiles = resolveIncludes(pattern: value, sourceURL: sourceURL)
                for file in includedFiles {
                    do {
                        let nested = try parse(url: file, visited: &visited, depth: depth + 1)
                        hosts.append(contentsOf: nested.hosts)
                        unknown.append(contentsOf: nested.unknownKeywords)
                    } catch {
                        logger.warning("include failed for \(file.path): \(error)")
                    }
                }

            default:
                if inMatchBlock { continue }
                guard var b = current else {
                    // 全局作用域的 key（OpenSSH 允许），v1.0 简化：跳过。
                    unknown.append(keyword)
                    continue
                }
                applyKeyword(&b, keyword: keyword, value: value, unknown: &unknown)
                current = b
            }
        }
        if let b = current { hosts.append(b.build()) }
        return ParsedFile(hosts: hosts, unknownKeywords: unknown)
    }

    // MARK: - Line utilities

    /// 去掉 `#` 注释与两端空白。**注意**：值里若真的包含 `#`（例如密码里有 `#`）会被截断 ——
    /// OpenSSH 本身也不支持 `#` 转义，此处与之一致。
    private func stripCommentAndTrim(_ s: String) -> String {
        var out = s
        if let hashIndex = out.firstIndex(of: "#") {
            out = String(out[..<hashIndex])
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 按 OpenSSH 语义拆分 `Keyword Value...` —— 分隔符是空格 / tab / `=` 中任意 1+。
    private func splitKV(_ line: String) -> (String, String)? {
        // 找第一个分隔符位置
        let separators: Set<Character> = [" ", "\t", "="]
        guard let firstSepIndex = line.firstIndex(where: { separators.contains($0) }) else {
            return nil
        }
        let key = String(line[..<firstSepIndex])
        // 跳过所有连续分隔符
        var i = line.index(after: firstSepIndex)
        while i < line.endIndex, separators.contains(line[i]) { i = line.index(after: i) }
        let value = String(line[i...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { return nil }
        return (key, value)
    }

    /// tokenize `Host` 后的多个 pattern：空格分隔。带引号 pattern 目前简化为按空格分。
    private func tokenize(_ value: String) -> [String] {
        value.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    // MARK: - Keyword dispatch

    private func applyKeyword(
        _ b: inout HostBuilder,
        keyword: String,
        value: String,
        unknown: inout [String]
    ) {
        switch keyword.lowercased() {
        case "hostname":
            b.hostname = value
        case "port":
            if let p = Int(value), (1...65535).contains(p) {
                b.port = p
            } else {
                logger.warning("invalid Port value: \(value)")
            }
        case "user":
            b.user = value
        case "identityfile":
            b.identityFile = expandUserPath(value)
        case "proxyjump":
            // 语法：`[user@]host[:port][,...]` 或 `none`
            if value.lowercased() == "none" {
                b.proxyJump = []
            } else {
                b.proxyJump = parseProxyJump(value)
            }
        default:
            unknown.append(keyword)
        }
    }

    /// 展开 `~` / `~user` 与相对路径。`~user` 简化为 `~`（v1.0 不查 passwd）。
    /// 绝对路径原样。相对路径以 `baseDirectory` 为基。
    private func expandUserPath(_ s: String) -> URL {
        let ns = NSString(string: s)
        let expanded = ns.expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded)
        }
        return baseDirectory.appendingPathComponent(expanded)
    }

    /// 解析 `ProxyJump` 值：逗号分隔的多跳，每跳形如 `[user@]host[:port]`。
    private func parseProxyJump(_ value: String) -> [ProxyJumpHop] {
        value
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .compactMap(parseProxyJumpHop)
    }

    private func parseProxyJumpHop(_ token: String) -> ProxyJumpHop? {
        var rest = token[...]
        var user: String? = nil
        if let atIdx = rest.firstIndex(of: "@") {
            user = String(rest[..<atIdx])
            rest = rest[rest.index(after: atIdx)...]
        }
        var host = String(rest)
        var port: Int? = nil
        // 端口解析规则（Review #4 加固）：
        // - `[ipv6]:port` —— 显式带方括号的 IPv6 字面量，`]:` 之后是端口；
        // - `host:port`   —— 主机名 / IPv4，只有 1 个冒号；
        // - `::1` / `fe80::1` 等**无方括号的 IPv6 字面量** —— 有 ≥ 2 个冒号，
        //   OpenSSH 语义下不允许在这种字面量后再拼端口（必须加方括号），
        //   因此这里**不拆端口**，整体作为 host。
        if host.hasPrefix("[") {
            // `[ipv6]` 或 `[ipv6]:port` —— 找 `]` 后可选的 `:port`
            if let closeIdx = host.firstIndex(of: "]") {
                let inside = String(host[host.index(after: host.startIndex)..<closeIdx])
                let afterClose = host.index(after: closeIdx)
                if afterClose < host.endIndex, host[afterClose] == ":" {
                    let portPart = String(host[host.index(after: afterClose)...])
                    if let p = Int(portPart), (1...65535).contains(p) {
                        port = p
                    }
                }
                host = inside
            }
        } else {
            // 冒号数量 ≥ 2 视为无方括号 IPv6 字面量（如 `::1`、`fe80::1`），保留原样
            let colonCount = host.filter { $0 == ":" }.count
            if colonCount == 1, let colonIdx = host.lastIndex(of: ":") {
                let portPart = String(host[host.index(after: colonIdx)...])
                if let p = Int(portPart), (1...65535).contains(p) {
                    port = p
                    host = String(host[..<colonIdx])
                }
            }
        }
        guard !host.isEmpty else { return nil }
        return ProxyJumpHop(user: user, host: host, port: port)
    }

    // MARK: - Include resolution

    /// 解析 `Include` 后的 pattern：支持绝对路径 / 相对 `baseDirectory` / glob（`*`、`?`）。
    private func resolveIncludes(pattern: String, sourceURL: URL?) -> [URL] {
        // 允许多路径以空白分隔（OpenSSH 语法）。
        let tokens = tokenize(pattern)
        var results: [URL] = []
        for token in tokens {
            let expanded = NSString(string: token).expandingTildeInPath
            let baseURL: URL
            if expanded.hasPrefix("/") {
                baseURL = URL(fileURLWithPath: expanded)
            } else if let src = sourceURL {
                // 相对当前文件所在目录
                baseURL = src.deletingLastPathComponent().appendingPathComponent(expanded)
            } else {
                baseURL = baseDirectory.appendingPathComponent(expanded)
            }
            let expandedPath = baseURL.path
            if expandedPath.contains("*") || expandedPath.contains("?") {
                results.append(contentsOf: expandGlob(pattern: expandedPath))
            } else {
                results.append(URL(fileURLWithPath: expandedPath))
            }
        }
        return results
    }

    /// 简易 glob 实现：借助 `Glob` 系统调用（`glob(3)`）。
    /// 失败或无匹配返回空。
    private func expandGlob(pattern: String) -> [URL] {
        var gt = glob_t()
        defer { globfree(&gt) }
        let rc = pattern.withCString { p -> Int32 in
            glob(p, 0, nil, &gt)
        }
        guard rc == 0 else { return [] }
        var out: [URL] = []
        let count = Int(gt.gl_pathc)
        for i in 0..<count {
            if let cstr = gt.gl_pathv?[i] {
                out.append(URL(fileURLWithPath: String(cString: cstr)))
            }
        }
        return out
    }
}

// MARK: - HostBuilder (mutable staging struct)

private struct HostBuilder {
    let patterns: [String]
    var hostname: String? = nil
    var port: Int? = nil
    var user: String? = nil
    var identityFile: URL? = nil
    var proxyJump: [SSHConfigParser.ProxyJumpHop] = []

    func build() -> SSHConfigParser.ParsedHost {
        SSHConfigParser.ParsedHost(
            patterns: patterns,
            hostname: hostname,
            port: port,
            user: user,
            identityFile: identityFile,
            proxyJump: proxyJump
        )
    }
}
