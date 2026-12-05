import XCTest
@testable import JamfReports

final class ComparedChartSelectionTests: XCTestCase {
    private let offered: [TrendSeries.Metric] = [
        .fileVault, .firewall, .osCurrent, .patch, .compliance, .sip, .stability,
    ]

    func testNothingStoredDrawsTheOfferedDefaults() {
        XCTAssertEqual(ComparedChartSelection.lines(stored: "", offered: offered),
                       [.fileVault, .firewall, .osCurrent, .patch])
        XCTAssertEqual(ComparedChartSelection.lines(stored: "", offered: [.patch, .sip]), [.patch])
    }

    func testTheStoredChoiceIsKeptAsWrittenAndReadLeniently() {
        let stored = "sip,unknownMetric,patch,sip"
        XCTAssertEqual(ComparedChartSelection.lines(stored: stored, offered: offered), [.sip, .patch])
        // A choice none of which is offered here falls back to the defaults without being
        // rewritten, so it returns where it is offered.
        XCTAssertEqual(ComparedChartSelection.lines(stored: "gatekeeper", offered: offered),
                       [.fileVault, .firewall, .osCurrent, .patch])
    }

    func testAtMostFourLines() {
        let stored = ComparedChartSelection.serialize([.sip, .patch, .compliance, .stability, .fileVault])
        XCTAssertEqual(ComparedChartSelection.lines(stored: stored, offered: offered).count, 4)
    }

    func testTogglingKeepsOneLineAndStopsAtFour() {
        let four: [TrendSeries.Metric] = [.fileVault, .firewall, .osCurrent, .patch]
        XCTAssertEqual(ComparedChartSelection.toggling(.sip, in: four), four)
        XCTAssertEqual(ComparedChartSelection.toggling(.patch, in: four), [.fileVault, .firewall, .osCurrent])
        XCTAssertEqual(ComparedChartSelection.toggling(.sip, in: [.patch]), [.patch, .sip])
        XCTAssertEqual(ComparedChartSelection.toggling(.patch, in: [.patch]), [.patch])
    }

    func testTheDefaultsKeepTheirOwnMetricColours() {
        for (metric, slot) in zip(ComparedChartSelection.defaults, ComparedChartSelection.slots)
            .prefix(3) {
            XCTAssertEqual(ChartPalette.hex(slot: slot, scheme: .dark),
                           ChartPalette.hex(forMetric: metric, scheme: .dark), "\(metric)")
        }
    }

    func testALineBreaksWhereItsDefinitionChanged() {
        let day: (Int) -> Date = { Date(timeIntervalSince1970: Double($0) * 86_400) }
        let points = (1...5).map { TrendPoint(date: day($0), value: Double($0)) }
        let parts = TrendsView.segments(points, at: [day(3)])
        XCTAssertEqual(parts.map { $0.map(\.value) }, [[1, 2], [3, 4, 5]])
        XCTAssertEqual(TrendsView.segments(points, at: []).count, 1)
    }
}
