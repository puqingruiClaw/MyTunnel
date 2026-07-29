import XCTest
@testable import MyTunnelDomain

final class TunnelStubTests: XCTestCase {
    func testSampleDataIsNotEmpty() {
        XCTAssertFalse(TunnelStub.sample.isEmpty)
    }

    func testTunnelStubInitializesWithProvidedValues() {
        let stub = TunnelStub(
            name: "Test",
            kind: .local,
            listen: "127.0.0.1:1000",
            target: "example.com:80"
        )
        XCTAssertEqual(stub.name, "Test")
        XCTAssertEqual(stub.kind, .local)
        XCTAssertEqual(stub.status, .idle)
    }

    func testModulePlaceholderNames() {
        XCTAssertEqual(ModulePlaceholder.name, "MyTunnelDomain")
    }
}
