import Foundation
import SwiftData
import XCTest
@testable import MyTunnelDomain
@testable import MyTunnelSSH

/// [SSHConfigBuilder](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/SSHConfigBuilder.swift) 的 3 kind × 2 auth 组合矩阵。
///
/// **策略**：纯映射函数——不接触 SwiftData / Keychain。生产路径由
/// [TunnelEditorRoundTripTests](file:///Users/puqingrui/workspace/Projects/MyTunnel/Tests/MyTunnelTests/TunnelEditorRoundTripTests.swift) 覆盖，
/// 这里只锁定"什么 kind + 什么 auth → 得到什么 [SSHConnectionConfig](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/SSH/SSHEngine.swift)"的形态。
@available(macOS 14, *)
final class SSHConfigBuilderMatrixTests: XCTestCase {

    /// SwiftData 1.0 needs a live schema before detached models with
    /// relationships can be constructed, even for pure mapping tests.
    private var modelContainer: ModelContainer?
    private var modelContext: ModelContext?

    override func setUpWithError() throws {
        try super.setUpWithError()
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: TunnelSchema.makeSchema(),
            configurations: [config]
        )
        modelContainer = container
        modelContext = ModelContext(container)
    }

    override func tearDownWithError() throws {
        modelContext = nil
        modelContainer = nil
        try super.tearDownWithError()
    }

    // MARK: - Matrix cells (3 × 2 = 6)

    func testLocalKind_PasswordAuth() throws {
        let cfg = try SSHConfigBuilder.build(
            tunnel: makeTunnel(kind: .local, targetPort: 3306),
            credential: passwordCred()
        )
        XCTAssertEqual(cfg.endpoint.host, "bastion.prod")
        XCTAssertEqual(cfg.endpoint.port, 22)
        XCTAssertEqual(cfg.forwards.count, 1)
        XCTAssertEqual(cfg.forwards.first?.direction, .local)
        XCTAssertEqual(cfg.forwards.first?.targetPort, 3306)
        if case .password = cfg.credential { /* ok */ } else { XCTFail("credential 应为 password") }
    }

    func testLocalKind_PublicKeyAuth() throws {
        let cfg = try SSHConfigBuilder.build(
            tunnel: makeTunnel(kind: .local, targetPort: 3306),
            credential: privateKeyCred(passphrase: "pk-secret")
        )
        XCTAssertEqual(cfg.forwards.first?.direction, .local)
        if case .privateKey(_, _, let pp) = cfg.credential {
            XCTAssertEqual(pp, "pk-secret")
        } else {
            XCTFail("credential 应为 privateKey")
        }
    }

    func testRemoteKind_PasswordAuth() throws {
        let cfg = try SSHConfigBuilder.build(
            tunnel: makeTunnel(kind: .remote, targetPort: 8080),
            credential: passwordCred()
        )
        XCTAssertEqual(cfg.forwards.first?.direction, .remote)
        XCTAssertEqual(cfg.forwards.first?.bindPort, 3307)
    }

    func testRemoteKind_PublicKeyAuth() throws {
        let cfg = try SSHConfigBuilder.build(
            tunnel: makeTunnel(kind: .remote, targetPort: 8080),
            credential: privateKeyCred(passphrase: nil)
        )
        XCTAssertEqual(cfg.forwards.first?.direction, .remote)
        if case .privateKey(_, _, let pp) = cfg.credential {
            XCTAssertNil(pp, "无 passphrase 的私钥要保留 nil，别隐式变成空串")
        } else {
            XCTFail("credential 应为 privateKey")
        }
    }

    func testDynamicKind_PasswordAuth() throws {
        let cfg = try SSHConfigBuilder.build(
            tunnel: makeTunnel(kind: .dynamic, targetPort: 0, targetHost: ""),
            credential: passwordCred()
        )
        XCTAssertEqual(cfg.forwards.first?.direction, .dynamic)
        XCTAssertEqual(cfg.forwards.first?.targetHost, "", "dynamic 忽略 target*")
        XCTAssertEqual(cfg.forwards.first?.targetPort, 0)
    }

    func testDynamicKind_PublicKeyAuth() throws {
        let cfg = try SSHConfigBuilder.build(
            tunnel: makeTunnel(kind: .dynamic, targetPort: 0, targetHost: ""),
            credential: privateKeyCred(passphrase: "s")
        )
        XCTAssertEqual(cfg.forwards.first?.direction, .dynamic)
    }

    // MARK: - Negative cases (拒绝形状不匹配的组合)

    func testLocalKindRejectsEmptyTargetHost() {
        XCTAssertThrowsError(try SSHConfigBuilder.build(
            tunnel: makeTunnel(kind: .local, targetPort: 3306, targetHost: ""),
            credential: passwordCred()
        )) { err in
            guard case SSHConfigBuildError.invalidBinding = err else {
                return XCTFail("应抛 invalidBinding，实际：\(err)")
            }
        }
    }

    func testDynamicKindRejectsZeroListenPort() {
        XCTAssertThrowsError(try SSHConfigBuilder.build(
            tunnel: makeTunnel(kind: .dynamic, targetPort: 0, targetHost: "", listenPort: 0),
            credential: passwordCred()
        )) { err in
            guard case SSHConfigBuildError.invalidBinding = err else {
                return XCTFail("应抛 invalidBinding，实际：\(err)")
            }
        }
    }

    func testHostMissingRejected() {
        let t = makeContextTunnel(name: "x", kind: .local, host: nil, bindings: [])
        XCTAssertThrowsError(try SSHConfigBuilder.build(tunnel: t, credential: passwordCred())) { err in
            XCTAssertEqual(err as? SSHConfigBuildError, .hostMissing)
        }
    }

    // MARK: - T4.3 ProxyJump 链映射

    /// 无 jumpChain：build 结果的 `jumpChain` 数组为空（对齐 [SSHConfigBuilder](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/Supervisor/SSHConfigBuilder.swift) 默认路径）。
    func testBuildEmitsEmptyJumpChainWhenNoneConfigured() throws {
        let cfg = try SSHConfigBuilder.build(
            tunnel: makeTunnel(kind: .local, targetPort: 3306),
            credential: passwordCred()
        )
        XCTAssertTrue(cfg.jumpChain.isEmpty, "无 jumpChain 时不应产生 SSHJumpHost")
    }

    /// 单跳：`orderedJumpChain=[bastion]` → build 出 `jumpChain=[SSHJumpHost(...)]`，
    /// **跳板用户名沿用 HostAlias.user**（可以与主 credential 用户不同）；
    /// **auth 方式复用主 credential**（同一把私钥即可覆盖 90% 场景）。
    func testBuildMapsSingleJumpHopWithHostAliasUser() throws {
        let host = HostAlias(hostname: "target.internal", port: 22, user: "deploy", auth: .password)
        let bastion = HostAlias(hostname: "bastion.example", port: 2222, user: "alice", auth: .password)
        let tunnel = makeContextTunnel(
            name: "via-bastion",
            kind: .local,
            host: host,
            jumpChain: [bastion],
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 3307,
                                     targetHost: "mysql.internal", targetPort: 3306)]
        )
        let cfg = try SSHConfigBuilder.build(tunnel: tunnel, credential: passwordCred())
        XCTAssertEqual(cfg.jumpChain.count, 1)
        XCTAssertEqual(cfg.jumpChain[0].endpoint.host, "bastion.example")
        XCTAssertEqual(cfg.jumpChain[0].endpoint.port, 2222)
        // 跳板机使用 HostAlias.user（alice），而不是主 credential 的 deploy
        if case let .password(user, _) = cfg.jumpChain[0].credential {
            XCTAssertEqual(user, "alice", "jump host credential 用户名应改写为 HostAlias.user")
        } else {
            XCTFail("jump credential 应保留主 credential 的 auth 类型（password）")
        }
    }

    /// 多跳 3 层：顺序必须与 `orderedJumpChain` 一致（客户端 → h1 → h2 → h3 → target）。
    /// 锁定 `SSHConfigBuilder` 不会重排 hop 顺序。
    func testBuildPreservesJumpChainOrder() throws {
        let host = HostAlias(hostname: "target", port: 22, user: "svc", auth: .password)
        let h1 = HostAlias(hostname: "hop1", port: 22, user: "u1", auth: .password)
        let h2 = HostAlias(hostname: "hop2", port: 2222, user: "u2", auth: .password)
        let h3 = HostAlias(hostname: "hop3", port: 22, user: "u3", auth: .password)
        let tunnel = makeContextTunnel(
            name: "3-hops",
            kind: .local,
            host: host,
            jumpChain: [h1, h2, h3],
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 5432,
                                     targetHost: "db.internal", targetPort: 5432)]
        )
        let cfg = try SSHConfigBuilder.build(tunnel: tunnel, credential: passwordCred())
        XCTAssertEqual(cfg.jumpChain.map(\.endpoint.host), ["hop1", "hop2", "hop3"])
        XCTAssertEqual(cfg.jumpChain.map(\.endpoint.port), [22, 2222, 22])
        // 每跳的用户名分别为 u1/u2/u3
        let users = cfg.jumpChain.map { hop -> String in
            if case let .password(user, _) = hop.credential { return user } else { return "?" }
        }
        XCTAssertEqual(users, ["u1", "u2", "u3"], "jump chain 用户名应逐跳来自 HostAlias.user")
    }

    /// jumpChain 里存在非法 endpoint（hostname 空或 port 越界）→ 抛 `.invalidEndpoint`。
    func testBuildRejectsInvalidJumpEndpoint() {
        let host = HostAlias(hostname: "target", port: 22, user: "svc", auth: .password)
        let badHop = HostAlias(hostname: "  ", port: 22, user: "u", auth: .password)
        let tunnel = makeContextTunnel(
            name: "bad-jump",
            kind: .local,
            host: host,
            jumpChain: [badHop],
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 3307,
                                     targetHost: "t", targetPort: 3306)]
        )
        XCTAssertThrowsError(try SSHConfigBuilder.build(tunnel: tunnel, credential: passwordCred())) { err in
            guard case SSHConfigBuildError.invalidEndpoint = err else {
                return XCTFail("空 hostname 的 jump host 应抛 .invalidEndpoint，实际：\(err)")
            }
        }
    }

    /// 私钥凭据 + 多跳：每跳的 auth 依旧是 `.privateKey`，且各自的 user 来自 HostAlias.user；
    /// 私钥路径 / passphrase 与主 credential 保持一致（复用同一把 key）。
    func testBuildMapsPrivateKeyCredentialAcrossJumpChain() throws {
        let host = HostAlias(hostname: "target", port: 22, user: "svc", auth: .publicKey(passphraseInKeychain: true))
        let hop = HostAlias(hostname: "gw", port: 22, user: "gw-user", auth: .publicKey(passphraseInKeychain: true))
        let tunnel = makeContextTunnel(
            name: "pk-jump",
            kind: .local,
            host: host,
            jumpChain: [hop],
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 6000,
                                     targetHost: "svc.internal", targetPort: 8080)]
        )
        let cfg = try SSHConfigBuilder.build(tunnel: tunnel, credential: privateKeyCred(passphrase: "pk-secret"))
        XCTAssertEqual(cfg.jumpChain.count, 1)
        if case let .privateKey(user, path, pass) = cfg.jumpChain[0].credential {
            XCTAssertEqual(user, "gw-user", "jump 用户名沿用 HostAlias.user")
            XCTAssertEqual(path.path, "/tmp/id_ed25519", "私钥路径与主 credential 一致")
            XCTAssertEqual(pass, "pk-secret", "passphrase 与主 credential 一致")
        } else {
            XCTFail("多跳应保持主 credential 的 privateKey 语义")
        }
    }

    // MARK: - Sprint 4 review #4: 异构 credential 显式拒绝

    /// 主 host 用 password、跳板用 publicKey → 抛 `.invalidBinding`。
    /// 引擎 B 的 `-J` 无法为每跳单独指定认证；宁可拒绝执行也不做隐式回退。
    func testBuildRejectsHeterogeneousAuthMethodBetweenHostAndJump() {
        let host = HostAlias(hostname: "target", port: 22, user: "svc", auth: .password)
        let hop = HostAlias(hostname: "gw", port: 22, user: "gw-user",
                            auth: .publicKey(passphraseInKeychain: false))
        let tunnel = makeContextTunnel(
            name: "heterogeneous-auth",
            kind: .local,
            host: host,
            jumpChain: [hop],
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 3307,
                                     targetHost: "db", targetPort: 3306)]
        )
        XCTAssertThrowsError(try SSHConfigBuilder.build(tunnel: tunnel, credential: passwordCred())) { err in
            guard case let SSHConfigBuildError.invalidBinding(reason) = err else {
                return XCTFail("异构 auth 应抛 .invalidBinding，实际：\(err)")
            }
            XCTAssertTrue(reason.contains("认证方式"), "错误 message 应明示原因，实际：\(reason)")
        }
    }

    /// 主 host 与跳板都是 publicKey，但 identityFile 路径不同 → 抛 `.invalidBinding`。
    /// 命令行 `-J` 只带一个 `-i`，per-hop IdentityFile 无法透传。
    func testBuildRejectsDifferentIdentityFileAcrossJumpChain() {
        let host = HostAlias(hostname: "target", port: 22, user: "svc",
                             auth: .publicKey(passphraseInKeychain: false),
                             identityFile: URL(fileURLWithPath: "/keys/main"))
        let hop = HostAlias(hostname: "gw", port: 22, user: "gw-user",
                            auth: .publicKey(passphraseInKeychain: false),
                            identityFile: URL(fileURLWithPath: "/keys/bastion"))
        let tunnel = makeContextTunnel(
            name: "different-identity",
            kind: .local,
            host: host,
            jumpChain: [hop],
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 3307,
                                     targetHost: "db", targetPort: 3306)]
        )
        XCTAssertThrowsError(try SSHConfigBuilder.build(
            tunnel: tunnel,
            credential: privateKeyCred(passphrase: nil)
        )) { err in
            guard case let SSHConfigBuildError.invalidBinding(reason) = err else {
                return XCTFail("异构 identityFile 应抛 .invalidBinding，实际：\(err)")
            }
            XCTAssertTrue(reason.contains("私钥"), "错误 message 应明示私钥路径冲突，实际：\(reason)")
        }
    }

    /// 主 host 与跳板都是 publicKey、跳板 identityFile == nil（沿用主 key）→ 通过校验。
    /// 允许"跳板不显式指定 identityFile"这种同构情况，避免过度严格影响 90% 场景。
    func testBuildAllowsJumpWithNilIdentityFileUnderPublicKey() throws {
        let host = HostAlias(hostname: "target", port: 22, user: "svc",
                             auth: .publicKey(passphraseInKeychain: false),
                             identityFile: URL(fileURLWithPath: "/keys/main"))
        let hop = HostAlias(hostname: "gw", port: 22, user: "gw-user",
                            auth: .publicKey(passphraseInKeychain: false),
                            identityFile: nil) // 沿用主 key
        let tunnel = makeContextTunnel(
            name: "shared-key",
            kind: .local,
            host: host,
            jumpChain: [hop],
            bindings: [ForwardBinding(listenHost: "127.0.0.1", listenPort: 3307,
                                     targetHost: "db", targetPort: 3306)]
        )
        let cfg = try SSHConfigBuilder.build(tunnel: tunnel, credential: privateKeyCred(passphrase: nil))
        XCTAssertEqual(cfg.jumpChain.count, 1)
    }

    // MARK: - Helpers

    /// Register both sides before assigning relationships. SwiftData 1.0
    /// otherwise traps when a mapping test reads a detached relationship.
    private func makeContextTunnel(
        name: String,
        kind: TunnelKind,
        host: HostAlias?,
        jumpChain: [HostAlias] = [],
        bindings: [ForwardBinding]
    ) -> Tunnel {
        guard let modelContext else {
            preconditionFailure("setUpWithError must create a model context")
        }

        if let host {
            modelContext.insert(host)
        }
        for hop in jumpChain {
            modelContext.insert(hop)
        }

        let tunnel = Tunnel(name: name, kind: kind, bindings: bindings)
        modelContext.insert(tunnel)
        tunnel.host = host
        tunnel.setJumpChain(jumpChain)
        return tunnel
    }

    private func makeTunnel(
        kind: TunnelKind,
        targetPort: Int,
        targetHost: String = "mysql.internal",
        listenPort: Int = 3307
    ) -> Tunnel {
        let host = HostAlias(
            hostname: "bastion.prod",
            port: 22,
            user: "deploy",
            auth: .password
        )
        let binding = ForwardBinding(
            listenHost: "127.0.0.1",
            listenPort: listenPort,
            targetHost: targetHost,
            targetPort: targetPort
        )
        return makeContextTunnel(name: "t", kind: kind, host: host, bindings: [binding])
    }

    private func passwordCred() -> SSHCredential {
        .password(user: "deploy", password: "s3cret")
    }

    private func privateKeyCred(passphrase: String?) -> SSHCredential {
        .privateKey(
            user: "deploy",
            privateKeyPath: URL(fileURLWithPath: "/tmp/id_ed25519"),
            passphrase: passphrase
        )
    }
}
