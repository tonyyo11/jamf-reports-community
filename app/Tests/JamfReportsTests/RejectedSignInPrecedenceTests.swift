import XCTest
@testable import JamfReports

/// What jamf-cli 1.40.0 printed on stdout for `pro computers-inventory list -o json` against a
/// server whose certificate the Mac does not trust, captured with made-up logins; HOST stands
/// for the address, and the list's query is shortened. stderr held only a deprecation warning.
enum UntrustedCertificate {
    static let tokenLogin = #"{"error": "general", "exitCode": 1, "exitCodeName": "general", "#
        + #""message": "request failed after 3 retries: Get \"https://HOST/api/v4/"#
        + #"computers-inventory?section=GENERAL\u0026page-size=2000\": tls: failed to verify "#
        + #"certificate: x509: certificate signed by unknown authority"}"#
    static let clientLogin = #"{"error": "authentication", "exitCode": 3, "#
        + #""exitCodeName": "authentication", "message": "getting auth token: token exchange "#
        + #"request failed: Post \"https://HOST/api/oauth/token\": tls: failed to verify "#
        + #"certificate: x509: certificate signed by unknown authority"}"#
    static let stderr = "`computers-inventory` is a deprecated name for `computer-inventory` "
        + "and stops working after 2027-03-09. Use `pro computer-inventory`."
}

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

    /// The client login exits 3 as "authentication", yet nothing was refused.
    func testTheCapturedCertificateErrorsReadAsAServerNotReached() {
        for (exit, stdout) in [
            (Int32(1), UntrustedCertificate.tokenLogin), (3, UntrustedCertificate.clientLogin),
        ] {
            let data = Data(stdout.utf8)
            let said = ConnectionSignals().reading(UntrustedCertificate.stderr)

            let cause = FailureCause.classify(exitCode: exit, stdout: data, stderrSignals: said)

            XCTAssertEqual(cause.kind, .serverUnreachable, "exit \(exit)")
            XCTAssertFalse(FailureCause.isRejectedSignIn(exitCode: exit, cause: cause.kind))
            XCTAssertEqual(FailureCause.exitCountingOutage(exit, said.reading(data)), 1)
            XCTAssertFalse(said.reading(data).rejectedSignIn)
        }
    }

    func testANetworkLineOnItsOwnIsAnOutage() throws {
        let cause = FailureCause.classify(exitCode: 3, stdout: try envelope(network))

        XCTAssertEqual(cause.kind, .serverUnreachable)
        XCTAssertFalse(FailureCause.isRejectedSignIn(exitCode: 3, cause: cause.kind))
    }

    /// A certificate that cannot be verified stops the connection before any answer, so exit 3
    /// there is not a refused sign-in: nobody should rotate a secret over it.
    func testACertificateThatCannotBeVerifiedIsAnOutage() throws {
        for reason in [
            "certificate signed by unknown authority", "certificate has expired or is not yet valid",
        ] {
            let line = #"getting auth token: Post "https://jamf.example.com/api/oauth/token": "#
                + "tls: failed to verify certificate: x509: \(reason)"

            let cause = FailureCause.classify(exitCode: 3, stdout: try envelope(line))

            XCTAssertEqual(cause.kind, .serverUnreachable, reason)
            XCTAssertFalse(FailureCause.isRejectedSignIn(exitCode: 3, cause: cause.kind), reason)
            XCTAssertTrue(ConnectionSignals().reading("Error: \(line)").isOutage, reason)
        }
    }
}
