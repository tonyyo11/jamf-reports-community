import XCTest
@testable import JamfReports

/// Collect against a stub that answers `volume-purchasing-locations list` from a file, each
/// `get <id>` from its own file and exit code, and everything else with an empty list.
final class VolumePurchasingCollectTests: XCTestCase {

    private var root: URL!
    private var answers: URL!
    private let profile = "vppcapture"
    private let kind = ReportEngine.volumePurchasingKind

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-VPP-\(UUID().uuidString)", isDirectory: true)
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

    /// The `get` ids the stub was asked for, in order.
    private var getCalls: [String] {
        ((try? String(contentsOf: answers.appendingPathComponent("gets"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    private func fixture(_ name: String) throws -> String {
        try String(contentsOf: TestFixtures.dir("server-health/\(name)"), encoding: .utf8)
    }

    /// What `get <id>` prints and exits with.
    private func answer(id: String, _ stdout: String, exit: Int = 0) throws {
        try stdout.write(to: answers.appendingPathComponent("get-\(id)"), atomically: true,
                         encoding: .utf8)
        try "\(exit)".write(to: answers.appendingPathComponent("get-\(id).exit"),
                            atomically: true, encoding: .utf8)
    }

    /// The captured `get` with its id replaced.
    private func detail(id: String) throws -> String {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(try fixture("volume-purchasing-locations-get.json").utf8)) as? [String: Any])
        object["id"] = id
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    @discardableResult
    private func collect(
        list: String, stop: Bool = false,
        kindTimeout: TimeInterval = ReportEngine.collectKindTimeout,
        walkBudget: TimeInterval = ReportEngine.serverHealthTimeout
    ) async throws -> (log: [String], error: Error?) {
        try list.write(to: answers.appendingPathComponent("list"), atomically: true,
                       encoding: .utf8)
        let stub = root.appendingPathComponent("stub-cli")
        let a = answers.path
        let script = """
        #!/bin/sh
        [ "$1" = "--version" ] && { echo "jamf-cli version 1.38.0"; exit 0; }
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"\(profile)"}]'; exit 0; }
        case "$*" in
          *"volume-purchasing-locations list"*) cat "\(a)/list"; exit 0 ;;
          *"volume-purchasing-locations get"*)
            id="$6"
            [ -f "\(a)/slow" ] && sleep 2
            echo "$id" >> "\(a)/gets"
            touch "\(a)/asked"
            cat "\(a)/get-$id" 2>/dev/null
            exit "$(cat "\(a)/get-$id.exit" 2>/dev/null || echo 1)" ;;
          *) printf '[]'; exit 0 ;;
        esac
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let log = VolumePurchasingLog()
        let asked = answers.appendingPathComponent("asked")
        // Stop only once a `get` has run, so the stop lands inside this source's walk.
        let runStop: @Sendable () -> ReportEngine.RunStop? = {
            stop && FileManager.default.fileExists(atPath: asked.path)
                ? .budgetUsed(minutes: 45) : nil
        }
        var thrown: Error?
        do {
            try await ReportEngine.$volumePurchasingWalkBudget.withValue(walkBudget) {
                try await ReportEngine.$runStop.withValue(runStop) {
                    _ = try await ReportEngine.collect(
                        workspace: WorkspaceID(validating: profile), profile: profile,
                        workspacePaths: WorkspacePaths.self, tiers: [.inventory], force: true,
                        locateJamfCLI: { stub }, kindTimeout: kindTimeout, onLine: log.append)
                }
            }
        } catch { thrown = error }
        return (log.texts, thrown)
    }

    private func saved() throws -> [[String: Any]]? {
        let dir = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent(kind, isDirectory: true)
        guard let url = FileManager.newestJSONFile(in: dir) else { return nil }
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]]
    }

    private func partial(_ log: [String]) -> [String] {
        log.filter { $0.hasPrefix("[partial]") && $0.contains(kind) }
    }

    private var oneFullRow: String {
        get throws { try fixture("volume-purchasing-locations-list.json") }
    }

    /// The captured row alone, which carries every field.
    private func fullList() throws -> String {
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(try oneFullRow.utf8)) as? [Any])
        return String(decoding: try JSONSerialization.data(withJSONObject: [rows[0]]),
                      as: UTF8.self)
    }

    func testAFullListMakesNoGetCall() async throws {
        let (log, error) = try await collect(list: try fullList())
        XCTAssertNil(error)
        XCTAssertTrue(getCalls.isEmpty)
        XCTAssertEqual(try saved()?.count, 1, "\(log)")
    }

    func testAShortRowIsFilledFromGetAndANumberIdIsText() async throws {
        try answer(id: "2", try detail(id: "2"))
        try answer(id: "3", try detail(id: "3"))
        let (log, _) = try await collect(list: try oneFullRow)
        XCTAssertEqual(getCalls, ["2", "3"], "only the short rows, the number id as text")
        let rows = try XCTUnwrap(try saved(), "\(log)")
        XCTAssertEqual(rows.count, 3)
        let second = try XCTUnwrap(rows.first { $0["id"] as? String == "2" })
        XCTAssertEqual(second["tokenExpiration"] as? String, "2027-03-14T09:30:00Z")
        XCTAssertEqual(second["totalPurchasedLicenses"] as? Int, 1)
        XCTAssertEqual(second["totalUsedLicenses"] as? Int, 1)
        XCTAssertNil(second["content"], "get's app list never reaches disk")
        XCTAssertTrue(partial(log).isEmpty, "\(log)")
    }

    func testAGetThatStillLacksFieldsLandsWithThemLeftOut() async throws {
        try answer(id: "2", #"{"id":"2","locationName":"x"}"#)
        try answer(id: "3", #"{"id":"3","tokenExpiration":null}"#)
        try await collect(list: try oneFullRow)
        let rows = try XCTUnwrap(try saved())
        let second = try XCTUnwrap(rows.first { $0["id"] as? String == "2" })
        XCTAssertNil(second["tokenExpiration"])
        XCTAssertNil(second["totalUsedLicenses"], "absent, never 0")
    }

    func testAGetExit4DropsThatLocationBeforeAndAfterALanding() async throws {
        for round in 0..<2 {
            try answer(id: "2", "", exit: 4)
            try answer(id: "3", try detail(id: "3"))
            let (log, _) = try await collect(list: try oneFullRow)
            let rows = try XCTUnwrap(try saved(), "round \(round): \(log)")
            XCTAssertEqual(rows.compactMap { $0["id"] as? String }.sorted(), ["1", "3"])
            XCTAssertTrue(log.contains(
                "[info] \(kind): location 2 no longer exists — left out"), "\(log)")
            XCTAssertNotEqual(try store.cause(for: kind)?.kind, .notConfiguredOnServer)
            XCTAssertNotNil(try store.lastRun(report: kind))
            try? FileManager.default.removeItem(at: answers.appendingPathComponent("gets"))
        }
    }

    func testANeverLandedRefusedGetIsAdviceAndSavesNothing() async throws {
        let envelope = """
            {"error":"request failed","message":"permission denied (HTTP 403)","exitCode":5,\
            "hint":"Required privilege(s): Read Volume Purchasing Locations."}
            """
        try answer(id: "2", envelope, exit: 5)
        let (log, error) = try await collect(list: try oneFullRow)
        XCTAssertNil(error)
        XCTAssertNil(try saved())
        XCTAssertEqual(getCalls, ["2"], "the walk stops at the first failure")
        XCTAssertTrue(try store.isAdvisory(kind: kind))
        XCTAssertTrue(partial(log).isEmpty, "\(log)")
    }

    func testAFailedGetAfterALandingIsPartialAndSavesNothing() async throws {
        try await collect(list: try fullList())
        let before = try XCTUnwrap(try saved())
        try answer(id: "2", "", exit: 1)
        let (log, _) = try await collect(list: try oneFullRow)
        XCTAssertFalse(partial(log).isEmpty, "\(log)")
        XCTAssertEqual(try saved()?.count, before.count, "the earlier snapshot stands")
    }

    func testAGetAnsweringAnotherIdOrShapeFailsAsUnexpectedOutput() async throws {
        for (round, wrong) in [try detail(id: "9"), "[1,2]", "7"].enumerated() {
            try? FileManager.default.removeItem(at: answers.appendingPathComponent("gets"))
            try answer(id: "2", wrong)
            try answer(id: "3", try detail(id: "3"))
            try await collect(list: try oneFullRow)
            XCTAssertNil(try saved(), "round \(round)")
            XCTAssertEqual(try store.cause(for: kind)?.kind, .unexpectedOutput, "round \(round)")
            XCTAssertEqual(getCalls, ["2"], "round \(round): no further get")
        }
    }

    func testAnIdThatCouldBeAFlagIsNeverSent() async throws {
        let rows: [[String: Any]] = [["id": "--name", "locationName": "x"],
                                     ["id": "-v", "locationName": "y"]]
        let list = String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
        let (log, _) = try await collect(list: list)
        XCTAssertTrue(getCalls.isEmpty)
        XCTAssertEqual(try saved()?.count, 2, "the rows still land, short")
        XCTAssertTrue(log.contains {
            $0.hasPrefix("[info] \(kind): 2 location(s) have an id that cannot be asked for")
        }, "\(log)")
        XCTAssertFalse(log.contains { $0.contains("--name") }, "the id is never logged")
        XCTAssertTrue(partial(log).isEmpty, "\(log)")
    }

    func testTheWalkStopsAtTwentyLocations() async throws {
        let rows: [[String: Any]] = (1...25).map { ["id": "\($0)", "locationName": "l\($0)"] }
        for id in 1...25 { try answer(id: "\(id)", try detail(id: "\(id)")) }
        let list = String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
        let (log, _) = try await collect(list: list)
        XCTAssertEqual(getCalls.count, ReportEngine.maxVolumePurchasingDetails)
        XCTAssertTrue(log.contains(
            "[info] \(kind): fetched 20 of 25 locations lacking fields"), "\(log)")
    }

    func testAWalkPastItsBudgetLandsWithTheRestNotReported() async throws {
        try answer(id: "2", try detail(id: "2"))
        let (log, error) = try await collect(list: try oneFullRow, walkBudget: 0)
        XCTAssertNil(error)
        XCTAssertEqual(getCalls, [], "no call starts past the budget")
        let rows = try XCTUnwrap(try saved())
        XCTAssertEqual(rows.count, 3)
        XCTAssertNil(rows[1]["tokenExpiration"], "left out, never invented")
        XCTAssertTrue(log.contains {
            $0.hasPrefix("[info] \(kind): asked for 0 of 2 locations within 0 s")
        }, "\(log)")
        XCTAssertTrue(partial(log).isEmpty, "\(log)")
    }

    func testAStoppedWalkDoesNotRecordItsCutShortDuration() async throws {
        try answer(id: "2", try detail(id: "2"))
        try answer(id: "3", try detail(id: "3"))
        try "".write(to: answers.appendingPathComponent("slow"), atomically: true, encoding: .utf8)
        _ = try await collect(list: try oneFullRow, stop: true)
        XCTAssertEqual(getCalls, ["2"])
        // The list call's own time stays; the 2 s walk is not written over it.
        XCTAssertLessThan(try XCTUnwrap(try store.lastDuration(for: kind)), 2)
    }

    func testAStopMidWalkSavesAndRecordsNothingAndIsNotPartial() async throws {
        try answer(id: "2", try detail(id: "2"))
        try answer(id: "3", try detail(id: "3"))
        let (log, _) = try await collect(list: try oneFullRow, stop: true)
        XCTAssertEqual(getCalls, ["2"])
        XCTAssertNil(try saved())
        XCTAssertNil(try store.lastRun(report: kind))
        XCTAssertNil(try store.failures(report: kind))
        XCTAssertTrue(partial(log).isEmpty, "\(log)")
        XCTAssertTrue(log.contains {
            $0.hasPrefix(ReportEngine.stoppedEarlyMarker) && $0.contains(kind)
        }, "\(log)")
    }
}

private final class VolumePurchasingLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var append: @Sendable (CLIBridge.LogLine) -> Void {
        { line in self.lock.withLock { self.lines.append(line.text) } }
    }

    var texts: [String] { lock.withLock { lines } }
}
