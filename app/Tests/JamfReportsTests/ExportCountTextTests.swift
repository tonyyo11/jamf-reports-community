import XCTest
@testable import JamfReports

/// The counts an exported image prints group their digits in English; a screen prints the same
/// figure as plain digits. These cover the texts that once printed a count their own way: the
/// adoption bars, the donut's slice, total and legend, the count axis, and the Trends takeaway.
final class ExportCountTextTests: XCTestCase {
    private func day(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text + "T12:00:00Z") ?? .distantPast
    }

    func testTheAdoptionBarsGroupTheirCountsAndSayOneMac() {
        let bars = [
            OSAdoptionChart.Bar(major: 26, label: "macOS 26", macs: 1_234, onLatest: 1_000,
                                latest: "26.7"),
            OSAdoptionChart.Bar(major: 15, label: "macOS 15", macs: 1, onLatest: nil, latest: nil),
        ]
        let data = OSAdoptionChart.chartData(bars)
        XCTAssertEqual(data.valueLabels?.first?.hasPrefix("1,234 Macs · "), true)
        XCTAssertEqual(data.valueLabels?.last?.hasPrefix("1 Mac · "), true)
        XCTAssertEqual(data.subLabels?.first, "1,000 of 1,234 on 26.7")
    }

    func testTheCountAxisAndDonutLabelsGroupDigits() {
        XCTAssertEqual(ChartRenderer.tickLabel(1_234, kind: .count), "1,234")
        XCTAssertEqual(ChartRenderer.tickLabel(500, kind: .count), "500")
        XCTAssertEqual(ChartRenderer.tickLabel(0, kind: .count), "0")
        // A slice of 1,999 reads "2k" when the full number does not fit the ring, never "1k".
        XCTAssertEqual(ChartRenderer.sliceLabel(999, ringWidth: 10), "999")
        XCTAssertEqual(ChartRenderer.sliceLabel(1_999, ringWidth: 200), "1,999")
        XCTAssertEqual(ChartRenderer.sliceLabel(1_999, ringWidth: 20), "2k")
        XCTAssertEqual(ChartRenderer.sliceLabel(12_499, ringWidth: 20), "12k")
        // Rounded to the nearest, and never "1000k": from 999,500 the full number stands.
        XCTAssertEqual(ChartRenderer.sliceLabel(1_000, ringWidth: 20), "1k")
        XCTAssertEqual(ChartRenderer.sliceLabel(1_499, ringWidth: 20), "1k")
        XCTAssertEqual(ChartRenderer.sliceLabel(999_499, ringWidth: 20), "999k")
        XCTAssertEqual(ChartRenderer.sliceLabel(999_500, ringWidth: 20), "999,500")
    }

    func testTheDonutLegendRowGroupsItsCount() {
        let slice = ChartRenderer.DonutSlice(
            label: "macOS 26", count: 1_234, pct: 81.2, color: CGColor(gray: 0.5, alpha: 1))
        XCTAssertEqual(ChartRenderer.donutLegendText(slice), "macOS 26: 1,234 (81%)")
    }

    /// The engine's chart footers group their counts and say one rule or one Mac, as the rest.
    func testTheChartFootersThatPrintACountGroupAndSayOne() {
        XCTAssertEqual(ExportText.complianceDonutFooter(total: 12_345, ruleCount: 1),
                       "Total systems: 12,345 · Baseline: 1 auditable rule")
        XCTAssertEqual(ExportText.complianceDonutFooter(total: 1, ruleCount: 1_234),
                       "Total systems: 1 · Baseline: 1,234 auditable rules")
        XCTAssertEqual(ExportText.complianceDonutFooter(total: 800, ruleCount: nil),
                       "Total systems: 800")
        XCTAssertEqual(ExportText.fleetBandsFooter(total: 12_345), "Total devices: 12,345")
        XCTAssertNil(ExportText.bandTrendNoDataNote(0))
        XCTAssertEqual(ExportText.bandTrendNoDataNote(1),
                       "Not shown: 1 Mac with no compliance data on the last day.")
        XCTAssertEqual(ExportText.bandTrendNoDataNote(1_200),
                       "Not shown: 1,200 Macs with no compliance data on the last day.")
    }

    /// A count in a chart's footnote groups digits in the export; the same sentence for a screen
    /// does not, since a grouped English number reads as a decimal in some languages.
    func testTheTakeawayGroupsCountsOnlyForAnExport() {
        let fleet = ChartSeries(
            label: "Total Computers", color: CGColor(gray: 0.5, alpha: 1),
            points: [(day("2026-11-01"), 1_000), (day("2026-11-05"), 12_500)])
        let note = ChartRenderer.takeawayNote([fleet], yAxis: .count, format: .standard)
        XCTAssertEqual(note?.hasPrefix("Total Computers rose from 1,000 to 12,500 since "), true)
        let highlights = ChartRenderer.highlightsNote(fleet, yAxis: .count, format: .standard)
        XCTAssertEqual(highlights?.hasPrefix("High 12,500 ("), true)
        XCTAssertEqual(highlights?.contains("largest change +11,500 ("), true)

        let screen = TrendChange.takeaway(
            label: "Devices", unit: "", first: 1_000, last: 12_500, since: "Nov 1",
            format: .whole)
        XCTAssertEqual(screen, "Devices rose from 1000 to 12500 since Nov 1.")
        let export = TrendChange.takeaway(
            label: "Devices", unit: "", first: 1_000, last: 12_500, since: "Nov 1",
            format: .whole, groupsCounts: true)
        XCTAssertEqual(export, "Devices rose from 1,000 to 12,500 since Nov 1.")
    }

    func testThePointValueGroupsOnlyWhenAskedAndKeepsAMeansTenth() {
        let point = TrendPoint(date: day("2026-11-05"), value: 12_500)
        XCTAssertEqual(TrendsView.pointValueText(point, format: .whole, unit: ""), "12500")
        XCTAssertEqual(
            TrendsView.pointValueText(point, format: .whole, unit: "", groupsCounts: true),
            "12,500")
        XCTAssertEqual(
            TrendsView.metricValueText(1_234.5, unit: "", groupsCounts: true), "1234.5",
            "a mean keeps its tenth and is not grouped")
        XCTAssertEqual(TrendsView.metricValueText(nil, unit: "", groupsCounts: true), "—")
    }
}
