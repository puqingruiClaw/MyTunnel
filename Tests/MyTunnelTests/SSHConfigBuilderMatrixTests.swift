import Foundation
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
        let t = Tunnel(name: "x", kind: .local, host: nil, bindings: [])
        XCTAssertThrowsError(try SSHConfigBuilder.build(tunnel: t, credential: passwordCred())) { err in
            XCTAssertEqual(err as? SSHConfigBuildError, .hostMissing)
        }
    }

    // MARK: - Helpers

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
        return Tunnel(name: "t", kind: kind, host: host, bindings: [binding])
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
