import XCTest
@testable import JamfReports

/// The one pin between the change log and Fleet Drift (design Decision 3): on one fixture pair,
/// the Macs whose OS changed are the same set on the devices both identity rules match. The two
/// differ on purpose elsewhere (UDID against Jamf ID and serial, the log's reversal rule).
final class ChangeLogDriftParityTests: XCTestCase {

    private var dataDir: URL!

    override func setUpWithError() throws {
        dataDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-changelog-parity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        dataDir = dataDir.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dataDir)
    }

    private func place(_ data: Data, kind: String, stamp: String) throws -> URL {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(kind)_\(stamp).json")
        try data.write(to: file)
        return file
    }

    /// The captured `computers-v4` rows with each row's OS version set from `versions`.
    private func computers(_ versions: [String], stamp: String) throws -> URL {
        let source = TestFixtures.dir("jamf-cli-data")
            .appendingPathComponent("computers-v4/computers-v4.json")
        guard var rows = try JSONSerialization.jsonObject(
            with: Data(contentsOf: source)) as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for (index, version) in versions.enumerated() {
            rows[index]["operatingSystem"] = ["version": version]
        }
        return try place(JSONSerialization.data(withJSONObject: rows), kind: "computers",
                         stamp: stamp)
    }

    private func day(_ file: URL, stamp: String) throws -> DayFacts {
        let compliance = try place(Data("[]".utf8), kind: "device-compliance", stamp: stamp)
        let date = try XCTUnwrap(CloudStorage.trustedSnapshotTimestamp(of: file))
        let result = ChangeLogFacts.dayFacts(
            .jamfProComputer, files: DayFiles(file: file, complianceFile: compliance),
            dataDir: dataDir,
            inputs: DayInputs(day: ChangeLogLine.dayString(date), dataDir: dataDir),
            policy: .default, snapshotDate: date)
        guard case .success(let facts) = result else {
            XCTFail("the fixture day should read: \(result)")
            throw CocoaError(.fileReadUnknown)
        }
        return facts
    }

    func testOSChangedSetEqualsFleetDriftOnSharedDevices() throws {
        let priorFile = try computers(["26.1", "26.1", "26.1"], stamp: "20261210T060000")
        let currentFile = try computers(["26.2", "26.1", "26.3.0"], stamp: "20261211T060000")
        let prior = try day(priorFile, stamp: "20261210T060000")
        let current = try day(currentFile, stamp: "20261211T060000")

        let lines = ChangeLogCompare.compare(prior: prior, current: current, keep: nil, rule: nil)
        let logged = Set(lines.compactMap { line -> String? in
            guard case .change(let change) = line, change.f == .os else { return nil }
            return current.serverIDs[change.k]
        })

        func snapshot(_ url: URL) throws -> ComputerSnapshot {
            try XCTUnwrap(ComputerDates.decodeComputerSnapshot(Data(contentsOf: url)))
        }
        let drift = SnapshotFleetDrift(
            current: try snapshot(currentFile), currentAt: current.snapshotDate,
            prior: try snapshot(priorFile), priorAt: prior.snapshotDate,
            rule: StaleRule(days: 30), policy: .default)
        let drifted = Set(drift.osChanged.compactMap(\.current.jamfID))

        XCTAssertEqual(drifted, ["21", "23"], "the fixture has two OS changes")
        XCTAssertEqual(logged, drifted)
    }
}
