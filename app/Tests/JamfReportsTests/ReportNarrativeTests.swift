import XCTest
import os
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

    /// A workspace folder with the fleet-scope fixtures staged and a config that leaves unmanaged
    /// devices out, so the scope note has whole-fleet figures to name.
    private func scopedWorkspace() throws -> (dataDir: URL, configURL: URL) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-NarrativeScope-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-3600))
        for kind in ["computers", "device-compliance", "security", "ea-results", "overview",
                     "mobile-devices-list"] {
            let target = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try TestFixtures.copyFile(
                TestFixtures.dir("fleet-scope/\(kind)/\(kind).json"),
                to: target.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        let configURL = root.appendingPathComponent("config.yaml")
        try "devices:\n  exclude_unmanaged: true\n".write(
            to: configURL, atomically: true, encoding: .utf8)
        return (dataDir, configURL)
    }

    /// The prompt is model input, so the scope note's whole-fleet figure names are English
    /// whatever language the app shows (`\u{27E6}` marks translated text under pseudo-localization).
    /// The dashboard builds the English note itself, so no caller's scope decides it.
    func testThePromptsScopeNoteNamesItsFiguresInEnglishInALocalizedApp() throws {
        let (dataDir, configURL) = try scopedWorkspace()
        let mark = "\u{27E6}"
        let config = try ConfigLoader.load(from: configURL)
        let dashboard = CoreDashboard(config: config, dataDir: dataDir, workbook: Workbook())
        Localization.$isPseudo.withValue(true) {
            XCTAssertTrue(dashboard.scopeNote?.text.contains(mark) == true,
                          "the screen's note is translated, so the marker reaches it")
            XCTAssertEqual(dashboard.scopeNoteText?.contains(mark), false)
        }
        let bare = Localization.$isPseudo.withValue(true) {
            CoreDashboard.executiveMetrics(config: config, dataDir: dataDir)
        }
        XCTAssertEqual(bare.scopeNote?.contains(mark), false, "a build with no scope is English")

        let input = try XCTUnwrap(Localization.$isPseudo.withValue(true) {
            ReportNarrative.input(configURL: configURL, dataDir: dataDir, workspace: "scoped")
        })
        let note = try XCTUnwrap(input.metrics.scopeNote)
        XCTAssertFalse(note.contains(mark), note)
        XCTAssertTrue(note.contains("Agent coverage"), note)
        XCTAssertFalse(input.promptContext().contains(mark))
    }

    /// `makeForGUIGenerate` builds the input in a detached task, which drops the caller's
    /// `Localization` scope: the hop must not lean on it, and the real build run inside the hop
    /// gives English whatever the caller set.
    func testTheBuildHopDropsTheCallersScopeAndStillBuildsEnglish() async throws {
        let (dataDir, configURL) = try scopedWorkspace()
        let seen = OSAllocatedUnfairLock<Bool?>(initialState: nil)
        _ = await Localization.$isEnglishOnly.withValue(true) {
            await ReportNarrative.detachedInput(
                configURL: configURL, dataDir: dataDir, workspace: "scoped"
            ) { _, _ in
                seen.withLock { $0 = Localization.isEnglishOnly }
                return nil
            }
        }
        XCTAssertEqual(seen.withLock { $0 }, false, "the hop is detached: nothing is inherited")

        let mark = "\u{27E6}"
        let built = await ReportNarrative.detachedInput(
            configURL: configURL, dataDir: dataDir, workspace: "scoped"
        ) { config, data in
            Localization.$isPseudo.withValue(true) {
                ReportNarrative.input(configURL: config, dataDir: data, workspace: "scoped")
            }
        }
        let note = try XCTUnwrap(built?.metrics.scopeNote)
        XCTAssertFalse(note.contains(mark), note)
    }

    /// The hop's own default build (the one `makeForGUIGenerate` uses) reads the workspace and
    /// gives English input, with no closure injected.
    func testTheDefaultBuildOfTheHopReadsTheWorkspaceInEnglish() async throws {
        let (dataDir, configURL) = try scopedWorkspace()
        let mark = "\u{27E6}"
        let built = await Localization.$isPseudo.withValue(true) {
            await ReportNarrative.detachedInput(
                configURL: configURL, dataDir: dataDir, workspace: "scoped")
        }
        let note = try XCTUnwrap(built?.metrics.scopeNote)
        XCTAssertFalse(note.contains(mark), note)
        XCTAssertTrue(note.contains("Agent coverage"), note)
    }

    /// A config.yaml that is there and does not decode gives the default thresholds, not no
    /// input: the section is still written, from the data on disk.
    func testAnUndecodableConfigStillBuildsTheInputFromDefaults() throws {
        let (dataDir, configURL) = try scopedWorkspace()
        try "devices: [unclosed\n".write(to: configURL, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ConfigLoader.load(from: configURL))
        let input = try XCTUnwrap(
            ReportNarrative.input(configURL: configURL, dataDir: dataDir, workspace: "scoped"))
        XCTAssertNil(input.metrics.scopeNote, "the unmanaged switch read as off, the default")
    }

    /// Model output is untrusted; the HTML narrative section must escape it.
    func testNarrativeSectionEscapesModelOutput() {
        let escaped = HtmlSectionFormatters.escapeHTML("<script>x</script> & \"q\"")
        XCTAssertFalse(escaped.contains("<script>"))
        XCTAssertTrue(escaped.contains("&lt;script&gt;"))
        XCTAssertTrue(escaped.contains("&amp;"))
    }
}
