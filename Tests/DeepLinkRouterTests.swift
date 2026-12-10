import XCTest
@testable import nexus_shell

/// URL Scheme 解析单测：格式合法性与锁屏路由载荷正确性。
final class DeepLinkRouterTests: XCTestCase {
    private let identifier = UUID(uuidString: "3F2504E0-4F89-41D3-9A0C-0305E82C3301")!

    func testConnectWithHostIsParsed() throws {
        let url = try XCTUnwrap(URL(string: "nexusshell://connect/\(identifier.uuidString)"))
        XCTAssertEqual(DeepLinkRoute.parse(url), .connect(identifier))
    }

    func testConnectWithoutHostIsParsed() throws {
        let url = try XCTUnwrap(URL(string: "nexusshell:///connect/\(identifier.uuidString)"))
        XCTAssertEqual(DeepLinkRoute.parse(url), .connect(identifier))
    }

    func testLowercaseSchemeAndHostAreAccepted() throws {
        let url = try XCTUnwrap(URL(string: "NEXUSSHELL://CONNECT/\(identifier.uuidString)"))
        XCTAssertEqual(DeepLinkRoute.parse(url), .connect(identifier))
    }

    func testWrongSchemeIsRejected() throws {
        let url = try XCTUnwrap(URL(string: "https://connect/\(identifier.uuidString)"))
        XCTAssertNil(DeepLinkRoute.parse(url))
    }

    func testWrongHostIsRejected() throws {
        let url = try XCTUnwrap(URL(string: "nexusshell://open/\(identifier.uuidString)"))
        XCTAssertNil(DeepLinkRoute.parse(url))
    }

    func testMalformedUUIDIsRejected() throws {
        let url = try XCTUnwrap(URL(string: "nexusshell://connect/not-a-uuid"))
        XCTAssertNil(DeepLinkRoute.parse(url))
    }

    func testExtraPathComponentsAreRejected() throws {
        let url = try XCTUnwrap(URL(string: "nexusshell://connect/\(identifier.uuidString)/terminal"))
        XCTAssertNil(DeepLinkRoute.parse(url))
    }

    func testMissingIdentifierIsRejected() throws {
        let url = try XCTUnwrap(URL(string: "nexusshell://connect"))
        XCTAssertNil(DeepLinkRoute.parse(url))
    }
}
