import XCTest
import ZIPFoundation
@testable import JamfReports

/// The fleet files name a workspace whose figures are not what a reader would take them for: it
/// is Protect-only, or its newest daily summary cannot be read.
final class FleetMemberNoteTests: XCTestCase {

    private let group = ReportGroup(name: "Prod Fleet", workspaces: ["alpha", "beta"])

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-fleet-unread-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let before = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            if let before { setenv("JRC_TEST_WORKSPACES_ROOT", before, 1) } else {
                unsetenv("JRC_TEST_WORKSPACES_ROOT")
            }
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    /// Writes `summary_<date>.json`; `body` nil writes a readable day.
    private func summary(
        _ date: String, profile: String, root: URL, body: String? = nil
    ) throws {
        let dir = root.appendingPathComponent("\(profile)/snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let day = DailySummary(
            date: date, totalDevices: 10, fileVaultPct: 90, compliancePct: nil, staleCount: nil,
            osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil, source: "jamf-cli")
        let data = try body.map { Data($0.utf8) } ?? JSONEncoder().encode(day)
        try data.write(to: dir.appendingPathComponent("summary_\(date).json"))
    }

    private func protectOnly(_ profile: String, root: URL) throws {
        let folder = root.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "profiles:\n  protect: \(profile)\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func printed(_ root: URL) throws -> [String] {
        var lines: [String] = []
        try emitFleetFiles(
            group: group, lookbackDays: 7, timestamp: "t",
            outputDir: root.appendingPathComponent("out", isDirectory: true),
            say: { lines.append($0) }, log: { _ in })
        return lines
    }

    private func csv(_ root: URL) throws -> String {
        let url = try XCTUnwrap(FleetReportEmitter.emit(
            group: group, lookbackDays: 7, timestamp: "t",
            outputDir: root.appendingPathComponent("out", isDirectory: true)))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func workbookText(_ root: URL) throws -> String {
        let url = try XCTUnwrap(FleetWorkbookEmitter.emit(
            group: group, lookbackDays: 7, timestamp: "t",
            outputDir: root.appendingPathComponent("out", isDirectory: true)))
        let archive = try Archive(url: url, accessMode: .read)
        var text = ""
        for entry in archive where entry.path.hasSuffix(".xml") {
            _ = try archive.extract(entry) { text += String(decoding: $0, as: UTF8.self) }
        }
        return text
    }

    func testBothFleetFilesSayWhichDayAnUnreadableNewestSummaryLeft() throws {
        let root = try makeRoot()
        try summary("2026-12-20", profile: "alpha", root: root)
        try summary("2026-12-21", profile: "alpha", root: root, body: "{")
        try summary("2026-12-21", profile: "beta", root: root)

        let note = "alpha: the newest daily summary could not be read, "
            + "so its figures are from 2026-12-20"
        let text = try csv(root)
        XCTAssertTrue(text.contains("Note: " + note), text)
        XCTAssertFalse(text.contains("beta:"), text)
        XCTAssertTrue(try workbookText(root).contains("Note: " + note))
    }

    func testAWorkspaceWithNoReadableSummaryIsNamedAsLeftOut() throws {
        let root = try makeRoot()
        try summary("2026-12-21", profile: "alpha", root: root, body: "{")
        try summary("2026-12-21", profile: "beta", root: root)

        let note = "Note: alpha: no daily summary could be read, so it is left out"
        let text = try csv(root)
        XCTAssertTrue(text.contains(note), text)
        XCTAssertTrue(try workbookText(root).contains(note))
    }

    func testAProtectOnlyWorkspaceIsNamedAsHavingNoFleetFigures() throws {
        let root = try makeRoot()
        try summary("2026-12-21", profile: "alpha", root: root)
        try protectOnly("beta", root: root)

        let note = "Note: beta: Protect-only, so it has no fleet figures"
        let text = try csv(root)
        XCTAssertTrue(text.contains(note), text)
        XCTAssertFalse(text.contains("alpha:"), text)
        XCTAssertTrue(try workbookText(root).contains(note))
    }

    func testAGroupWithNoFleetFiguresSaysNoCSVWasWritten() throws {
        let root = try makeRoot()
        try protectOnly("alpha", root: root)
        try protectOnly("beta", root: root)

        XCTAssertEqual(try printed(root), [
            "[warn] no consolidated fleet CSV for 'Prod Fleet': "
                + "no workspace in it has fleet figures; "
                + "alpha: Protect-only, so it has no fleet figures; "
                + "beta: Protect-only, so it has no fleet figures"
        ])
    }

    /// The background item's output goes nowhere, so the line for a group with no file is kept,
    /// without the workspace names the shared log hides.
    func testAGroupWithNoFileSaysWhyAndKeepsTheLine() throws {
        let root = try makeRoot()
        try summary("2026-12-21", profile: "alpha", root: root, body: "{")
        var said: [String] = []
        var logged: [String] = []
        try emitFleetFiles(
            group: group, lookbackDays: 7, timestamp: "t",
            outputDir: root.appendingPathComponent("out", isDirectory: true),
            say: { said.append($0) }, log: { logged.append($0) })

        let reason = "alpha: no daily summary could be read, so it is left out"
        XCTAssertTrue(said.contains { $0.contains(reason) }, "\(said)")
        XCTAssertEqual(logged.count, 1, "\(logged)")
        let line = logged.first ?? ""
        XCTAssertTrue(line.contains("no consolidated fleet CSV"), line)
        XCTAssertFalse(line.contains("alpha"), line)
    }

    func testAWorkspaceWhoseSummariesFolderIsALinkIsNamed() throws {
        let root = try makeRoot()
        try summary("2026-12-21", profile: "beta", root: root)
        let link = try WorkspacePaths.summariesDir(for: "alpha")
        try FileManager.default.createDirectory(
            at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: try WorkspacePaths.summariesDir(for: "beta"))

        let note = "Note: alpha: its summaries folder could not be read, so it is left out"
        let text = try csv(root)
        XCTAssertTrue(text.contains(note), text)
        XCTAssertTrue(try workbookText(root).contains(note))
    }

    /// A day dated too far ahead is left out on purpose, and a workspace never collected has no
    /// file: neither is a day that could not be read.
    func testNoNoteWhenEveryEligibleNewestDayWasRead() throws {
        let root = try makeRoot()
        try summary("2026-12-21", profile: "alpha", root: root)
        try summary("2099-01-01", profile: "alpha", root: root)

        let text = try csv(root)
        XCTAssertFalse(text.contains("daily summary"), text)
        XCTAssertFalse(try workbookText(root).contains("daily summary"))
        let lines = try printed(root)
        XCTAssertEqual(lines.count, 2, "\(lines)")
        XCTAssertTrue(lines.allSatisfy { $0.hasPrefix("[ok] consolidated fleet ") }, "\(lines)")
    }

    /// A summary that arrived after the figures were loaded was not tried, so nothing says
    /// it could not be read.
    func testASummaryThatArrivedAfterTheLoadIsNotCalledUnreadable() throws {
        let root = try makeRoot()
        try summary("2026-12-20", profile: "alpha", root: root)
        let loaded = TrendStore.readSummaries(profile: "alpha")
        XCTAssertEqual(loaded.map(\.date), ["2026-12-20"])
        try summary("2026-12-21", profile: "alpha", root: root)
        XCTAssertEqual(
            FleetReportEmitter.memberNotes([("alpha", loaded)], protectOnly: []), [])

        // One whose date is not its file name's is no day of its own.
        let dir = root.appendingPathComponent("alpha/snapshots/summaries", isDirectory: true)
        try FileManager.default.copyItem(
            at: dir.appendingPathComponent("summary_2026-12-20.json"),
            to: dir.appendingPathComponent("summary_2026-12-22.json"))
        XCTAssertEqual(
            FleetReportEmitter.memberNotes([("alpha", loaded)], protectOnly: []),
            ["alpha: the newest daily summary could not be read, "
                + "so its figures are from 2026-12-20"])
    }

    func testAHistoryFolderThatIsNotUsedIsSaid() throws {
        let root = try makeRoot()
        try summary("2026-12-21", profile: "alpha", root: root)
        try summary("2026-12-21", profile: "beta", root: root)
        try "charts:\n  historical_csv_dir: /etc/snapshots\n".write(
            to: root.appendingPathComponent("alpha/config.yaml"),
            atomically: true, encoding: .utf8)

        let unused = "Note: alpha: the history folder config.yaml names is not used, "
        let note = unused + "so its figures are from its own summary of 2026-12-21"
        let text = try csv(root)
        XCTAssertTrue(text.contains(note), text)
        XCTAssertFalse(text.contains("beta:"), text)
        XCTAssertTrue(try workbookText(root).contains("history folder config.yaml names"))

        // With no summaries of its own either, the workspace is still named.
        try FileManager.default.removeItem(
            at: root.appendingPathComponent("alpha/snapshots", isDirectory: true))
        XCTAssertTrue(
            try csv(root).contains(unused + "and it has no summary of its own, so it is left out"))

        // The other notes about the summaries say it too.
        let also = "; the history folder config.yaml names is not used"
        try summary("2026-12-22", profile: "alpha", root: root, body: "{")
        var later = try csv(root)
        XCTAssertTrue(later.contains(
            "alpha: no daily summary could be read, so it is left out" + also), later)
        try summary("2026-12-21", profile: "alpha", root: root)
        later = try csv(root)
        XCTAssertTrue(later.contains("so its figures are from 2026-12-21" + also), later)
        try FileManager.default.removeItem(
            at: root.appendingPathComponent("alpha/snapshots", isDirectory: true))
        try summary("2099-01-01", profile: "alpha", root: root)
        later = try csv(root)
        XCTAssertTrue(later.contains("dated in the future, so it is left out" + also), later)

        // A summaries path that is a file is a folder that cannot be listed.
        let summaries = root.appendingPathComponent("alpha/snapshots/summaries")
        try FileManager.default.removeItem(at: summaries)
        try Data().write(to: summaries)
        later = try csv(root)
        XCTAssertTrue(later.contains(
            "alpha: its summaries folder could not be read, so it is left out" + also), later)
    }

    func testAStrayFileInTheSummariesFolderIsNotCalledFutureDated() throws {
        let root = try makeRoot()
        try summary("2026-12-21", profile: "beta", root: root)
        let dir = root.appendingPathComponent("alpha/snapshots/summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("notes.json"))
        XCTAssertFalse(try csv(root).contains("dated in the future"))
    }

    func testAWorkspaceWithOnlyFutureDatedSummariesIsNamed() throws {
        let root = try makeRoot()
        try summary("2099-01-01", profile: "alpha", root: root)
        try summary("2026-12-21", profile: "beta", root: root)

        let note = "Note: alpha: its daily summaries are dated in the future, so it is left out"
        let text = try csv(root)
        XCTAssertTrue(text.contains(note), text)
    }

    /// The figures come from the summaries loaded before the note is worded: a folder that has
    /// since lost them (a sync) does not make a counted workspace "left out".
    func testAWorkspaceWhoseDaysLeftAfterLoadingIsNotCalledLeftOut() throws {
        let root = try makeRoot()
        try summary("2026-12-20", profile: "alpha", root: root)
        let dir = root.appendingPathComponent("alpha/snapshots/summaries", isDirectory: true)
        let loaded = [(profile: "alpha", summaries: SummaryJSONParser.parseDirectory(dir))]
        XCTAssertEqual(loaded[0].summaries.map(\.date), ["2026-12-20"])

        try FileManager.default.removeItem(at: dir.appendingPathComponent("summary_2026-12-20.json"))
        try summary("2099-01-01", profile: "alpha", root: root)
        XCTAssertEqual(
            FleetReportEmitter.memberNotes(loaded, protectOnly: []),
            ["alpha: its daily summaries are dated in the future, "
                + "so its figures are from 2026-12-20"])

        try FileManager.default.removeItem(at: dir)
        try Data().write(to: dir)
        XCTAssertEqual(
            FleetReportEmitter.memberNotes(loaded, protectOnly: []),
            ["alpha: its summaries folder could not be read, "
                + "so its figures are from 2026-12-20"])
    }
}
