import Foundation
import XCTest
@testable import MyTunnelDomain
@testable import MyTunnelSSH

/// [TunnelError](file:///Users/puqingrui/workspace/Projects/MyTunnel/Sources/Domain/TunnelError.swift) 归一化的单元测试。
///
/// **策略**：每条底层错误至少覆盖一次映射，验证 `category / isRetryable` 语义是否符合 UI 预期。
/// 用户不必等 Toast 才发现语义错位——测试就能挡住 mapping 的漂移。
final class TunnelErrorMappingTests: XCTestCase {

    // MARK: - SSHEngineError

    func testAuthenticationFailedMapsToAuthCategoryNotRetryable() {
        let te = TunnelError.from(.authenticationFailed(underlying: "bad password"))
        XCTAssertEqual(te.category, .auth)
        XCTAssertFalse(te.isRetryable, "认证失败不应鼓励用户裸重试；应该改密码 / 换 key")
        XCTAssertNotNil(te.hint)
    }

    func testConnectFailedMapsToNetworkCategoryRetryable() {
        let te = TunnelError.from(.connectFailed(underlying: "ECONNREFUSED"))
        XCTAssertEqual(te.category, .network)
        XCTAssertTrue(te.isRetryable)
    }

    func testHostKeyMismatchNeedsHumanIntervention() {
        let te = TunnelError.from(.hostKeyMismatch(expected: "a", actual: "b"))
        XCTAssertEqual(te.category, .hostKey)
        XCTAssertFalse(te.isRetryable, "host key 不匹配一定要人工判断，绝不能默默重试")
    }

    func testForwardFailedCarriesDirectionInTitle() {
        let spec = SSHForwardSpec(direction: .remote, bindHost: "", bindPort: 8080, targetHost: "", targetPort: 80)
        let te = TunnelError.from(.forwardFailed(spec, underlying: "EADDRINUSE"))
        XCTAssertEqual(te.category, .forward)
        XCTAssertTrue(te.title.contains("remote"), "title 应包含转发方向以帮助定位")
        XCTAssertTrue(te.title.contains("8080"))
        XCTAssertTrue(te.isRetryable)
    }

    func testInvalidEndpointMapsToConfigCategory() {
        let te = TunnelError.from(.invalidEndpoint("empty host"))
        XCTAssertEqual(te.category, .config)
        XCTAssertFalse(te.isRetryable, "配置错要走编辑器修，不能盲重试")
    }

    // MARK: - SSHConfigBuildError

    func testConfigBuildErrorMapsToConfigCategory() {
        let te = TunnelError.from(SSHConfigBuildError.invalidPort(value: 99999))
        XCTAssertEqual(te.category, .config)
        XCTAssertFalse(te.isRetryable)
        XCTAssertNotNil(te.hint)
    }

    // MARK: - CredentialServiceError

    func testCredentialUserCancelledMapsToAuthRetryable() {
        let te = TunnelError.from(CredentialServiceError.userCancelled)
        XCTAssertEqual(te.category, .auth)
        XCTAssertTrue(te.isRetryable, "取消凭证输入后允许用户重新点启动")
    }

    func testCredentialConfigurationInvalidMapsToConfig() {
        let te = TunnelError.from(CredentialServiceError.configurationInvalid(reason: "no identityFile"))
        XCTAssertEqual(te.category, .config)
        XCTAssertFalse(te.isRetryable)
    }

    // MARK: - TunnelManagerError

    func testTunnelNotFoundMapsToInternal() {
        let te = TunnelError.from(TunnelManagerError.tunnelNotFound(UUID()))
        XCTAssertEqual(te.category, .internalError)
        XCTAssertFalse(te.isRetryable)
    }

    // MARK: - fromAny 兜底

    func testFromAnyPassesTunnelErrorThrough() {
        let base = TunnelError(category: .network, title: "x", message: "y", isRetryable: true)
        let round = TunnelError.fromAny(base)
        XCTAssertEqual(base, round, "fromAny 遇到 TunnelError 应原样返回，避免嵌套包装")
    }

    func testFromAnyWrapsUnknownError() {
        struct Weird: Error { let msg = "oops" }
        let te = TunnelError.fromAny(Weird())
        XCTAssertEqual(te.category, .internalError)
        XCTAssertTrue(te.isRetryable)
    }

    // MARK: - Coalescing key stability

    /// Toast 折叠要求同 category + 相同 title 视为"同一条错误"；这里锁定 mapping 的
    /// title 语句稳定（不允许被误插值成 UUID 之类的动态串）。
    func testMappedTitlesAreStableAcrossInvocations() {
        let a = TunnelError.from(.authenticationFailed(underlying: "x"))
        let b = TunnelError.from(.authenticationFailed(underlying: "y"))
        XCTAssertEqual(a.title, b.title, "认证失败的 title 应稳定，让 ToastCenter 能正确折叠")
    }
}
