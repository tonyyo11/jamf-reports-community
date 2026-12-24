import XCTest
@testable import JamfReports

/// Spec 2026-09-12 §9.2, first matching rule wins. Message strings marked "tester log" are
/// captures with IDs zeroed; the rest are jamf-cli 1.29.0 source strings (spec §6.1) until
/// the tester's captures replace them.
final class FailureCauseTests: XCTestCase {

    private func envelope(_ message: String, hint: String? = nil, exit: Int32) -> Data {
        var object: [String: Any] = [
            "error": "request failed", "message": message,
            "exitCode": Int(exit), "exitCodeName": "error",
        ]
        if let hint { object["hint"] = hint }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private func classify(_ message: String, hint: String? = nil, exit: Int32) -> FailureCause {
        FailureCause.classify(exitCode: exit, stdout: envelope(message, hint: hint, exit: exit))
    }

    private let gatewayHint = "grant the Jamf Platform API integration these permissions in "
        + "Jamf Account: Compliance > Compliance Benchmarks: Read (compliance-benchmarks:read); "
        + "Inventory > Devices: Read (devices:read). Names are as the permission picker shows "
        + "them: <map URL>"

    /// jamf-cli's timeout hint names flags (`--page-size`, `--section`, `--filter`) the app
    /// chooses itself (jamf-cli #476), so the Run History line carries the app's own advice.
    func testAServerTimeoutCarriesTheAppHintNotJamfCLIFlagAdvice() {
        let flagAdvice = "the request asked for more than the server could assemble in time; "
            + "for a list, pass a smaller --page-size or narrow it with --section or --filter"
        let message = "fetching page 0: the server did not answer in time: gateway timeout"
        for hint in [flagAdvice, "the server did not answer in time; retry later", nil] {
            let cause = classify(message, hint: hint, exit: 1)
            XCTAssertEqual(cause.serverTimedOut, true)
            XCTAssertEqual(cause.hint, FailureCause.serverTimeoutHint)
            let line = ReportEngine.causeSuffix(cause)
            XCTAssertFalse(line.contains("--page-size"), line)
            XCTAssertTrue(line.contains("turn it off in Data Sources"), line)
        }
        let other = classify("unexpected end of JSON input", hint: "retry", exit: 1)
        XCTAssertNil(other.serverTimedOut)
        XCTAssertEqual(other.hint, "retry", "any other failure keeps jamf-cli's hint")
    }

    /// Go does not always put "certificate" right after "x509:". A server reached by an address
    /// its certificate has no IP SAN for gets this one (crypto/x509's HostnameError).
    func testACertificateErrorWordedOtherwiseIsStillAServerNotReached() {
        let message = "Get \"https://192.0.2.10/api/v1/jamf-pro-version\": tls: failed to verify "
            + "certificate: x509: cannot validate certificate for 192.0.2.10 because it doesn't "
            + "contain any IP SANs"
        XCTAssertEqual(classify(message, exit: 1).kind, .serverUnreachable)
    }

    // Rule 1

    func testOwnershipForbiddenIsAScopeRejectionEvenWithAPermissionHint() {
        let cause = classify("permission denied (HTTP 403): {\"code\":\"OWNERSHIP_FORBIDDEN\"}",
                             hint: gatewayHint, exit: 5)
        XCTAssertEqual(cause.kind, .scopeRejected, "rule 1 must win over rule 5")
    }

    func testScopeMismatchHintIsAScopeRejection() {
        let hint = "The credential's scope level does not match the scope header sent."
        XCTAssertEqual(classify("forbidden", hint: hint, exit: 5).kind, .scopeRejected)
    }

    /// No scope header (organization level). Body from jamfplatform-go-sdk WIRE-FACTS (2026-09-03,
    /// trace ID zeroed) in jamf-cli 1.29.0's Jamf Pro 400 wrapper, exit 1.
    func testAMissingScopeHeaderIsAScopeRejection() {
        let message = "request failed (HTTP 400): {\"httpStatus\":400,\"traceId\":"
            + "\"00000000000000000000000000000000\",\"errors\":[{\"code\":"
            + "\"REQUEST_CONTEXT_NOT_PROVIDED\",\"field\":\"\",\"description\":"
            + "\"The request context could not be detected.\",\"id\":\"\"}]}"
        let cause = classify(message, exit: 1)
        XCTAssertEqual(cause.kind, .scopeRejected)
        XCTAssertTrue(cause.isPermanent, "an hourly retry cannot add a scope header")
    }

    // Rule 2 (tester log)

    func testEnvironmentNotFoundIsAnUnknownEnvironment() {
        let message = "API request failed with status 404 Not Found, traceId 0000000000000000 "
            + "(method=GET, url=https://us.api.jamfcloud.com/compliance-benchmarks/v1/benchmarks)"
            + ": [ENVIRONMENT_NOT_FOUND] Environment '00000000-0000-0000-0000-000000000000' "
            + "not found."
        XCTAssertEqual(classify(message, exit: 4).kind, .unknownEnvironment)
    }

    // Rule 3

    func testGatewayEdgeBlockIsRetryable() {
        let cause = classify("request blocked at the Jamf gateway edge (HTTP 403)", exit: 5)
        XCTAssertEqual(cause.kind, .edgeBlocked)
        XCTAssertFalse(cause.isPermanent)
    }

    // Rule 4

    func testUnservedEndpointNoteBeatsThePermissionHint() {
        let hint = gatewayHint + " The Jamf Platform gateway does not serve this endpoint"
        XCTAssertEqual(classify("permission denied (HTTP 403)", hint: hint, exit: 5).kind,
                       .notServed)
    }

    func testExitEightIsNotServed() {
        XCTAssertEqual(classify("refused by policy", exit: 8).kind, .notServed)
    }

    // Rules 5–7

    func testGatewayHintNamesThePermissions() {
        let cause = classify("permission denied (HTTP 403)", hint: gatewayHint, exit: 5)
        XCTAssertEqual(cause.kind, .missingPermission)
        XCTAssertEqual(cause.names, [
            "Compliance > Compliance Benchmarks: Read (compliance-benchmarks:read)",
            "Inventory > Devices: Read (devices:read)",
        ])
    }

    func testGatewayFallbackHintNamesNothing() {
        let hint = "the Jamf Platform API integration lacks a permission this endpoint requires; "
            + "check the integration's permissions in Jamf Account — <map URL>"
        let cause = classify("permission denied (HTTP 403)", hint: hint, exit: 5)
        XCTAssertEqual(cause.kind, .missingPermission)
        XCTAssertEqual(cause.names, [])
    }

    func testJamfProHintNamesThePrivileges() {
        let hint = "Required privilege(s): Read Computers, Read Smart Computer Groups"
        let cause = classify("permission denied (HTTP 403)", hint: hint, exit: 5)
        XCTAssertEqual(cause.names, ["Read Computers", "Read Smart Computer Groups"])
    }

    func testExitFiveWithoutARecognisedHintIsStillAMissingPermission() {
        let hint = "the authenticated account lacks the required API privileges; check its API role"
        XCTAssertEqual(classify("permission denied (HTTP 403)", hint: hint, exit: 5).kind,
                       .missingPermission)
        XCTAssertEqual(FailureCause.classify(exitCode: 5, stdout: Data("oops".utf8)).kind,
                       .missingPermission)
    }

    /// `pro report update-status` exits 0 after both its fetches fail; the 403 is on stderr.
    func testASwallowed403IsAMissingPermission() {
        let cause = FailureCause.classify(exitCode: 0, stdout: Data(), sawForbiddenOnStderr: true)
        XCTAssertEqual(cause.kind, .missingPermission)
    }

    /// The stderr 403 signal only applies to a swallowed (exit 0) failure — a non-zero exit
    /// has its own classification and must not pick up a stale 403 line from an earlier call.
    func testAForbiddenStderrLineOnANonZeroExitIsIgnored() {
        let cause = FailureCause.classify(exitCode: 1, stdout: Data(), sawForbiddenOnStderr: true)
        XCTAssertEqual(cause.kind, .other)
    }

    /// `pro report ddm-status` skips refused device reports and says only that it found nothing.
    func testNoDeclarationDataOnStderrIsItsOwnPermanentCause() {
        let cause = FailureCause.classify(
            exitCode: 0, stdout: Data(), sawNoDeclarationDataOnStderr: true)
        XCTAssertEqual(cause.kind, .noDeclarationData)
        XCTAssertTrue(cause.isPermanent)
        XCTAssertTrue(cause.label.contains("Deployment > Declarations reporting"), cause.label)
    }

    func testASwallowed403WinsOverNoDeclarationData() {
        let cause = FailureCause.classify(
            exitCode: 0, stdout: Data(), sawForbiddenOnStderr: true,
            sawNoDeclarationDataOnStderr: true)
        XCTAssertEqual(cause.kind, .missingPermission)
    }

    func testNoDeclarationDataOnANonZeroExitIsIgnored() {
        let cause = FailureCause.classify(
            exitCode: 1, stdout: Data(), sawNoDeclarationDataOnStderr: true)
        XCTAssertEqual(cause.kind, .other)
    }

    /// Jamf Pro answers the plans endpoint with 503 until the setting is turned on.
    func testSoftwareUpdatePlansTurnedOffIsItsOwnPermanentCause() {
        let cause = FailureCause.classify(
            exitCode: 0, stdout: Data(), sawSoftwareUpdatePlansOffOnStderr: true)
        XCTAssertEqual(cause.kind, .softwareUpdatePlansOff)
        XCTAssertTrue(cause.isPermanent)
        XCTAssertTrue(cause.label.contains("Data Sources"), cause.label)
    }

    func testTheWatcherSeesTheSoftwareUpdatePlansLine() {
        let watcher = StderrSignalWatcher()
        let forward = watcher.forwarding(to: { _ in })
        forward(.init(timestamp: Date(), level: .warn, text: "    \"description\" : \"This "
            + "endpoint cannot be used if the Managed Software Update Plans toggle is off.\","))
        XCTAssertTrue(watcher.sawSoftwareUpdatePlansOff)
        XCTAssertFalse(watcher.sawForbidden || watcher.sawNoDeclarationData)
        watcher.reset()
        XCTAssertFalse(watcher.sawSoftwareUpdatePlansOff)
    }

    func testTheWatcherSeesNoUpdateDataOnlyWithoutAFetchWarning() {
        let watcher = StderrSignalWatcher()
        let forward = watcher.forwarding(to: { _ in })
        forward(.init(timestamp: Date(), level: .warn,
                      text: "No managed software update data found."))
        XCTAssertTrue(watcher.sawNoUpdateData)
        forward(.init(timestamp: Date(), level: .warn,
                      text: "WARNING: failed to fetch update statuses: request failed (HTTP 500)"))
        XCTAssertFalse(watcher.sawNoUpdateData, "both fetches failing prints the same line")
        watcher.reset()
        XCTAssertFalse(watcher.sawNoUpdateData)
    }

    /// jamf-cli 1.29 writes `fetch_error` into a document it exits 0 on.
    func testAFetchError403IsAMissingPermissionCarryingTheText() {
        let text = "fetching page 0: permission denied (HTTP 403)"
        let cause = FailureCause.fetchError(text, exitCode: 0)
        XCTAssertEqual(cause.kind, .missingPermission)
        XCTAssertEqual(cause.hint, text)
        XCTAssertEqual(
            FailureCause.fetchError("request failed (HTTP 503)", exitCode: 0).kind, .other)
    }

    func testTheWatcherSeesEachLineAndAResetClearsThem() {
        let watcher = StderrSignalWatcher()
        let forward = watcher.forwarding(to: { _ in })
        forward(.init(timestamp: Date(), level: .warn, text: "No blueprints found."))
        forward(.init(timestamp: Date(), level: .warn, text: "No DDM declaration data found."))
        XCTAssertTrue(watcher.sawNoBlueprints)
        XCTAssertTrue(watcher.sawNoDeclarationData)
        XCTAssertFalse(watcher.sawForbidden)
        watcher.reset()
        XCTAssertFalse(watcher.sawNoBlueprints || watcher.sawNoDeclarationData)
    }

    // Rule 8 (tester log)

    func testABare404OnAJamfProCommandIsOther() {
        let cause = classify(
            "resource not found (HTTP 404): GET /pro/v1/buildings?page=0&page-size=100", exit: 4)
        XCTAssertEqual(cause.kind, .other)
        XCTAssertFalse(cause.isPermanent)
    }

    // Storage shape

    func testTheHintIsCappedAtFourKilobytes() throws {
        let cause = classify("x", hint: String(repeating: "a", count: 5_000), exit: 5)
        XCTAssertEqual(try XCTUnwrap(cause.hint).utf8.count, FailureCause.hintByteLimit)
    }

    func testPermanenceFollowsSpecSection95() {
        let permanent: [FailureCause.Kind] =
            [.scopeRejected, .unknownEnvironment, .notServed, .missingPermission]
        for kind in [FailureCause.Kind.scopeRejected, .unknownEnvironment, .edgeBlocked,
                     .notServed, .missingPermission, .other] {
            let cause = FailureCause(kind: kind, names: [], hint: nil, exitCode: 5)
            XCTAssertEqual(cause.isPermanent, permanent.contains(kind), kind.rawValue)
        }
    }

    func testRoundTripsThroughJSON() throws {
        let cause = FailureCause(kind: .missingPermission, names: ["Read Computers"],
                                 hint: "Required privilege(s): Read Computers", exitCode: 5,
                                 recordedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let data = try JSONEncoder().encode(cause)
        XCTAssertEqual(try JSONDecoder().decode(FailureCause.self, from: data), cause)
    }
}
