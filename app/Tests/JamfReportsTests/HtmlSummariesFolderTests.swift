import Foundation
import XCTest
@testable import JamfReports

/// The HTML report reads the daily summaries from the folder the run wrote them to, through the
/// same path rules as the engine and the Trends screen, and refuses a folder that is a link.
final class HtmlSummariesFolderTests: XCTestCase {
    private let profile = "html-summaries"
    private var root: URL!
    private var workspace: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-html-summaries-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent("Jamf-Reports/\(profile)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("jamf-cli-data"), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("Jamf-Reports").path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func writeSummary(_ date: String, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let summary = DailySummary(
            date: date, totalDevices: 10, fileVaultPct: 90, compliancePct: 70, staleCount: nil,
            osCurrentPct: 80, crowdstrikePct: nil, patchPct: 70, source: "jamf-cli", sipPct: 95)
        try JSONEncoder().encode(summary)
            .write(to: folder.appendingPathComponent("summary_\(date).json"))
    }

    private func writeConfig(_ text: String) throws {
        try text.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func report(named: Bool) -> HtmlReport {
        var report = HtmlReport(
            config: ReportConfig().withDefaults(),
            dataDir: workspace.appendingPathComponent("jamf-cli-data", isDirectory: true))
        if named { report.workspace = WorkspaceID(profile) }
        return report
    }

    /// `charts.historical_csv_dir` moves where a run writes its summaries; the report read
    /// `snapshots/summaries` whatever it said.
    func testTheReportReadsTheFolderTheRunWroteTheSummariesTo() throws {
        try writeConfig("charts:\n  historical_csv_dir: history\n")
        try writeSummary("2026-01-15", in: workspace.appendingPathComponent("history/summaries"))
        let named = report(named: true)
        XCTAssertEqual(named.loadSummarySnapshots().snapshots.map(\.date), ["2026-01-15"])
        XCTAssertEqual(named.loadDailySummaries().map(\.date), ["2026-01-15"])
    }

    /// With no workspace named the folder is `snapshots/summaries` beside the data folder, as
    /// the tests and a caller without a workspace have always had it.
    func testWithNoWorkspaceNamedTheFolderIsBesideTheDataFolder() throws {
        try writeSummary("2026-01-16", in: workspace.appendingPathComponent("snapshots/summaries"))
        let unnamed = report(named: false)
        XCTAssertEqual(unnamed.loadSummarySnapshots().snapshots.map(\.date), ["2026-01-16"])
        XCTAssertEqual(unnamed.loadDailySummaries().map(\.date), ["2026-01-16"])
    }

    /// A summaries folder that is a link leads outside the workspace; neither reader follows it,
    /// named workspace or not, and the parser refuses it when handed the link directly.
    func testALinkedSummariesFolderIsNotRead() throws {
        let outside = root.appendingPathComponent("outside-summaries", isDirectory: true)
        try writeSummary("2026-01-17", in: outside)
        let snapshots = workspace.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        let link = snapshots.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        try writeConfig("")
        for named in [true, false] {
            let report = report(named: named)
            XCTAssertTrue(report.loadSummarySnapshots().snapshots.isEmpty, "named \(named)")
            XCTAssertTrue(report.loadDailySummaries().isEmpty, "named \(named)")
        }
        XCTAssertTrue(SummaryJSONParser.parseDirectory(link).isEmpty)
    }

    /// A link above the folder (`snapshots` swapped for one after the folder was checked) is
    /// refused file by file when the read opens from the workspace, which a read with no root of
    /// its own now does; the same fixture reads when the root is explicitly nil, so the empty
    /// result is the root's doing.
    func testAFileBelowALinkedParentIsNotReadFromTheRoot() throws {
        let outside = root.appendingPathComponent("outside-snapshots", isDirectory: true)
        try writeSummary("2026-01-17", in: outside.appendingPathComponent("summaries"))
        try FileManager.default.createSymbolicLink(
            at: workspace.appendingPathComponent("snapshots", isDirectory: true),
            withDestinationURL: outside)
        let dir = workspace.appendingPathComponent("snapshots/summaries", isDirectory: true)
        XCTAssertEqual(
            SummaryJSONParser.parseDirectory(dir, now: Date(), inside: nil).map(\.date),
            ["2026-01-17"])
        XCTAssertTrue(SummaryJSONParser.parseDirectory(dir, inside: workspace).isEmpty)
        XCTAssertTrue(SummaryJSONParser.parseDirectory(dir).isEmpty)
    }

    /// A history folder deeper than `snapshots` opens its files from the workspace root, so a link
    /// at any level above the summaries folder is refused; one outside the workspace, which the
    /// config can opt into, opens from its own parent.
    func testTheReadsOpenFromTheWorkspaceRootForAFolderInsideIt() throws {
        try writeConfig("charts:\n  historical_csv_dir: area/history\n")
        try writeSummary("2026-01-15", in: workspace.appendingPathComponent("area/history/summaries"))
        let inside = try XCTUnwrap(report(named: true).summariesFolder)
        XCTAssertEqual(inside.root, workspace.resolvingSymlinksInPath().standardizedFileURL)

        // Under the home folder, which a policy-permitted folder outside the workspace must be.
        let outside = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("jrc-hist-\(UUID().uuidString.prefix(8))/history", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: outside.deletingLastPathComponent())
        }
        try writeSummary("2026-01-16", in: outside.appendingPathComponent("summaries"))
        try writeConfig(
            "output:\n  allow_absolute_paths: true\ncharts:\n  historical_csv_dir: \(outside.path)\n")
        let away = try XCTUnwrap(report(named: true).summariesFolder)
        XCTAssertEqual(
            away.root, outside.resolvingSymlinksInPath().standardizedFileURL)
        XCTAssertEqual(report(named: true).loadSummarySnapshots().snapshots.map(\.date), ["2026-01-16"])
    }

    /// Every reader that passes no root takes the workspace the folder sits in; a folder in no
    /// workspace opens from its own parent, and a read from either still finds its files.
    func testASummariesReadWithNoRootOpensFromItsWorkspace() throws {
        let real = workspace.appendingPathComponent("area/history/summaries", isDirectory: true)
        try writeSummary("2026-01-18", in: real)
        XCTAssertEqual(
            WorkspacePaths.readRoot(for: real).resolvingSymlinksInPath(),
            workspace.resolvingSymlinksInPath())
        let elsewhere = root.appendingPathComponent("elsewhere/summaries", isDirectory: true)
        try writeSummary("2026-01-19", in: elsewhere)
        XCTAssertEqual(
            WorkspacePaths.readRoot(for: elsewhere).path,
            elsewhere.deletingLastPathComponent().standardizedFileURL.path)
        XCTAssertEqual(SummaryJSONParser.parseDirectory(real).map(\.date), ["2026-01-18"])
        XCTAssertEqual(SummaryJSONParser.parseDirectory(elsewhere).map(\.date), ["2026-01-19"])
    }

    /// A report reads one history folder: config.yaml edited between its two readers does not
    /// send the second to another folder, and the next report reads the new one.
    func testAConfigEditBetweenTheTwoReadersDoesNotChangeTheFolderOfAReport() throws {
        try writeSummary("2026-01-15", in: workspace.appendingPathComponent("one/summaries"))
        try writeSummary("2026-01-16", in: workspace.appendingPathComponent("two/summaries"))
        try writeConfig("charts:\n  historical_csv_dir: one\n")
        let first = report(named: true)
        XCTAssertEqual(first.loadDailySummaries().map(\.date), ["2026-01-15"])
        try writeConfig("charts:\n  historical_csv_dir: two\n")
        XCTAssertEqual(first.loadSummarySnapshots().snapshots.map(\.date), ["2026-01-15"])
        XCTAssertEqual(report(named: true).loadSummarySnapshots().snapshots.map(\.date), ["2026-01-16"])
    }

    /// A refused folder is refused for the whole report, and its warning is written once.
    func testARefusedFolderIsRefusedAndLoggedOncePerReport() throws {
        let outside = root.appendingPathComponent("outside-summaries", isDirectory: true)
        try writeSummary("2026-01-17", in: outside)
        let snapshots = workspace.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: snapshots.appendingPathComponent("summaries", isDirectory: true),
            withDestinationURL: outside)
        try writeConfig("")
        let lines = LockedLines()
        var named = report(named: true)
        named.onLine = { lines.append($0.text) }
        XCTAssertTrue(named.loadDailySummaries().isEmpty)
        XCTAssertTrue(named.loadSummarySnapshots().snapshots.isEmpty)
        XCTAssertEqual(lines.all.count, 1, "\(lines.all)")
    }

    /// The Trends store falls back to the workspace's own `snapshots/summaries` when the resolver
    /// refuses; a link at that folder or at `snapshots` above it holds nothing for every reader.
    func testTheTrendStoreReadsAndListsALinkedFallbackFolderAsNothing() throws {
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try writeSummary("2026-01-17", in: outside.appendingPathComponent("summaries"))
        let snapshots = workspace.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        try writeConfig("")
        func assertNothing(_ context: String, line: UInt = #line) {
            XCTAssertTrue(TrendStore.readSummaries(profile: profile).isEmpty, context, line: line)
            XCTAssertFalse(TrendStore.hasDailySummary(profile: profile), context, line: line)
            XCTAssertNil(TrendStore.readLatestSnapshotMTime(profile: profile), context, line: line)
        }

        let summaries = snapshots.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: summaries, withDestinationURL: outside.appendingPathComponent("summaries"))
        assertNothing("a link at summaries")

        try FileManager.default.removeItem(at: summaries)
        try FileManager.default.removeItem(at: snapshots)
        try FileManager.default.createSymbolicLink(at: snapshots, withDestinationURL: outside)
        assertNothing("a link at snapshots")
    }

    /// A refused folder says so on the run's log, with fixed wording.
    func testARefusedSummariesFolderIsNamedOnTheRunsLog() throws {
        let outside = root.appendingPathComponent("outside-summaries", isDirectory: true)
        try writeSummary("2026-01-17", in: outside)
        let snapshots = workspace.appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: snapshots.appendingPathComponent("summaries", isDirectory: true),
            withDestinationURL: outside)
        try writeConfig("")
        let lines = LockedLines()
        var named = report(named: true)
        named.onLine = { lines.append($0.text) }
        _ = named.loadDailySummaries()
        XCTAssertEqual(
            lines.all, ["[warn] the daily summaries folder is not used: "
                + "it is a symbolic link inside the workspace."])
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
