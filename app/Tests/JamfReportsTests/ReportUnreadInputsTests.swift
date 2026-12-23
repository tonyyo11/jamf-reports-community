import XCTest
@testable import JamfReports

/// The HTML report names a file it could not read, in its appendix and under Needs attention,
/// and states no older day's figure in place of a newest daily summary it could not read.
final class ReportUnreadInputsTests: XCTestCase {

    nonisolated(unsafe) private var root: URL!
    private let profile = "unread-inputs"
    private var workspace: URL {
        root.appendingPathComponent("Jamf-Reports/\(profile)", isDirectory: true)
    }
    private var data: URL { workspace.appendingPathComponent("jamf-cli-data", isDirectory: true) }
    private var summaries: URL {
        workspace.appendingPathComponent("snapshots/summaries", isDirectory: true)
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-inputs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        setenv(
            "JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("Jamf-Reports").path, 1)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDownWithError() throws {
        BoundedFile.resetSizeRefusals()
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func save(_ kind: String, _ text: String, stamp: String = "20261220T080000") throws {
        try write(text, to: data.appendingPathComponent("\(kind)/\(kind)_\(stamp).json"))
    }

    private func day(_ daysAgo: Int) -> String {
        SummaryJSONParser.dateFormatter.string(
            from: Date().addingTimeInterval(Double(-daysAgo) * 86_400))
    }

    private func writeSummary(_ date: String) throws {
        let summary = DailySummary(
            date: date, totalDevices: 10, fileVaultPct: 90, compliancePct: 70, staleCount: 7,
            osCurrentPct: 80, crowdstrikePct: nil, patchPct: 70, source: "jamf-cli", sipPct: 95,
            actionItemsP0: 3)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        try JSONEncoder().encode(summary)
            .write(to: summaries.appendingPathComponent("summary_\(date).json"))
    }

    private func html() async throws -> String {
        let output = root.appendingPathComponent("run.html")
        _ = try await ReportEngine.generateHTML(
            config: ReportConfig(), dataDir: data, outputURL: output,
            workspace: try WorkspaceID(validating: profile), locateJamfCLI: { nil },
            onLine: { _ in })
        return try String(contentsOf: output, encoding: .utf8)
    }

    private func attention(_ html: String) -> Substring {
        guard let start = html.range(of: "id=\"needs-attention\""),
              let end = html.range(of: "</section>", range: start.upperBound..<html.endIndex)
        else { return "" }
        return html[start.upperBound..<end.lowerBound]
    }

    private func assertNamed(
        _ kind: String, in html: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(
            html.contains("\(kind) data — the \(kind) snapshot"),
            "appendix: \(kind)", file: file, line: line)
        XCTAssertTrue(
            attention(html).contains("the \(kind) snapshot"),
            "needs attention: \(kind)", file: file, line: line)
    }

    // MARK: - Server health, the enrollment safety net, ADE tokens

    func testTheReportNamesAServerHealthASafetyNetAndATokenFileItCouldNotRead() async throws {
        let kinds = [
            ServerHealth.caKind, ReportEngine.adeDevicesKind, "device-enrollment-instances",
        ]
        for kind in kinds { try save(kind, "5") }
        let page = try await html()
        for kind in kinds { assertNamed(kind, in: page) }
    }

    /// A stamp far ahead dates nothing, so the file is not read; the report said nothing.
    func testAFileDatedFarAheadIsNamedNotJustLeftOut() async throws {
        let kinds = [
            ServerHealth.caKind, ReportEngine.patchTitleConfigurationsKind,
            ReportEngine.computerStorageKind,
        ]
        for kind in kinds { try save(kind, "[]", stamp: "20990101T080000") }
        let page = try await html()
        for kind in kinds { assertNamed(kind, in: page) }
    }

    // MARK: - Daily summaries

    private let staleSentence = "7 Macs have not checked in"
    private let gapSentence = "3 P0 security gaps"

    func testAReadableNewestSummaryStatesItsFiguresAndIsNotNamed() async throws {
        try writeSummary(day(2))
        try writeSummary(day(0))
        let page = try await html()
        XCTAssertTrue(attention(page).contains(staleSentence))
        XCTAssertTrue(attention(page).contains(gapSentence))
        XCTAssertFalse(page.contains("daily-summaries data"))
    }

    func testAnUnreadableNewestSummaryStatesNoOlderDaysFigures() async throws {
        try writeSummary(day(2))
        try write("{", to: summaries.appendingPathComponent("summary_\(day(0)).json"))
        let page = try await html()
        assertNamed("daily-summaries", in: page)
        XCTAssertFalse(attention(page).contains(staleSentence))
        XCTAssertFalse(attention(page).contains(gapSentence))
        XCTAssertTrue(page.contains("the newest daily summary could not be read"))
        XCTAssertFalse(page.contains("a collect writes one"))
    }

    func testAnOversizedOrLinkedNewestSummaryIsNamed() async throws {
        try writeSummary(day(2))
        let newest = summaries.appendingPathComponent("summary_\(day(0)).json")
        try write(String(repeating: " ", count: SummaryJSONParser.maxSummaryFileBytes + 1),
                  to: newest)
        assertNamed("daily-summaries", in: try await html())

        try FileManager.default.removeItem(at: newest)
        try FileManager.default.createSymbolicLink(
            at: newest, withDestinationURL: root.appendingPathComponent("nowhere.json"))
        assertNamed("daily-summaries", in: try await html())
    }

    func testALinkedSummariesFolderIsNotCalledNoSummaryYet() async throws {
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: summaries.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: summaries, withDestinationURL: elsewhere)
        let page = try await html()
        assertNamed("daily-summaries", in: page)
        XCTAssertFalse(page.contains("a collect writes one"))
    }

    /// A summary dated past tomorrow is left out on purpose, so it is not one "not read".
    func testAFutureDatedSummaryIsNotCountedAsTheNewest() async throws {
        try writeSummary(day(0))
        try write("{", to: summaries.appendingPathComponent("summary_2099-01-01.json"))
        let page = try await html()
        XCTAssertTrue(attention(page).contains(staleSentence))
        XCTAssertFalse(page.contains("daily-summaries data"))
    }
}
