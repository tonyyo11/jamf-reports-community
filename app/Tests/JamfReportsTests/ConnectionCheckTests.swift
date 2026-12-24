import XCTest
@testable import JamfReports

/// One test per row of spec 2026-09-12 §10.4's result table, plus when step 2 runs. The bare
/// 404 and ENVIRONMENT_NOT_FOUND strings follow the tester's log; the 403 strings are jamf-cli
/// 1.29.0 source strings (spec §6.1).
final class ConnectionCheckTests: XCTestCase {

    private func failure(
        _ exit: Int32, _ message: String, hint: String? = nil
    ) -> ConnectionCheck.Attempt {
        var object: [String: Any] = [
            "error": "request failed", "message": message,
            "exitCode": Int(exit), "exitCodeName": "error",
        ]
        if let hint { object["hint"] = hint }
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return (exitCode: exit, stdout: data)
    }

    private func success(_ stdout: String) -> ConnectionCheck.Attempt {
        (exitCode: 0, stdout: Data(stdout.utf8))
    }

    private var bare404: ConnectionCheck.Attempt {
        failure(4, "resource not found (HTTP 404): GET /pro/v1/jamf-pro-version")
    }

    private var unknownEnvironment: ConnectionCheck.Attempt {
        failure(4, "API request failed with status 404 Not Found, traceId 0000000000000000 "
            + "(method=GET, url=https://us.api.jamfcloud.com/devices/v1/devices): "
            + "[ENVIRONMENT_NOT_FOUND] Environment '00000000-0000-0000-0000-000000000000' "
            + "not found.")
    }

    func testAJamfProVersionAcceptsTheID() {
        let verdict = ConnectionCheck.verdict(version: success(#"{"version":"11.25.0"}"#),
                                              probe: nil)
        XCTAssertEqual(verdict, .accepted(jamfProVersion: "11.25.0"))
    }

    func testOwnershipForbiddenOnStepOneBlocks() {
        let version = failure(5, "permission denied (HTTP 403): {\"code\":\"OWNERSHIP_FORBIDDEN\"}")
        let verdict = ConnectionCheck.verdict(version: version, probe: nil)
        XCTAssertEqual(verdict, .rejectedID(.scopeRejected))
    }

    func testUnknownEnvironmentOnStepTwoBlocks() {
        XCTAssertEqual(ConnectionCheck.verdict(version: bare404, probe: unknownEnvironment),
                       .rejectedID(.unknownEnvironment))
    }

    func testAnEmptyPageOnStepTwoMeansNoJamfProInThisEnvironment() {
        XCTAssertEqual(ConnectionCheck.verdict(version: bare404, probe: success("[]")),
                       .noJamfPro)
    }

    /// The gateway resolves scope before capability, so a permission error proves the ID.
    func testAPermissionErrorOnStepTwoStillProvesTheID() {
        let hint = "the Jamf Platform API integration lacks a permission this endpoint "
            + "requires; check the integration's permissions in Jamf Account — <map URL>"
        let probe = failure(5, "permission denied (HTTP 403)", hint: hint)
        XCTAssertEqual(ConnectionCheck.verdict(version: bare404, probe: probe), .noJamfPro)
    }

    // MARK: - a permission 403 is not a rejected ID (#207 M3)

    private let gatewayPermissionHint = "grant the Jamf Platform API integration these "
        + "permissions in Jamf Account: Inventory > Devices: Read (devices:read) (jamf-pro:read). "
        + "Names are shown as in the permission picker."

    /// A plain 403 on the version call: the gateway read the scope and let the ID through.
    func testAPermissionErrorOnStepOneNamesThePermissionAndDoesNotBlock() {
        let version = failure(5, "permission denied (HTTP 403)", hint: gatewayPermissionHint)
        let verdict = ConnectionCheck.verdict(version: version, probe: nil)
        let name = "Inventory > Devices: Read (devices:read) (jamf-pro:read)"
        XCTAssertEqual(verdict, .missingPermission(names: [name]))
        XCTAssertFalse(verdict.suggestsJamfSchool)
        XCTAssertTrue(verdict.message.contains("Inventory > Devices: Read (devices:read)"))
        XCTAssertFalse(verdict.message.contains("Jamf School"))
        XCTAssertFalse(ConnectionCheck.needsProbe(version), "a 403 asks no second question")
    }

    func testAPermissionErrorThatNamesNothingSaysAPermissionTheCheckNeeds() {
        let version = failure(5, "permission denied (HTTP 403)")
        let verdict = ConnectionCheck.verdict(version: version, probe: nil)
        XCTAssertEqual(verdict, .missingPermission(names: []))
        XCTAssertTrue(verdict.message.contains("refused the request"), verdict.message)
        XCTAssertFalse(verdict.message.contains("the check needs"), "the check needs no permission")
    }

    func testAJamfProPrivilegeHintNamesThePrivilege() {
        let version = failure(5, "permission denied (HTTP 403)",
                              hint: "Required privilege(s): Read Jamf Pro Version.")
        XCTAssertEqual(ConnectionCheck.verdict(version: version, probe: nil),
                       .missingPermission(names: ["Read Jamf Pro Version"]))
    }

    /// The scope refusal is also a 403 and exit 5; it stays a rejected ID whatever the hint says.
    func testOwnershipForbiddenWithAPermissionHintStaysRejected() {
        let version = failure(5, "permission denied (HTTP 403): {\"code\":\"OWNERSHIP_FORBIDDEN\"}",
                              hint: gatewayPermissionHint)
        XCTAssertEqual(ConnectionCheck.verdict(version: version, probe: nil),
                       .rejectedID(.scopeRejected))
    }

    func testAMissingPermissionMessageNeverClaimsJamfSchool() {
        let text = ConnectionCheck.Verdict.missingPermission(names: ["Read"]).message
        XCTAssertTrue(text.contains("You can continue"))
        let bare = ConnectionCheck.Verdict.missingPermission(names: [])
        XCTAssertEqual(bare.message(tenantLevel: true), bare.message)
    }

    /// Organization level sends no scope header; every scoped call answers 400.
    func testAMissingScopeHeaderOnStepOneBlocks() {
        let version = failure(1, "request failed (HTTP 400): {\"httpStatus\":400,\"traceId\":"
            + "\"00000000000000000000000000000000\",\"errors\":[{\"code\":"
            + "\"REQUEST_CONTEXT_NOT_PROVIDED\",\"field\":\"\",\"description\":"
            + "\"The request context could not be detected.\",\"id\":\"\"}]}")
        let verdict = ConnectionCheck.verdict(version: version, probe: nil)
        XCTAssertEqual(verdict, .rejectedID(.scopeRejected))
    }

    /// `404 TENANT_NOT_FOUND` (jamfplatform-go-sdk WIRE-FACTS, 2026-09-01): the environment exists
    /// but holds no tenant. Its description is not captured yet; the check reads only the code.
    func testNoTenantOnStepTwoMeansNoJamfProInThisEnvironment() {
        let probe = failure(4, "API request failed with status 404 Not Found, traceId "
            + "0000000000000000 (method=GET, "
            + "url=https://us.api.jamfcloud.com/devices/v1/devices): [TENANT_NOT_FOUND]")
        XCTAssertEqual(ConnectionCheck.verdict(version: bare404, probe: probe), .noJamfPro)
    }

    /// `devices` answers TENANT_NOT_FOUND even for an environment the integration does not own.
    func testTheNoJamfProWarningDoesNotSayTheIDWasAccepted() {
        XCTAssertFalse(ConnectionCheck.Verdict.noJamfPro.message.contains("accepted"))
    }

    /// A tenant-level integration's tenant that is not Jamf Pro may be Jamf School, Jamf Protect or
    /// Jamf Security Cloud, so the message names all three instead of assuming School.
    func testNoJamfProAtTenantLevelNamesProtectAndSecurityCloud() {
        let text = ConnectionCheck.Verdict.noJamfPro.message(tenantLevel: true)
        XCTAssertFalse(text.contains("probably Jamf School"))
        for phrase in ["Jamf School workspace",
                       "Jamf Protect is added to a Jamf Pro or Jamf School workspace",
                       "Jamf Security Cloud can be added to a Jamf Pro or Jamf School environment"] {
            XCTAssertTrue(text.contains(phrase), phrase)
        }
        XCTAssertEqual(ConnectionCheck.Verdict.noJamfPro.message(tenantLevel: false),
                       ConnectionCheck.Verdict.noJamfPro.message)
        for other: ConnectionCheck.Verdict in [
            .accepted(jamfProVersion: "11.31.0"), .rejectedID(.unknownEnvironment),
            .undecided(exitCode: 1),
        ] {
            XCTAssertEqual(other.message(tenantLevel: true), other.message)
        }
    }

    func testConnectionCardRowWordsNoJamfProByLevel() {
        let row = ConnectionCredentialsModel.Row(label: "east", profile: "acme-east",
                                                 outcome: .notJamfPro)
        XCTAssertTrue(row.message(tenantLevel: false).contains("probably Jamf School"))
        let tenant = row.message(tenantLevel: true)
        XCTAssertFalse(tenant.contains("probably Jamf School"))
        XCTAssertTrue(tenant.contains("Jamf Security Cloud can be added to a Jamf Pro or Jamf School environment"))
        XCTAssertTrue(tenant.contains("acme-east"), "the removal hint still names the profile")
    }

    /// An environment the gateway knows with no Jamf Pro is probably a Jamf School tenant, read
    /// with a School API key; the message says so and the verdict is not a way to continue.
    func testNoJamfProPointsToAJamfSchoolWorkspace() {
        let verdict = ConnectionCheck.Verdict.noJamfPro
        XCTAssertTrue(verdict.message.contains("probably Jamf School"))
        XCTAssertTrue(verdict.message.contains("School API key"))
        XCTAssertTrue(verdict.message.contains("Add connection, then Jamf School"))
        XCTAssertTrue(verdict.suggestsJamfSchool)
        for other: ConnectionCheck.Verdict in [
            .accepted(jamfProVersion: nil), .rejectedID(.unknownEnvironment), .undecided(exitCode: 1),
        ] {
            XCTAssertFalse(other.suggestsJamfSchool)
        }
    }

    func testAnythingElseIsUndecided() {
        XCTAssertEqual(ConnectionCheck.verdict(version: nil, probe: nil),
                       .undecided(exitCode: nil))
        XCTAssertEqual(ConnectionCheck.verdict(version: failure(1, "timeout"), probe: nil),
                       .undecided(exitCode: 1))
        XCTAssertEqual(ConnectionCheck.verdict(version: bare404, probe: failure(1, "timeout")),
                       .undecided(exitCode: 1))
    }

    /// jamf-cli exits 3 when the token request gets no answer: the ID is not in question.
    func testAnUnreachedServerIsSaidInsteadOfAnExitCode() {
        let verdict = ConnectionCheck.verdict(
            version: failure(3, "getting auth token: token exchange request failed: Post "
                + "\"https://us.api.jamfcloud.com/auth/token\": dial tcp: lookup "
                + "us.api.jamfcloud.com: no such host"),
            probe: nil)
        XCTAssertTrue(verdict.message.contains(FailureCause.unreachableLabel), verdict.message)
        XCTAssertFalse(verdict.message.contains("exit 3"), verdict.message)
    }

    /// The second call can be the one that gets no answer.
    func testAnUnreachedProbeIsSaidToo() {
        let verdict = ConnectionCheck.verdict(
            version: bare404,
            probe: failure(3, "token exchange request failed: dial tcp: lookup x: no such host"))
        XCTAssertTrue(verdict.message.contains(FailureCause.unreachableLabel), verdict.message)
    }

    func testOnlyABare404RunsStepTwo() {
        XCTAssertTrue(ConnectionCheck.needsProbe(bare404))
        XCTAssertFalse(ConnectionCheck.needsProbe(unknownEnvironment))
        XCTAssertFalse(ConnectionCheck.needsProbe(success("{}")))
        XCTAssertFalse(ConnectionCheck.needsProbe(failure(1, "timeout")))
        XCTAssertFalse(ConnectionCheck.needsProbe(nil))
    }

    func testRunAsksTheSecondQuestionOnlyAfterABare404() async {
        let twoStep = RecordingRunner(version: bare404, probe: success("[]"))
        let verdict = await ConnectionCheck.run(profile: "p", runner: twoStep.runner)
        XCTAssertEqual(verdict, .noJamfPro)
        XCTAssertEqual(twoStep.calls.count, 2)
        XCTAssertTrue(twoStep.calls.last?.contains("platform-devices") ?? false)

        let oneStep = RecordingRunner(version: success(#"{"version":"11.25.0"}"#), probe: nil)
        _ = await ConnectionCheck.run(profile: "p", runner: oneStep.runner)
        XCTAssertEqual(oneStep.calls.count, 1)
    }

    // MARK: - timeout (#207 G22)

    /// A timed-out call is a check that could not tell, whatever partial output it left. Here
    /// the partial output is a gateway refusal, which on its own is a rejected ID.
    func testATimedOutCallIsUndecidedNeverARejectedID() {
        let timedOut = CLIBridge.exitCodeTimedOut
        let partial = (exitCode: timedOut, stdout: unknownEnvironment.stdout)

        XCTAssertEqual(ConnectionCheck.verdict(version: partial, probe: nil),
                       .undecided(exitCode: timedOut))
        XCTAssertEqual(ConnectionCheck.verdict(version: bare404, probe: partial),
                       .undecided(exitCode: timedOut), "the probe step timing out")
        XCTAssertFalse(ConnectionCheck.needsProbe(partial), "no second call after a timeout")
    }

    func testTheTimedOutMessageSaysSoInsteadOfAnExitCode() {
        let message = ConnectionCheck.Verdict
            .undecided(exitCode: CLIBridge.exitCodeTimedOut).message
        XCTAssertTrue(message.contains("60 seconds"), message)
        XCTAssertFalse(message.contains("exit"), message)
        XCTAssertTrue(message.contains("You can continue"), message)
    }

    func testEachCallGetsSixtySeconds() {
        XCTAssertEqual(ConnectionCheck.timeout, 60)
    }

    /// A jamf-cli stand-in that prints a refusal and then never answers. Not named `jamf-cli`:
    /// CLIBridge's codesign gate keys on exactly that filename.
    func testTheRunnerStopsACallThatNeverAnswers() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ConnCheck-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = dir.appendingPathComponent("stub-cli")
        let refusal = String(data: unknownEnvironment.stdout, encoding: .utf8) ?? ""
        try "#!/bin/sh\ncat <<'JRC_EOF'\n\(refusal)\nJRC_EOF\nexec /bin/sleep 10\n"
            .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let verdict = await ConnectionCheck.run(
            profile: "p", runner: ConnectionCheck.runner(binary: stub, timeout: 0.5)
        )

        XCTAssertEqual(verdict, .undecided(exitCode: CLIBridge.exitCodeTimedOut))
    }

    func testArguments() {
        XCTAssertEqual(ConnectionCheck.versionArguments(profile: "p"),
                       ["-p", "p", "pro", "jamf-pro-version", "list", "--output", "json"])
        XCTAssertTrue(ConnectionCheck.probeArguments(profile: "p")
            .contains(#"serialNumber=="jrc-connection-check""#),
            "the filter is one argv element; no shell ever parses it")
    }

    func testTheVersionIsReadFromAnObjectOrAnArray() {
        XCTAssertEqual(ConnectionCheck.jamfProVersion(in: Data(#"{"version":"11.2"}"#.utf8)),
                       "11.2")
        XCTAssertEqual(ConnectionCheck.jamfProVersion(in: Data(#"[{"version":"11.3"}]"#.utf8)),
                       "11.3")
        XCTAssertNil(ConnectionCheck.jamfProVersion(in: Data("not json".utf8)))
    }
}

private final class RecordingRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    private let version: ConnectionCheck.Attempt?
    private let probe: ConnectionCheck.Attempt?

    init(version: ConnectionCheck.Attempt?, probe: ConnectionCheck.Attempt?) {
        self.version = version
        self.probe = probe
    }

    var calls: [[String]] { lock.withLock { recorded } }

    var runner: ConnectionCheck.Runner {
        { arguments in
            self.lock.withLock { self.recorded.append(arguments) }
            return arguments.contains("platform-devices") ? self.probe : self.version
        }
    }
}
