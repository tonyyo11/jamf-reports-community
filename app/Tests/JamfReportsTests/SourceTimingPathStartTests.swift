import XCTest
@testable import JamfReports

/// Where a Source timing path starts, by the product of the row that ran the call.
final class SourceTimingPathStartTests: XCTestCase {

    private func stored(_ product: CollectSourcesPlan.Product, _ path: String) -> String {
        SourceTimingParser.templated(
            path.split(separator: "/", omittingEmptySubsequences: true),
            start: .of(product))
    }

    /// Each product starts at its own roots only: a word that is another product's root, in
    /// front of the API, is the server's.
    func testEachProductStartsAtItsOwnRoots() {
        XCTAssertEqual(stored(.jamfPro, "/app/api/v1/x"), "/api/v1/x")
        XCTAssertEqual(stored(.jamfPro, "/risk/uapi/x"), "/uapi/x")
        XCTAssertEqual(stored(.jamfPro, "/v1/acme/x"), "/{id}")
        XCTAssertEqual(stored(.school, "/uapi/acme/api/x"), "/api/x")
        XCTAssertEqual(stored(.school, "/JSSResource/acme/x"), "/{id}")
        XCTAssertEqual(stored(.protect, "/api/acme/graphql"), "/graphql")
        XCTAssertEqual(stored(.protect, "/risk/app/acme/app/v1"), "/app/v1")
        XCTAssertEqual(stored(.protect, "/api/acme/v1/x"), "/{id}")
        XCTAssertEqual(stored(.securityCloud, "/app/acme/risk/v2/devices"), "/risk/v2/devices")
        XCTAssertEqual(stored(.securityCloud, "/api/acme/v1/login"), "/v1/login")
        XCTAssertEqual(stored(.securityCloud, "/acme/login"), "/{id}")
        XCTAssertEqual(stored(.securityCloud, "/risk/v2/devices"), "/risk/v2/devices")
        XCTAssertEqual(stored(.jamfPro, ""), "/")
    }

    /// The server's own path can hold root words and selector words in any order, and its words
    /// are never kept: the start is found on the raw segments, so a selector word in the server's
    /// path cannot turn the API's root into `{id}` and leave an earlier root word as the start.
    func testAServerPathWithRootAndSelectorWordsIsNeverKept() {
        XCTAssertEqual(stored(.jamfPro, "/api/acme/group/api/v1/computers-inventory"),
                       "/api/v1/computers-inventory")
        XCTAssertEqual(stored(.jamfPro, "/JSSResource/JSSResource/policies/category/finance"),
                       "/JSSResource/policies/category/{id}")
        XCTAssertEqual(stored(.securityCloud, "/risk/acme/v1/login"), "/v1/login")
        XCTAssertEqual(stored(.securityCloud, "/v2/acme/name/v1/login"), "/v1/login")
    }

    /// A value that equals a root word only shortens the stored path.
    func testAValueThatEqualsARootWordOnlyShortensThePath() {
        XCTAssertEqual(stored(.jamfPro, "/api/v1/computer-groups/name/api"), "/api")
    }

    /// A value named like a root word moves the cut to it, and the Classic root in front of it
    /// is then the only thing that says which later segments are values. A name the cut left
    /// unmasked would reach the stored path and the card.
    func testAValueNamedLikeARootWordDoesNotUnmaskTheValuesAfterIt() {
        XCTAssertEqual(stored(.jamfPro, "/JSSResource/policies/category/api/createdBy/jdoe"),
                       "/api/{id}/{id}")
        XCTAssertEqual(stored(.jamfPro, "/JSSResource/computers/name/uapi/subset/basic"),
                       "/uapi/subset/{id}")
        // A Classic root that sits an even distance in front cannot have the root word as a value.
        XCTAssertEqual(stored(.jamfPro, "/JSSResource/acme/api/v1/x"), "/api/v1/x")
    }

    /// A line that names its server context cannot tell that context from a Classic root, so
    /// the values after the cut word are read as values: the stored path gives up a word, not a
    /// name.
    func testAClassicRootWordInTheServersPathMasksAfterTheApiRoot() {
        XCTAssertEqual(stored(.jamfPro, "/JSSResource/acme/tenant/api/v1/x"), "/api/v1/{id}")
    }

    func testAMaskedValueNeverReachesTheCallsOfAParsedRun() {
        let result = SourceTimingParser.parse(
            lines: ["--> GET https://h.example/JSSResource/policies/category/api/createdBy/jdoe",
                    "<-- HTTP/2.0 200 OK (12ms)"],
            start: .of(.jamfPro))
        XCTAssertEqual(result.calls.map(\.path), ["/api/{id}/{id}"])
    }
}
