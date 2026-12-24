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
        // The mobile figures are read by a line of their own under Needs attention.
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any])
        object["mobile"] = ["managed": 2, "unmanaged": 0, "jailbroken": 1]
        try JSONSerialization.data(withJSONObject: object)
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

    /// What the report states from a newest daily summary, and only from one.
    private var summaryFigures: [String] {
        [staleSentence, gapSentence, "jailbreak detected", "Reporting week", "Daily summaries"]
    }

    private func assertStatesNoSummaryFigure(
        _ page: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        for figure in summaryFigures {
            XCTAssertFalse(page.contains(figure), figure, file: file, line: line)
        }
    }

    func testAReadableNewestSummaryStatesItsFiguresAndIsNotNamed() async throws {
        try writeSummary(day(2))
        try writeSummary(day(0))
        let page = try await html()
        for figure in summaryFigures { XCTAssertTrue(page.contains(figure), figure) }
        XCTAssertFalse(page.contains("daily-summaries data"))
        XCTAssertTrue(page.contains("latest \(day(0))"), "the Trends heading's control")
    }

    func testAnUnreadableNewestSummaryStatesNoOlderDaysFigures() async throws {
        try writeSummary(day(2))
        try write("{", to: summaries.appendingPathComponent("summary_\(day(0)).json"))
        let page = try await html()
        assertNamed("daily-summaries", in: page)
        assertStatesNoSummaryFigure(page)
        XCTAssertTrue(page.contains("the newest daily summary could not be read"))
        XCTAssertFalse(page.contains("latest \(day(2))"), "an older day is not the latest")
        XCTAssertTrue(page.contains("newest that could be read \(day(2))"))
        XCTAssertFalse(page.contains("a collect writes one"))
    }

    func testAnOversizedOrLinkedNewestSummaryIsNamed() async throws {
        try writeSummary(day(2))
        let newest = summaries.appendingPathComponent("summary_\(day(0)).json")
        try write(String(repeating: " ", count: SummaryJSONParser.maxSummaryFileBytes + 1),
                  to: newest)
        let oversized = try await html()
        assertNamed("daily-summaries", in: oversized)
        assertStatesNoSummaryFigure(oversized)

        try FileManager.default.removeItem(at: newest)
        try FileManager.default.createSymbolicLink(
            at: newest, withDestinationURL: root.appendingPathComponent("nowhere.json"))
        let linked = try await html()
        assertNamed("daily-summaries", in: linked)
        assertStatesNoSummaryFigure(linked)
    }

    func testANewestSummaryHoldingAnotherDayIsNamed() async throws {
        try writeSummary(day(2))
        try writeSummary(day(5))
        try FileManager.default.moveItem(
            at: summaries.appendingPathComponent("summary_\(day(5)).json"),
            to: summaries.appendingPathComponent("summary_\(day(0)).json"))
        let page = try await html()
        assertNamed("daily-summaries", in: page)
        assertStatesNoSummaryFigure(page)
    }

    func testASummariesPathThatIsAFileIsNotCalledNoSummaryYet() async throws {
        try write("", to: summaries)
        let page = try await html()
        assertNamed("daily-summaries", in: page)
        XCTAssertFalse(page.contains("a collect writes one"))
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

    // MARK: - The Needs attention item

    /// The open "Not read" item's message after a report, nil when nothing is open.
    private func itemAfterAReport() async throws -> String? {
        try await AttentionLog.recording(profile: profile) { _ = try await html() }
        return AttentionLog.openItems(profile: profile)
            .first { $0.code == .snapshotNotRead }?.message
    }

    func testTheItemClearsOnceTheSummaryAndTheFeedAreReadableOrGone() async throws {
        try FileManager.default.createDirectory(
            at: workspace.appendingPathComponent("automation"), withIntermediateDirectories: true)
        let newest = summaries.appendingPathComponent("summary_\(day(0)).json")
        // Typed here, so the Swift 6.1 type checker does not infer each closure from the rest.
        let cases: [(String, () throws -> Void, () throws -> Void)] = [
            ("daily-summaries", { try self.write("{", to: newest) },
             { try self.writeSummary(self.day(0)) }),
            ("daily-summaries", { try self.write("{", to: newest) },
             { try FileManager.default.removeItem(at: newest) }),
            ("daily-summaries", {
                try FileManager.default.removeItem(at: self.summaries)
                try self.write("", to: self.summaries)
             }, { try FileManager.default.removeItem(at: self.summaries) }),
            ("sofa", { try self.write("{", to: self.feed) }, {
                try TestFixtures.copyFile(
                    TestFixtures.dir("sofa/macos_data_feed.json"), to: self.feed)
             }),
            ("sofa", { try self.write("{", to: self.feed) },
             { try FileManager.default.removeItem(at: self.feed) }),
        ]
        for (kind, damage, fix) in cases {
            if kind == "sofa" { try? FileManager.default.removeItem(at: feed) }
            try damage()
            let raised = try await itemAfterAReport()
            XCTAssertEqual(raised?.contains(kind), true, "\(kind): \(raised ?? "no item")")
            try fix()
            let cleared = try await itemAfterAReport()
            XCTAssertNil(cleared, kind)
        }
    }

    // MARK: - SOFA

    private var feed: URL { data.appendingPathComponent("sofa/macos_data_feed.json") }

    func testADamagedSOFAFeedIsNotCalledNotCached() async throws {
        try write("{", to: feed)
        let page = try await html()
        assertNamed("sofa", in: page)
        XCTAssertTrue(page.contains("the SOFA feed cache could not be read"))
        XCTAssertFalse(page.contains("the SOFA feed is not cached"))
    }

    func testADanglingFeedLinkAndALinkedSOFAFolderAreNamed() async throws {
        try FileManager.default.createDirectory(
            at: feed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: feed, withDestinationURL: root.appendingPathComponent("nowhere.json"))
        assertNamed("sofa", in: try await html())

        try FileManager.default.removeItem(at: feed.deletingLastPathComponent())
        let elsewhere = root.appendingPathComponent("feeds", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: feed.deletingLastPathComponent(), withDestinationURL: elsewhere)
        assertNamed("sofa", in: try await html())
    }

    func testOneDamagedPlatformAmongGoodOnesIsNamed() async throws {
        try FileManager.default.createDirectory(
            at: feed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try TestFixtures.copyFile(TestFixtures.dir("sofa/macos_data_feed.json"), to: feed)
        try write("{", to: data.appendingPathComponent("sofa/ios_data_feed.json"))
        let page = try await html()
        assertNamed("sofa", in: page)
        XCTAssertFalse(page.contains("the SOFA feed cache could not be read"))
    }

    func testNoFeedStaysNotCachedAndAScreenReadRecordsNothing() async throws {
        let page = try await html()
        XCTAssertTrue(page.contains("the SOFA feed is not cached"))
        XCTAssertFalse(page.contains("sofa data"))

        try write("{", to: feed)
        BoundedFile.resetSizeRefusals()
        _ = SOFAFeedService.load(dataDir: data, recording: false)
        XCTAssertNil(BoundedFile.refusalSentence(forAnyOf: ["sofa"]))
        _ = SOFAFeedService.load(dataDir: data)
        XCTAssertNotNil(BoundedFile.refusalSentence(forAnyOf: ["sofa"]))
    }

    /// The Mobile Devices, Security Cloud and Fleet screens read the feed through here.
    func testAMobileScreenReadRecordsNoFeedRefusal() throws {
        try write("{", to: feed)
        try save("mobile-devices-list",
                 #"[{"id":"1","name":"iPad","serialNumber":"ABC123"}]"#)
        XCTAssertTrue(MobileFleetService.load(profile: profile).isDetected)
        XCTAssertNil(BoundedFile.refusalSentence(forAnyOf: ["sofa"]))
        _ = MobileFleetService.load(dataDir: data)
        XCTAssertNotNil(BoundedFile.refusalSentence(forAnyOf: ["sofa"]))
    }

    /// The loader's rule: the name is a real day, the same as the day inside.
    func testASummaryForADayThatDoesNotExistIsNamed() async throws {
        try writeSummary("2026-01-05")
        try writeSummary("2026-02-31")
        let page = try await html()
        assertNamed("daily-summaries", in: page)
    }
}
