import Foundation
import os
import XCTest
@testable import JamfReports

/// `ReportEngine.reduceAccountNames`: the one-time removal of account names and purchasing
/// details from snapshots saved before 2.12 (case matrix A1-A4, A18-A25).
final class AccountNameReduceTests: XCTestCase {

    private var root: URL!
    private var workspace: URL!
    private var dataDir: URL!
    private let profile = "reduceprof"
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) {
            lock.lock(); defer { lock.unlock() }
            stored.append(line.text)
        }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private static let names = #"""
        [{"id":"1","general":{"name":"Mac-A","lastLoggedInUsernameMdm":"placeholder-user"},
          "userAndLocation":{"username":"placeholder-user","realname":"Placeholder Name"},
          "purchasing":{"poDate":"2022-06-01","vendor":"Example Vendor"}}]
        """#
    private static let mobileNames = #"""
        [{"id":"7","general":{"udid":"U-1","lastLoggedInUsernameSelfService":"placeholder"},
          "userAndLocation":{"username":"placeholder","realName":"Placeholder Name"}}]
        """#

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reduce-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        try config("jamf_cli:\n  profile: \"\(profile)\"\n")
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        for dir in ["computers", "devices"] {
            chmod(dataDir.appendingPathComponent(dir).path, 0o700)
        }
        try? FileManager.default.removeItem(at: root)
    }

    private func config(_ text: String) throws {
        try text.write(to: workspace.appendingPathComponent("config.yaml"),
                       atomically: true, encoding: .utf8)
    }

    @discardableResult
    private func snapshot(
        _ kind: String, _ stamp: String, _ text: String, under base: URL? = nil
    ) throws -> URL {
        let folder = (base ?? dataDir).appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(kind)_\(stamp).json")
        try Data(text.utf8).write(to: file)
        return file
    }

    private func reduce(
        mode: ReportEngine.AccountNameReduceMode = .automatic,
        stopAfter: Int? = nil, holds: Bool = true, lines: Lines = Lines(), pinned: Bool = false,
        walk: SnapshotRewriteWalk.Dependencies = .live
    ) throws -> ReportEngine.AccountNameReduceRecord? {
        var asked = 0
        return ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: mode, now: now,
            shouldStop: {
                defer { asked += 1 }
                return stopAfter.map { asked >= $0 } ?? false
            },
            stillHolds: { holds },
            gateProbes: .init(home: root, hasPin: { _ in pinned }),
            walkDependencies: walk, onLine: lines.add)
    }

    private func text(_ url: URL) throws -> String {
        String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    private func mtime(_ url: URL) throws -> Date? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    private var stateFiles: [String] {
        (try? FileManager.default.contentsOfDirectory(
            atPath: dataDir.appendingPathComponent("state").path)) ?? []
    }

    // MARK: - A1

    func testA1AbsentOrFalseReducesEverySnapshotAndCompletes() throws {
        for keep in ["", "  keep_account_names: false\n", "  keep_account_names: \"false\"\n"] {
            try config("jamf_cli:\n  profile: \"\(profile)\"\n" + keep)
            let computers = try snapshot("computers", "2026-01-01T000000", Self.names)
            let mobile = try snapshot(MobileFleetService.deviceKind, "2026-01-02T000000",
                                      Self.mobileNames)
            let record = try XCTUnwrap(try reduce(), keep)
            XCTAssertTrue(record.complete, keep)
            XCTAssertEqual(record.reduced, 2, keep)
            for (file, gone) in [(computers, "lastLoggedInUsernameMdm"), (computers, "realname"),
                                 (computers, "Example Vendor"), (mobile, "Placeholder Name")] {
                XCTAssertFalse(try text(file).contains(gone), "\(keep) \(gone)")
            }
            XCTAssertTrue(try text(computers).contains("2022-06-01"), "poDate stays")
            XCTAssertTrue(try text(computers).contains("\"username\""), "username stays")
            XCTAssertEqual(ReportEngine.accountNameReduceRecord(dataDir: dataDir)?.complete, true)
            try FileManager.default.removeItem(at: dataDir)
            try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        }
    }

    /// Counts outside the accepted range read as the nearest one in it.
    func testARecordWithCountsOutOfRangeReads() throws {
        let state = dataDir.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let json = """
            {"version":1,"startedAt":"2026-01-01T00:00:00Z","completedAt":"2026-01-01T00:00:00Z",
             "complete":false,"checked":0,"reduced":0,"left":0,
             "skipped":{"permanent":0,"unreadable":\(Int.max),"writeFailed":\(Int.max),
                        "placeholder":1,"folderFailed":1}}
            """
        try Data(json.utf8).write(
            to: state.appendingPathComponent(ReportEngine.accountNamesResultFile))
        let record = try XCTUnwrap(ReportEngine.accountNameReduceRecord(dataDir: dataDir))
        XCTAssertEqual(record.retries, .max)
        XCTAssertTrue(record.saysWhatIsLeft)
        var negative = record
        negative.skipped = .init()
        negative.skipped.unreadable = -5
        negative.skipped.placeholder = 1
        XCTAssertEqual(negative.retries, 1)
    }

    // MARK: - Files older releases saved

    /// Every older folder name a reader takes a kind from, with a row of that kind.
    private static let olderFolders: [(folder: String, row: String, stays: String)] = [
        ("computers-list", names, "2022-06-01"), ("computers_list", names, "2022-06-01"),
        ("mobile_devices_list", mobileNames, "U-1"),
        ("mobile_device_inventory_details", mobileNames, "U-1"),
        ("profile_status", #"[{"device_failures":[{"name":"Mac-A","username":"P Name"}]}]"#,
         "Mac-A"),
        ("app_status", #"[{"device_pending":[{"name":"Mac-A","username":"P Name"}]}]"#, "Mac-A"),
        ("device-enrollments", enrollment, #""tokenExpirationDate":"2027-01-01""#),
        ("classic-device-enrollments", enrollment, #""tokenExpirationDate":"2027-01-01""#),
    ]
    private static let enrollment = #"""
        [{"id":"1","name":"ADE","serverName":"Server","tokenExpirationDate":"2027-01-01",
          "adminId":"P Name","orgEmail":"P Name","orgPhone":"P Name"}]
        """#

    func testEveryOlderFolderNameIsReducedInTheDataFolderAndTheArchive() throws {
        for (folder, row, stays) in Self.olderFolders {
            let archive = workspace.appendingPathComponent("_archive/jamf-cli-data")
            let files = try [
                snapshot(folder, "2026-01-01T000000", row),
                snapshot(folder, "2025-01-01T000000", row, under: archive),
            ]
            let record = try XCTUnwrap(try reduce(), folder)
            XCTAssertTrue(record.complete, folder)
            XCTAssertEqual(record.reduced, 2, folder)
            for file in files {
                let left = try text(file)
                for gone in ["Placeholder Name", "P Name", "Example Vendor"] {
                    XCTAssertFalse(left.contains(gone), "\(folder): \(gone)")
                }
                XCTAssertTrue(left.contains(stays), "\(folder): \(stays)")
            }
        }
    }

    /// A pass of an earlier version is done again, over the files on its checked list too. The
    /// literal 1 is a pre-release build's.
    func testACompletePassOfAnEarlierVersionIsDoneAgain() throws {
        let file = try snapshot(
            MobileFleetService.deviceKind, "2026-01-01T000000",
            #"[{"id":"7","name":"iPad","phoneNumber":"555-0100"}]"#)
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: fixed], ofItemAtPath: file.path)
        let state = dataDir.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let size = try Data(contentsOf: file).count
        let key = "\(MobileFleetService.deviceKind)/\(file.lastPathComponent)"
        try Data((#"{"version":1,"files":{"\#(key)":{"size":\#(size),"#
            + #""mtime":"2023-11-14T22:13:20Z"}}}"#).utf8).write(
            to: state.appendingPathComponent(ReportEngine.accountNamesCheckedFile))
        try Data((#"{"version":1,"startedAt":"2026-01-01T00:00:00Z","complete":true,"#
            + #""completedAt":"2026-01-01T00:00:00Z","checked":1,"reduced":1,"left":0,"#
            + #""skipped":{"permanent":0,"unreadable":0,"writeFailed":0,"placeholder":0,"#
            + #""folderFailed":0}}"#).utf8).write(
            to: state.appendingPathComponent(ReportEngine.accountNamesResultFile))
        XCTAssertEqual(ReportEngine.accountNameReduceRecord(dataDir: dataDir)?.complete, false)

        XCTAssertEqual(try reduce()?.reduced, 1)
        XCTAssertFalse(try text(file).contains("phoneNumber"))
        let record = try XCTUnwrap(ReportEngine.accountNameReduceRecord(dataDir: dataDir))
        XCTAssertTrue(record.complete)
        XCTAssertEqual(record.version, ReportEngine.accountNameReducerVersion)
        XCTAssertGreaterThan(record.version, 1)
    }

    /// A plain file at an older name is counted as skipped and the pass finishes; one at a
    /// current name keeps it unfinished.
    func testAStrayPlainFileAtAnOlderNameLetsThePassFinish() throws {
        let stray = dataDir.appendingPathComponent("computers-list")
        try Data("x".utf8).write(to: stray)
        let done = try XCTUnwrap(try reduce())
        XCTAssertTrue(done.complete)
        XCTAssertEqual(done.skipped.permanent, 1)
        XCTAssertEqual(try text(stray), "x")

        try FileManager.default.moveItem(
            at: stray, to: dataDir.appendingPathComponent("computers"))
        XCTAssertEqual(try reduce()?.complete, false, "a current name")
    }

    func testALinkAtAnOlderNameKeepsThePassUnfinished() throws {
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: dataDir.appendingPathComponent("computers-list"), withDestinationURL: outside)
        XCTAssertEqual(try reduce()?.complete, false)
    }

    /// Newest first: a pass stopped after one file has reduced the newest.
    func testA1TheNewestFileIsReducedFirst() throws {
        let older = try snapshot("computers", "2026-01-01T000000", Self.names)
        let newer = try snapshot("computers", "2026-03-01T000000", Self.names)
        _ = try reduce(stopAfter: 1)
        XCTAssertFalse(try text(newer).contains("Placeholder Name"))
        XCTAssertTrue(try text(older).contains("Placeholder Name"))
    }

    // MARK: - A2-A4

    func testA2AKeptValueChangesNoByte() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        let older = try snapshot("computers-list", "2026-01-01T000000", Self.names)
        for keep in ["true", "\"true\"", "yes", "1", "[true]"] {
            try config("jamf_cli:\n  profile: \"\(profile)\"\n  keep_account_names: \(keep)\n")
            for mode in [ReportEngine.AccountNameReduceMode.automatic, .operator] {
                XCTAssertNil(try reduce(mode: mode), keep)
            }
            XCTAssertEqual(try text(file), Self.names, keep)
            XCTAssertEqual(try text(older), Self.names, keep)
            XCTAssertEqual(stateFiles, [], keep)
        }
    }

    func testA3ASkippedLineOrAParseNoteChangesNoByte() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        for yaml in ["jamf_cli:\n  profile: \"\(profile)\"\n keep_account_names: true\n",
                     "jamf_cli:\n  profile: \"\(profile)\"\nnotes: |\n  text\n"] {
            try config(yaml)
            XCTAssertNil(try reduce(), yaml)
            XCTAssertEqual(try text(file), Self.names, yaml)
        }
    }

    func testA4AConfigThatDoesNotDecodeOrIsMissingChangesNoByte() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        try config("jamf_cli: \"not a block\"\n")
        XCTAssertNil(try reduce(mode: .operator))
        try FileManager.default.removeItem(at: workspace.appendingPathComponent("config.yaml"))
        XCTAssertNil(try reduce(mode: .operator))
        XCTAssertEqual(try text(file), Self.names)
        XCTAssertEqual(stateFiles, [], "no checked list, no record")
    }

    // MARK: - Storage

    func testAutomaticRefusesASharedWorkspaceTheOperatorModeDoesNot() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        try config("jamf_cli:\n  profile: \"\(profile)\"\nshared_workspace:\n  enabled: true\n")
        XCTAssertNil(try reduce())
        XCTAssertEqual(try text(file), Self.names)
        XCTAssertNotNil(try reduce(mode: .operator))
        XCTAssertFalse(try text(file).contains("Placeholder Name"))
    }

    /// What the treat-as-shared consent and the Stop text say: a pin on this Mac turns the
    /// automatic pass off and leaves the operator's, and the automatic pass runs again once the
    /// pin is gone.
    func testAPinRefusesTheAutomaticPassNotTheOperatorsAndReleasingItRunsTheAutomaticOne() throws {
        let first = try snapshot("computers", "2026-01-01T000000", Self.names)
        XCTAssertNil(try reduce(pinned: true))
        XCTAssertEqual(try text(first), Self.names, "a pin refuses the automatic pass")
        XCTAssertNotNil(try reduce(mode: .operator, pinned: true))
        XCTAssertFalse(try text(first).contains("Placeholder Name"), "the operator's pass runs")
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                atPath: first.deletingLastPathComponent().path), [first.lastPathComponent],
            "the removal keeps no copy")

        let later = try snapshot("computers", "2026-02-01T000000", Self.names)
        XCTAssertNil(try reduce(pinned: true))
        XCTAssertEqual(try text(later), Self.names)
        XCTAssertNotNil(try reduce(), "without the pin the next collect's pass runs")
        XCTAssertFalse(try text(later).contains("Placeholder Name"))
    }

    // MARK: - A18-A25

    func testA18KeptFilesAreReducedOnceTheValueTurnsFalse() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        try config("jamf_cli:\n  profile: \"\(profile)\"\n  keep_account_names: true\n")
        XCTAssertNil(try reduce())
        try config("jamf_cli:\n  profile: \"\(profile)\"\n  keep_account_names: false\n")
        XCTAssertEqual(try reduce()?.reduced, 1)
        XCTAssertFalse(try text(file).contains("Placeholder Name"))
    }

    func testA19ABudgetStopResumesOnTheNextPassWithNoStoppedEarlyMarker() throws {
        let files = try (1...3).map {
            try snapshot("computers", "2026-01-0\($0)T000000", Self.names)
        }
        let lines = Lines()
        let first = try XCTUnwrap(try reduce(stopAfter: 2, lines: lines))
        XCTAssertFalse(first.complete)
        XCTAssertEqual(first.reduced, 2)
        XCTAssertEqual(first.left, 1)
        XCTAssertTrue(try text(files[0]).contains("Placeholder Name"), "the oldest is left")
        XCTAssertFalse(lines.all.contains { $0.contains(ReportEngine.stoppedEarlyMarker) })
        XCTAssertFalse(lines.all.contains { $0.hasPrefix("[partial]") })
        XCTAssertTrue(lines.all.contains { $0.contains("1 files left for the next collect") })
        let second = try XCTUnwrap(try reduce())
        XCTAssertTrue(second.complete)
        XCTAssertEqual(second.reduced, 1, "the finished files are on the checked list")
        XCTAssertEqual(second.checked, 3)
        XCTAssertFalse(try text(files[0]).contains("Placeholder Name"))
    }

    func testA20ACrashBetweenStampAndWriteIsRepairedWithTheSameBytes() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        let reduced = try XCTUnwrap(ReportEngine.accountNameReducer(forKind: "computers")?
            .reduce(Data(Self.names.utf8)))
        // The manifest already names the reduced bytes; the file still holds the original.
        try SnapshotManifest.record(snapshotFile: file, data: reduced)
        XCTAssertEqual(try reduce()?.reduced, 1)
        XCTAssertEqual(try Data(contentsOf: file), reduced)
        XCTAssertEqual(SnapshotManifest.entries(in: file.deletingLastPathComponent())[
            file.lastPathComponent]?.lowercased(), SnapshotManifest.sha256Hex(reduced))
    }

    func testA21AFailedWriteOrUnreadableFileKeepsThePassIncomplete() throws {
        let readOnly = try snapshot("computers", "2026-01-01T000000", Self.names)
        chmod(readOnly.deletingLastPathComponent().path, 0o500)
        var record = try XCTUnwrap(try reduce())
        XCTAssertFalse(record.complete)
        XCTAssertEqual(record.skipped.writeFailed, 1)
        chmod(readOnly.deletingLastPathComponent().path, 0o700)
        let unreadable = try snapshot("app-status", "2026-01-01T000000",
                                      #"[{"device_failures":[{"username":"x"}]}]"#)
        chmod(unreadable.path, 0)
        defer { chmod(unreadable.path, 0o600) }
        record = try XCTUnwrap(try reduce())
        XCTAssertFalse(record.complete)
        XCTAssertEqual(record.skipped.unreadable, 1)
        XCTAssertEqual(record.reduced, 1, "the write that failed is retried")
    }

    func testA22LinksHardLinksAndNonJSONAreCountedAndComplete() throws {
        let target = try snapshot("computers", "2026-01-01T000000", Self.names)
        let folder = target.deletingLastPathComponent()
        let outside = root.appendingPathComponent("outside.json")
        try Data(Self.names.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("computers_2026-01-02T000000.json"),
            withDestinationURL: outside)
        try FileManager.default.linkItem(
            at: outside, to: folder.appendingPathComponent("computers_2026-01-03T000000.json"))
        try Data("not json \"realname\"".utf8).write(
            to: folder.appendingPathComponent("computers_2026-01-04T000000.json"))
        let record = try XCTUnwrap(try reduce())
        XCTAssertTrue(record.complete)
        XCTAssertEqual(record.skipped.permanent, 3)
        XCTAssertEqual(try text(outside), Self.names, "never written through a link")
    }

    /// A file the pass cannot use stays off the checked list, so every pass reports it.
    func testA22bAnUnusableFileIsReportedByEveryPass() throws {
        let folder = try snapshot("computers", "2026-01-01T000000", Self.names)
            .deletingLastPathComponent()
        try Data("not json \"realname\"".utf8).write(
            to: folder.appendingPathComponent("computers_2026-01-04T000000.json"))
        for pass in 1...2 {
            let record = try XCTUnwrap(try reduce())
            XCTAssertTrue(record.complete, "pass \(pass)")
            XCTAssertEqual(record.skipped.permanent, 1, "pass \(pass)")
        }
    }

    func testA23AllowListResidueIsReduced() throws {
        let enrollment = try snapshot(ReportEngine.enrollmentInstancesKind, "2026-01-01T000000",
                                      #"[{"id":"1","name":"ADE","orgEmail":"org@example.com"}]"#)
        let computers = try snapshot("computers", "2026-01-01T000000",
                                     #"[{"id":"1","purchasing":{"poDate":"x","vendor":"V-1"}}]"#)
        XCTAssertEqual(try reduce()?.reduced, 2)
        XCTAssertFalse(try text(enrollment).contains("org@example.com"))
        XCTAssertFalse(try text(computers).contains("V-1"))
    }

    /// A file 2.12 wrote holds nothing to remove: same bytes and date, and a rerun of a reduced
    /// tree changes no byte.
    func testA24AReducedFileIsLeftAsItIs() throws {
        let saved = try XCTUnwrap(ReportEngine.reducingComputers(Data(Self.names.utf8)))
        let file = try snapshot("computers", "2026-01-01T000000",
                                String(decoding: saved, as: UTF8.self))
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        XCTAssertEqual(try reduce()?.reduced, 0)
        XCTAssertEqual(try Data(contentsOf: file), saved)
        XCTAssertEqual(try mtime(file), old)
    }

    func testARerunChangesNoByteAndARewriteKeepsTheDate() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        XCTAssertEqual(try reduce()?.reduced, 1)
        XCTAssertEqual(try mtime(file), old, "freshness reads snapshot dates")
        let once = try Data(contentsOf: file)
        try FileManager.default.removeItem(
            at: dataDir.appendingPathComponent("state/\(ReportEngine.accountNamesCheckedFile)"))
        XCTAssertEqual(try reduce()?.reduced, 0)
        XCTAssertEqual(try Data(contentsOf: file), once)
    }

    /// The hold is asked again right before the swap: a lock given up mid-file writes nothing.
    func testAHoldLostBeforeTheWriteWritesNothing() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        let asked = Counter()
        let record = ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
            shouldStop: { false }, stillHolds: { asked.next() < 3 },
            gateProbes: .init(home: root, hasPin: { _ in false }), onLine: { _ in })
        XCTAssertEqual(record?.skipped.writeFailed, 1)
        XCTAssertEqual(try text(file), Self.names)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> Int { lock.lock(); defer { count += 1; lock.unlock() }; return count }
    }

    /// An evicted cloud placeholder is not read (that would download it): counted, and the
    /// pass stays incomplete so the next one tries it again.
    func testAnEvictedPlaceholderIsNotReadAndKeepsThePassIncomplete() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        var deps = SnapshotRewriteWalk.Dependencies.live
        deps.isPlaceholder = { _ in true }
        let record = ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
            shouldStop: { false }, stillHolds: { true },
            gateProbes: .init(home: root, hasPin: { _ in false }), walkDependencies: deps,
            onLine: { _ in })
        XCTAssertEqual(record?.skipped.placeholder, 1)
        XCTAssertEqual(record?.complete, false)
        XCTAssertEqual(try text(file), Self.names)
    }

    /// A snapshot this run's collect saved is already reduced: it goes on the checked list and
    /// is not read again.
    func testAFileTheCollectJustSavedIsNotReadAgain() throws {
        let fresh = try snapshot("computers", "2026-01-01T000000", Self.names)
        let record = ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
            shouldStop: { false }, stillHolds: { true },
            gateProbes: .init(home: root, hasPin: { _ in false }), savedThisRun: [fresh],
            onLine: { _ in })
        XCTAssertEqual(record?.reduced, 0)
        XCTAssertEqual(record?.checked, 1)
        XCTAssertEqual(try text(fresh), Self.names, "not read")
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dataDir
            .appendingPathComponent("state/\(ReportEngine.accountNamesCheckedFile)")))
            as? [String: Any])
        XCTAssertEqual((list["files"] as? [String: Any])?.keys.first,
                       "computers/\(fresh.lastPathComponent)")
        XCTAssertEqual(list["version"] as? Int, ReportEngine.accountNameReducerVersion)
    }

    /// Another workspace whose data folder resolves to this one and that keeps names: nothing
    /// is changed, in either mode.
    func testADataFolderAnotherWorkspaceKeepsNamesInIsLeftAlone() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        let keeper = workspace.deletingLastPathComponent().appendingPathComponent("keeper")
        try FileManager.default.createDirectory(at: keeper, withIntermediateDirectories: true)
        let shared = dataDir.resolvingSymlinksInPath().standardizedFileURL
        let elsewhere = root.appendingPathComponent("elsewhere")
        for (keep, folder, refused) in [("true", shared, true), ("yes", shared, true),
                                         ("false", shared, false), ("true", elsewhere, false)] {
            try "jamf_cli:\n  keep_account_names: \(keep)\n".write(
                to: keeper.appendingPathComponent("config.yaml"), atomically: true,
                encoding: .utf8)
            for mode in [ReportEngine.AccountNameReduceMode.automatic, .operator] {
                let record = ReportEngine.reduceAccountNames(
                    workspace: try WorkspaceID(validating: profile), mode: mode, now: now,
                    shouldStop: { true }, stillHolds: { true },
                    gateProbes: .init(home: root, hasPin: { _ in false }),
                    dataDirOfWorkspace: { $0.lastPathComponent == "keeper" ? folder
                        : try? WorkspacePaths.dataDir(workspace: $0) },
                    onLine: { _ in })
                XCTAssertEqual(record == nil, refused, "\(keep) \(folder.lastPathComponent)")
            }
        }
        XCTAssertEqual(try text(file), Self.names)
    }

    /// A peer folder whose config.yaml is there but unreadable (a link that leads nowhere), or
    /// that gives no data folder, may keep names: the pass is refused, not skipped past it.
    func testAPeerConfigThatCannotBeReadOrPlacedKeepsNames() throws {
        let keeper = workspace.deletingLastPathComponent().appendingPathComponent("keeper")
        try FileManager.default.createDirectory(at: keeper, withIntermediateDirectories: true)
        let shared = dataDir.resolvingSymlinksInPath().standardizedFileURL
        let config = keeper.appendingPathComponent("config.yaml")
        func refused(placed: URL?) throws -> Bool {
            ReportEngine.reduceAccountNames(
                workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
                shouldStop: { true }, stillHolds: { true },
                gateProbes: .init(home: root, hasPin: { _ in false }),
                dataDirOfWorkspace: { $0.lastPathComponent == "keeper" ? placed
                    : try? WorkspacePaths.dataDir(workspace: $0) },
                onLine: { _ in }) == nil
        }
        try FileManager.default.createSymbolicLink(
            atPath: config.path, withDestinationPath: root.appendingPathComponent("gone").path)
        XCTAssertTrue(try refused(placed: shared), "a dangling link")
        // A shared or pinned workspace gives its default folder while its file does not read.
        XCTAssertTrue(try refused(placed: root.appendingPathComponent("elsewhere")),
                      "a dangling link, with the data folder elsewhere")
        try FileManager.default.removeItem(at: config)
        try "jamf_cli:\n  keep_account_names: false\n".write(
            to: config, atomically: true, encoding: .utf8)
        XCTAssertFalse(try refused(placed: shared), "a readable config that keeps nothing")
        XCTAssertTrue(try refused(placed: nil), "a config that names no data folder")
    }

    /// A veto nobody chose says so in one `[warn]` line naming the workspace, with no path; a
    /// peer that keeps names on purpose has no line (Config Doctor's row names it).
    func testAVetoNobodyChoseIsWarnedOfByWorkspaceNameAndAChoiceIsNot() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        let keeper = workspace.deletingLastPathComponent().appendingPathComponent("keeper")
        try FileManager.default.createDirectory(at: keeper, withIntermediateDirectories: true)
        let shared = dataDir.resolvingSymlinksInPath().standardizedFileURL
        let config = keeper.appendingPathComponent("config.yaml")
        func run(
            mode: ReportEngine.AccountNameReduceMode = .automatic, pinned: Bool = false
        ) throws -> [String] {
            let lines = Lines()
            XCTAssertNil(ReportEngine.reduceAccountNames(
                workspace: try WorkspaceID(validating: profile), mode: mode, now: now,
                shouldStop: { true }, stillHolds: { true },
                gateProbes: .init(home: root, hasPin: { _ in pinned }),
                dataDirOfWorkspace: { $0.lastPathComponent == "keeper" ? shared
                    : try? WorkspacePaths.dataDir(workspace: $0) },
                onLine: lines.add))
            return lines.all
        }
        try "jamf_cli:\n  keep_account_names: true\n".write(
            to: config, atomically: true, encoding: .utf8)
        XCTAssertEqual(try run(), [], "a peer that keeps names on purpose")

        try "jamf_cli:\n  keep_account_names: maybe\n".write(
            to: config, atomically: true, encoding: .utf8)
        let line = try XCTUnwrap(try run().first)
        XCTAssertTrue(line.hasPrefix("[warn] account names: not removed"), line)
        XCTAssertTrue(line.contains("workspace 'keeper'"), line)
        XCTAssertTrue(line.contains("keep_account_names is neither true nor false"), line)
        XCTAssertTrue(line.contains("the next collect"), line)
        XCTAssertFalse(line.contains(root.path), "no path: \(line)")
        XCTAssertEqual(try run(pinned: true), [],
                       "shared storage refuses the automatic pass whatever the peer holds")
        XCTAssertEqual(try run(mode: .operator, pinned: true).count, 1,
                       "the operator's pass is not gated on storage")

        try FileManager.default.removeItem(at: config)
        try FileManager.default.createSymbolicLink(
            atPath: config.path, withDestinationPath: root.appendingPathComponent("gone").path)
        let linked = try XCTUnwrap(try run(mode: .operator).first)
        XCTAssertTrue(linked.contains("workspace 'keeper'"), linked)
        XCTAssertTrue(linked.contains("cannot be read"), linked)
        XCTAssertTrue(linked.contains("the next Remove account names in Config Doctor"), linked)
        XCTAssertFalse(linked.contains(root.path), "no path: \(linked)")
        XCTAssertEqual(try text(file), Self.names, "the veto still holds")
        XCTAssertEqual(stateFiles, [])

        let silent = Lines()
        XCTAssertNil(ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
            shouldStop: { true }, stillHolds: { false },
            gateProbes: .init(home: root, hasPin: { _ in false }),
            dataDirOfWorkspace: { $0.lastPathComponent == "keeper" ? shared
                : try? WorkspacePaths.dataDir(workspace: $0) },
            onLine: silent.add))
        XCTAssertEqual(silent.all, [], "without the lock the pass says nothing")
    }

    /// The hold is lost while the folders are listed: no result record is written.
    func testAHoldLostWhileListingWritesNoResult() throws {
        try snapshot("computers", "2026-01-01T000000", Self.names)
        let asked = OSAllocatedUnfairLock(initialState: 0)
        ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .operator, now: now,
            shouldStop: { false },
            stillHolds: { asked.withLock { $0 += 1; return $0 == 1 } },
            gateProbes: .init(home: root, hasPin: { _ in false }), onLine: { _ in })
        XCTAssertEqual(stateFiles, [])
    }

    func testA25NothingIsWrittenWithoutTheLock() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        XCTAssertNil(try reduce(holds: false))
        XCTAssertEqual(try text(file), Self.names)
        XCTAssertEqual(stateFiles, [])
    }

    /// An automatic collect with nothing to check must not leave an unfinished record that a
    /// kill before the closing write would keep ("has not finished" in Doctor). The lock is
    /// lost after entry, so nothing reaches the disk; the looks show no early write is tried.
    func testAnEmptyPlanWritesNoEarlyUnfinishedRecordAndStampsThePassClock() throws {
        func run(stillHolds: @escaping @Sendable () -> Bool) throws
            -> ReportEngine.AccountNameReduceRecord? {
            ReportEngine.reduceAccountNames(
                workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
                shouldStop: { false }, stillHolds: stillHolds,
                gateProbes: .init(home: root, hasPin: { _ in false }), onLine: { _ in })
        }
        let emptyLooks = OSAllocatedUnfairLock(initialState: 0)
        let record = try run { emptyLooks.withLock { $0 += 1; return $0 <= 1 } }
        XCTAssertEqual(record?.completedAt, now)
        XCTAssertEqual(stateFiles, [], "nothing planned, nothing written")
        XCTAssertEqual(emptyLooks.withLock { $0 }, 2, "at entry and at the closing write")

        try snapshot("computers", "2026-01-01T000000", Self.names)
        // Held at entry and at the early write.
        let looks = OSAllocatedUnfairLock(initialState: 0)
        _ = try run { looks.withLock { $0 += 1; return $0 <= 2 } }
        XCTAssertEqual(stateFiles, [ReportEngine.accountNamesResultFile],
                       "a non-empty plan still writes the unfinished record first")
    }

    // MARK: - Merged folders

    private var workspaces: URL { workspace.deletingLastPathComponent() }

    private func mergedFolder(_ name: String) -> URL {
        workspaces.appendingPathComponent("_merged/\(name)", isDirectory: true)
    }

    private func write(_ text: String, _ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func keep(_ value: String?) -> String {
        "jamf_cli:\n  profile: \"old\"\n"
            + (value.map { "  keep_account_names: \($0)\n" } ?? "")
    }

    /// A merged folder whose own settings are `config`, with one archived file holding names.
    @discardableResult
    private func merged(_ name: String, config: String? = nil) throws -> URL {
        if let config {
            try write(config, mergedFolder(name).appendingPathComponent("workspace/config.yaml"))
        }
        return try snapshot("computers", "2025-01-01T000000", Self.names,
                            under: mergedFolder(name).appendingPathComponent("archive/snapshots"))
    }

    private func keysOnCheckedList() throws -> Set<String> {
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dataDir
            .appendingPathComponent("state/\(ReportEngine.accountNamesCheckedFile)")))
            as? [String: Any])
        return Set(try XCTUnwrap(list["files"] as? [String: Any]).keys)
    }

    func testAMergedFolderThereBeforeTheUpgradeIsReducedAndListed() throws {
        try write(#"{"version":\#(ReportEngine.accountNameReducerVersion),"complete":true,"#
            + #""startedAt":"2026-01-01T00:00:00Z","completedAt":"2026-01-01T00:00:00Z","#
            + #""checked":0,"reduced":0,"left":0,"skipped":{"permanent":0,"unreadable":0,"#
            + #""writeFailed":0,"placeholder":0,"folderFailed":0}}"#,
            dataDir.appendingPathComponent("state/\(ReportEngine.accountNamesResultFile)"))
        XCTAssertEqual(ReportEngine.accountNameReduceRecord(dataDir: dataDir)?.complete, true)
        let file = try merged("old-20260101-120000", config: keep(nil))
        XCTAssertEqual(try reduce()?.reduced, 1)
        XCTAssertFalse(try text(file).contains("Placeholder Name"))
        XCTAssertEqual(ReportEngine.accountNameReduceRecord(dataDir: dataDir)?.seen,
                       ["merged/old-20260101-120000#1"])
    }

    func testMergedFoldersWaitWhileAnotherMacIsWorking() throws {
        let file = try merged("old-20260101-120000", config: keep(nil))
        let stamp = ISO8601DateFormatter()
        try write(#"{"host":{"id":"other-mac","name":"Other"},"operation":"collect","#
            + #""startedAt":"\#(stamp.string(from: Date()))","#
            + #""expiresAt":"\#(stamp.string(from: Date().addingTimeInterval(3600)))","#
            + #""pid":1,"appVersion":"3.0"}"#,
            workspaces.appendingPathComponent("peer/automation/.workspace-claim.json"))
        let record = try XCTUnwrap(try reduce())
        XCTAssertEqual(record.waiting, 1)
        XCTAssertFalse(record.complete)
        XCTAssertEqual(try text(file), Self.names)
    }

    func testAMergedFolderFollowsItsOwnKeepSetting() throws {
        let kept = try [
            merged("on-20260101-120000", config: keep("true")),
            merged("word-20260101-120000", config: keep("maybe")),
            merged("bare-20260101-120000"),
            merged("renamed"),
        ]
        let linked = try merged("linked-20260101-120000")
        try write("jamf_cli:\n  profile: \"old\"\n", root.appendingPathComponent("real.yaml"))
        let link = mergedFolder("linked-20260101-120000")
            .appendingPathComponent("workspace/config.yaml")
        try FileManager.default.createDirectory(
            at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: root.appendingPathComponent("real.yaml"))
        let split = try merged("split-20260101-120000", config: keep("false"))
        try write(keep("true"), mergedFolder("split-20260101-120000")
            .appendingPathComponent("archive/config/config.yaml"))
        let off = try merged("off-20260101-120000", config: keep("false"))
        let record = try XCTUnwrap(try reduce())
        for file in kept + [linked, split] {
            XCTAssertEqual(try text(file), Self.names, file.path)
        }
        XCTAssertFalse(try text(off).contains("Placeholder Name"))
        XCTAssertEqual(record.reduced, 1)
        XCTAssertTrue(record.complete)
        XCTAssertEqual(Set(record.seen ?? []), [
            "kept/on-20260101-120000", "kept/word-20260101-120000", "kept/bare-20260101-120000",
            "kept/renamed", "kept/linked-20260101-120000", "kept/split-20260101-120000",
            "merged/off-20260101-120000#1",
        ])
    }

    func testAMergedFolderAWorkspaceReadsFollowsThatWorkspace() throws {
        let read = try merged("read-20260101-120000", config: keep("false"))
        let other = try merged("other-20260101-120000", config: keep("false"))
        let theirs = mergedFolder("read-20260101-120000")
            .appendingPathComponent("workspace/jamf-cli-data")
        try FileManager.default.createDirectory(at: theirs, withIntermediateDirectories: true)
        try write("jamf_cli:\n  keep_account_names: true\n",
                  workspaces.appendingPathComponent("reader/config.yaml"))
        let record = ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
            shouldStop: { false }, stillHolds: { true },
            gateProbes: .init(home: root, hasPin: { _ in false }),
            dataDirOfWorkspace: { $0.lastPathComponent == "reader" ? theirs
                : try? WorkspacePaths.dataDir(workspace: $0) },
            onLine: { _ in })
        XCTAssertEqual(try text(read), Self.names)
        XCTAssertFalse(try text(other).contains("Placeholder Name"))
        XCTAssertEqual(record?.complete, true)
    }

    func testSavedDeviceLookupsInAMergeArchiveAreReduced() throws {
        let name = "old-20260101-120000"
        try write(keep(nil), mergedFolder(name).appendingPathComponent("workspace/config.yaml"))
        let snapshots = mergedFolder(name).appendingPathComponent("archive/snapshots")
        let computer = snapshots.appendingPathComponent("devices/C02TEST-abc.json")
        try write(#"[{"section":"User & Location","resource":"Full Name","#
            + #""value":"Placeholder Name"}]"#, computer)
        let mobile = snapshots.appendingPathComponent("mobile-devices/U-1.json")
        try write(#"{"location":{"realName":"P N"}}"#, mobile)
        XCTAssertEqual(try reduce()?.reduced, 2)
        XCTAssertFalse(try text(computer).contains("Placeholder Name"))
        XCTAssertFalse(try text(mobile).contains("P N"))
        XCTAssertEqual(try keysOnCheckedList(), [
            "merged/\(name)/archive/snapshots/devices/C02TEST-abc.json",
            "merged/\(name)/archive/snapshots/mobile-devices/U-1.json",
        ])
    }

    func testAMergedWorkspacesTypedFoldersAreFound() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertEqual(SavedCopyFolders.placed(
            "~/Reports-Test/old/data", source: "old",
            root: home.appendingPathComponent("Reports-Test")), ["data"])
        // The workspaces folder is reached through a link; the folder is typed resolved.
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: workspaces)
        setenv("JRC_TEST_WORKSPACES_ROOT", link.path, 1)
        let typed = workspaces.resolvingSymlinksInPath().path + "/old/data2"
        let old = mergedFolder("old-20260101-120000")
        try write(keep(nil) + "  data_dir: \(typed)\nretention:\n  archive_dir: arch2\n",
                  old.appendingPathComponent("workspace/config.yaml"))
        let files = try [
            snapshot("computers", "2026-01-01T000000", Self.names,
                     under: old.appendingPathComponent("workspace/data2")),
            snapshot("computers", "2025-01-01T000000", Self.names,
                     under: old.appendingPathComponent("workspace/arch2/jamf-cli-data")),
        ]
        try write(keep(nil) + "  data_dir: /mnt/share/Jamf-Reports/away/data\n",
                  mergedFolder("away-20260101-120000")
                      .appendingPathComponent("workspace/config.yaml"))
        XCTAssertEqual(try reduce()?.reduced, 2)
        for file in files { XCTAssertFalse(try text(file).contains("Placeholder Name")) }
        let found = SavedCopyFolders.find(
            root: link, appSupport: root.appendingPathComponent("support"),
            dataDirOf: { try? WorkspacePaths.dataDir(workspace: $0) })
        let notPlaced = found.ready.map { ($0.name, $0.notPlaced) }
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: notPlaced),
                       ["old-20260101-120000": 0, "away-20260101-120000": 1])
    }

    func testMergedFolderPathsStayInTheWorkspacesFolder() throws {
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        let name = "old-20260101-120000"
        let rel = "archive/snapshots/computers"
        let kept = try snapshot("computers", "2025-01-01T000000", Self.names,
                                under: outside.appendingPathComponent("\(name)/archive/snapshots"))
        try write(keep(nil), outside.appendingPathComponent("\(name)/workspace/config.yaml"))
        let cases: [(link: String, target: URL)] = [
            ("_merged", outside),
            ("_merged/\(name)", outside.appendingPathComponent(name)),
            ("_merged/\(name)/\(rel)", outside.appendingPathComponent("\(name)/\(rel)")),
        ]
        for (path, target) in cases {
            try? FileManager.default.removeItem(at: workspaces.appendingPathComponent("_merged"))
            let link = workspaces.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            if path.hasSuffix(rel) {
                try write(keep(nil),
                          mergedFolder(name).appendingPathComponent("workspace/config.yaml"))
            }
            let record = try XCTUnwrap(try reduce(), path)
            XCTAssertEqual(try text(kept), Self.names, path)
            XCTAssertFalse(record.complete, path)
            XCTAssertEqual(
                path.hasSuffix(rel) ? record.skipped.folderFailed : record.waiting, 1, path)
            XCTAssertEqual(record.checked, 0, path)
        }
    }

    func testTheDefaultFoldersStayCoveredAfterASettingChange() throws {
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("_archive"), withIntermediateDirectories: true)
        XCTAssertEqual(try reduce()?.seen, [], "both are the configured folders")
        try config("jamf_cli:\n  profile: \"\(profile)\"\n  data_dir: data2\n"
            + "retention:\n  archive_dir: arch2\n")
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("data2"), withIntermediateDirectories: true)
        let data = try snapshot("computers", "2026-01-01T000000", Self.names)
        let archive = try snapshot(
            "computers", "2025-01-01T000000", Self.names,
            under: workspace.appendingPathComponent("_archive/jamf-cli-data"))
        let record = try XCTUnwrap(try reduce())
        for file in [data, archive] {
            XCTAssertFalse(try text(file).contains("Placeholder Name"), file.path)
        }
        XCTAssertEqual(Set(record.seen ?? []), ["default-data", "default-archive"])

        try Data(Self.names.utf8).write(to: data)
        try write("jamf_cli:\n  keep_account_names: true\n",
                  workspaces.appendingPathComponent("reader/config.yaml"))
        let theirs = dataDir
        XCTAssertNil(ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
            shouldStop: { false }, stillHolds: { true },
            gateProbes: .init(home: root, hasPin: { _ in false }),
            dataDirOfWorkspace: { $0.lastPathComponent == "reader" ? theirs
                : try? WorkspacePaths.dataDir(workspace: $0) },
            onLine: { _ in }))
        XCTAssertEqual(try text(data), Self.names)
    }

    func testAFileReplacedDuringThePassIsCheckedAgain() throws {
        let file = try merged("old-20260101-120000", config: keep(nil))
        var replaced = false
        let record = try XCTUnwrap(ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
            shouldStop: { false }, stillHolds: { true },
            gateProbes: .init(home: root, hasPin: { _ in false }),
            progress: { record in
                guard record.reduced == 1, !replaced else { return }
                replaced = true
                try? Data(Self.names.utf8).write(to: file, options: .atomic)
            },
            onLine: { _ in }))
        XCTAssertTrue(replaced)
        XCTAssertFalse(record.complete)
        XCTAssertEqual(try keysOnCheckedList(), [])
    }

    /// A merged folder's snapshots and the workspace's own, each with `bytes` in one file.
    private func inBothFolders(
        _ bytes: String, body: (URL) throws -> Void
    ) throws {
        let old = mergedFolder("old-20260101-120000")
        try write(keep(nil), old.appendingPathComponent("workspace/config.yaml"))
        let bases = [old.appendingPathComponent("archive/snapshots"), dataDir!]
        for (index, base) in bases.enumerated() {
            try body(try snapshot(
                "computers", "2026-01-0\(index + 1)T000000", bytes, under: base))
        }
    }

    /// What another writer leaves: `bytes` at the name, dated `date`.
    private static func put(_ bytes: String, at file: URL, dated date: Date) {
        try? Data(bytes.utf8).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    /// The size and date recorded are those read, so a file put at the name after a read that
    /// removes nothing is read again.
    func testAFileReplacedAfterACleanReadIsCheckedAgain() throws {
        try inBothFolders(#"[{"id":"1","general":{"name":"Mac-A"}}]"#) { file in
            let fired = OSAllocatedUnfairLock(initialState: false)
            var walk = SnapshotRewriteWalk.Dependencies.live
            walk.read = { url, limit, root in
                let data = try BoundedFile.read(
                    url, limit: limit, followSymlinks: false, inside: root)
                if url.lastPathComponent == file.lastPathComponent,
                   fired.withLock({ was in defer { was = true }; return !was }) {
                    try Data(Self.names.utf8).write(to: file, options: .atomic)
                }
                return data
            }
            XCTAssertEqual(try reduce(walk: walk)?.complete, false, file.path)
            XCTAssertEqual(try text(file), Self.names, "control: replaced after the read")
            XCTAssertEqual(try reduce()?.reduced, 1, file.path)
            XCTAssertFalse(try text(file).contains("Placeholder Name"), file.path)
        }
    }

    /// The size and date recorded are those written.
    func testAFileRestoredRightAfterARewriteIsCheckedAgain() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try inBothFolders(Self.names) { file in
            Self.put(Self.names, at: file, dated: date)
            let record = try SnapshotRewriteWalk.$afterInstall.withValue({ url in
                guard url.lastPathComponent == file.lastPathComponent else { return }
                Self.put(Self.names, at: file, dated: date)
            }, operation: { try XCTUnwrap(try reduce()) })
            XCTAssertFalse(record.complete, file.path)
            XCTAssertEqual(record.reduced, 0, file.path)
            XCTAssertFalse(
                try keysOnCheckedList().contains { $0.hasSuffix(file.lastPathComponent) })
            XCTAssertEqual(try reduce()?.reduced, 1, file.path)
            XCTAssertFalse(try text(file).contains("Placeholder Name"), file.path)
        }
    }

    func testAWriterThatRestoresTheOldBytesIsCountedByEveryPass() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        Self.put(Self.names, at: file, dated: date)
        try SnapshotRewriteWalk.$afterInstall.withValue({ _ in
            Self.put(Self.names, at: file, dated: date)
        }, operation: {
            for pass in 1...3 {
                let record = try XCTUnwrap(try reduce())
                XCTAssertEqual(record.reduced, 0, "pass \(pass)")
                XCTAssertEqual(record.skipped.writeFailed, 1, "pass \(pass)")
                XCTAssertFalse(record.complete, "pass \(pass)")
            }
        })
    }

    func testALinkedDefaultArchiveFolderLetsThePassFinish() throws {
        let away = root.appendingPathComponent("away", isDirectory: true)
        let outside = try snapshot("computers", "2024-01-01T000000", Self.names,
                                   under: away.appendingPathComponent("jamf-cli-data"))
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("_archive"), withDestinationURL: away)
        let old = mergedFolder("old-20260101-120000")
        try write(keep(nil), old.appendingPathComponent("workspace/config.yaml"))
        try FileManager.default.createSymbolicLink(
            at: old.appendingPathComponent("workspace/_archive"), withDestinationURL: away)
        let record = try XCTUnwrap(try reduce())
        XCTAssertTrue(record.complete)
        XCTAssertEqual(record.skipped.folderFailed, 0)
        XCTAssertEqual(try text(outside), Self.names)
        XCTAssertEqual(SavedCopyFolders.find(
            root: workspaces, appSupport: root,
            dataDirOf: { try? WorkspacePaths.dataDir(workspace: $0) }).ready.map(\.notPlaced), [1])
    }

    func testAnArchiveFolderAnotherWorkspaceKeepsNamesInIsUnchanged() throws {
        let theirs = workspace.appendingPathComponent("_archive/jamf-cli-data")
        let file = try snapshot("computers", "2025-01-01T000000", Self.names, under: theirs)
        try write("jamf_cli:\n  keep_account_names: true\n",
                  workspaces.appendingPathComponent("reader/config.yaml"))
        for setting in ["", "archive_dir: arch2\n", "retention:\n  archive_dir: arch2\n"] {
            try config("jamf_cli:\n  profile: \"\(profile)\"\n" + setting)
            XCTAssertNil(ReportEngine.reduceAccountNames(
                workspace: try WorkspaceID(validating: profile), mode: .automatic, now: now,
                shouldStop: { false }, stillHolds: { true },
                gateProbes: .init(home: root, hasPin: { _ in false }),
                dataDirOfWorkspace: { $0.lastPathComponent == "reader" ? theirs
                    : try? WorkspacePaths.dataDir(workspace: $0) },
                onLine: { _ in }), setting)
            XCTAssertEqual(try text(file), Self.names, setting)
        }
    }

    /// The workspace `old` is a link into a merged folder and calls its storage shared, so its
    /// own pass waits for a person.
    func testAnotherWorkspaceLeavesTheSnapshotsOfALinkedWorkspaceAlone() throws {
        let name = "old-20260101-120000"
        for linked in [false, true] {
            let folder = mergedFolder(name)
            try write(keep(nil) + "shared_workspace:\n  enabled: true\n",
                      folder.appendingPathComponent("workspace/config.yaml"))
            let inUse = try snapshot("computers", "2025-02-01T000000", Self.names,
                                     under: folder.appendingPathComponent("workspace/jamf-cli-data"))
            let archived = try merged(name)
            let link = workspaces.appendingPathComponent("old")
            if linked {
                try FileManager.default.createSymbolicLink(
                    atPath: link.path, withDestinationPath: "_merged/\(name)/workspace")
            }
            let record = try XCTUnwrap(try reduce(), "linked \(linked)")
            XCTAssertTrue(record.complete, "linked \(linked)")
            XCTAssertEqual(try text(inUse) == Self.names, linked, "its own data folder")
            XCTAssertNotEqual(try text(archived), Self.names, "the merge's archive")
            try FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: dataDir.appendingPathComponent("state"))
        }
    }

    /// On shared storage the row comes back for a new file of the merge's copies, not for one a
    /// linked workspace collects into its own folder.
    func testAFileALinkedWorkspaceCollectsBringsNoRowBack() throws {
        try config("jamf_cli:\n  profile: \"\(profile)\"\nshared_workspace:\n  enabled: true\n")
        let name = "old-20260101-120000"
        try merged(name, config: keep(nil))
        let folder = mergedFolder(name)
        try FileManager.default.createSymbolicLink(
            atPath: workspaces.appendingPathComponent("old").path,
            withDestinationPath: "_merged/\(name)/workspace")
        let record = try XCTUnwrap(try reduce(mode: .operator))
        XCTAssertTrue(record.complete)
        func isNew() throws -> Bool {
            let folders = try XCTUnwrap(ReportEngine.accountNameFolders(
                workspace: try WorkspaceID(validating: profile), workspacesRoot: workspaces,
                probes: .init(home: root, hasPin: { _ in false })))
            return ReportEngine.hasNewFolder(folders.ids(true), seen: record.seen ?? [])
        }
        try snapshot("computers", "2026-02-01T000000", Self.names,
                     under: folder.appendingPathComponent("workspace/jamf-cli-data"))
        XCTAssertFalse(try isNew(), "the linked workspace's own data folder")
        try snapshot("computers", "2025-02-01T000000", Self.names,
                     under: folder.appendingPathComponent("archive/snapshots"))
        XCTAssertTrue(try isNew(), "the merge's archive")
    }

    func testMergedFoldersWaitWhenTheWorkspacesFolderCannotBeListed() throws {
        try merged("old-20260101-120000", config: keep(nil))
        chmod(workspaces.path, 0o300)
        defer { chmod(workspaces.path, 0o700) }
        let found = SavedCopyFolders.find(
            root: workspaces, appSupport: root, dataDirOf: { _ in nil })
        XCTAssertEqual(found.ready, [])
        XCTAssertEqual(found.waiting, 1)
    }

    // MARK: - Folders

    func testTheArchiveAndBothCacheFoldersAreReduced() throws {
        let archived = try snapshot("computers", "2025-01-01T000000", Self.names,
                                    under: workspace.appendingPathComponent(
                                        "_archive/jamf-cli-data"))
        let cache = dataDir.appendingPathComponent("devices/C02TEST-abc.json")
        try FileManager.default.createDirectory(
            at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        let row = #"[{"section":"User & Location","resource":"Full Name","#
            + #""value":"Placeholder Name"}]"#
        try Data(row.utf8).write(to: cache)
        let meta = cache.appendingPathExtension("meta")
        try Data("2026-01-01".utf8).write(to: meta)
        let mobileCache = try snapshot("mobile-devices", "x", #"{"location":{"realName":"P N"}}"#)
        let record = try XCTUnwrap(try reduce())
        XCTAssertEqual(record.reduced, 3)
        XCTAssertFalse(try text(archived).contains("Placeholder Name"))
        XCTAssertFalse(try text(cache).contains("Placeholder Name"))
        XCTAssertFalse(try text(mobileCache).contains("P N"))
        XCTAssertEqual(try text(meta), "2026-01-01", "the sidecar is left as is")
        let list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: dataDir
            .appendingPathComponent("state/\(ReportEngine.accountNamesCheckedFile)")))
            as? [String: Any])
        let keys = try XCTUnwrap(list["files"] as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["archive/computers/\(archived.lastPathComponent)"],
                       "the cache is checked on every pass")
    }

    /// A cache file is checked on every pass, even when a (forged) list entry names it.
    func testACacheEntryOnTheCheckedListIsIgnored() throws {
        let cache = try snapshot("devices", "x", #"{"userAndLocation":{"realname":"P N"}}"#)
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: fixed], ofItemAtPath: cache.path)
        let state = dataDir.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let size = try Data(contentsOf: cache).count
        let list = #"{"version":1,"files":{"devices/\#(cache.lastPathComponent)":"#
            + #"{"size":\#(size),"mtime":"2023-11-14T22:13:20Z"}}}"#
        try Data(list.replacingOccurrences(of: #""version":1"#, with:
            #""version":\#(ReportEngine.accountNameReducerVersion)"#).utf8).write(
            to: state.appendingPathComponent(ReportEngine.accountNamesCheckedFile))
        XCTAssertEqual(try reduce()?.reduced, 1)
        XCTAssertFalse(try text(cache).contains("P N"))
    }

    /// A changed file (size or date) is checked again; the list does not hide it.
    func testAFileChangedSinceItWasCheckedIsCheckedAgain() throws {
        let file = try snapshot("computers", "2026-01-01T000000", #"[{"id":"1"}]"#)
        XCTAssertEqual(try reduce()?.reduced, 0)
        try Data(Self.names.utf8).write(to: file)
        XCTAssertEqual(try reduce()?.reduced, 1)
    }

    /// An interrupted swap leaves the unreduced original at a hidden staging name, and a failed
    /// swap-back a `.recovered-` copy: neither keeps the names.
    func testLeftoversOfAnInterruptedRewriteDoNotKeepTheNames() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        let staged = AtomicInstall.stagedURL(for: file)
        try Data(Self.names.utf8).write(to: staged)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: staged.path)
        let recovered = file.deletingLastPathComponent()
            .appendingPathComponent("\(file.lastPathComponent).recovered-1")
        try Data(Self.names.utf8).write(to: recovered)
        XCTAssertEqual(try underMtimeStagingClock { try reduce() }?.reduced, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        XCTAssertFalse(try text(recovered).contains("Placeholder Name"))
    }

    /// A list written for another reducer table names nothing as checked.
    func testACheckedListOfAnotherVersionChecksEveryFileAgain() throws {
        let file = try snapshot("computers", "2026-01-01T000000", Self.names)
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: fixed], ofItemAtPath: file.path)
        let state = dataDir.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let entry = #"{"computers/\#(file.lastPathComponent)":{"size":\#(Self.names.utf8.count),"#
            + #""mtime":"2023-11-14T22:13:20Z"}}"#
        let list = state.appendingPathComponent(ReportEngine.accountNamesCheckedFile)
        let current = ReportEngine.accountNameReducerVersion
        try Data(#"{"version":\#(current),"files":\#(entry)}"#.utf8).write(to: list)
        XCTAssertEqual(try reduce()?.reduced, 0, "a list of this version is honoured")
        try Data(#"{"version":\#(current - 1),"files":\#(entry)}"#.utf8).write(to: list)
        XCTAssertEqual(try reduce()?.reduced, 1)
    }
}
