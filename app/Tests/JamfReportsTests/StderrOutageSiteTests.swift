import XCTest
import os
@testable import JamfReports

/// jamf-cli can say the server is unreachable on stderr alone, with nothing on stdout and exit 3.
/// Every site that reads an exit 3 as a rejected sign-in has to hear that line first.
final class StderrOutageSiteTests: XCTestCase {
    private var root: URL!
    private let profile = "stderr-outage"
    private let outage =
        "Error: getting auth token: dial tcp: lookup jamf.example.com: no such host"

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-stderr-outage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        root = folder
    }

    /// A stub not named `jamf-cli` (the codesign gate keys on that name). `list` answers a
    /// call whose arguments hold `listFor`, saying `listSays` on stderr; every other call says
    /// `others` there (the outage) and exits 3.
    private func stub(
        listFor: String? = nil, list: String = "[]", listSays: String? = nil, others: String? = nil,
        stdout: String = ""
    ) throws -> URL {
        let url = root.appendingPathComponent("stub-cli")
        let said = listSays.map { "echo '\($0)' >&2; " } ?? ""
        let answer = listFor.map {
            "*\" \($0) \"*) \(said)printf '%s' '\(list)'; exit 0 ;;"
        } ?? ""
        try """
        #!/bin/sh
        case " $* " in
          \(answer)
          *) printf '%s' '\(stdout)'; echo '\(others ?? outage)' >&2; exit 3 ;;
        esac
        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func store() -> StateFileStore {
        StateFileStore(directory: root.appendingPathComponent("state"))
    }

    private var dataDir: URL { root.appendingPathComponent("data", isDirectory: true) }

    func testTheSignInProbeDoesNotReadAnOutageAsRejected() async throws {
        let answer = await ReportEngine.authConfirmationProbe(timeout: 30)(profile, try stub())

        XCTAssertEqual(answer, .unconfirmed)
    }

    func testTheSignInProbeDoesNotReadALaunchFailureAsRejected() async {
        let missing = root.appendingPathComponent("missing-cli")

        let answer = await ReportEngine.authConfirmationProbe(timeout: 30)(profile, missing)

        XCTAssertEqual(answer, .unconfirmed)
    }

    func testTheSignInProbeReadsARefusalAsRejected() async throws {
        let bin = try stub(others: "Error: authentication failed (HTTP 401)")

        let answer = await ReportEngine.authConfirmationProbe(timeout: 30)(profile, bin)

        XCTAssertEqual(answer, .rejected)
    }

    func testARefusalBesideAnOutageLineIsStillRejected() async throws {
        let bin = try stub(others: "Error: authentication failed (HTTP 401)\n" + outage)

        let answer = await ReportEngine.authConfirmationProbe(timeout: 30)(profile, bin)

        XCTAssertEqual(answer, .rejected)
    }

    /// The envelope on stdout can name the outage while stderr says nothing of it.
    private var offlineEnvelope: String {
        #"{"error":"auth","message":"getting auth token: dial tcp: lookup jamf.example.com: no such host"}"#
    }

    func testAPatchSummaryOutageSaidOnStdoutIsRecorded() async throws {
        let bin = try stub(
            listFor: "classic-patch-titles", list: #"[{"id":"1"}]"#, others: "Error: failed",
            stdout: offlineEnvelope)

        let cause = try await patchWalkCause(bin: bin)

        XCTAssertEqual(cause, .serverUnreachable)
    }

    func testTheReleaseDateWalkRecordsAnOutageSaidOnStdout() async throws {
        let result = await releaseDateWalk(
            bin: try stub(others: "Error: failed", stdout: offlineEnvelope))

        guard case .failed(_, let cause) = result else {
            return XCTFail("\(String(describing: result))")
        }
        XCTAssertEqual(cause?.kind, .serverUnreachable)
    }

    /// The audit screens word the code they get back, so an outage must not stay a 3.
    func testAHealthAuditOutageIsNotReturnedAsARefusedSignIn() async throws {
        let codes = try await auditCodes(bin: try stub())

        XCTAssertEqual(codes, [1, 1])
    }

    func testARefusedHealthAuditStaysARefusal() async throws {
        let bin = try stub(
            listFor: "token", list: #"{"token":"t"}"#, others: "Error: authentication failed (HTTP 401)")
        let said = OSAllocatedUnfairLock(initialState: [String]())

        let codes = try await auditCodes(bin: bin) { line in said.withLock { $0.append(line.text) } }

        XCTAssertEqual(codes, [3, 3])
        // Both commands ran: a 3 from the sign-in check alone would never print this.
        let refusals = said.withLock { $0.filter { $0.contains("HTTP 401") } }
        XCTAssertEqual(refusals.count, 2, "\(said.withLock { $0 })")
    }

    func testAHealthAuditOutageSaidOnStdoutIsNotReturnedAsARefusedSignIn() async throws {
        let codes = try await auditCodes(
            bin: try stub(others: "Error: failed", stdout: offlineEnvelope))

        XCTAssertEqual(codes, [1, 1])
    }

    private func auditCodes(
        bin: URL, onLine: @escaping @Sendable (CLIBridge.LogLine) -> Void = { _ in }
    ) async throws -> [Int32] {
        let bridge = await MainActor.run { CLIBridge() }
        let audit = try await bridge.audit(
            profile: profile, category: nil, _testExecutable: bin, onLine: onLine)
        let groups = try await bridge.groupHygiene(
            profile: profile, _testExecutable: bin, onLine: onLine)
        return [audit, groups]
    }

    func testTheDashboardRecordsAnOutage() async throws {
        let bridge = await MainActor.run { CLIBridge() }
        let store = store()

        let result = try await ReportEngine.collectDashboard(
            profile: profile, arguments: ["-p", profile, "dashboard"],
            supportsQuietFlags: false, bin: try stub(), bridge: bridge, dataDir: dataDir,
            recordManifest: false, useCachedData: true, stateStore: store,
            collectStart: Date(), onLine: { _ in })

        XCTAssertEqual(result.outcome.cause, .serverUnreachable)
        XCTAssertEqual(store.cause(for: "dashboard")?.kind, .serverUnreachable)
    }

    func testABenchmarkListingRecordsAnOutage() async throws {
        try await assertBenchmarksRecordAnOutage(bin: try stub())
    }

    func testABenchmarkReportRecordsAnOutage() async throws {
        try await assertBenchmarksRecordAnOutage(
            bin: try stub(listFor: "list", list: #"[{"title":"CIS","id":"1"}]"#))
    }

    private func assertBenchmarksRecordAnOutage(
        bin: URL, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let bridge = await MainActor.run { CLIBridge() }
        let store = store()
        var discovery: ReportEngine.BenchmarkDiscovery?
        let kind = "compliance-rules"

        let result = try await ReportEngine.collectBenchmarkReport(
            kind: kind, profile: profile,
            arguments: ["-p", profile, "pro", "report", "compliance-rules", "--output", "json"],
            configuredTitles: [], discovery: &discovery, supportsQuietFlags: false, bin: bin,
            bridge: bridge, dataDir: dataDir, recordManifest: false, useCachedData: true,
            stateStore: store, collectStart: Date(), onLine: { _ in })

        XCTAssertEqual(result.outcome.cause, .serverUnreachable, file: file, line: line)
        XCTAssertEqual(store.cause(for: kind)?.kind, .serverUnreachable, file: file, line: line)
    }

    /// The list answered; the titles are what could not reach the server.
    func testAPatchSummaryOutageIsRecorded() async throws {
        let bin = try stub(listFor: "classic-patch-titles", list: #"[{"id":"1"}]"#)

        let cause = try await patchWalkCause(bin: bin)

        XCTAssertEqual(cause, .serverUnreachable)
    }

    /// A line an earlier call said does not excuse a later call that was refused.
    func testAnEarlierOutageLineDoesNotExcuseALaterRejection() async throws {
        let bin = try stub(
            listFor: "classic-patch-titles", list: #"[{"id":"1"}]"#, listSays: outage,
            others: "Error: authentication failed (HTTP 401)")

        let store = store()
        let result = try await ReportEngine.collectPatchStatusByTitle(
            profile: profile, bin: bin, bridge: await MainActor.run { CLIBridge() },
            dataDir: dataDir, recordManifest: false, stateStore: store, collectStart: Date(),
            limits: ReportEngine.DeviceCallLimits(timeout: 30), afterReportTimeout: false,
            onLine: { _ in })

        let outcome = try XCTUnwrap(result).outcome
        XCTAssertEqual(outcome.exitCode, CLIBridge.exitCodeUnauthorized)
        XCTAssertTrue(FailureCause.isRejectedSignIn(
            exitCode: outcome.exitCode, cause: outcome.cause))
        XCTAssertEqual(store.lastFailureExitCode(for: "patch-status"),
                       CLIBridge.exitCodeUnauthorized)
    }

    private func patchWalkCause(bin: URL) async throws -> FailureCause.Kind? {
        let bridge = await MainActor.run { CLIBridge() }
        let result = try await ReportEngine.collectPatchStatusByTitle(
            profile: profile, bin: bin, bridge: bridge, dataDir: dataDir, recordManifest: false,
            stateStore: store(), collectStart: Date(),
            limits: ReportEngine.DeviceCallLimits(timeout: 30), afterReportTimeout: false,
            onLine: { _ in })
        return try XCTUnwrap(result).outcome.cause
    }

    private func releaseDateWalk(
        bin: URL, enveloped: Bool = false
    ) async -> ReportEngine.PatchReleaseResult? {
        do {
            let snapshot = dataDir.appendingPathComponent("patch-status", isDirectory: true)
            try FileManager.default.createDirectory(
                at: snapshot, withIntermediateDirectories: true)
            let list = #"""
                [{"id":"1","title":"Firefox","on_latest":1,"on_other":0,"total":1,"latest":"1.0",
                  "compliance_pct":"100%"}]
                """#
            try Data((enveloped ? "{\"results\": \(list)}" : list).utf8).write(
                to: snapshot.appendingPathComponent("patch-status_20261101T000000.json"))
        } catch {
            XCTFail("\(error)")
        }
        return await ReportEngine.collectPatchReleaseDates(
            profile: profile, bin: bin, dataDir: dataDir, refreshAfter: 0,
            limits: ReportEngine.DeviceCallLimits(timeout: 30), onLine: { _ in })
    }

    /// The titles are read from a patch-status list saved bare or in its envelope.
    func testTheReleaseDateWalkRecordsAnOutage() async throws {
        for enveloped in [false, true] {
            let result = await releaseDateWalk(bin: try stub(), enveloped: enveloped)

            guard case .failed(_, let cause) = result else {
                return XCTFail("\(String(describing: result))")
            }
            XCTAssertEqual(cause?.kind, .serverUnreachable)
        }
    }

    func testTheSettingsChangeHistoryNamesAnOutage() async throws {
        let bridge = await MainActor.run { CLIBridge() }

        let filled = await ReportEngine.fillingSettingsHistory(
            kind: "sso-settings", getPayload: Data("{}".utf8), profile: profile,
            supportsQuietFlags: false, bin: try stub(), bridge: bridge, kindTimeout: 30,
            onLine: { _ in })

        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: filled) as? [String: Any])
        XCTAssertEqual(object["historyError"] as? String, FailureCause.unreachableLabel)
    }

    func testTheTitleByTitlePatchWalkRecordsAnOutage() async throws {
        let bridge = await MainActor.run { CLIBridge() }
        let store = store()

        let result = try await ReportEngine.collectPatchStatusByTitle(
            profile: profile, bin: try stub(), bridge: bridge, dataDir: dataDir,
            recordManifest: false, stateStore: store, collectStart: Date(),
            limits: ReportEngine.DeviceCallLimits(timeout: 30), afterReportTimeout: false,
            onLine: { _ in })

        XCTAssertEqual(result?.outcome.cause, .serverUnreachable)
        XCTAssertEqual(store.cause(for: "patch-status")?.kind, .serverUnreachable)
    }
}
