import XCTest
@testable import JamfReports

/// Collect against a stub that answers `sso-settings get` and `sso-settings history` from files,
/// and everything else with an empty list: the history call adds the last change, and never
/// changes the kind's outcome.
final class ManagementSettingsCollectTests: XCTestCase {

    private var root: URL!
    private var answers: URL!
    private let profile = "settingscapture"
    private let kind = "sso-settings"
    private let refusal = """
        {"error":"request failed","message":"permission denied (HTTP 403)","exitCode":5,\
        "hint":"Required privilege(s): Read SSO Settings."}
        """

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Settings-\(UUID().uuidString)", isDirectory: true)
        let workspacesRoot = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspacesRoot.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        answers = root.appendingPathComponent("answers", isDirectory: true)
        try FileManager.default.createDirectory(at: answers, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        ProfileAuthMethod.invalidateCache()
        let ws = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try "jamf_cli:\n  profile: \"\(profile)\"\n".write(
            to: ws.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private var store: StateFileStore {
        get throws { StateFileStore(directory: try WorkspacePaths.stateDir(for: profile)) }
    }

    private func fixture(_ name: String) throws -> String {
        try String(contentsOf: TestFixtures.dir("server-health/\(name)"), encoding: .utf8)
    }

    @discardableResult
    private func collect(
        get: String, getExit: Int = 0, history: String, historyExit: Int = 0
    ) async throws -> (log: [String], error: Error?) {
        let a = answers.path
        for (name, text) in [("get", get), ("get.exit", "\(getExit)"), ("history", history),
                             ("history.exit", "\(historyExit)")] {
            try text.write(to: answers.appendingPathComponent(name), atomically: true,
                           encoding: .utf8)
        }
        let stub = root.appendingPathComponent("stub-cli")
        let script = """
        #!/bin/sh
        [ "$1" = "--version" ] && { echo "jamf-cli version 1.38.0"; exit 0; }
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"\(profile)"}]'; exit 0; }
        case "$*" in
          *"sso-settings get"*) cat "\(a)/get"; exit "$(cat "\(a)/get.exit")" ;;
          *"sso-settings history"*)
            echo "$*" >> "\(a)/history-calls"
            cat "\(a)/history"; exit "$(cat "\(a)/history.exit")" ;;
          *) printf '[]'; exit 0 ;;
        esac
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let log = SettingsCollectLog()
        var thrown: Error?
        do {
            _ = try await ReportEngine.collect(
                workspace: WorkspaceID(validating: profile), profile: profile,
                workspacePaths: WorkspacePaths.self, tiers: [.inventory], force: true,
                locateJamfCLI: { stub }, onLine: log.append)
        } catch { thrown = error }
        return (log.texts, thrown)
    }

    private func saved() throws -> (object: [String: Any], bytes: String)? {
        let dir = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent(kind, isDirectory: true)
        guard let url = FileManager.newestJSONFile(in: dir) else { return nil }
        let data = try Data(contentsOf: url)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (object, String(decoding: data, as: UTF8.self))
    }

    func testHistoryAddsTheLastChangeAndNoUser() async throws {
        let (log, error) = try await collect(
            get: try fixture("sso-settings-get.json"),
            history: try fixture("sso-settings-history.json"))
        XCTAssertNil(error)
        let snapshot = try XCTUnwrap(try saved())
        XCTAssertEqual(snapshot.object["historyRead"] as? Bool, true)
        XCTAssertEqual(snapshot.object["lastChanged"] as? String, "2027-03-14T09:30:00.111Z")
        XCTAssertEqual(snapshot.object["ssoEnabled"] as? Bool, true)
        for absent in ["example-username", "example-note", "example-details", "samlSettings",
                       "oidcSettings", "groupEnrollmentAccessName", "enrollmentSsoConfig"] {
            XCTAssertFalse(snapshot.bytes.contains(absent), absent)
        }
        let calls = (try? String(contentsOf: answers.appendingPathComponent("history-calls"),
                                 encoding: .utf8)) ?? ""
        XCTAssertTrue(calls.contains("--sort date:desc --limit 1"), calls)
        XCTAssertFalse(log.contains { $0.hasPrefix("[partial]") && $0.contains(kind) }, "\(log)")
    }

    func testARefusedHistoryLeavesTheKindLandedAndRecordsNothing() async throws {
        let (log, error) = try await collect(
            get: try fixture("sso-settings-get.json"), history: refusal, historyExit: 5)
        XCTAssertNil(error)
        let snapshot = try XCTUnwrap(try saved())
        XCTAssertEqual(snapshot.object["historyRead"] as? Bool, false)
        XCTAssertNil(snapshot.object["lastChanged"])
        XCTAssertNotNil(try store.lastRun(report: kind))
        XCTAssertNil(try store.failures(report: kind))
        XCTAssertNil(try store.cause(for: kind))
        XCTAssertTrue(log.contains { $0.hasPrefix("[info] \(kind): change history not read") },
                      "\(log)")
        XCTAssertFalse(log.contains { $0.hasPrefix("[partial]") && $0.contains(kind) }, "\(log)")
    }

    func testAnEmptyHistoryIsReadWithNoChange() async throws {
        try await collect(get: try fixture("sso-settings-get.json"), history: "null")
        let snapshot = try XCTUnwrap(try saved())
        XCTAssertEqual(snapshot.object["historyRead"] as? Bool, true)
        XCTAssertNil(snapshot.object["lastChanged"])
    }

    func testARefusedGetBeforeLandingIsAdvice() async throws {
        let (log, error) = try await collect(get: refusal, getExit: 5, history: "[]")
        XCTAssertNil(error)
        XCTAssertTrue(try store.isAdvisory(kind: kind))
        XCTAssertNil(try saved())
        XCTAssertTrue(log.contains {
            $0.hasPrefix("[info] \(kind): not permitted for this login (Read SSO Settings)")
        }, "\(log)")
        XCTAssertFalse(log.contains { $0.hasPrefix("[partial]") && $0.contains(kind) }, "\(log)")
        XCTAssertNil(try? String(contentsOf: answers.appendingPathComponent("history-calls"),
                                 encoding: .utf8), "no history call after a refused get")
    }

    func testExit4AfterLandingIsAnOrdinaryFailure() async throws {
        try await collect(
            get: try fixture("sso-settings-get.json"),
            history: try fixture("sso-settings-history.json"))
        XCTAssertNotNil(try store.lastRun(report: kind))
        let notFound = #"{"error":"not found","message":"HTTP 404","exitCode":4}"#
        try await collect(get: notFound, getExit: 4, history: "[]")
        XCTAssertNotEqual(try store.cause(for: kind)?.kind, .notConfiguredOnServer)
        XCTAssertFalse(try store.isAdvisory(kind: kind))
    }
}

private final class SettingsCollectLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var append: @Sendable (CLIBridge.LogLine) -> Void {
        { line in self.lock.withLock { self.lines.append(line.text) } }
    }

    var texts: [String] { lock.withLock { lines } }
}
