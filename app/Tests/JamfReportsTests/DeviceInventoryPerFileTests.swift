import XCTest
@testable import JamfReports

/// The Mac loader has one body for the newest files and for a day's rows (change log step 2):
/// `records(computerRows:complianceRows:…)` is what `load` runs, so the two cannot drift.
final class DeviceInventoryPerFileTests: XCTestCase {

    private var root: URL!
    private let profile = "perfile"

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-perfile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private var dataDir: URL {
        root.appendingPathComponent(profile, isDirectory: true)
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
    }

    /// The captured Mac and compliance files, copied under stamped names where `load` looks.
    private func installCapturedFiles() throws {
        let fixtures = TestFixtures.dir("jamf-cli-data")
        for (kind, name, stamped) in [
            ("computers", "computers-v4/computers-v4.json", "computers_20260901T090000.json"),
            ("device-compliance", "device-compliance/device-compliance.json",
             "device-compliance_20260901T090000.json"),
        ] {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try TestFixtures.copyFile(
                fixtures.appendingPathComponent(name), to: folder.appendingPathComponent(stamped))
        }
    }

    /// The Devices list and Stale devices judge a Mac at this date: the file the load read,
    /// not one listed again after it.
    func testTheReadDateIsOfTheFileTheLoadRead() throws {
        try installCapturedFiles()
        let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
        let folder = dataDir.appendingPathComponent("computers", isDirectory: true)
        let read = folder.appendingPathComponent("computers_20260901T090000.json")
        try TestFixtures.copyFile(
            read, to: folder.appendingPathComponent("computers_20260905T090000.json"))
        XCTAssertEqual(inventory.fileDates["computers"], CloudStorage.snapshotTimestamp(of: read))
    }

    func testMacsFromTheComplianceListAreNotDatedByAnEmptyComputersFile() throws {
        var files: [String: URL] = [:]
        for (kind, stamp, json) in [
            ("computers", "20260905T090000", "[]"),
            ("device-compliance", "20260901T090000",
             #"[{"name":"Mac-1","serial":"C02A","days_since_contact":1}]"#),
        ] {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            files[kind] = folder.appendingPathComponent("\(kind)_\(stamp).json")
            try Data(json.utf8).write(to: XCTUnwrap(files[kind]))
        }
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.count, 1)
        XCTAssertNil(snapshot.fileDates["computers"])
        XCTAssertEqual(
            snapshot.generatedDate,
            CloudStorage.snapshotTimestamp(of: try XCTUnwrap(files["device-compliance"])))
        XCTAssertEqual(
            snapshot.fileDates["device-compliance"],
            CloudStorage.snapshotTimestamp(of: try XCTUnwrap(files["device-compliance"])))
    }

    /// Patch failures name the only Mac: an empty list beside them supplies none and dates none.
    func testAnEmptyComputersListDoesNotDateThePatchFailureMacs() throws {
        try assertPatchFailuresDateTheMac(besideEmpty: ["computers"])
    }

    func testAnEmptyComplianceListDoesNotDateThePatchFailureMacs() throws {
        try assertPatchFailuresDateTheMac(besideEmpty: ["device-compliance"])
    }

    func testTwoEmptyListsDoNotDateThePatchFailureMacs() throws {
        try assertPatchFailuresDateTheMac(besideEmpty: ["computers", "device-compliance"])
    }

    private func assertPatchFailuresDateTheMac(besideEmpty kinds: [String]) throws {
        var files = kinds.map { (kind: $0, stamp: "20260901T090000", json: "[]") }
        files.append(
            (kind: "patch-device-failures", stamp: "20260905T090000",
             json: #"[{"device":"Mac-1","serial":"C02A","policy":"App"}]"#))
        var patch: URL?
        for file in files {
            let folder = dataDir.appendingPathComponent(file.kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent("\(file.kind)_\(file.stamp).json")
            try Data(file.json.utf8).write(to: url)
            patch = url
        }
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.count, 1)
        XCTAssertEqual(
            snapshot.generatedDate,
            CloudStorage.snapshotTimestamp(of: try XCTUnwrap(patch)))
    }

    /// Every state of the computers and compliance lists, with either newer. The guard for the
    /// merged Mac list: the date the screens judge by is of the file that supplied the Macs.
    func testMacsAreDatedByTheFileThatSuppliedThem() throws {
        let states = ["rows", "empty", "unreadable", "absent"]
        let computers = [
            "rows": #"[{"general":{"id":"1","name":"Mac-1"}}]"#, "empty": "[]", "unreadable": "{",
        ]
        let compliance = [
            "rows": #"[{"name":"Mac-1","serial":"C02A","days_since_contact":1}]"#,
            "empty": "[]", "unreadable": "{",
        ]
        for computersState in states {
            for complianceState in states {
                for computersNewer in [true, false] {
                    try? FileManager.default.removeItem(at: dataDir)
                    let put = { (kind: String, json: String?, stamp: String) throws -> Date? in
                        guard let json else { return nil }
                        let folder = self.dataDir.appendingPathComponent(kind, isDirectory: true)
                        try FileManager.default.createDirectory(
                            at: folder, withIntermediateDirectories: true)
                        let file = folder.appendingPathComponent("\(kind)_\(stamp).json")
                        try Data(json.utf8).write(to: file)
                        return CloudStorage.snapshotTimestamp(of: file)
                    }
                    let computersDate = try put(
                        "computers", computers[computersState],
                        computersNewer ? "20260905T090000" : "20260801T090000")
                    let complianceDate = try put(
                        "device-compliance", compliance[complianceState], "20260901T090000")
                    // Newer than both lists, and supplies no Mac.
                    _ = try put(
                        "patch-status", #"[{"title":"App","latest":"1","total":1}]"#,
                        "20260920T090000")
                    let date: Date? =
                        computersState == "rows" ? computersDate
                        : complianceState == "rows" ? complianceDate
                        : computersState == "empty" ? computersDate
                        : complianceState == "empty" ? complianceDate : nil
                    let loaded = DeviceInventoryService.load(profile: profile, demoMode: false)
                    let dates = loaded.fileDates
                    let fix = "computers \(computersState), compliance \(complianceState), "
                        + "computers newer \(computersNewer): take the date from the read that "
                        + "supplied the rows (DeviceInventoryService.load); do not pick the file "
                        + "again"
                    XCTAssertEqual(dates["computers"] ?? dates["device-compliance"], date, fix)
                    XCTAssertEqual(loaded.generatedDate, date, fix)
                }
            }
        }
    }

    /// Pinned on the code before `records` existed: the refactor moves the merge, not its result.
    func testNewestLoadIsUnchangedOnExistingFixtures() throws {
        try installCapturedFiles()
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertEqual(snapshot.devices.count, 104)
        XCTAssertEqual(snapshot.warnings, [])
        XCTAssertEqual(snapshot.unreadable, [:])
        XCTAssertEqual(snapshot.sourceFiles.map { URL(fileURLWithPath: $0).lastPathComponent },
                       ["computers_20260901T090000.json", "device-compliance_20260901T090000.json"])
        let labs = snapshot.devices.filter { $0.name.hasPrefix("Lab-Mac-") }
            .sorted { $0.name < $1.name }
        XCTAssertEqual(labs.map(\.id),
                       ["serial:fxtr0021aa", "serial:fxtr0022aa", "serial:fxtr0023aa"])
        XCTAssertEqual(labs.map(\.serial), ["FXTR0021AA", "FXTR0022AA", "FXTR0023AA"])
        XCTAssertEqual(Set(labs.map(\.source)), ["computers_20260901T090000.json"])
        XCTAssertEqual(labs.map(\.lastContact),
                       ["2022-04-11T09:15:42.318Z", "2024-03-18T13:02:51.447Z", ""])
        XCTAssertTrue(labs.allSatisfy(\.stale))
        XCTAssertEqual(snapshot.devices.first?.id, "name:backancient")
    }

    private func rows(_ url: URL) throws -> [[String: Any]] {
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    func testRowsEntryPointEqualsNewestFileLoad() throws {
        try installCapturedFiles()
        let computers = dataDir.appendingPathComponent(
            "computers/computers_20260901T090000.json")
        let compliance = dataDir.appendingPathComponent(
            "device-compliance/device-compliance_20260901T090000.json")
        let snapshot = DeviceInventoryService.load(profile: profile, demoMode: false)
        XCTAssertFalse(snapshot.devices.isEmpty)

        let merger = DeviceInventoryService.records(
            computerRows: try rows(computers), complianceRows: try rows(compliance),
            snapshotDate: Date(), complianceDate: FileManager.snapshotDate(of: compliance),
            staleThresholdDays: snapshot.staleDays,
            computersSource: computers.lastPathComponent,
            complianceSource: compliance.lastPathComponent)
        // `load` sorts by risk and restates stale under the config's rule: the same two steps.
        let rule = StaleRule(days: snapshot.staleDays, basis: snapshot.staleBasis)
        let fromRows = merger.records.map {
            DeviceInventoryService.restatingStale($0, rule: rule)
        }
        XCTAssertEqual(Set(fromRows.map(\.id)).count, fromRows.count)
        // A count worked out from a date is as of its call's own `now`, which differs between
        // the two; the file's counts are as of the file's day, which must agree.
        let fileDay = FileManager.snapshotDate(of: compliance)
        func withoutNowStamp(_ record: DeviceInventoryRecord) -> DeviceInventoryRecord {
            var record = record
            if let asOf = record.checkInDaysAsOf, asOf != fileDay {
                XCTAssertLessThan(abs(asOf.timeIntervalSinceNow), 300, record.id)
                record.checkInDaysAsOf = nil
            }
            return record
        }
        XCTAssertEqual(
            Dictionary(uniqueKeysWithValues: fromRows.map { ($0.id, withoutNowStamp($0)) }),
            Dictionary(uniqueKeysWithValues: snapshot.devices.map { ($0.id, withoutNowStamp($0)) }))
        XCTAssertEqual(DeviceInventoryService.leftOutWarnings(merger.leftOutRows),
                       snapshot.warnings)
    }

    /// Two rows no identifier can tell apart are left out and counted under the file's name,
    /// the same warning the newest-file load gives.
    func testRowsEntryPointCountsLeftOutRowsUnderTheSourceName() {
        let row: [String: Any] = ["name": "Twin", "serial": "S1"]
        let twin: [String: Any] = ["name": "Twin", "serial": "S2"]
        let sameName: [String: Any] = ["name": "Twin"]
        let merger = DeviceInventoryService.records(
            computerRows: [], complianceRows: [row, twin, sameName], snapshotDate: Date(),
            complianceSource: "device-compliance_x.json")
        XCTAssertEqual(merger.records.count, 2)
        XCTAssertEqual(merger.leftOutRows, ["device-compliance_x.json": 1])
    }
}
