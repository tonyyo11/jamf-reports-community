import XCTest
@testable import JamfReports

/// Where a Source timing path starts, by the product of the row that ran the call.
final class SourceTimingPathStartTests: XCTestCase {

    /// Each product starts at its own roots only: a word that is another product's root, in
    /// front of the API, is the server's.
    func testEachProductStartsAtItsOwnRoots() {
        func cut(_ product: CollectSourcesPlan.Product, _ parts: [String]) -> [String] {
            SourceTimingParser.PathStart.of(product).cut(parts)
        }
        XCTAssertEqual(cut(.jamfPro, ["app", "api", "v1", "x"]), ["api", "v1", "x"])
        XCTAssertEqual(cut(.jamfPro, ["risk", "uapi", "x"]), ["uapi", "x"])
        XCTAssertEqual(cut(.jamfPro, ["v1", "acme", "x"]), ["{id}"])
        XCTAssertEqual(cut(.school, ["uapi", "acme", "api", "x"]), ["api", "x"])
        XCTAssertEqual(cut(.school, ["JSSResource", "acme", "x"]), ["{id}"])
        XCTAssertEqual(cut(.protect, ["api", "acme", "graphql"]), ["graphql"])
        XCTAssertEqual(cut(.protect, ["risk", "app", "acme", "app", "v1"]), ["app", "v1"])
        XCTAssertEqual(cut(.protect, ["api", "acme", "v1", "x"]), ["{id}"])
        XCTAssertEqual(cut(.securityCloud, ["app", "acme", "risk", "v2", "devices"]),
                       ["risk", "v2", "devices"])
        XCTAssertEqual(cut(.securityCloud, ["api", "acme", "v1", "login"]), ["v1", "login"])
        XCTAssertEqual(cut(.securityCloud, ["acme", "login"]), ["{id}"])
        // Nothing to cut from an empty path, and a value after a selector is no root.
        XCTAssertEqual(cut(.jamfPro, []), [])
        XCTAssertEqual(cut(.jamfPro, ["api", "v1", "x", "name", "{id}"]),
                       ["api", "v1", "x", "name", "{id}"])
    }
}
