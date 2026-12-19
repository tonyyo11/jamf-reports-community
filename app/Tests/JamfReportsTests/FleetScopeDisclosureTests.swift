import Foundation
import XCTest
@testable import JamfReports

/// Where the report and its neighbours say what the scope left out (spec Design 7), over the
/// fleet-scope fixture (30 Macs: 4 unmanaged, 2 with no managed state; 10 mobile devices, 2
/// unmanaged): the workbook, the log line, the alert, the model's prompt. The note is one string
/// built once, so each surface is compared to the summary's own marker.
final class FleetScopeDisclosureTests: XCTestCase {

    private var root: URL!
    private var dataDir: URL!

    private static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    private let on = "devices:\n  exclude_unmanaged: true\n"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-ScopeNote-\(UUID().uuidString)", isDirectory: true)
        dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for kind in ["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"] {
            let object = try JSONSerialization.jsonObject(
                with: Data(contentsOf: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json")))
            let target = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let stamp = GoldenFleetClock.stamp(Self.day.addingTimeInterval(-3600))
            try JSONSerialization.data(withJSONObject: object)
                .write(to: target.appendingPathComponent("\(kind)_\(stamp).json"))
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func summary(config yaml: String) throws -> DailySummary {
        let summariesDir = root.appendingPathComponent("summaries", isDirectory: true)
        try? FileManager.default.removeItem(at: summariesDir)
        let engine = ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
        XCTAssertEqual(
            engine.emitSummaryJSON(
                summariesDir: summariesDir,
                liveKinds: ["computers", "security", "mobile-devices-list"], day: Self.day),
            .wrote)
        let file = summariesDir.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: Self.day)).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    private func written(config yaml: String) throws -> (CoreDashboard, Workbook) {
        let workbook = Workbook()
        let dash = CoreDashboard(
            config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir, workbook: workbook,
            now: Self.day)
        for (_, write) in dash.sheetPlan { try? write() }
        return (dash, workbook)
    }

    private func texts(_ name: String, in book: Workbook) -> [String] {
        (book.sheet(named: name)?.dedupedCells ?? []).compactMap {
            if case .string(let text) = $0.value { text } else { nil }
        }
    }

    // MARK: Workbook

    func testTheWorkbookSaysWhatTheSummaryRecords() throws {
        let kept = try summary(config: on)
        let marker = try XCTUnwrap(kept.fleetScope)
        let (dash, book) = try written(config: on)
        let macLines = try XCTUnwrap(dash.scopeNote).sentences.prefix {
            $0.contains("Mac") || $0.contains("Outreach")
        }
        XCTAssertTrue(macLines.contains("1 of them has no Jamf binary and stays under Outreach."))
        // The marker does not record the Macs the join could not tie to a flag; the run's note
        // does. Every Mac of the fixture has a Jamf ID of its own, so the join places them all,
        // and the three its `security` rows cannot tie (Macs 7 and 8 share a serial, Mac 9 has
        // none) are the only ones it names.
        let recorded = try XCTUnwrap(FleetScopeNote(recorded: marker, hasMobile: true)).sentences
            .prefix { $0.contains("Mac") || $0.contains("Outreach") }.map { $0 }
        XCTAssertEqual(
            Array(macLines).filter { !$0.contains("could not be matched") }, recorded)
        XCTAssertEqual(
            Array(macLines).filter { $0.contains("could not be matched") },
            ["3 Macs could not be matched by serial or Jamf ID and are counted."])
        let text = try XCTUnwrap(dash.scopeNoteText)
        XCTAssertTrue(text.contains("\(try XCTUnwrap(marker.macsLeftOut)) unmanaged Macs are left out"))
        XCTAssertTrue(text.contains("2 unmanaged mobile devices are left out"))
        for sheet in ["Executive Summary", "Cover"] {
            XCTAssertTrue(texts(sheet, in: book).contains(text), "\(sheet) carries the note")
        }
        XCTAssertTrue(texts("Security Posture", in: book).contains(text), "under the title")
    }

    func testOnlyTheSheetsThatFollowTheScopeCarryTheNote() throws {
        let (dash, book) = try written(config: on)
        let text = try XCTUnwrap(dash.scopeNoteText)
        let carrying = Set(book.worksheets.filter { texts($0.name, in: book).contains(text) }.map(\.name))
        let allowed: Set<String> = [
            "Executive Summary", "Cover", "Security Posture", "Device Compliance",
            "Mobile Fleet Summary", "Mobile Inventory", "Check-in Health", "Active Devices",
            "Device Security State", "Mobile Supervision Status", "Compliance Posture",
        ]
        XCTAssertFalse(carrying.isEmpty)
        XCTAssertTrue(carrying.isSubset(of: allowed), "\(carrying.subtracting(allowed))")
    }

    func testTheSwitchOffWritesNoNoteAnywhere() throws {
        let (dash, book) = try written(config: "")
        XCTAssertNil(dash.scopeNote)
        XCTAssertNil(dash.scopeNoteText)
        for sheet in book.worksheets {
            XCTAssertFalse(
                texts(sheet.name, in: book).contains { $0.contains("left out of these figures") },
                sheet.name)
        }
    }
}

// MARK: - Disclosure on the other surfaces

extension FleetScopeDisclosureTests {

    private func day(
        _ scope: RecordedFleetScope?, mobileUnmanaged: Int = 0
    ) throws -> DailySummary {
        let summary = DailySummary(
            date: "2026-12-17", totalDevices: 26, fileVaultPct: 90, compliancePct: 80,
            staleCount: 3, osCurrentPct: 70, crowdstrikePct: 60, patchPct: 50,
            source: "jamf-cli", mobile: MobileSummary(managed: 8, unmanaged: mobileUnmanaged))
        return try scope.map { try summary.recording($0) } ?? summary
    }

    private var marker: RecordedFleetScope {
        RecordedFleetScope(
            key: RecordedFleetScope.unmanagedOut, macsKey: RecordedFleetScope.unmanagedOut,
            mobileKey: RecordedFleetScope.unmanagedOut, securityWholeFleet: false,
            macsLeftOut: 4, mobileLeftOut: 2, macsUnknown: 2, mobileUnknown: 0)
    }

    func testTheInsightInputCarriesTheEnglishNoteAndNoMisleadingUnmanagedMobileZero() throws {
        let scoped = FleetInsightInput.fleet(current: try day(marker), previous: nil)
        XCTAssertTrue(scoped.notes.contains {
            $0.contains("4 unmanaged Macs are left out of these figures.")
        })
        XCTAssertFalse(scoped.facts.contains { $0.label == "Unmanaged mobile devices" },
                       "built over the kept devices it would read 0")
        let whole = FleetInsightInput.fleet(current: try day(nil, mobileUnmanaged: 3), previous: nil)
        XCTAssertFalse(whole.notes.contains { $0.contains("left out") })
        XCTAssertTrue(whole.facts.contains { $0.label == "Unmanaged mobile devices" })
    }

    func testTheNarrativePromptNamesTheScopeFirstAndOnlyWithTheSwitchOn() throws {
        var metrics = CoreDashboard.ExecutiveSummaryMetrics()
        metrics.totalDevices = 26
        XCTAssertFalse(ReportNarrativeInput(metrics: metrics).promptContext().contains("Scope:"))
        metrics.scopeNote = "4 unmanaged Macs are left out of these figures."
        let lines = ReportNarrativeInput(metrics: metrics).promptContext().split(separator: "\n")
        XCTAssertEqual(lines[1], "- Scope: 4 unmanaged Macs are left out of these figures.")
    }

    func testAnAlertOnAScopedDaySaysSoBesideTheValueAndKeepsItsDedupKey() throws {
        let rule = AlertRule(
            metric: "stale_count", when: "above", threshold: 1, lookbackDays: nil)
        let scoped = MetricAlertEvaluator.evaluate(rules: [rule], current: try day(marker), prior: nil)
        let whole = MetricAlertEvaluator.evaluate(rules: [rule], current: try day(nil), prior: nil)
        let hit = try XCTUnwrap(scoped.first)
        XCTAssertTrue(hit.message.hasSuffix("(4 unmanaged left out)"), hit.message)
        XCTAssertFalse(try XCTUnwrap(whole.first).message.contains("unmanaged"))
        XCTAssertEqual(
            MetricAlertEvaluator.dedupKey(for: hit),
            MetricAlertEvaluator.dedupKey(for: try XCTUnwrap(whole.first)))
    }

    func testTheRunLogGetsOneInfoLineOnlyWithTheSwitchOn() throws {
        for (yaml, expected) in [(on, true), ("", false)] {
            let lines = LineBox()
            let engine = ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
            _ = engine.emitSummaryJSON(
                summariesDir: root.appendingPathComponent("log-\(expected)"),
                liveKinds: ["computers", "security", "mobile-devices-list"], day: Self.day,
                onLine: { lines.append($0.text) })
            XCTAssertEqual(
                lines.all.contains { $0 == "[info] unmanaged devices left out: Macs 4, mobile 2; kept with no managed state: Macs 2; of the Macs, no Jamf binary: 1" },
                expected, "\(lines.all)")
        }
    }

    func testTheHtmlReportHasTheStripOnlyWithTheSwitchOn() throws {
        for (yaml, expected) in [(on, true), ("", false)] {
            let report = HtmlReport(
                config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir,
                now: Self.day)
            let strip = report.scopeStrip(report.loadInputs(for: Set(SectionID.allCases)))
            XCTAssertEqual(strip.contains("unmanaged Macs are left out of these figures"), expected)
            XCTAssertEqual(strip.isEmpty, !expected)
        }
    }
}

private final class LineBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
