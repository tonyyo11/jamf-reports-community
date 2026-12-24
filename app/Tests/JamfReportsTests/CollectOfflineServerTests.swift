import XCTest
@testable import JamfReports

/// A Mac that cannot reach Jamf Pro at all (DNS fails). jamf-cli exits 3 on every command
/// whose token exchange cannot connect, and `pro overview` exits 0 with Health Status
/// `offline` and `N/A` for every figure. Field defect, 2026-12-01 to 12-06: the run read the
/// exit 3s as expired credentials, and the offline overview as a landed source, which wrote a
/// daily summary from cached snapshots.
final class CollectOfflineServerTests: XCTestCase {

    private var root: URL!
    private var binDir: URL!
    private let profile = "offline"

    static let dnsFailure = #"{"error":"auth","message":"getting auth token: token exchange request failed: Post \"https://jamf.example.com/api/oauth/token\": dial tcp: lookup jamf.example.com: no such host"}"#

    /// The rows jamf-cli 1.38 prints offline (shape of the field capture, values replaced).
    static let offlineOverview = """
    [{"section":"Health & Alerts","resource":"Health Status","value":"offline"},\
    {"section":"Instance","resource":"Server URL","value":"https://jamf.example.com"},\
    {"section":"Fleet","resource":"Managed Computers","value":"N/A"},\
    {"section":"Fleet","resource":"Unmanaged Computers","value":"N/A"},\
    {"section":"Fleet","resource":"Managed Devices","value":"N/A"},\
    {"section":"Fleet","resource":"Unmanaged Devices","value":"N/A"}]
    """

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-Offline-\(UUID().uuidString)", isDirectory: true)
        let workspacesRoot = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspacesRoot.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        binDir = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspacesRoot.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let ws = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try "jamf_cli:\n  profile: \"\(profile)\"\n  collect_skip: [sofa]\n"
            .write(to: ws.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    /// Answers `pro overview` offline and every other command, the token check included, with
    /// the DNS failure. Not named `jamf-cli`: the codesign gate keys on that name.
    private func makeOfflineStub() throws -> URL {
        let url = binDir.appendingPathComponent("stub-cli")
        let script = """
        #!/bin/sh
        case " $* " in
          *" overview "*) cat <<'JSON'
        \(Self.offlineOverview)
        JSON
            exit 0 ;;
          *" audit "*)
            echo 'WARNING: check "Stale check-in" failed: getting auth token: dial tcp: lookup jamf.example.com: no such host' >&2
            echo 'All checks passed — no findings.' >&2
            exit 0 ;;
        esac
        cat <<'JSON'
        \(Self.dnsFailure)
        JSON
        exit 3
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func testAnUnreachableServerIsAnOutageWithNoSummary() async throws {
        let stub = try makeOfflineStub()
        let collector = OfflineLogLines()
        do {
            try await ReportEngine.collect(
                workspace: WorkspaceID(validating: profile), profile: profile,
                workspacePaths: WorkspacePaths.self, tiers: [.refresh], force: true,
                locateJamfCLI: { stub }, onLine: collector.append)
            XCTFail("a run that reached no server must not succeed")
        } catch ReportEngineError.collectDead {
        } catch {
            XCTFail("expected an outage, not \(error)")
        }
        XCTAssertFalse(collector.texts.contains { $0.contains("re-authenticate") },
                       "a DNS failure is not a rejected credential: \(collector.texts)")
        XCTAssertTrue(collector.texts.contains { $0.contains("overview: jamf-cli could not reach") })
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        let written = (try? FileManager.default.contentsOfDirectory(atPath: summaries.path)) ?? []
        XCTAssertTrue(written.isEmpty, "no summary from a run that reached no server: \(written)")
        let store = StateFileStore(directory: try WorkspacePaths.stateDir(for: profile))
        XCTAssertEqual(store.cause(for: "overview")?.kind, .serverUnreachable)
        XCTAssertEqual(store.cause(for: "security")?.kind, .serverUnreachable)
        XCTAssertEqual(store.cause(for: "audit")?.kind, .serverUnreachable,
                       "an audit whose checks could not run found nothing, it did not pass")
        XCTAssertFalse(WorkspaceStore.lastFailureRepeatsOnRetry("security", in: store),
                       "self-repair retries a source the network kept from landing")
    }

    func testTheOfflineOverviewShapeIsRecognisedAndARealOneIsNot() throws {
        XCTAssertTrue(ReportEngine.isOfflineOverview(Data(Self.offlineOverview.utf8)))
        XCTAssertTrue(ReportEngine.isOfflineOverview(
            Data(#"{"results": \#(Self.offlineOverview)}"#.utf8)), "in an envelope")
        let online = Self.offlineOverview
            .replacingOccurrences(of: #""value":"offline""#, with: #""value":"ok""#)
            .replacingOccurrences(of: #"Managed Computers","value":"N/A""#,
                                  with: #"Managed Computers","value":"684""#)
        XCTAssertFalse(ReportEngine.isOfflineOverview(Data(online.utf8)))
        // Offline health with fleet counts present still holds data worth keeping.
        let counted = Self.offlineOverview.replacingOccurrences(
            of: #"Managed Computers","value":"N/A""#, with: #"Managed Computers","value":"684""#)
        XCTAssertFalse(ReportEngine.isOfflineOverview(Data(counted.utf8)))
    }

    func testANetworkErrorIsNotARejectedCredential() {
        let dns = FailureCause.classify(exitCode: 3, stdout: Data(Self.dnsFailure.utf8))
        XCTAssertEqual(dns.kind, .serverUnreachable)
        XCTAssertFalse(dns.isPermanent)
        let rejected = FailureCause.classify(
            exitCode: 3, stdout: Data(#"{"error":"auth","message":"401 Unauthorized"}"#.utf8))
        XCTAssertEqual(rejected.kind, .other)

        let outcomes = ["security", "patch-status"].map {
            ReportEngine.CollectOutcome(kind: $0, exitCode: 3, cause: .serverUnreachable)
        }
        XCTAssertFalse(ReportEngine.isCollectAuthDead(outcomes, savedKinds: []))
        XCTAssertTrue(ReportEngine.isCollectDead(outcomes, savedKinds: []))
        let mixed = outcomes + [ReportEngine.CollectOutcome(kind: "computers", exitCode: 3)]
        XCTAssertTrue(ReportEngine.isCollectAuthDead(mixed, savedKinds: []),
                      "one plain 401 among network failures still asks the probe")
    }

    func testTheConfirmationProbeCallsANetworkFailureUnconfirmed() async throws {
        let stub = try makeOfflineStub()
        let probe = ReportEngine.authConfirmationProbe(timeout: 30)
        let result = await probe(profile, stub)
        XCTAssertEqual(result, .unconfirmed)
    }
}

private final class OfflineLogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var append: @Sendable (CLIBridge.LogLine) -> Void {
        { line in self.lock.lock(); defer { self.lock.unlock() }; self.lines.append(line.text) }
    }
    var texts: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
