import XCTest
@testable import JamfReports

/// Collect against a stub that answers `device-enrollments list` and each instance's
/// `device-enrollments devices <id>` from files: every instance must answer before the ADE
/// device list is saved, and the walk stops on its first failure.
final class ADEDevicesCollectTests: XCTestCase {

    private var root: URL!
    private var answers: URL!
    private let profile = "adecapture"
    private let kind = ReportEngine.adeDevicesKind

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ADE-\(UUID().uuidString)", isDirectory: true)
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

    /// `devices` maps an instance id to its answer and exit; an id not listed answers `[]`.
    /// `stopAfterFirstCall` asks the run to stop once one instance has been called.
    @discardableResult
    private func collect(
        instances: String, devices: [String: (String, Int)], kindTimeout: TimeInterval = 60,
        stopAfterFirstCall: Bool = false
    ) async throws -> (log: [String], error: Error?) {
        let a = answers.path
        try instances.write(to: answers.appendingPathComponent("instances"),
                            atomically: true, encoding: .utf8)
        for (id, answer) in devices {
            try answer.0.write(to: answers.appendingPathComponent("devices-\(id)"),
                               atomically: true, encoding: .utf8)
            try "\(answer.1)".write(to: answers.appendingPathComponent("devices-\(id).exit"),
                                    atomically: true, encoding: .utf8)
        }
        let stub = root.appendingPathComponent("stub-cli")
        let script = """
        #!/bin/sh
        [ "$1" = "--version" ] && { echo "jamf-cli version 1.38.0"; exit 0; }
        [ "$1 $2" = "config list" ] && { printf '%s' '[{"name":"\(profile)"}]'; exit 0; }
        case "$*" in
          *"device-enrollments list"*) cat "\(a)/instances"; exit 0 ;;
          *"device-enrollments devices "*)
            id="$6"
            echo "$id" >> "\(a)/calls"
            [ -f "\(a)/devices-$id.exit" ] || { printf '[]'; exit 0; }
            [ "$(cat "\(a)/devices-$id.exit")" = "99" ] && { sleep 5; exit 0; }
            cat "\(a)/devices-$id"; exit "$(cat "\(a)/devices-$id.exit")" ;;
          *) printf '[]'; exit 0 ;;
        esac
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let log = ADECollectLog()
        var thrown: Error?
        let callsPath = answers.appendingPathComponent("calls").path
        let stopOnceCalled: @Sendable () -> ReportEngine.RunStop? = {
            guard FileManager.default.fileExists(atPath: callsPath) else { return nil }
            return .manualRefresh(sameWorkspaceFull: true)
        }
        let stop: (@Sendable () -> ReportEngine.RunStop?)? =
            stopAfterFirstCall ? stopOnceCalled : nil
        do {
            try await ReportEngine.$runStop.withValue(stop) { () async throws -> Void in
                _ = try await ReportEngine.collect(
                    workspace: WorkspaceID(validating: profile), profile: profile,
                    workspacePaths: WorkspacePaths.self, tiers: [.inventory], force: true,
                    locateJamfCLI: { stub }, kindTimeout: kindTimeout, onLine: log.append)
            }
        } catch { thrown = error }
        return (log.texts, thrown)
    }

    private var calls: [String] {
        ((try? String(contentsOf: answers.appendingPathComponent("calls"), encoding: .utf8))
            ?? "").split(separator: "\n").map(String.init)
    }

    private func saved() throws -> (object: [String: Any], bytes: String)? {
        let dir = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent(kind, isDirectory: true)
        guard let url = FileManager.newestJSONFile(in: dir) else { return nil }
        let data = try Data(contentsOf: url)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (object, String(decoding: data, as: UTF8.self))
    }

    private let twoInstances = #"[{"id":"1","name":"Example A"},{"id":"2","name":"Example B"}]"#

    func testEveryInstanceAnsweringLandsTheReducedList() async throws {
        let (log, error) = try await collect(
            instances: twoInstances,
            devices: ["1": (try fixture("ade-devices-list.json"), 0),
                      "2": (try fixture("ade-devices-empty.json"), 0)])
        XCTAssertNil(error)
        XCTAssertEqual(calls, ["1", "2"])
        let snapshot = try XCTUnwrap(try saved())
        XCTAssertEqual(snapshot.object["instances"] as? Int, 2)
        XCTAssertEqual((snapshot.object["rows"] as? [Any])?.count, 2)
        for absent in ["syncState", "assetTag", "description", "color", "deviceAssignedDate",
                       "profileAssignTime", "EXAMPLE GRAY", "10001"] {
            XCTAssertFalse(snapshot.bytes.contains(absent), absent)
        }
        XCTAssertNotNil(try store.lastRun(report: kind))
        XCTAssertFalse(log.contains { $0.hasPrefix("[partial]") && $0.contains(kind) }, "\(log)")
    }

    func testOneFailedInstanceSavesNothing() async throws {
        let failure = #"{"error":"request failed","message":"HTTP 500","exitCode":1}"#
        try await collect(
            instances: twoInstances,
            devices: ["1": (failure, 1), "2": (try fixture("ade-devices-list.json"), 0)])
        XCTAssertNil(try saved())
        XCTAssertNil(try store.lastRun(report: kind))
        XCTAssertNotNil(try store.failures(report: kind))
        XCTAssertFalse(calls.contains("2"), "the walk stops at the first failure")
    }

    func testAPerInstanceNotFoundIsAnOrdinaryFailure() async throws {
        let notFound = #"{"error":"not found","message":"HTTP 404","exitCode":4}"#
        try await collect(instances: twoInstances, devices: ["1": (notFound, 4)])
        XCTAssertNil(try saved())
        XCTAssertNotEqual(try store.cause(for: kind)?.kind, .notConfiguredOnServer)
        XCTAssertFalse(try store.isAdvisory(kind: kind))
    }

    func testACountThatDoesNotMatchItsRowsFailsTheKind() async throws {
        let short = #"{"totalCount":5,"results":[{"serialNumber":"C00X00A0BB0C"}]}"#
        try await collect(instances: twoInstances, devices: ["1": (short, 0)])
        XCTAssertNil(try saved())
        XCTAssertEqual(try store.cause(for: kind)?.kind, .unexpectedOutput)
    }

    /// An instance the walk cannot address skips the walk: a list without it would read as
    /// complete, and none of the ids reaches argv.
    func testAnInstanceWithNoUsableIDSkipsTheWalk() async throws {
        for instances in [#"[{"id":"1"},{"id":"1 --help"}]"#, #"[{"id":"1"},{"name":"x"}]"#] {
            let (log, _) = try await collect(
                instances: instances, devices: ["1": (try fixture("ade-devices-list.json"), 0)])
            XCTAssertEqual(calls, [], instances)
            XCTAssertNil(try saved(), instances)
            XCTAssertNil(try store.lastRun(report: kind), instances)
            XCTAssertNil(try store.failures(report: kind), instances)
            XCTAssertTrue(log.contains { $0.hasPrefix("[skip] \(kind):") && $0.contains("ID") },
                          "\(log)")
        }
    }

    func testAStopBetweenInstancesSavesAndRecordsNothing() async throws {
        let (log, _) = try await collect(
            instances: twoInstances,
            devices: ["1": (try fixture("ade-devices-list.json"), 0),
                      "2": (try fixture("ade-devices-empty.json"), 0)],
            stopAfterFirstCall: true)
        XCTAssertEqual(calls, ["1"], "no instance is started once the run is asked to stop")
        XCTAssertNil(try saved())
        XCTAssertNil(try store.lastRun(report: kind))
        XCTAssertNil(try store.failures(report: kind))
        XCTAssertTrue(log.contains { $0.hasPrefix(ReportEngine.stoppedEarlyMarker) }, "\(log)")
    }

    func testNoInstancesLandsAnEmptyList() async throws {
        try await collect(instances: "[]", devices: [:])
        XCTAssertEqual(calls, [])
        let snapshot = try XCTUnwrap(try saved())
        XCTAssertEqual(snapshot.object["instances"] as? Int, 0)
        XCTAssertEqual((snapshot.object["rows"] as? [Any])?.count, 0)
    }

    func testATimeoutStopsTheWalkAtOnce() async throws {
        try await collect(
            instances: twoInstances,
            devices: ["1": ("", 99), "2": (try fixture("ade-devices-list.json"), 0)],
            kindTimeout: 1)
        XCTAssertNil(try saved())
        XCTAssertEqual(calls, ["1"], "no retry and no second instance after a timeout")
        XCTAssertEqual(try store.cause(for: kind)?.isTimeout, true)
    }

    // MARK: - The instances snapshot and one instance's answer

    func testOnlyTodaysReadableInstancesSnapshotIsWalked() throws {
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let dir = dataDir.appendingPathComponent(
            ReportEngine.enrollmentInstancesKind, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Date()
        XCTAssertNil(ReportEngine.adeInstanceIDs(dataDir: dataDir, day: now).ids, "missing")
        func write(_ text: String, daysAgo: Int) throws {
            let date = Calendar.current.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd'T'HHmmss"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            try text.write(
                to: dir.appendingPathComponent(
                    "\(ReportEngine.enrollmentInstancesKind)_\(formatter.string(from: date)).json"),
                atomically: true, encoding: .utf8)
        }
        try write(#"[{"id":"7"}]"#, daysAgo: 1)
        XCTAssertNil(ReportEngine.adeInstanceIDs(dataDir: dataDir, day: now).ids, "yesterday's")
        try write("not json", daysAgo: 0)
        XCTAssertNil(ReportEngine.adeInstanceIDs(dataDir: dataDir, day: now).ids, "unreadable")
    }

    func testOneAnswerReadsTheEnvelopeABareListAndNull() throws {
        XCTAssertEqual(ReportEngine.adeRows(Data(
            try fixture("ade-devices-list.json").utf8))?.count, 2)
        XCTAssertEqual(ReportEngine.adeRows(Data(#"[{"serialNumber":"A"}]"#.utf8))?.count, 1)
        XCTAssertEqual(ReportEngine.adeRows(Data("null".utf8))?.count, 0)
        XCTAssertNil(ReportEngine.adeRows(Data(#"{"other":1}"#.utf8)))
    }

    func testNumericIDsAreOneToTwentyDigits() {
        XCTAssertTrue(ReportEngine.isNumericID("1"))
        XCTAssertTrue(ReportEngine.isNumericID(String(repeating: "9", count: 20)))
        XCTAssertFalse(ReportEngine.isNumericID(String(repeating: "9", count: 21)))
        for bad in ["", "-1", "1a", " 1", "١"] { XCTAssertFalse(ReportEngine.isNumericID(bad), bad) }
    }
}

private final class ADECollectLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var append: @Sendable (CLIBridge.LogLine) -> Void {
        { line in self.lock.withLock { self.lines.append(line.text) } }
    }

    var texts: [String] { lock.withLock { lines } }
}
