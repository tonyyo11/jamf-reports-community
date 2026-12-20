import XCTest
@testable import JamfReports

/// F3 report-narrative seam: the timebox guarantee (a report must NEVER block on
/// the model), the fail-closed-to-omitted contract, and HTML escaping of model
/// output. All default-toolchain (no FoundationModels types constructed).
@MainActor
final class ReportNarrativeTests: XCTestCase {

    /// Configurable seam double.
    private struct FakeGenerator: ReportNarrativeGenerating {
        enum Behavior: Sendable { case text(String), fail, slow(Duration) }
        let behavior: Behavior
        func narrative(_ input: ReportNarrativeInput) async throws -> String {
            switch behavior {
            case .text(let t): return t
            case .fail: throw FleetInsightError.generationFailed("boom")
            case .slow(let d): try await Task.sleep(for: d); return "late"
            }
        }
    }

    private var input: ReportNarrativeInput {
        var m = CoreDashboard.ExecutiveSummaryMetrics()
        m.totalDevices = 662
        return ReportNarrativeInput(metrics: m)
    }

    func testGenerateReturnsTrimmedText() async {
        let out = await ReportNarrative.generate(
            generator: FakeGenerator(behavior: .text("  Fleet is healthy.\n")),
            input: input, timeout: .seconds(5))
        XCTAssertEqual(out, "Fleet is healthy.")
    }

    func testGenerateReturnsNilOnError() async {
        let out = await ReportNarrative.generate(
            generator: FakeGenerator(behavior: .fail), input: input, timeout: .seconds(5))
        XCTAssertNil(out, "a failed narrative omits the section rather than embedding text")
    }

    func testGenerateReturnsNilOnEmptyOutput() async {
        let out = await ReportNarrative.generate(
            generator: FakeGenerator(behavior: .text("   \n  ")), input: input, timeout: .seconds(5))
        XCTAssertNil(out)
    }

    /// The report must NEVER block on the model: a generation slower than the
    /// timebox resolves to nil (section omitted) without waiting for the model.
    func testGenerateTimeboxDoesNotBlock() async {
        let start = ContinuousClock.now
        let out = await ReportNarrative.generate(
            generator: FakeGenerator(behavior: .slow(.seconds(30))),
            input: input, timeout: .milliseconds(100))
        let elapsed = ContinuousClock.now - start
        XCTAssertNil(out)
        XCTAssertLessThan(elapsed, .seconds(5), "timebox must not wait for the slow generator")
    }

    func testHasAnyDataGating() {
        XCTAssertFalse(ReportNarrativeInput.hasAnyData(CoreDashboard.ExecutiveSummaryMetrics()))
        var m = CoreDashboard.ExecutiveSummaryMetrics()
        m.totalDevices = 1
        XCTAssertTrue(ReportNarrativeInput.hasAnyData(m))
    }

    /// The tiers count Macs with a usable date; the model is told how many the tiers leave out.
    func testThePromptNamesTheMacsWithNoUsableDateOnlyWhenThereAreSome() {
        var m = CoreDashboard.ExecutiveSummaryMetrics()
        m.totalDevices = 10
        m.recentCount = 8
        m.unagedCount = 2
        XCTAssertTrue(ReportNarrativeInput(metrics: m).promptContext().contains(
            "- Devices not counted (no usable date, future date or no Jamf binary): 2"))
        m.unagedCount = 0
        XCTAssertFalse(ReportNarrativeInput(metrics: m).promptContext()
            .contains("not counted"))
    }

    /// The stub throws so stub output can never land inside a generated report.
    func testStubThrowsSoSectionIsOmitted() async {
        do {
            _ = try await StubReportNarrativeGenerator().narrative(input)
            XCTFail("stub must throw so a report never embeds placeholder text")
        } catch {
            // expected
        }
    }

    /// The prompt is model input, so the scope note's whole-fleet figure names are English
    /// whatever language the app shows (`⟦` marks translated text under pseudo-localization). The
    /// first half shows the marker reaches the note when nothing wraps the build.
    func testThePromptsScopeNoteNamesItsFiguresInEnglishInALocalizedApp() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-NarrativeScope-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-3600))
        for kind in ["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"] {
            let target = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try FileManager.default.copyItem(
                at: TestFixtures.dir("fleet-scope/\(kind)/\(kind).json"),
                to: target.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        let configURL = root.appendingPathComponent("config.yaml")
        try "devices:\n  exclude_unmanaged: true\n".write(
            to: configURL, atomically: true, encoding: .utf8)
        let mark = "\u{27E6}"

        let config = try ConfigLoader.load(from: configURL)
        let bare = Localization.$isPseudo.withValue(true) {
            CoreDashboard.executiveMetrics(config: config, dataDir: dataDir)
        }
        XCTAssertTrue(bare.scopeNote?.contains(mark) == true, "a build with no scope is translated")

        let input = try XCTUnwrap(Localization.$isPseudo.withValue(true) {
            ReportNarrative.input(configURL: configURL, dataDir: dataDir)
        })
        let note = try XCTUnwrap(input.metrics.scopeNote)
        XCTAssertFalse(note.contains(mark), note)
        XCTAssertTrue(note.contains("Agent coverage"), note)
        XCTAssertFalse(input.promptContext().contains(mark))
    }

    /// Model output is untrusted; the HTML narrative section must escape it.
    func testNarrativeSectionEscapesModelOutput() {
        let escaped = HtmlSectionFormatters.escapeHTML("<script>x</script> & \"q\"")
        XCTAssertFalse(escaped.contains("<script>"))
        XCTAssertTrue(escaped.contains("&lt;script&gt;"))
        XCTAssertTrue(escaped.contains("&amp;"))
    }
}
