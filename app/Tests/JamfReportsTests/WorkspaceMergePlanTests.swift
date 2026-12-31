import XCTest

@testable import JamfReports

final class WorkspaceMergePlanTests: XCTestCase {
    private var root: URL!
    private let src = "Cloud", tgt = "OnPrem"
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory
            .appendingPathComponent("jrc-merge-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        for name in [src, tgt] { try write("", name, "config.yaml") }
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fm.removeItem(at: root)
    }

    private func write(_ text: String, _ ws: String, _ rel: String) throws {
        let url = root.appendingPathComponent(ws).appendingPathComponent(rel)
        try fm.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func plan() throws -> WorkspaceMergePlan {
        try WorkspaceMergePlan.make(source: src, target: tgt, root: root)
    }

    private func steps(_ p: WorkspaceMergePlan, _ area: WorkspaceMergePlan.Area)
        -> [WorkspaceMergePlan.Step] { p.steps.filter { $0.area == area } }

    /// Which schedules exclude both workspaces is part of the plan: with the store unreadable
    /// the plan is refused, not made as if none did.
    func testAnUnreadableScheduleStoreRefusesThePlan() throws {
        let url = ScheduleStore().url
        try? fm.removeItem(at: url)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try plan()) { error in
            guard case .unreadable(let area, _)? = error as? WorkspaceMergePlan.PlanError else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(area, "schedules.json")
        }
    }

    func testHiddenLeftoversAreNotCopied() throws {
        let d = "jamf-cli-data/computers/"
        try write("a", src, d + "computers_2026-01-01_000000.json")
        try write("staged", src, d + ".computers_2026-01-02_000000.json.tmp-1234")
        let copied = steps(try plan(), .snapshots).map(\.source)
        XCTAssertEqual(copied.count, 1)
        XCTAssertFalse(copied.contains { $0.contains(".tmp-") })
    }

    /// A linked source folder would be moved as a link, leaving the data live where it was.
    func testLinkedWorkspaceFolderIsRefused() throws {
        let real = root.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.moveItem(at: root.appendingPathComponent(src), to: real)
        try fm.createSymbolicLink(at: root.appendingPathComponent(src), withDestinationURL: real)
        XCTAssertThrowsError(try plan())
    }

    func testSnapshotRules() throws {
        let d = "jamf-cli-data/computers/"
        try write("a", src, d + "computers_2026-01-01_000000.json")
        try write("b", src, d + "computers_2026-01-02_000000.json")
        try write("same", src, d + "computers_2026-01-03_000000.json")
        try write("same", tgt, d + "computers_2026-01-03_000000.json")
        try write("x", src, d + "computers_2026-01-04_000000.json")
        try write("y", tgt, d + "computers_2026-01-04_000000.json")
        let p = try plan()
        let counts = try XCTUnwrap(p.counts()[.snapshots])
        XCTAssertEqual(counts["copy"], 2)
        XCTAssertEqual(counts["skipIdentical"], 1)
        XCTAssertEqual(counts["archiveSource"], 1)
        let archived = try XCTUnwrap(steps(p, .snapshots).first { $0.action == .archiveSource })
        XCTAssertTrue(archived.archive?.contains("/archive/snapshots/computers/") == true)
        XCTAssertTrue(archived.archive?.hasPrefix(p.mergedFolder) == true)
    }

    func testAMergeLeavesCleanUpRecordsWithTheSource() throws {
        let names = ["account-names.checked", "account-names.result.json",
                     "stale-history-backfill.done", "school-history-backfill.done"]
        for name in names + ["other.marker"] {
            try write("x", src, "jamf-cli-data/state/\(name)")
        }
        let copied = steps(try plan(), .state).map {
            URL(fileURLWithPath: $0.source).lastPathComponent
        }
        XCTAssertEqual(copied, ["other.marker"])
    }

    func testAMergeLeavesTheOtherCleanUpMarkersWithTheSource() throws {
        let names = [
            "lost-mode-rewrite.done", "lost-mode-rewrite.checked",
            "credential-scrub.Other-Mac.done",
        ]
        for name in names + ["other.marker"] {
            try write("x", src, "jamf-cli-data/state/\(name)")
        }
        let copied = steps(try plan(), .state).map {
            URL(fileURLWithPath: $0.source).lastPathComponent
        }
        XCTAssertEqual(copied, ["other.marker"])
    }

    /// A backup folder is read by no step: it stays in the source folder the merge moves.
    func testNoBackupIsPlannedForCopying() throws {
        for day in 10..<14 {
            try write("{}", src, "backups/202601\(day)T000000/manifest.json")
            try write("{}", tgt, "backups/202602\(day)T000000/manifest.json")
        }
        XCTAssertTrue(steps(try plan(), .backups).isEmpty)
    }

    func testSummaries() throws {
        try write("{}", src, "snapshots/summaries/summary_2026-01-01.json")
        try write("{}", src, "snapshots/summaries/summary_2026-01-02.json")
        try write("{}", tgt, "snapshots/summaries/summary_2026-01-02.json")
        let s = steps(try plan(), .summaries)
        XCTAssertEqual(s.filter { $0.action == .copy }.count, 1)
        let fill = try XCTUnwrap(s.first {
            if case .fillSummary = $0.action { return true }
            return false
        })
        XCTAssertTrue(fill.archive?.hasSuffix("summaries/target/summary_2026-01-02.json") == true)
        guard case .fillSummary(let sourceArchive) = fill.action else { return XCTFail() }
        XCTAssertTrue(sourceArchive.hasSuffix("summaries/source/summary_2026-01-02.json"))
    }

    func testStateNewerSourceWins() throws {
        let st = "jamf-cli-data/state/"
        try write("2026-02-01T00:00:00Z", src, st + "overview.last")
        try write("2026-01-01T00:00:00Z", tgt, st + "overview.last")
        try write("1 x", tgt, st + "overview.fail")
        try write("2026-01-01T00:00:00Z", src, st + "policies.last")
        try write("2026-02-01T00:00:00Z", tgt, st + "policies.last")
        try write("1 x", tgt, st + "policies.fail")
        let s = steps(try plan(), .state)
        XCTAssertEqual(s.filter { $0.action == .replaceState }.count, 1)
        XCTAssertTrue(s.contains {
            $0.action == .archiveTarget && $0.target.hasSuffix("overview.fail")
        })
        XCTAssertFalse(s.contains { $0.target.contains("policies") })
    }

    func testRunHistoryAndBackups() throws {
        try write("l", src, "automation/logs/a.log")
        try write("{}", src, "automation/x_status.json")
        try write("{}", src, "automation/.workspace-claim.json")
        try write("h", src, "automation/hosts/h.json")
        try write("1", src, "backups/scheduled-1/manifest.json")
        let p = try plan()
        let paths = steps(p, .runHistory).map(\.source)
        XCTAssertEqual(paths.count, 2)
        // Both absent from the target: plain copies (the archive is only a fallback).
        XCTAssertEqual(steps(p, .runHistory).map(\.action), [.copy, .copy])
        XCTAssertFalse(paths.contains { $0.contains("claim") || $0.contains("hosts") })
        XCTAssertTrue(steps(p, .backups).isEmpty)
    }

    func testSourceProductLoginsTheTargetLacksAreListed() throws {
        try write("profiles:\n  platform: \"Cloud\"\n  protect: \"Cloud-Protect\"\n  security_cloud: \"SC\"\n",
                  src, "config.yaml")
        try write("profiles:\n  jamf_pro: \"OnPrem\"\n  platform: \"Cloud\"\n  security_cloud: \"SC2\"\n",
                  tgt, "config.yaml")
        XCTAssertEqual(try plan().droppedConnections,
                       [.init(product: "Jamf Protect", profile: "Cloud-Protect")])
    }

    func testSourcePinIsRemovedOnlyAfterTheMove() throws {
        XCTAssertEqual(try plan().steps.suffix(2).map(\.action),
                       [.tail(.moveSource), .tail(.removeSourcePin)])
    }

    func testTailComesLastAndConfigKeys() throws {
        try write("a: 1\nprofiles:\n  x: y\n", src, "config.yaml")
        try write("a: 2\nb: 1\nprofiles:\n  x: z\n", tgt, "config.yaml")
        try write("x", src, "jamf-cli-data/computers/c_2026-01-01_000000.json")
        let p = try plan()
        XCTAssertEqual(p.differingConfigKeys, ["a", "b"])
        let tail = p.steps.suffix(7).map(\.action)
        XCTAssertEqual(tail, WorkspaceMergePlan.Tail.allCases.map { .tail($0) })
        XCTAssertFalse(p.steps.dropLast(7).contains {
            if case .tail = $0.action { true } else { false }
        })
    }

    func testOutsideFolderAndLinkRefused() throws {
        // /var and /tmp are refused as absolute folders, so the outside folder sits in home.
        let elsewhere = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-merge-outside-\(UUID().uuidString)")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: elsewhere) }
        try write(
            "output:\n  allow_absolute_paths: true\njamf_cli:\n  data_dir: \"\(elsewhere.path)\"\n",
            src, "config.yaml")
        let outside = try plan().outsideSourceFolder
        XCTAssertEqual(outside.count, 1)
        XCTAssertTrue(outside[0].hasSuffix(elsewhere.lastPathComponent))

        try write("", src, "config.yaml")
        let kinds = root.appendingPathComponent("\(src)/jamf-cli-data")
        try fm.createDirectory(at: kinds, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: kinds.appendingPathComponent("computers"),
                                  withDestinationURL: elsewhere)
        XCTAssertThrowsError(try plan()) {
            guard case WorkspaceMergePlan.PlanError.unreadable = $0 else { return XCTFail("\($0)") }
        }
    }

    func testSameAndMissing() {
        XCTAssertThrowsError(try WorkspaceMergePlan.make(source: src, target: src, root: root)) {
            XCTAssertEqual($0 as? WorkspaceMergePlan.PlanError, .sameWorkspace)
        }
        XCTAssertThrowsError(try WorkspaceMergePlan.make(source: src, target: "Nope", root: root)) {
            XCTAssertEqual($0 as? WorkspaceMergePlan.PlanError, .noWorkspace("Nope"))
        }
    }

    func testRoundTrip() throws {
        try write("a", src, "jamf-cli-data/computers/c_2026-01-01_000000.json")
        try write("{}", src, "snapshots/summaries/summary_2026-01-02.json")
        try write("{}", tgt, "snapshots/summaries/summary_2026-01-02.json")
        let p = try plan()
        let back = try JSONDecoder().decode(WorkspaceMergePlan.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back, p)
    }

    private func assertUnreadable(_ area: String, line: UInt = #line) {
        XCTAssertThrowsError(try plan(), line: line) {
            guard case WorkspaceMergePlan.PlanError.unreadable(let got, _) = $0 else {
                return XCTFail("\($0)", line: line)
            }
            XCTAssertEqual(got, area, line: line)
        }
    }

    func testRunHistoryArchivesKeepSubfolder() throws {
        try write("a", src, "automation/logs/a.log")
        try write("b", tgt, "automation/logs/a.log")
        try write("a", src, "automation/x_status.json")
        try write("b", tgt, "automation/x_status.json")
        let archives = steps(try plan(), .runHistory).filter { $0.action == .archiveSource }
            .compactMap(\.archive)
        XCTAssertEqual(archives.count, 2)
        XCTAssertTrue(archives.contains { $0.hasSuffix("archive/runHistory/logs/a.log") })
        XCTAssertTrue(archives.contains { $0.hasSuffix("archive/runHistory/status/x_status.json") })
    }

    func testReportsRule7() throws {
        let r = "Generated Reports/"
        try write("1", src, r + "new.xlsx")
        try write("2", src, r + "same.xlsx")
        try write("2", tgt, r + "same.xlsx")
        try write("3", src, r + "diff.xlsx")
        try write("4", tgt, r + "diff.xlsx")
        let counts = try XCTUnwrap(try plan().counts()[.reports])
        XCTAssertEqual(counts["copy"], 1)
        XCTAssertEqual(counts["skipIdentical"], 1)
        XCTAssertEqual(counts["archiveSource"], 1)
    }

    /// `Latest` repeats files already listed under their dated names, so a merge leaves it out.
    func testReportsMergeSkipsTheLatestFolder() throws {
        let r = "Generated Reports/"
        try write("1", src, r + "new.xlsx")
        try write("2", src, r + "Latest/jamf_report_x.xlsx")
        try write("3", src, r + "Latest/jamf_report_x_csv/Devices.csv")
        let counts = try XCTUnwrap(try plan().counts()[.reports])
        XCTAssertEqual(counts["copy"], 1)
    }

    func testRefusedReportsFolderIsUnreadable() throws {
        let elsewhere = root.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        for ws in [src, tgt] {
            let link = root.appendingPathComponent("\(ws)/Generated Reports")
            try fm.createSymbolicLink(at: link, withDestinationURL: elsewhere)
            assertUnreadable("reports")
            try fm.removeItem(at: link)
        }
    }

    func testNonFileOrLinkedTargetIsRefused() throws {
        let name = "jamf-cli-data/computers/c_2026-01-01_000000.json"
        try write("a", src, name)
        try fm.createDirectory(
            at: root.appendingPathComponent("\(tgt)/\(name)"), withIntermediateDirectories: true)
        assertUnreadable("snapshots")
        try fm.removeItem(at: root.appendingPathComponent("\(tgt)/jamf-cli-data/computers"))

        let elsewhere = root.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let kind = root.appendingPathComponent("\(tgt)/jamf-cli-data/computers")
        try fm.createSymbolicLink(at: kind, withDestinationURL: elsewhere)
        assertUnreadable("computers")
    }

    func testUnreadableConfigIsRefused() throws {
        try fm.removeItem(at: root.appendingPathComponent("\(src)/config.yaml"))
        assertUnreadable("config")
    }

    func testStateKindOnlyTheTargetHasMakesNoSteps() throws {
        try write("2026-01-01T00:00:00Z", tgt, "jamf-cli-data/state/overview.last")
        try write("1 x", tgt, "jamf-cli-data/state/overview.fail")
        XCTAssertTrue(steps(try plan(), .state).isEmpty)
    }

    /// Copying more logs than the recorder keeps would make the target's next run prune its own.
    func testRunHistoryCopiesOnlyLogsAmongTheNewestKept() throws {
        let keep = ScheduledRunRecorder.maxWorkspaceRunLogs
        let now = Date()
        func log(_ ws: String, _ name: String, age: TimeInterval) throws {
            try write("l", ws, "automation/logs/\(name)")
            try fm.setAttributes(
                [.modificationDate: now.addingTimeInterval(-age)],
                ofItemAtPath: root.appendingPathComponent("\(ws)/automation/logs/\(name)").path)
        }
        for i in 0..<(keep - 1) {
            try log(tgt, String(format: "t.20260101-%06d.log", i), age: Double(11 + i))
        }
        try log(src, "s.20260201-000000.log", age: 10)
        try log(src, "s.20260202-000000.log", age: Double(keep + 100))
        try log(src, "s.20250101-000000.log", age: 10_000)
        try log(src, "notes.txt", age: 10_000)
        let copied = steps(try plan(), .runHistory).map { URL(fileURLWithPath: $0.source)
            .lastPathComponent }
        XCTAssertEqual(Set(copied), ["s.20260201-000000.log", "notes.txt"])
    }
}

// MARK: - Hard links

extension WorkspaceMergePlanTests {
    /// The second name is made outside every folder the plan lists, so the file under test is
    /// the one that is named (a second name inside the folder would be refused in its place).
    private func hardLink(_ ws: String, _ rel: String) throws {
        let file = root.appendingPathComponent(ws).appendingPathComponent(rel)
        try fm.linkItem(at: file, to: root.appendingPathComponent("outside-\(UUID().uuidString)"))
    }

    private func assertHardLinked(
        _ ws: String, _ rel: String, line: UInt = #line
    ) throws {
        XCTAssertThrowsError(try plan(), "\(ws)/\(rel)", line: line) { error in
            guard case WorkspaceMergePlan.PlanError.hardLinked(let path) = error else {
                return XCTFail("expected hardLinked, got \(error)", line: line)
            }
            XCTAssertEqual(path, "\(ws)/\(rel)", line: line)
        }
    }

    /// A second name for a file leaves its bytes reachable from outside the merge, so the copy
    /// would carry another file's content: the plan refuses it and names the file and its side.
    func testASourceFileWithAnotherHardLinkRefusesThePlan() throws {
        let rel = "jamf-cli-data/computers/c_2026-01-01_000000.json"
        try write("a", src, rel)
        try hardLink(src, rel)
        try assertHardLinked(src, rel)
    }

    func testEverySourceListingChecksItsFilesLinkCount() throws {
        try write("2026-01-01T00:00:00Z", tgt, "jamf-cli-data/state/overview.last")
        let files: [(String, String)] = [
            ("jamf-cli-data/state/overview.last", "2026-02-01T00:00:00Z"),
            ("jamf-cli-data/state/overview.fail", "1 x"),
            ("snapshots/summaries/summary_2026-01-02.json", "{}"),
            ("automation/logs/a.log", "x"),
        ]
        for (rel, text) in files {
            try write("2026-02-01T00:00:00Z", src, "jamf-cli-data/state/overview.last")
            try write(text, src, rel)
            try hardLink(src, rel)
            try assertHardLinked(src, rel)
            for other in files { try? fm.removeItem(
                at: root.appendingPathComponent(src).appendingPathComponent(other.0)) }
        }
    }

    /// The state kind's date is read from its `.last`; a `.last` that cannot be read must
    /// refuse the merge, not drop the kind's files from it.
    func testAHardLinkedLastRunFileRefusesInsteadOfDroppingItsKind() throws {
        try write("2026-01-01T00:00:00Z", tgt, "jamf-cli-data/state/overview.last")
        try write("2026-02-01T00:00:00Z", src, "jamf-cli-data/state/overview.last")
        try hardLink(src, "jamf-cli-data/state/overview.last")
        try assertHardLinked(src, "jamf-cli-data/state/overview.last")
    }

    func testAHardLinkedConfigFileOnEitherSideRefusesThePlan() throws {
        for ws in [src, tgt] {
            try write("a: 1\n", ws, "config.yaml")
            try hardLink(ws, "config.yaml")
            try assertHardLinked(ws, "config.yaml")
            try fm.removeItem(at: root.appendingPathComponent(ws).appendingPathComponent("config.yaml"))
            try write("", ws, "config.yaml")
        }
    }

    /// The target file a step reads (to compare, archive or replace) is checked; one nothing
    /// reads is not a reason to refuse the merge.
    func testATargetFileAStepReadsWithAnotherHardLinkRefusesThePlanAndOneNothingReadsDoesNot() throws {
        let rel = "jamf-cli-data/computers/c_2026-01-04_000000.json"
        try write("source", src, rel)
        try write("target", tgt, rel)
        try hardLink(tgt, rel)
        try assertHardLinked(tgt, rel)
        try fm.removeItem(at: root.appendingPathComponent(tgt)
            .appendingPathComponent(rel))
        try write("target", tgt, rel)
        let unread = "jamf-cli-data/computers/c_2026-01-09_000000.json"
        try write("only", tgt, unread)
        try hardLink(tgt, unread)
        XCTAssertNoThrow(try plan())
    }

    func testAHardLinkedBackupFileIsNotAReasonToRefuseTheMerge() throws {
        try write("{}", src, "backups/20260105T000000/manifest.json")
        try hardLink(src, "backups/20260105T000000/manifest.json")
        XCTAssertNoThrow(try plan())
    }
}
