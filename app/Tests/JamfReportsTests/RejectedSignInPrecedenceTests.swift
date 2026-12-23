import XCTest
@testable import JamfReports

/// jamf-cli can say both that the server refused the sign-in and that it could not be reached.
/// A refusal proves the server answered, so it wins; a network line on its own is an outage.
final class RejectedSignInPrecedenceTests: XCTestCase {

    private let network = "dial tcp: lookup jamf.example.com: connection refused"

    private func envelope(_ message: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["error": "auth", "message": message])
    }

    func testARejectedSignInBeatsANetworkLine() throws {
        for refusal in [
            "authentication failed (HTTP 401)",
            "OAuth2 token exchange failed: invalid client credentials",
            #"token exchange failed (HTTP 400): {"error":"invalid_client"}"#,
        ] {
            let cause = FailureCause.classify(
                exitCode: 3, stdout: try envelope("\(refusal); \(network)"))

            XCTAssertNotEqual(cause.kind, .serverUnreachable, refusal)
            XCTAssertTrue(FailureCause.isRejectedSignIn(exitCode: 3, cause: cause.kind), refusal)
        }
    }

    func testARefusalAndANetworkLineInDifferentStreamsStayARefusal() throws {
        let refusal = "authentication failed (HTTP 401)"
        for (stderr, stdout) in [(network, refusal), (refusal, network)] {
            let cause = FailureCause.classify(
                exitCode: 3, stdout: try envelope(stdout),
                stderrSignals: ConnectionSignals().reading(stderr))

            XCTAssertNotEqual(cause.kind, .serverUnreachable, "\(stderr) | \(stdout)")
        }
    }

    func testANetworkLineOnItsOwnIsAnOutage() throws {
        let cause = FailureCause.classify(exitCode: 3, stdout: try envelope(network))

        XCTAssertEqual(cause.kind, .serverUnreachable)
        XCTAssertFalse(FailureCause.isRejectedSignIn(exitCode: 3, cause: cause.kind))
    }
}
