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
                stderrSignals: ConnectionSignals().reading("Error: \(stderr)"))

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

    /// jamf-cli prints tenant names on some lines; one holding the word cannot refuse a sign-in.
    func testAPrintedNameDoesNotCancelAnOutage() {
        for name in ["Unauthorized Access", "HTTP 401 alerts"] {
            let said = ConnectionSignals()
                .reading(#"  skipped override for "\#(name)": absent or not Jamf-managed"#)
                .reading("Error: dial tcp: lookup jamf.example.com: no such host")

            XCTAssertTrue(said.isOutage, name)
        }
    }

    /// "token exchange request failed" is transport-only: no answer came back. Built from
    /// jamf-cli 1.40.0's format strings (internal/auth/auth.go), not captured.
    func testATokenExchangeWithNoAnswerIsAnOutage() throws {
        let url = #"Post "https://jamf.example.com/api/oauth/token": "#
        for line in [
            "getting auth token: token exchange request failed: " + url + "EOF",
            "getting auth token: token exchange request failed: " + url
                + "read tcp: read: connection reset by peer",
            "platform token exchange request failed: " + url + "unexpected EOF",
        ] {
            let said = ConnectionSignals().reading("Error: " + line)
            let cause = FailureCause.classify(exitCode: 3, stdout: try envelope(line))

            XCTAssertEqual(FailureCause.exitCountingOutage(3, said), 1, line)
            XCTAssertEqual(cause.kind, .serverUnreachable, line)
        }
    }

    /// Built from jamfprotect-go-sdk 0.12.0's format strings (internal/client/auth.go), not
    /// captured: no answer came back.
    func testAProtectTokenRequestWithNoAnswerIsAnOutage() {
        let said = ConnectionSignals().reading(
            "Error: jamfprotect: authentication failed: requesting token: Post "
                + "https://x.example.com/token: EOF")

        XCTAssertTrue(said.isOutage)
        XCTAssertFalse(said.rejectedSignIn)
    }

    /// Each form a refusal takes is one on its own.
    func testEachFormOfARefusalCounts() {
        for line in [
            "Error: invalid client credentials", #"Error: {"error":"invalid_client"}"#,
            "Error: authentication failed (HTTP 401)", "Error: request failed: status 401",
            // x/oauth2 0.38.0's format string, which the Platform SDK returns; not captured.
            "Error: oauth2: cannot fetch token: 401 Unauthorized",
            "Error: request failed: 401 Unauthorized",
        ] {
            XCTAssertTrue(ConnectionSignals().reading(line).rejectedSignIn, line)
        }
        XCTAssertFalse(ConnectionSignals().reading("Error: HTTP 403").rejectedSignIn)
        XCTAssertTrue(ConnectionSignals()
            .reading("note\nError: request failed (HTTP 401)").rejectedSignIn)
    }

    /// Only the error envelope is jamf-cli's report; data printed before it is the tenant's.
    func testNamesPrintedBeforeTheEnvelopeAreNotRead() {
        let output = #"[{"name":"no such host"}]"# + "\n" + #"{"error":"x","message":"boom"}"#

        XCTAssertFalse(ConnectionSignals().reading(Data(output.utf8)).isOutage)
    }

    /// Built from jamf-cli 1.40.0's source, not captured: a fatal error is printed with no
    /// `Error:` (internal/commands/root.go, FprintError), as internal/client/client.go and
    /// internal/commands/pro_auth.go wrap it.
    func testABareFatalLineCountsOnlyWithARefusalAfterItsStart() {
        let refused = "OAuth2 token exchange failed: invalid client credentials, verify it"
        let unanswered = #"token exchange request failed: Post "https://x.example.com/t": EOF"#
        for start in ["getting auth token: ", "obtaining access token: "] {
            let said = ConnectionSignals().reading(network + "\n" + start + refused)
            XCTAssertTrue(said.rejectedSignIn, start)
            XCTAssertFalse(said.isOutage, start)

            let silent = ConnectionSignals().reading(start + unanswered)
            XCTAssertFalse(silent.rejectedSignIn, start)
            XCTAssertTrue(silent.isOutage, start)

            let named = "exported policy " + start + refused
            XCTAssertFalse(ConnectionSignals().reading(named).rejectedSignIn, start)
        }
        // This start is the server's answer itself (internal/client/client.go).
        let answered = #"authentication failed (HTTP 401): {"httpStatus":401}"#
        XCTAssertTrue(ConnectionSignals().reading(answered).rejectedSignIn)
        XCTAssertFalse(ConnectionSignals().reading("exported " + answered).rejectedSignIn)
    }

    /// "token exchange failed" is the refusal: an answer came back. Built from jamf-cli 1.40.0's
    /// format strings (internal/auth/auth.go), not captured.
    func testARefusedExchangeStaysARefusal() throws {
        for line in [
            "OAuth2 token exchange failed: invalid client credentials, verify your client-id",
            #"OAuth2 token exchange failed (HTTP 400): {"error":"invalid_client"}"#,
        ] {
            let cause = FailureCause.classify(exitCode: 3, stdout: try envelope(line))

            XCTAssertTrue(FailureCause.isRejectedSignIn(exitCode: 3, cause: cause.kind), line)
            XCTAssertTrue(ConnectionSignals().reading("Error: \(line)").rejectedSignIn, line)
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

    /// jamf-cli 1.40.0's `pro backup` against a server that takes the connection and never answers,
    /// with a token and with a client ID: captured lines, the address replaced.
    static let unanswered = [
        "WARNING: failed to list scripts: fetching page 0: the server did not answer in time: "
            + #"Get "https://jamf.example.invalid/api/v1/scripts?page=0&page-size=100": "#
            + "timeout awaiting response headers after 10s",
        "WARNING: failed to list scripts: fetching page 0: getting auth token: token exchange "
            + #"request failed: Post "https://jamf.example.invalid/api/oauth/token": "#
            + "net/http: timeout awaiting response headers",
    ]
    static let smallerPage = "page of 2000 timed out; continuing at page size 1000."

    /// A backup counts it as it counts a server it cannot reach; a refusal still wins, and a page
    /// jamf-cli asks for again in a smaller size says nothing.
    func testAServerThatNeverAnswersCountsForABackupsSecondTry() {
        for line in Self.unanswered {
            XCTAssertTrue(ConnectionSignals().reading(line).isOutageOrNoAnswer, line)
            XCTAssertFalse(
                ConnectionSignals().reading(line).reading("Error: authentication failed (HTTP 401)")
                    .isOutageOrNoAnswer, line)
        }
        XCTAssertFalse(ConnectionSignals().reading(Self.smallerPage).isOutageOrNoAnswer)
        XCTAssertTrue(ConnectionSignals().reading(network).isOutageOrNoAnswer)
    }

    /// The list that gave up stays a timeout, which a collect's hold counts. The token exchange
    /// that got no answer is a server not reached, so it never reads as a refused sign-in.
    func testACollectKeepsItsTimeoutAsTheCause() throws {
        let expected: [(outage: Bool, kind: FailureCause.Kind, timedOut: Bool)] = [
            (false, .other, true), (true, .serverUnreachable, false),
        ]
        for (line, want) in zip(Self.unanswered, expected) {
            let said = ConnectionSignals().reading(line)
            XCTAssertEqual(said.isOutage, want.outage, line)
            let cause = FailureCause.classify(
                exitCode: 1, stdout: try envelope(line), stderrSignals: said)
            XCTAssertEqual(cause.kind, want.kind, line)
            XCTAssertEqual(cause.isTimeout, want.timedOut, line)
        }
    }

    /// Why a collect keeps its timeout as the cause: two in a row hold the kind. The list that
    /// gave up still does; the token exchange with no answer never did.
    func testTwoUnansweredRunsHoldOnlyTheListThatGaveUp() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-hold-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        for (line, held) in zip(Self.unanswered, [true, false]) {
            let store = StateFileStore(directory: folder.appendingPathComponent("\(held)"))
            let cause = FailureCause.classify(
                exitCode: 1, stdout: try envelope(line),
                stderrSignals: ConnectionSignals().reading(line))
            for _ in 1...2 {
                store.record(.failed(exitCode: 1), report: "scripts", at: Date(), cause: cause)
            }
            XCTAssertEqual(store.failures(report: "scripts")?.count, 2, line)
            XCTAssertEqual(store.timeoutHoldUntil(report: "scripts") != nil, held, line)
        }
    }
}
