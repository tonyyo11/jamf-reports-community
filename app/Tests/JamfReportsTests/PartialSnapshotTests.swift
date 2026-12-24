import XCTest
@testable import JamfReports

/// A cut-off `ea-results` file keeps the rows before the cut, so every figure read from it is a
/// part of the fleet. Each place one shows says so, and the daily summary records none of them.
final class PartialSnapshotTests: XCTestCase {

    private var root: URL!
    private var dataDir: URL!

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    private static let cutNote = "the ea-results snapshot is cut off: only 6 rows were read"

    private static let yaml = """
        security_agents:
          - name: Falcon
            column: Falcon State
            connected_value: connected
        compliance:
          enabled: true
          failures_count_column: Failed Count
          baseline_label: Base
        custom_eas:
          - name: Falcon State
            column: Falcon State
            type: text
          - name: Flag
            column: Flag
            type: boolean
          - name: Disk Pct
            column: Disk Pct
            type: percentage
          - name: App Version
            column: App Version
            type: version
          - name: Cert Date
            column: Cert Date
            type: date
          - name: Missing
            column: No Such Column
            type: text
        """

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-partial-\(UUID().uuidString)", isDirectory: true)
        dataDir = root.appendingPathComponent("data", isDirectory: true)
        try save("computers", #"[{"id":"1","general":{"name":"mac-1"}},"#
            + #"{"id":"2","general":{"name":"mac-2"}},{"id":"3","general":{"name":"mac-3"}}]"#)
        // The summary writes a day only with a device total.
        try save("security", #"[{"section":"summary","data":{"total_devices":3}}]"#)
        // Cut mid-way through its seventh row.
        try save("ea-results", #"[{"device":"mac-1","ea_name":"Falcon State","value":"connected"},"#
            + #"{"device":"mac-2","ea_name":"Failed Count","value":"0"},"#
            + #"{"device":"mac-1","ea_name":"Flag","value":"true"},"#
            + #"{"device":"mac-1","ea_name":"Disk Pct","value":"80"},"#
            + #"{"device":"mac-1","ea_name":"App Version","value":"1.2"},"#
            + #"{"device":"mac-1","ea_name":"Cert Date","value":"2026-12-30"},"#
            + #"{"device":"mac-3","ea_na"#)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDownWithError() throws {
        BoundedFile.resetSizeRefusals()
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func save(_ kind: String, _ text: String) throws {
        let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent("\(kind)_20261220T080000.json"))
    }

    private func config() throws -> ReportConfig { try ConfigLoader.loadFromString(Self.yaml) }

    private func texts(_ name: String, in book: Workbook) -> [String] {
        (book.sheet(named: name)?.dedupedCells ?? []).compactMap {
            if case .string(let text) = $0.value { text } else { nil }
        }
    }

    func testTheHTMLReportSaysItsAgentFiguresCameFromACutOffFile() async throws {
        let lines = Lines()
        let out = root.appendingPathComponent("report.html")
        try await ReportEngine.generateHTML(
            config: try config(), dataDir: dataDir, outputURL: out,
            workspace: try WorkspaceID(validating: "partial"), locateJamfCLI: { nil },
            onLine: lines.add)
        let html = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(html.contains("The ea-results snapshot is cut off: only 6 rows were read"), html)
        XCTAssertTrue(html.contains("Falcon on 33%, partial snapshot"), "section summary")
        XCTAssertTrue(
            html.contains("% (partial snapshot)."), "the needs-attention line on agents")
        XCTAssertTrue(
            lines.all.contains("[warn] \(Self.cutNote): the figures from it are partial"),
            "\(lines.all)")
    }

    func testEveryWorkbookTabFromTheFileSaysItIsCutOff() throws {
        let book = Workbook()
        let core = CoreDashboard(
            config: try config(), dataDir: dataDir, workbook: book)
        try core.writeEACoverage()
        try core.writeMSCPCompliance()
        BoundedFile.resetSizeRefusals()
        let eaSheets = try XCTUnwrap(
            EASheets.load(config: try config(), workbook: book, dataDir: dataDir))
        let written = eaSheets.writeAll(sheets: SheetsConfig())
        XCTAssertEqual(written.count, 6, "five typed tabs and EA Warnings: \(written)")
        for name in ["EA Coverage", "mSCP Compliance"] + written {
            XCTAssertTrue(
                texts(name, in: book).contains { $0.contains(Self.cutNote) },
                "\(name): \(texts(name, in: book))")
        }
    }

    func testTheDailySummaryRecordsNoFigureFromACutOffFile() throws {
        let summaries = root.appendingPathComponent("summaries", isDirectory: true)
        let lines = Lines()
        let engine = ReportEngine(config: try config(), dataDir: dataDir)
        let day = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-12-20"))
        XCTAssertEqual(
            engine.emitSummaryJSON(summariesDir: summaries, day: day, onLine: lines.add), .wrote)
        let file = summaries.appendingPathComponent("summary_2026-12-20.json")
        let summary = try SummaryJSONParser.decode(Data(contentsOf: file))
        XCTAssertNil(summary.crowdstrikePct)
        XCTAssertNil(summary.securityAgentCoverage)
        XCTAssertNil(summary.mscpBands)
        XCTAssertTrue(
            lines.all.contains(
                "[warn] \(Self.cutNote): today's summary records no figure from it"),
            "\(lines.all)")
    }

    func testACutOffRunKeepsTheScoreTheDayAlreadyHas() throws {
        let summaries = root.appendingPathComponent("summaries", isDirectory: true)
        let day = try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-12-20"))
        let engine = ReportEngine(config: try config(), dataDir: dataDir)
        func today() throws -> DailySummary {
            let file = summaries.appendingPathComponent("summary_2026-12-20.json")
            return try SummaryJSONParser.decode(Data(contentsOf: file))
        }
        try save("security", #"[{"section":"summary","data":"#
            + #"{"total_devices":3,"filevault_encrypted":3}}]"#)
        let row = #"{"device":"mac-1","ea_name":"Falcon State","value":"connected"}"#
        // The morning's run reads the results whole, so its score counts the agent.
        try save("ea-results", "[\(row)]")
        XCTAssertEqual(engine.emitSummaryJSON(summariesDir: summaries, day: day), .wrote)
        let morning = try today()
        XCTAssertNotNil(morning.securityScore)

        BoundedFile.resetSizeRefusals()
        try save("ea-results", "[\(row),{\"dev")
        XCTAssertEqual(
            engine.emitSummaryJSON(summariesDir: summaries, liveKinds: ["security"], day: day),
            .wrote)
        XCTAssertEqual(try today().securityScore, morning.securityScore)
        XCTAssertEqual(try today().securityScoreBasis, morning.securityScoreBasis)
    }

    /// Only `ea-results` records that it was cut off, so the day's score is kept by what the
    /// run could measure, not by what it noted about a file.
    func testALaterRunThatCannotMeasureAListedFactorKeepsTheDaysScore() throws {
        let score = try scoreRuns(yaml: """
            security_policy:
              score_factors:
                - factor: filevault
                  weight: 15
                - factor: secure_boot
                  weight: 5
            """)
        try save("security", score.security(encrypted: 3))
        try save("computers", #"[{"id":"1","security":{"secureBootLevel":"MEDIUM_SECURITY"}}]"#)
        let morning = try score.run()
        XCTAssertEqual(morning.securityScoreBasis, "filevault=15,secure_boot=5", "the control")

        try save("computers", #"[{"id":"1","security":{"secureBoot"#)
        BoundedFile.resetSizeRefusals()
        let lines = Lines()
        let later = try score.run(liveKinds: ["security"], onLine: { lines.add($0) })
        XCTAssertEqual(later.securityScore, morning.securityScore)
        XCTAssertEqual(later.securityScoreBasis, morning.securityScoreBasis)
        XCTAssertTrue(
            lines.all.contains { $0.hasPrefix("[warn]") && $0.contains("secure_boot") },
            "the run log says the earlier score stands: \(lines.all)")
    }

    /// The day's score stands only when a factor the config still lists went unmeasured.
    func testALaterScoreIsWrittenWhenNoFactorWasLost() throws {
        let one = """
            security_policy:
              score_factors:
                - factor: filevault
                  weight: 15
            """
        let two = one + """

                - factor: sip
                  weight: 10
            """
        let narrow = try scoreRuns(yaml: one)
        let wide = try scoreRuns(yaml: two)
        try save("security", narrow.security(encrypted: 3))
        let morning = try narrow.run()

        try save("security", narrow.security(encrypted: 2))
        let same = Lines()
        let newer = try narrow.run(liveKinds: ["security"], onLine: { same.add($0) })
        XCTAssertNotEqual(newer.securityScore, morning.securityScore, "same factors")
        XCTAssertFalse(same.all.contains { $0.contains("earlier score") }, "\(same.all)")

        let added = try wide.run(liveKinds: ["security"])
        XCTAssertEqual(added.securityScoreBasis, "filevault=15,sip=10", "a factor added")

        let lines = Lines()
        let removed = try narrow.run(liveKinds: ["security"], onLine: { lines.add($0) })
        XCTAssertFalse(lines.all.contains { $0.contains("earlier score") }, "\(lines.all)")
        XCTAssertEqual(removed.securityScoreBasis, "filevault=15", "a factor removed")

        // Weight 0 switches a factor off, which is not losing it.
        _ = try wide.run(liveKinds: ["security"])
        let zero = try scoreRuns(
            yaml: two.replacingOccurrences(of: "weight: 10", with: "weight: 0"))
        let off = Lines()
        let zeroed = try zero.run(liveKinds: ["security"], onLine: { off.add($0) })
        XCTAssertFalse(off.all.contains { $0.contains("earlier score") }, "\(off.all)")
        XCTAssertEqual(zeroed.securityScoreBasis, "filevault=15", "a factor switched off")
    }

    /// A weight edited between the day's runs does not hide that a factor went unmeasured.
    func testAnEditedWeightStillKeepsTheDaysScoreWhenAFactorIsLost() throws {
        func yaml(_ weight: Int) -> String {
            "security_policy:\n  score_factors:\n    - factor: filevault\n      weight: 15\n"
                + "    - factor: secure_boot\n      weight: \(weight)\n"
        }
        let before = try scoreRuns(yaml: yaml(5))
        let after = try scoreRuns(yaml: yaml(7))
        try save("security", before.security(encrypted: 3))
        try save("computers", #"[{"id":"1","security":{"secureBootLevel":"MEDIUM_SECURITY"}}]"#)
        let morning = try before.run()

        try save("computers", #"[{"id":"1","security":{"secureBoot"#)
        BoundedFile.resetSizeRefusals()
        let lines = Lines()
        let later = try after.run(liveKinds: ["security"], onLine: { lines.add($0) })
        XCTAssertTrue(lines.all.contains { $0.contains("secure_boot") }, "\(lines.all)")
        XCTAssertEqual(later.securityScore, morning.securityScore)
        XCTAssertEqual(later.securityScoreBasis, "filevault=15,secure_boot=5")
    }

    /// Runs of one day's summary under `yaml`, each returning the day as then stored.
    private func scoreRuns(yaml: String) throws -> ScoreRuns {
        ScoreRuns(
            engine: ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir),
            summaries: root.appendingPathComponent("summaries", isDirectory: true),
            day: try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: "2026-12-20")))
    }

    private struct ScoreRuns {
        let engine: ReportEngine
        let summaries: URL
        let day: Date

        func security(encrypted: Int) -> String {
            #"[{"section":"summary","data":{"total_devices":3,"sip_enabled":3,"#
                + #""filevault_encrypted":\#(encrypted)}}]"#
        }

        func run(
            liveKinds: Set<String>? = nil,
            onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
        ) throws -> DailySummary {
            _ = engine.emitSummaryJSON(
                summariesDir: summaries, liveKinds: liveKinds, day: day, onLine: onLine)
            let file = summaries.appendingPathComponent("summary_2026-12-20.json")
            return try SummaryJSONParser.decode(Data(contentsOf: file))
        }
    }

    func testTheSecurityScoreMeasuresNothingFromACutOffFile() {
        let sources = SecurityScoreInputs.load(
            dataDir: dataDir,
            factors: [SecurityScoreFactor(.agent, weight: 1, target: "Falcon")],
            computerDates: nil)
        XCTAssertNil(sources.eaRows)
        XCTAssertEqual(BoundedFile.allPartialReads.map(\.kind), ["ea-results"])
    }

    func testThePeriodReportTakesNoValueFromACutOffFile() throws {
        let data = try Data(contentsOf: dataDir
            .appendingPathComponent("ea-results/ea-results_20261220T080000.json"))
        XCTAssertNotNil(EAResultRow.decodeSnapshot(data).rows, "the rows before the cut")
        XCTAssertNil(PeriodEAReader.snapshot(from: data, at: Date()))
    }

    /// A day with only a cut-off file has no reading: its cells are empty, never 0 or the
    /// other day's figure.
    func testThePeriodReportLeavesACutOffDaysCellsEmpty() throws {
        let data = try Data(contentsOf: dataDir
            .appendingPathComponent("ea-results/ea-results_20261220T080000.json"))
        let calendar = Calendar(identifier: .gregorian)
        let start = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 20)))
        let end = try XCTUnwrap(
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 21)))
        let period = try XCTUnwrap(ReportPeriod.resolve(
            kind: .explicit(start: start, end: end), availableDates: [start, end],
            now: end.addingTimeInterval(86_400), calendar: calendar))
        func metric(_ id: String, _ unit: PeriodMetric.Unit, match: String?) -> PeriodMetric {
            PeriodMetric(
                id: id, label: id, unit: unit,
                source: .extensionAttribute(name: "Falcon State", match: match))
        }
        let whole = PeriodEASnapshot(
            date: end, valuesByEA: ["Falcon State": ["mac-1": "connected"]])
        let model = PeriodReportModel.build(
            period: period,
            metrics: [
                metric("running", .count, match: "connected"),
                metric("values", .distribution, match: nil),
            ],
            summaries: [],
            eaSnapshots: [PeriodEAReader.snapshot(from: data, at: start), whole]
                .compactMap { $0 },
            profile: "partial")
        let book = PeriodReportEmitter.workbook(for: model)
        func cell(_ sheet: String, _ row: Int, _ col: Int) throws -> String {
            let value = try XCTUnwrap(book.sheet(named: sheet)?.dedupedCells
                .first { $0.row == row && $0.col == col }?.value)
            switch value {
            case .blank: return ""
            case .string(let text): return text
            case .int(let number): return "\(number)"
            default: return "\(value)"
            }
        }
        XCTAssertEqual(try (1...3).map { try cell("Summary", 4, $0) }, ["—", "1", "—"])
        XCTAssertEqual(try (0...2).map { try cell("Value distributions", 2, $0) },
                       ["connected", "", "1"])
    }

    func testTheChartsTabSaysItsFiguresAreFromACutOffFile() throws {
        let book = Workbook()
        let engine = ReportEngine(config: try config(), dataDir: dataDir)
        engine.renderChartSheet(
            workbook: book,
            summariesDir: root.appendingPathComponent("none", isDirectory: true))
        XCTAssertTrue(
            texts("Charts", in: book).contains { $0.contains(Self.cutNote) },
            "\(texts("Charts", in: book))")
    }

    func testTheComplianceTrendTabSaysADayIsFromACutOffFile() throws {
        let book = Workbook()
        try CoreDashboard(config: try config(), dataDir: dataDir, workbook: book)
            .writeComplianceTrend()
        XCTAssertTrue(
            texts("Compliance Trend", in: book).contains { $0.contains("from a cut-off file") },
            "\(texts("Compliance Trend", in: book))")
    }

    /// The day was read whole first; a later cut-off collect does not replace that figure.
    func testACutOffFileDoesNotReplaceAWholeFilesPoint() throws {
        let baseline = try XCTUnwrap(config().compliance?.resolvedBaselines.first)
        let rows = (1...3).map {
            #"{"device":"mac-\#($0)","ea_name":"Failed Count","value":"0"}"#
        }.joined(separator: ",")
        try Data("[\(rows)]".utf8).write(to: dataDir
            .appendingPathComponent("ea-results/ea-results_20261220T070000.json"))
        let point = try XCTUnwrap(MSCPChartDataBuilder.buildSeries(
            baseline: baseline, dataDir: dataDir, summaries: []).first)
        XCTAssertEqual(point.counts.pass, 3)
        XCTAssertFalse(point.isSalvaged)
    }

    func testAResetForgetsTheCutOffRead() {
        BoundedFile.notePartialRead(kind: "ea-results", rows: 6)
        BoundedFile.resetSizeRefusals()
        XCTAssertEqual(BoundedFile.allPartialReads.map(\.kind), [])
    }

    /// A screen reads on its own task while a run records: what it could not read whole is
    /// not the run's.
    func testAScreenReadDuringARunIsNotInTheRunsItems() async throws {
        let lines = Lines()
        let folder = try XCTUnwrap(dataDir)
        await AttentionLog.recording(profile: "other", usesAppRecord: false) {
            BoundedFile.resetSizeRefusals()
            await Task.detached {
                _ = SecurityScoreInputs.load(
                    dataDir: folder,
                    factors: [SecurityScoreFactor(.agent, weight: 1, target: "Falcon")],
                    computerDates: nil, recording: false)
            }.value
            ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: lines.add)
            XCTAssertNil(AttentionLog.current?.changes[.snapshotReadInPart])
        }
        XCTAssertEqual(lines.all, [])
        // The screen did read it: the cut is in the record a screen keeps.
        XCTAssertEqual(BoundedFile.allPartialReads.map(\.kind), ["ea-results"])
    }

    func testTheRunEndRaisesAReadInPartItem() {
        BoundedFile.notePartialRead(kind: "ea-results", rows: 6)
        let log = AttentionLog(profile: "partial", usesAppRecord: false)
        let lines = Lines()
        AttentionLog.$current.withValue(log) {
            ReportEngine.reportSizeRefusals(artifact: "tabs", onLine: lines.add)
        }
        guard case .raised(let message)? = log.changes[.snapshotReadInPart] else {
            return XCTFail("\(log.changes)")
        }
        XCTAssertEqual(
            message, "Read only in part: ea-results. See the run log for why.")
        XCTAssertEqual(lines.all, ["[warn] \(Self.cutNote): the figures from it are partial"])
    }
}
