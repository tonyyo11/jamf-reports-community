import XCTest
@testable import JamfReports

/// What VoiceOver says. A spoken label is a whole translated sentence per state, says so when a
/// figure was not reported, and writes a count as the number it is. The pseudo language marks
/// every `L` text, so a label built from English fragments around an `L` word shows up here.
@MainActor
final class SpokenLabelTests: XCTestCase {

    private let mark = "\u{27E6}"

    private func marked<T>(_ body: () -> T) -> T { Localization.$isPseudo.withValue(true, operation: body) }

    // MARK: Getting started

    func testAStepIsSpokenAsOneSentencePerState() {
        XCTAssertEqual(
            GettingStartedCard.spokenLabel(title: "Connect", detail: "Add a profile.", done: true),
            "Connect: complete.")
        XCTAssertEqual(
            GettingStartedCard.spokenLabel(title: "Connect", detail: "Add a profile.", done: false),
            "Connect: incomplete. Add a profile.")
        XCTAssertTrue(marked {
            GettingStartedCard.spokenLabel(title: "Connect", detail: "x", done: true)
        }.hasPrefix(mark), "the whole label goes through the catalog")
        XCTAssertTrue(marked {
            GettingStartedCard.spokenLabel(title: "Connect", detail: "x", done: false)
        }.hasPrefix(mark))
    }

    // MARK: Menus and buttons

    func testTheAgentMenuIsNamedForTheAgentOrSaysAgent() {
        XCTAssertEqual(actionsMenuLabel(name: "CrowdStrike"), "Actions for CrowdStrike")
        XCTAssertEqual(actionsMenuLabel(name: "  "), "Actions for agent")
        XCTAssertTrue(marked { actionsMenuLabel(name: "") }.hasPrefix(mark))
        XCTAssertTrue(marked { actionsMenuLabel(name: "CrowdStrike") }.hasPrefix(mark))
    }

    // MARK: Plurals

    func testOneScoreCardIsNotScoreCards() {
        XCTAssertTrue(CustomizeView.scoreCardsNote(selected: 1).hasSuffix("1 score card selected."))
        XCTAssertTrue(CustomizeView.scoreCardsNote(selected: 3).hasSuffix("3 score cards selected."))
        XCTAssertTrue(CustomizeView.scoreCardsNote(selected: 0).hasSuffix("0 score cards selected."))
    }

    // MARK: Figures that were not reported

    func testAnActionTileWithNoCountSaysNoCount() {
        let label = SecurityPostureView.actionTileLabel(level: "P0", count: nil, caption: "Gaps")
        XCTAssertEqual(label, "P0 priority, count not reported, Gaps")
        XCTAssertFalse(label.contains("Optional"))
        XCTAssertEqual(
            SecurityPostureView.actionTileLabel(level: "P0", count: 0, caption: "Gaps"),
            "P0 priority, 0 devices, Gaps", "a measured zero is still read as zero")
        XCTAssertEqual(
            SecurityPostureView.actionTileLabel(level: "P1", count: 1, caption: "Gaps"),
            "P1 priority, 1 device, Gaps")
        XCTAssertEqual(
            SecurityPostureView.actionTileLabel(level: "P1", count: 7, caption: "Gaps"),
            "P1 priority, 7 devices, Gaps")
        XCTAssertTrue(marked {
            SecurityPostureView.actionTileLabel(level: "P0", count: nil, caption: "Gaps")
        }.hasPrefix(mark))
    }

    private func rule(passed: Int, failed: Int?, unknown: Int) -> ComplianceBenchmarksService.Snapshot.Rule {
        .init(rule: "os_firewall", passed: passed, failed: failed, unknown: unknown,
              devices: passed + (failed ?? 0) + unknown, passRate: "")
    }

    func testARuleNoDeviceReportedOnIsNotZeroFailingOfOne() {
        XCTAssertEqual(
            ComplianceBenchmarksView.ruleSpokenLabel(rule(passed: 0, failed: nil, unknown: 0)),
            "os_firewall, not reported")
        XCTAssertEqual(
            ComplianceBenchmarksView.ruleSpokenLabel(rule(passed: 0, failed: 0, unknown: 0)),
            "os_firewall, not reported")
    }

    func testARuleWithNoFailureCountSaysSo() {
        XCTAssertEqual(
            ComplianceBenchmarksView.ruleSpokenLabel(rule(passed: 5, failed: nil, unknown: 1)),
            "os_firewall, failures not reported")
    }

    func testARuleSaysHowManyFailedOfHowManyReported() {
        XCTAssertEqual(
            ComplianceBenchmarksView.ruleSpokenLabel(rule(passed: 6, failed: 2, unknown: 0)),
            "os_firewall, 2 failing of 8")
        XCTAssertEqual(
            ComplianceBenchmarksView.ruleSpokenLabel(rule(passed: 5, failed: 0, unknown: 0)),
            "os_firewall, 0 failing of 5", "a measured zero is still read as zero")
        XCTAssertTrue(marked {
            ComplianceBenchmarksView.ruleSpokenLabel(rule(passed: 0, failed: nil, unknown: 0))
        }.hasPrefix(mark))
    }

    // MARK: Chart descriptors

    func testACountIsWrittenAsAWholeNumber() {
        XCTAssertEqual(descriptorNumber(12), "12")
        XCTAssertEqual(descriptorNumber(0), "0")
        XCTAssertEqual(descriptorNumber(12.5), "12.5")
        XCTAssertEqual(descriptorNumber(-3), "-3")
        XCTAssertEqual(descriptorNumber(.nan), "nan")
    }

    func testADonutSummaryReadsCountsWithoutADecimal() {
        let descriptor = SectorChartDescriptor(
            title: "OS", unit: " devices",
            slices: [.init(label: "26.1", value: 12), .init(label: "15.7", value: 3)])
        XCTAssertEqual(descriptor.makeChartDescriptor().summary, "26.1: 12 devices; 15.7: 3 devices")
    }

    private func line(_ values: [Double]) -> String? {
        let dates = values.indices.map { Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 86_400) }
        return TrendLineChartDescriptor(
            title: "Stale", seriesName: "Stale", dates: dates, values: values, unit: " devices"
        ).makeChartDescriptor().summary
    }

    func testALineSummaryNamesItsDirectionInAWholeSentence() throws {
        XCTAssertTrue(try XCTUnwrap(line([40, 30])).hasPrefix("Stale down from 40 devices to 30 devices"))
        XCTAssertTrue(try XCTUnwrap(line([30, 40])).hasPrefix("Stale up from 30 devices to 40 devices"))
        XCTAssertTrue(try XCTUnwrap(line([30, 30])).hasPrefix("Stale unchanged from 30 devices to 30 devices"))
        // Marked, the direction sits inside the one translated sentence, so the whole summary is.
        XCTAssertTrue(try XCTUnwrap(marked { line([40, 30]) }).hasPrefix(mark))
        XCTAssertTrue(try XCTUnwrap(marked { line([30, 30]) }).hasPrefix(mark))
    }
}
