import Foundation
import XCTest
@testable import MyTunnelDomain

/// **T5.6** —— SSHConfigParser 边界用例集。
///
/// **策略**：所有 fixture 通过 `parse(text:)` 直接注入，避免依赖磁盘 —— 唯一走磁盘的两条
/// （Include 相对路径 / Include glob）用临时目录构造。
final class SSHConfigParserTests: XCTestCase {

    private var parser: SSHConfigParser { SSHConfigParser() }

    // MARK: - Baseline

    func testParsesSimpleHostBlock() {
        let text = """
        Host prod
            HostName prod.example.com
            User deploy
            Port 2222
            IdentityFile ~/.ssh/id_ed25519_prod
        """
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.count, 1)
        let h = file.hosts[0]
        XCTAssertEqual(h.patterns, ["prod"])
        XCTAssertEqual(h.hostname, "prod.example.com")
        XCTAssertEqual(h.user, "deploy")
        XCTAssertEqual(h.port, 2222)
        XCTAssertTrue(h.identityFile?.path.hasSuffix("id_ed25519_prod") == true)
    }

    // MARK: - Case insensitivity

    func testKeywordCaseInsensitive() {
        let text = """
        HOST staging
        hostname staging.example.com
        USER app
        proxYJump bastion
        """
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.first?.hostname, "staging.example.com")
        XCTAssertEqual(file.hosts.first?.user, "app")
        XCTAssertEqual(file.hosts.first?.proxyJump.first?.host, "bastion")
    }

    // MARK: - Whitespace / comments

    func testStripsCommentsAndBlankLines() {
        let text = """
        # global comment
        Host qa
            HostName qa.example.com  # inline comment
            # blank line follows

            User deploy
        """
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.first?.hostname, "qa.example.com")
        XCTAssertEqual(file.hosts.first?.user, "deploy")
    }

    func testAcceptsEqualsAndTabsAsSeparator() {
        let text = "Host=eq-example\n\tHostName\t=\texample.com\n\tPort=2200"
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.first?.patterns, ["eq-example"])
        XCTAssertEqual(file.hosts.first?.hostname, "example.com")
        XCTAssertEqual(file.hosts.first?.port, 2200)
    }

    // MARK: - ProxyJump

    func testProxyJumpMultiHopPreservesOrder() {
        let text = """
        Host target
            HostName target.example.com
            ProxyJump alice@bastion1:2201, bob@bastion2, hop3:2203
        """
        let file = parser.parse(text: text)
        let hops = file.hosts.first?.proxyJump ?? []
        XCTAssertEqual(hops.count, 3)
        XCTAssertEqual(hops[0], .init(user: "alice", host: "bastion1", port: 2201))
        XCTAssertEqual(hops[1], .init(user: "bob", host: "bastion2", port: nil))
        XCTAssertEqual(hops[2], .init(user: nil, host: "hop3", port: 2203))
    }

    func testProxyJumpNoneClearsChain() {
        let text = """
        Host bypassed
            ProxyJump bastion
            ProxyJump none
        """
        let file = parser.parse(text: text)
        XCTAssertTrue(file.hosts.first?.proxyJump.isEmpty == true)
    }

    // MARK: - Multiple hosts

    func testMultipleHostBlocks() {
        let text = """
        Host a
            HostName a.example.com
        Host b c d
            HostName bcd.example.com
        """
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.count, 2)
        XCTAssertEqual(file.hosts[0].patterns, ["a"])
        XCTAssertEqual(file.hosts[1].patterns, ["b", "c", "d"])
        XCTAssertEqual(file.hosts[1].hostname, "bcd.example.com")
    }

    func testWildcardOnlyHostIsFlagged() {
        let text = """
        Host *
            User default-user
        Host prod
            HostName prod.example.com
        """
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.count, 2)
        XCTAssertTrue(file.hosts[0].isWildcardOnly)
        XCTAssertFalse(file.hosts[1].isWildcardOnly)
    }

    // MARK: - Unknown keywords

    func testUnknownKeywordsAccumulate() {
        let text = """
        Host x
            HostName x.example.com
            ForwardAgent yes
            ServerAliveInterval 60
        """
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.first?.hostname, "x.example.com")
        XCTAssertTrue(file.unknownKeywords.contains("ForwardAgent"))
        XCTAssertTrue(file.unknownKeywords.contains("ServerAliveInterval"))
    }

    // MARK: - Match block

    func testMatchBlockIsIgnoredButSubsequentHostStillParsed() {
        let text = """
        Host before
            HostName before.example.com
        Match user *
            HostName should-be-ignored
        Host after
            HostName after.example.com
        """
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.count, 2)
        XCTAssertEqual(file.hosts[0].hostname, "before.example.com")
        XCTAssertEqual(file.hosts[1].hostname, "after.example.com")
        XCTAssertTrue(file.unknownKeywords.contains("Match"))
    }

    // MARK: - Invalid values

    func testInvalidPortIsSkippedNotFatal() {
        let text = """
        Host bad-port
            HostName bad.example.com
            Port 99999
        Host good
            HostName good.example.com
            Port 22
        """
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.count, 2)
        XCTAssertNil(file.hosts[0].port)
        XCTAssertEqual(file.hosts[0].hostname, "bad.example.com")
        XCTAssertEqual(file.hosts[1].port, 22)
    }

    // MARK: - IdentityFile expansion

    func testIdentityFileExpandsTilde() {
        let text = """
        Host home
            IdentityFile ~/.ssh/id_rsa
        """
        let file = parser.parse(text: text)
        let path = file.hosts.first?.identityFile?.path ?? ""
        XCTAssertFalse(path.hasPrefix("~"), "tilde should be expanded, got \(path)")
        XCTAssertTrue(path.hasSuffix(".ssh/id_rsa"))
    }

    func testIdentityFileAbsolutePathPreserved() {
        let text = """
        Host abs
            IdentityFile /opt/keys/prod_key
        """
        let file = parser.parse(text: text)
        XCTAssertEqual(file.hosts.first?.identityFile?.path, "/opt/keys/prod_key")
    }

    // MARK: - Include (file-based)

    func testIncludeAbsolutePathIsResolved() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let included = tmp.appendingPathComponent("extra.conf")
        try """
        Host included
            HostName extra.example.com
        """.write(to: included, atomically: true, encoding: .utf8)

        let root = tmp.appendingPathComponent("config")
        try """
        Host root
            HostName root.example.com
        Include \(included.path)
        """.write(to: root, atomically: true, encoding: .utf8)

        let parser = SSHConfigParser(baseDirectory: tmp)
        let file = try parser.parse(url: root)
        XCTAssertEqual(file.hosts.count, 2)
        XCTAssertEqual(file.hosts[0].hostname, "root.example.com")
        XCTAssertEqual(file.hosts[1].hostname, "extra.example.com")
    }

    func testIncludeRelativePathResolvesToSourceDir() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let subDir = tmp.appendingPathComponent("conf.d")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let included = subDir.appendingPathComponent("a.conf")
        try """
        Host nested
            HostName nested.example.com
        """.write(to: included, atomically: true, encoding: .utf8)

        let root = tmp.appendingPathComponent("config")
        try """
        Include conf.d/a.conf
        """.write(to: root, atomically: true, encoding: .utf8)

        let parser = SSHConfigParser(baseDirectory: tmp)
        let file = try parser.parse(url: root)
        XCTAssertEqual(file.hosts.first?.hostname, "nested.example.com")
    }

    func testIncludeGlobExpandsMultipleFiles() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let subDir = tmp.appendingPathComponent("conf.d")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try "Host g1\nHostName g1.example.com".write(
            to: subDir.appendingPathComponent("g1.conf"), atomically: true, encoding: .utf8
        )
        try "Host g2\nHostName g2.example.com".write(
            to: subDir.appendingPathComponent("g2.conf"), atomically: true, encoding: .utf8
        )
        try "not-included".write(
            to: subDir.appendingPathComponent("g3.txt"), atomically: true, encoding: .utf8
        )

        let root = tmp.appendingPathComponent("config")
        try "Include conf.d/*.conf".write(to: root, atomically: true, encoding: .utf8)

        let parser = SSHConfigParser(baseDirectory: tmp)
        let file = try parser.parse(url: root)
        let hostnames = Set(file.hosts.compactMap(\.hostname))
        XCTAssertEqual(hostnames, ["g1.example.com", "g2.example.com"])
    }

    func testIncludeCycleIsDetected() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let a = tmp.appendingPathComponent("a.conf")
        let b = tmp.appendingPathComponent("b.conf")
        try "Host root\nHostName a.example.com\nInclude \(b.path)".write(
            to: a, atomically: true, encoding: .utf8
        )
        try "Host loop\nHostName b.example.com\nInclude \(a.path)".write(
            to: b, atomically: true, encoding: .utf8
        )
        let parser = SSHConfigParser(baseDirectory: tmp)
        // 循环不应死循环 —— visited 集合会拦住第二次进入 a.conf
        let file = try parser.parse(url: a)
        let hostnames = file.hosts.compactMap(\.hostname)
        XCTAssertTrue(hostnames.contains("a.example.com"))
        XCTAssertTrue(hostnames.contains("b.example.com"))
        // 不应重复
        XCTAssertEqual(hostnames.filter { $0 == "a.example.com" }.count, 1)
    }

    func testMissingIncludeFileIsSkippedNotFatal() throws {
        let tmp = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent("config")
        try """
        Host a
            HostName a.example.com
        Include \(tmp.path)/nonexistent.conf
        Host b
            HostName b.example.com
        """.write(to: root, atomically: true, encoding: .utf8)
        let parser = SSHConfigParser(baseDirectory: tmp)
        let file = try parser.parse(url: root)
        XCTAssertEqual(file.hosts.map(\.hostname), ["a.example.com", "b.example.com"])
    }

    // MARK: - IO error

    func testParseUrlThrowsOnMissingFile() {
        let missing = URL(fileURLWithPath: "/tmp/definitely-not-here-\(UUID())")
        XCTAssertThrowsError(try parser.parse(url: missing)) { error in
            guard case SSHConfigParser.ParseError.ioFailed = error else {
                return XCTFail("expected .ioFailed, got \(error)")
            }
        }
    }

    // MARK: - Helper

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "sshconfig-parser-test-\(UUID().uuidString)"
        )
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
