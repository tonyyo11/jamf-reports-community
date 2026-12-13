import XCTest
@testable import JamfReports

/// Pins `TrendsView.chartYDomain`: device counts get a top derived from the data, so a small
/// fleet fills the chart, while percentage metrics keep their preferred frame.
final class TrendsViewYDomainTests: XCTestCase {

    func testSmallFleetIsNotFlattenedUnderAThousand() {
        // The demo fleet: 524 Macs and 25 mobile devices.
        let domain = TrendsView.chartYDomain(metric: .managedDevices, values: [520, 524, 25, 23])
        XCTAssertEqual(domain.lowerBound, 0)
        XCTAssertEqual(domain.upperBound, 580, accuracy: 0.0001)
    }

    func testLargeFleetKeepsHeadroomAboveItsLargestCount() {
        let domain = TrendsView.chartYDomain(metric: .managedDevices, values: [1_050, 1_100])
        XCTAssertEqual(domain.upperBound, 1_400, accuracy: 0.0001)
        XCTAssertGreaterThan(domain.upperBound, 1_100)
    }

    func testActiveDevicesFollowTheDataToo() {
        let domain = TrendsView.chartYDomain(metric: .activeDevices, values: [40, 42])
        XCTAssertEqual(domain.lowerBound, 0)
        XCTAssertEqual(domain.upperBound, 48, accuracy: 0.0001)
    }

    func testSmallMobileFleetFillsItsAxis() {
        let domain = TrendsView.chartYDomain(metric: .mobileManaged, values: [13])
        XCTAssertEqual(domain.lowerBound, 0)
        XCTAssertEqual(domain.upperBound, 16, accuracy: 0.0001)
    }

    func testEveryPercentMetricIsZeroToHundred() {
        let all = TrendSeries.Metric.allCases + TrendSeries.Metric.mobileMetrics
        let percent = all.filter { !$0.isDeviceCount && $0 != .mscpBandTrend }
        XCTAssertFalse(percent.isEmpty)
        for metric in percent {
            XCTAssertEqual(TrendsView.chartYDomain(metric: metric, values: [97, 97.3]), 0...100,
                           "\(metric)")
            XCTAssertEqual(TrendsView.chartYDomain(metric: metric, values: []), 0...100)
        }
        XCTAssertEqual(TrendsView.chartYDomain(metric: .securityScore, values: [12]), 0...100)
        XCTAssertEqual(TrendsView.percentTicks(for: 0...100), [0, 25, 50, 75, 100])
        XCTAssertNotEqual(TrendsView.chartYDomain(metric: .stale, values: [3]), 0...100)
    }

    /// A count axis ticks in whole numbers only, from a short axis to a fleet-sized one.
    func testCountTicksAreWholeNumbers() {
        XCTAssertEqual(TrendsView.countTicks(for: 0...3), [0, 1, 2, 3])
        XCTAssertEqual(TrendsView.countTicks(for: 0...10), [0, 5, 10])
        XCTAssertEqual(TrendsView.countTicks(for: 0...580), [0, 200, 400])
        XCTAssertEqual(TrendsView.countTicks(for: -3...10), [0, 5, 10])
        // == cannot see a sign: an expired credential's days-left floor must not draw "-0".
        XCTAssertEqual(TrendsView.countTicks(for: -3...90).first?.sign, .plus)
        for ticks in [TrendsView.countTicks(for: 0...1), TrendsView.countTicks(for: 0...7)] {
            XCTAssertTrue(ticks.allSatisfy { $0 == $0.rounded() }, "\(ticks)")
        }
    }

    /// The band chart's ticks run to its tallest day's stack, not its largest band.
    func testStackTopSumsEachDaysBands() {
        let d1 = Date(timeIntervalSince1970: 0), d2 = Date(timeIntervalSince1970: 86_400)
        let color = ChartPalette.cgColor(hex: 0x000000)
        let series = [
            ChartSeries(label: "Pass", color: color, points: [(d1, 2), (d2, 1)]),
            ChartSeries(label: "Fail", color: color, points: [(d1, 1), (d2, 1)]),
        ]
        XCTAssertEqual(TrendsView.stackTop(series), 3)
        XCTAssertEqual(TrendsView.stackTop([]), 1)
    }

    /// A five-Mac fleet's bands fill their axis instead of a fixed 500 frame.
    func testBandChartAxisFollowsTheTallestStack() {
        let small = TrendsView.chartYDomain(metric: .mscpBandTrend, values: [5, 4])
        XCTAssertEqual(small, 0...10)
        XCTAssertEqual(TrendsView.countTicks(for: small), [0, 5, 10])
        XCTAssertEqual(TrendsView.chartYDomain(metric: .mscpBandTrend, values: [580]).upperBound,
                       640, accuracy: 0.0001)
        XCTAssertEqual(TrendsView.chartYDomain(metric: .mscpBandTrend, values: []), 0...10)
    }

    /// Guided and annotated fit a percentage's axis: 66% to 71% shows, a two-point wobble does
    /// not fill the chart, and the axis never leaves 0-100.
    func testTheFittedPercentAxis() throws {
        let fitted = try XCTUnwrap(TrendsView.fittedPercentDomain([66, 68, 71]))
        XCTAssertEqual(fitted, 55...75)
        XCTAssertEqual(TrendsView.percentTicks(for: fitted), [55, 60, 65, 70, 75])
        XCTAssertEqual(TrendsView.fittedPercentDomain([97, 97.3]), 80...100)
        XCTAssertEqual(TrendsView.fittedPercentDomain([1, 2]), 0...20)
        XCTAssertEqual(TrendsView.fittedPercentDomain([5, 95]), 0...100)
        XCTAssertNil(TrendsView.fittedPercentDomain([]))
    }

    /// A long wait between snapshots is a named gap; the line's ordinary cadence is not.
    func testLineGapsAreTheLongWaits() {
        let day: TimeInterval = 86_400
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        let dates = [0, 7, 14, 42, 49].map { start.addingTimeInterval(Double($0) * day) }
        let gaps = TrendsView.lineGaps(dates)
        XCTAssertEqual(gaps.count, 1)
        XCTAssertEqual(gaps.first?.from, dates[2])
        XCTAssertEqual(gaps.first?.to, dates[3])
        XCTAssertTrue(TrendsView.lineGaps(Array(dates.prefix(3))).isEmpty)
    }

    func testEveryDeviceCountMetricFollowsTheData() {
        let counts = TrendSeries.Metric.allCases + TrendSeries.Metric.mobileMetrics
        XCTAssertEqual(
            Set(counts.filter(\.isDeviceCount)),
            [.managedDevices, .activeDevices, .stale, .mobileManaged, .mobileStale,
             .mobileJailbroken])
        XCTAssertEqual(TrendsView.chartYDomain(metric: .stale, values: [3]).upperBound, 10)
        XCTAssertEqual(TrendsView.chartYDomain(metric: .mobileJailbroken, values: [0]).upperBound, 10)
    }

    func testDeviceCountAxisTopNeverDropsBelowTen() {
        XCTAssertEqual(TrendsView.deviceCountAxisTop(0), 10, accuracy: 0.0001)
        XCTAssertEqual(TrendsView.deviceCountAxisTop(3), 10, accuracy: 0.0001)
    }

    func testDeviceCountAxisTopRoundsUpToAFifthOfTheMagnitude() {
        XCTAssertEqual(TrendsView.deviceCountAxisTop(25), 28, accuracy: 0.0001)
        XCTAssertEqual(TrendsView.deviceCountAxisTop(1_000), 1_200, accuracy: 0.0001)
    }

    func testNoDataKeepsTheMetricFrame() {
        let metric = TrendSeries.Metric.managedDevices
        let domain = TrendsView.chartYDomain(metric: metric, values: [])
        XCTAssertEqual(domain, metric.minY...metric.maxY)
    }

    func testPercentMetricIgnoresItsOldPreferredFrame() {
        let domain = TrendsView.chartYDomain(metric: .stability, values: [70, 72])
        XCTAssertEqual(domain, 0...100)
    }

    func testPercentMetricStillExpandsBelowItsFloor() {
        let domain = TrendsView.chartYDomain(metric: .stability, values: [0, 25])
        XCTAssertEqual(domain, 0...100)
    }
}
