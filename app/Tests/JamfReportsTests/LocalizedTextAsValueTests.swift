import XCTest
@testable import JamfReports

/// Text that is shown goes through `L` and is never the value code picks, compares or keys on:
/// in another language the shown text changes and the match would fail. Each test runs with
/// every `L` text marked (the pseudo language) and checks the value did not move.
@MainActor
final class LocalizedTextAsValueTests: XCTestCase {

    private let mark = "\u{27E6}"

    /// A range is stored and compared by its raw value; only "All" is a word to translate.
    func testARangeIsStoredByItsRawValueWhateverItsLabel() {
        XCTAssertEqual(TrendRange.allCases.map(\.rawValue), ["W4", "W12", "W26", "W52", "All"])
        XCTAssertEqual(TrendRange.allCases.map(\.label), ["W4", "W12", "W26", "W52", "All"])
        XCTAssertEqual(TrendRange(rawValue: "All"), .all)
    }

    func testARangeIsSpokenInWordsNotLetters() {
        let spoken = Localization.$isPseudo.withValue(true) { TrendRange.allCases.map(\.spokenLabel) }
        XCTAssertEqual(spoken.count, 5)
        XCTAssertTrue(spoken.allSatisfy { $0.hasPrefix(mark) }, "spoken labels are shown text")
        XCTAssertEqual(
            TrendRange.allCases.map(\.spokenLabel),
            ["4 weeks", "12 weeks", "26 weeks", "52 weeks", "All"])
    }

    /// A drill-down button is keyed by its tab and conditions, not by the words on it.
    func testADrillDownButtonIsKeyedByItsConditionsNotItsWords() {
        for metric in TrendSeries.Metric.allCases {
            let plain = OverviewView.relatedDestinations(for: metric, shown: 3)
            let marked = Localization.$isPseudo.withValue(true) {
                OverviewView.relatedDestinations(for: metric, shown: 3).map(\.id)
            }
            XCTAssertEqual(plain.map(\.id), marked, "\(metric): the id follows the language")
            XCTAssertEqual(Set(plain.map(\.id)).count, plain.count, "\(metric): ids repeat")
        }
    }

    func testABenchmarkRowShowsItsWordsInTheAppLanguage() {
        let (name, missing, count) = Localization.$isPseudo.withValue(true) {
            (ComplianceBenchmarksView.deviceName(""), ComplianceBenchmarksView.failedText(nil),
             ComplianceBenchmarksView.failedText(3))
        }
        XCTAssertTrue(name.hasPrefix(mark), "an unnamed device's word is shown text")
        XCTAssertTrue(missing.hasPrefix(mark), "an unreported count's word is shown text")
        XCTAssertTrue(count.hasPrefix(mark))
        XCTAssertEqual(ComplianceBenchmarksView.deviceName("Mac-1"), "Mac-1")
        XCTAssertEqual(
            Localization.$isPseudo.withValue(true) { ComplianceBenchmarksView.deviceName("Mac-1") },
            "Mac-1", "a device's own name is data, not translated")
        XCTAssertEqual(ComplianceBenchmarksView.failedText(nil), "unknown")
        XCTAssertEqual(ComplianceBenchmarksView.failedText(3), "3 failed")
    }
}
