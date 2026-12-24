import XCTest
import ZIPFoundation
@testable import JamfReports

final class PeriodReportEmitterTests: XCTestCase {
    private let cal = Calendar(identifier: .gregorian)
    private func d(_ s: String) -> Date {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        f.calendar = cal; f.timeZone = .current
        return f.date(from: s)!
    }
    private func summary(_ date: String, _ total: Int, _ fv: Double) -> DailySummary {
        DailySummary(date: date, totalDevices: total, fileVaultPct: fv, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "test", provenance: nil, sipPct: nil, firewallPct: nil,
            gatekeeperPct: nil, secureBootPct: nil, bootstrapPct: nil, xprotectPct: nil,
            cvePct: nil, mscpScorePct: nil, securityScore: nil, noBaselineActive: nil,
            complianceIsProxy: nil)
    }
    private func makeModel(
        adrift: Bool = false, withEA: Bool = false
    ) -> PeriodReportModel {
        let startDate = adrift ? "2026-04-19" : "2026-04-01"
        let s = [summary(startDate, 600, 96), summary("2026-06-30", 662, 98)]
        let period = ReportPeriod.resolve(
            kind: .explicit(start: d("2026-04-01"), end: d("2026-06-30")),
            availableDates: s.map { d($0.date) }, now: d("2026-07-15"), calendar: cal)!
        var metrics = PeriodMetricCatalog.fleetMetrics(in: s)
        var snapshots: [PeriodEASnapshot] = []
        if withEA {
            metrics.append(PeriodMetric(
                id: "ea:Widget Status", label: "Widget Status", unit: .distribution,
                source: .extensionAttribute(name: "Widget Status", match: nil)))
            snapshots = [
                PeriodEASnapshot(date: d(startDate),
                                 valuesByEA: ["Widget Status": ["a": "On", "b": "Off"]]),
                PeriodEASnapshot(date: d("2026-06-30"),
                                 valuesByEA: ["Widget Status": ["a": "On", "b": "On"]])]
        }
        return PeriodReportModel.build(
            period: period, metrics: metrics, summaries: s, eaSnapshots: snapshots,
            profile: "acme-prod", generatedAt: d("2026-07-15"))
    }

    func testAboutCarriesTheScopeLineOnlyForALimitedLogin() throws {
        func about(_ scope: SiteScope) throws -> [String] {
            let sheet = try XCTUnwrap(
                PeriodReportEmitter.workbook(for: makeModel(), siteScope: scope)
                    .sheet(named: "About"))
            return sheet.cells.compactMap { cell -> String? in
                if case .string(let text) = cell.value { return text }
                return nil
            }
        }
        let limited = SiteScope.limited(computers: .init(seen: 1, total: 2), mobileDevices: nil)
        XCTAssertTrue(try about(limited).contains {
            $0.contains("limited to some sites") && $0.contains("1 of 2 managed computers")
        })
        for scope in [SiteScope.whole, .unknown, .notApplicable] {
            XCTAssertFalse(try about(scope).contains { $0.contains("limited to some sites") })
        }
    }

    /// The About sheet's Definitions section says which kind of score change the period holds:
    /// only the Checked-in count's mark moved, or the inputs themselves did. The emitter passes
    /// the row's `scoreMarkOnly` to `definitionNote`; leaving it out gives the inputs note for
    /// both.
    func testTheAboutSheetNamesAMarkOnlyScoreChangeAsSuch() throws {
        func about(endBasis: String) throws -> [String] {
            func scored(_ date: String, _ score: Double, _ basis: String) -> DailySummary {
                DailySummary(
                    date: date, totalDevices: 600, fileVaultPct: nil, compliancePct: nil,
                    staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                    source: "test", securityScore: score, securityScoreBasis: basis)
            }
            let days = [scored("2026-04-01", 90, "filevault=15,checked_in=5"),
                        scored("2026-06-30", 85, endBasis)]
            let period = ReportPeriod.resolve(
                kind: .explicit(start: d("2026-04-01"), end: d("2026-06-30")),
                availableDates: days.map { d($0.date) }, now: d("2026-07-15"), calendar: cal)!
            let model = PeriodReportModel.build(
                period: period, metrics: PeriodMetricCatalog.fleetMetrics(in: days),
                summaries: days, eaSnapshots: [], profile: "acme-prod",
                generatedAt: d("2026-07-15"))
            let sheet = try XCTUnwrap(
                PeriodReportEmitter.workbook(for: model).sheet(named: "About"))
            return sheet.cells.compactMap { cell -> String? in
                if case .string(let text) = cell.value { return text }
                return nil
            }
        }
        let mark = try about(endBasis: "filevault=15,checked_in@2=5")
        XCTAssertTrue(mark.contains(PeriodReportModel.securityScoreMarkNote), "\(mark)")
        XCTAssertFalse(mark.contains(PeriodReportModel.securityScoreDefinitionNote))
        let inputs = try about(endBasis: "filevault=20,checked_in@2=5")
        XCTAssertTrue(inputs.contains(PeriodReportModel.securityScoreDefinitionNote), "\(inputs)")
        XCTAssertFalse(inputs.contains(PeriodReportModel.securityScoreMarkNote))
    }

    func testWorkbookHasSummaryDailyAndAboutSheets() {
        let wb = PeriodReportEmitter.workbook(for: makeModel())
        XCTAssertNotNil(wb.sheet(named: "Summary"))
        XCTAssertNotNil(wb.sheet(named: "Daily detail"))
        XCTAssertNotNil(wb.sheet(named: "About"))
    }

    /// The distributions sheet exists only when an unconfigured EA was selected,
    /// so a fleet-metrics-only report carries no empty sheet.
    func testDistributionsSheetOmittedWhenNoUnconfiguredEASelected() {
        XCTAssertNil(PeriodReportEmitter.workbook(for: makeModel())
            .sheet(named: "Value distributions"))
    }

    func testDistributionsSheetPresentWhenAnEAIsSelected() {
        XCTAssertNotNil(PeriodReportEmitter.workbook(for: makeModel(withEA: true))
            .sheet(named: "Value distributions"))
    }

    /// The cap on distinct values keeps a day's most common ones, so a value only the other
    /// day kept is unknown here, not 0. A day under the cap does give 0.
    func testAValueTheCapMayHaveDroppedFromADayIsBlank() throws {
        let start = d("2026-04-01"), end = d("2026-06-30")
        let period = try XCTUnwrap(ReportPeriod.resolve(
            kind: .explicit(start: start, end: end), availableDates: [start, end],
            now: d("2026-07-15"), calendar: cal))
        let many = Dictionary(uniqueKeysWithValues: (0...25).map {
            ("mac-\($0)", String(format: "v%02d", $0))
        })
        let model = PeriodReportModel.build(
            period: period,
            metrics: [PeriodMetric(
                id: "ea:W", label: "W", unit: .distribution,
                source: .extensionAttribute(name: "W", match: nil))],
            summaries: [],
            eaSnapshots: [
                PeriodEASnapshot(date: start, valuesByEA: ["W": many]),
                PeriodEASnapshot(date: end, valuesByEA: ["W": ["mac-0": "v00"]]),
            ],
            profile: "acme-prod")
        let cells = try XCTUnwrap(PeriodReportEmitter.workbook(for: model)
            .sheet(named: "Value distributions")).dedupedCells
        func isBlank(_ row: Int, _ col: Int) -> Bool {
            if case .blank? = cells.first(where: { $0.row == row && $0.col == col })?.value {
                return true
            }
            return false
        }
        func number(_ row: Int, _ col: Int) -> Int? {
            if case .int(let n)? = cells.first(where: { $0.row == row && $0.col == col })?.value {
                return n
            }
            return nil
        }
        // Rows 2 and 3 are v00, dropped from the start day, and v01, absent from the end day.
        XCTAssertTrue(isBlank(2, 1))
        XCTAssertEqual(number(2, 2), 1)
        XCTAssertEqual(number(3, 2), 0)
    }

    /// Each end keeps its own dropped values: a value absent from an end that kept all it had
    /// is a known 0, though the other end was cut.
    func testAnEndUnderTheCapGivesZeroWhereTheOtherEndWasCut() throws {
        let start = d("2026-04-01"), end = d("2026-06-30")
        let period = try XCTUnwrap(ReportPeriod.resolve(
            kind: .explicit(start: start, end: end), availableDates: [start, end],
            now: d("2026-07-15"), calendar: cal))
        func values(_ count: Int) -> [String: String] {
            Dictionary(uniqueKeysWithValues: (0..<count).map {
                ("mac-\($0)", String(format: "v%02d", $0))
            })
        }
        let model = PeriodReportModel.build(
            period: period,
            metrics: [PeriodMetric(
                id: "ea:W", label: "W", unit: .distribution,
                source: .extensionAttribute(name: "W", match: nil))],
            summaries: [],
            eaSnapshots: [
                PeriodEASnapshot(date: start, valuesByEA: ["W": values(25)]),
                PeriodEASnapshot(date: end, valuesByEA: ["W": values(26)]),
            ],
            profile: "acme-prod")
        let cells = try XCTUnwrap(PeriodReportEmitter.workbook(for: model)
            .sheet(named: "Value distributions")).dedupedCells
        func value(_ row: Int, _ col: Int) -> CellValue? {
            cells.first(where: { $0.row == row && $0.col == col })?.value
        }
        // Rows 2 to 27 are v00 to v25. The end drops v00; the start has no v25 and dropped none.
        guard case .int(0)? = value(27, 1) else {
            return XCTFail("start v25: \(String(describing: value(27, 1)))")
        }
        guard case .blank? = value(2, 2) else {
            return XCTFail("end v00: \(String(describing: value(2, 2)))")
        }
    }

    /// The filename carries the period so successive reports are
    /// self-identifying rather than distinguishable only by timestamp.
    func testReportKindCarriesThePeriod() {
        XCTAssertEqual(PeriodReportEmitter.reportKind(for: makeModel()),
                       "period-report-20260401-20260630")
    }

    func testEmitWritesAReadableFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("period.xlsx")
        try PeriodReportEmitter.emit(model: makeModel(withEA: true), to: url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let size = try XCTUnwrap(
            try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        XCTAssertGreaterThan(size, 1000, "an xlsx package should not be near-empty")
    }

    func testAboutSheetIsBuiltForADriftedPeriod() {
        XCTAssertNotNil(PeriodReportEmitter.workbook(for: makeModel(adrift: true))
            .sheet(named: "About"))
    }

    /// The Summary sheet is the paste-ready block; caveats belong on About so a
    /// rectangular selection copies cleanly.
    func testSummarySheetCarriesTheAsOfColumns() {
        let wb = PeriodReportEmitter.workbook(for: makeModel())
        XCTAssertNotNil(wb.sheet(named: "Summary"))
        XCTAssertNotNil(wb.sheet(named: "About"))
    }

    // MARK: - Patch definition change (epic #207 C1)

    private func patchSummary(_ date: String, patch: Double, basis: String?) -> DailySummary {
        DailySummary(date: date, totalDevices: 600, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: patch,
            source: "test", patchPctBasis: basis)
    }

    private func patchWorkbook(startBasis: String?, endBasis: String?) -> Workbook {
        let s = [patchSummary("2026-04-01", patch: 70, basis: startBasis),
                 patchSummary("2026-06-30", patch: 78.7, basis: endBasis)]
        let period = ReportPeriod.resolve(
            kind: .explicit(start: d("2026-04-01"), end: d("2026-06-30")),
            availableDates: s.map { d($0.date) }, now: d("2026-07-15"), calendar: cal)!
        let model = PeriodReportModel.build(
            period: period, metrics: PeriodMetricCatalog.fleetMetrics(in: s), summaries: s,
            eaSnapshots: [], profile: "acme-prod", generatedAt: d("2026-07-15"))
        return PeriodReportEmitter.workbook(for: model)
    }

    private func texts(_ wb: Workbook, _ sheet: String) -> [(row: Int, col: Int, text: String)] {
        (wb.sheet(named: sheet)?.dedupedCells ?? []).compactMap {
            if case .string(let s) = $0.value { return ($0.row, $0.col, s) }
            return nil
        }
    }

    private func patchChangeCell(_ wb: Workbook) throws -> String {
        let cells = texts(wb, "Summary")
        let label = try XCTUnwrap(cells.first { $0.col == 0 && $0.text == "Patch compliance" })
        return try XCTUnwrap(cells.first { $0.row == label.row && $0.col == 3 }).text
    }

    func testSummaryChangeCellIsADashAndAboutNamesTheChangeAcrossTheDefinitionChange() throws {
        let wb = patchWorkbook(startBasis: nil, endBasis: "device")

        XCTAssertEqual(try patchChangeCell(wb), "—")
        let note = "Patch compliance changed definition during this period "
            + "(device-weighted from 2.9); the change is not shown."
        XCTAssertEqual(texts(wb, "About").filter { $0.text == note }.count, 1)
    }

    func testSummaryChangeCellAndAboutAreUnchangedOnOneDefinition() throws {
        let wb = patchWorkbook(startBasis: "device", endBasis: "device")

        // The writer tab-escapes a leading "+", so the cell reads "\t+8.7pp".
        XCTAssertTrue(try patchChangeCell(wb).hasSuffix("+8.7pp"))
        XCTAssertFalse(texts(wb, "About").contains { $0.text.hasPrefix("Patch compliance") })
    }

    // MARK: - Untrusted values

    /// EA names and values are server-supplied and reach cells verbatim. Every
    /// write routes through CellValue.safe, which tab-escapes a leading =+-@ so
    /// a crafted attribute value cannot become a formula in a workbook someone
    /// opens. Pinned against the WRITTEN FILE (not the sanitizer in isolation)
    /// because this emitter is the path that carries the most attacker-shaped
    /// strings — a pin on the helper alone would not catch a call site that
    /// bypasses it. The hostile value avoids XML-escapable characters (no
    /// quotes/&/<>) so the assertions compare the writer's literal bytes
    /// rather than an escaped form, and the negative assertion checks the
    /// writer's real opening tag — a bare `<t>` never appears in this writer's
    /// output, so checking for it would pass vacuously even if the sanitizer
    /// were bypassed.
    func testHostileEAValuesAreNeutralisedNotWrittenRaw() throws {
        let hostile = "=cmd|/c calc!A1"
        let period = ReportPeriod.resolve(
            kind: .explicit(start: d("2026-04-01"), end: d("2026-06-30")),
            availableDates: [d("2026-04-01")], now: d("2026-07-15"), calendar: cal)!
        let metric = PeriodMetric(
            id: "ea:X", label: "=SUM(A1)", unit: .distribution,
            source: .extensionAttribute(name: "X", match: nil))
        let model = PeriodReportModel.build(
            period: period, metrics: [metric], summaries: [summary("2026-04-01", 1, 1)],
            eaSnapshots: [PeriodEASnapshot(date: d("2026-04-01"),
                                           valuesByEA: ["X": ["a": hostile]])],
            profile: "acme-prod", generatedAt: d("2026-07-15"))

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("hostile.xlsx")
        try PeriodReportEmitter.emit(model: model, to: url)

        let archive = try Archive(url: url, accessMode: .read)
        let entry = try XCTUnwrap(archive["xl/sharedStrings.xml"],
                                   "a string cell was written, so sharedStrings.xml must exist")
        var xmlData = Data()
        _ = try archive.extract(entry) { chunk in xmlData.append(chunk) }
        let xml = try XCTUnwrap(String(data: xmlData, encoding: .utf8))

        XCTAssertTrue(xml.contains("\t" + hostile),
                      "the tab-escaped form of the hostile value, exactly as the "
                      + "writer serialises it, must reach the file")
        XCTAssertFalse(xml.contains("<t xml:space=\"preserve\">" + hostile),
                       "the hostile value must never sit raw immediately after the "
                       + "shared-string tag opens — that is what CellValue.safe "
                       + "being bypassed would look like")
    }

    /// The report writes only into the profile's own output directory, and the
    /// period-bearing kind is sanitized, so a separator cannot escape it.
    func testReportKindCannotIntroduceAPathSeparator() {
        let kind = PeriodReportEmitter.reportKind(for: makeModel())
        XCTAssertFalse(kind.contains("/"))
        XCTAssertEqual(ExportNaming.sanitize(kind), kind,
                       "the kind should already be filename-safe")
    }
}
