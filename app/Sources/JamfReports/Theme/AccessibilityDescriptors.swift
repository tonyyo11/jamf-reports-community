import Charts
import SwiftUI

/// A count as spoken: "12", not "12.0". A figure that is not whole keeps one decimal.
func descriptorNumber(_ value: Double) -> String {
    value.isFinite && value == value.rounded() && abs(value) < 1e15
        ? String(Int(value)) : String(format: "%.1f", value)
}

// MARK: - Trend Line Chart Descriptor

/// Provides VoiceOver data navigation for single-metric line/area trend charts.
/// Pass `dates` and `values` arrays from the chart's data source.
struct TrendLineChartDescriptor: AXChartDescriptorRepresentable {
    let title: String
    let seriesName: String
    let dates: [Date]
    let values: [Double]
    let unit: String
    var percentFormat: PercentFormat = .standard

    /// The number as printed; a "%" unit goes through the workspace's format.
    private func number(_ value: Double) -> String {
        unit == "%" ? percentFormat.numberText(value) : descriptorNumber(value)
    }

    func makeChartDescriptor() -> AXChartDescriptor {
        let f = SummaryJSONParser.dateFormatter
        let labels = dates.map { f.string(from: $0) }

        let xAxis = AXCategoricalDataAxisDescriptor(
            title: L("Snapshot Date"),
            categoryOrder: labels
        )
        let minVal = values.min() ?? 0
        let maxVal = values.max() ?? 100
        let yAxis = AXNumericDataAxisDescriptor(
            title: seriesName,
            range: min(minVal * 0.9, 0.0)...max(maxVal * 1.1, 1.0),
            gridlinePositions: []
        ) { "\(self.number($0))\(self.unit)" }

        let series = AXDataSeriesDescriptor(
            name: seriesName,
            isContinuous: true,
            dataPoints: zip(labels, values).map { AXDataPoint(x: $0, y: $1) }
        )

        return AXChartDescriptor(
            title: title,
            summary: summaryString(labels: labels),
            xAxis: xAxis, yAxis: yAxis, additionalAxes: [], series: [series]
        )
    }

    private func summaryString(labels: [String]) -> String? {
        guard let first = values.first, let last = values.last, labels.count >= 2,
              let firstLabel = labels.first, let lastLabel = labels.last else { return nil }
        let delta = last - first
        let from = number(first), to = number(last)
        // A whole sentence per direction: the direction is a word to translate, not a fragment.
        if delta > 0 {
            return L("\(seriesName) up from \(from)\(unit) to \(to)\(unit), \(firstLabel) through \(lastLabel)")
        }
        if delta < 0 {
            return L("\(seriesName) down from \(from)\(unit) to \(to)\(unit), \(firstLabel) through \(lastLabel)")
        }
        return L("\(seriesName) unchanged from \(from)\(unit) to \(to)\(unit), \(firstLabel) through \(lastLabel)")
    }
}

// MARK: - Multi-Series Line Chart Descriptor

/// For comparison charts showing multiple metrics on the same axes.
struct MultiLineChartDescriptor: AXChartDescriptorRepresentable {
    struct Series {
        let name: String
        let dates: [Date]
        let values: [Double]
    }
    let title: String
    let seriesList: [Series]
    let percentFormat: PercentFormat

    func makeChartDescriptor() -> AXChartDescriptor {
        let f = SummaryJSONParser.dateFormatter
        let allDateStrings = Array(
            Set(seriesList.flatMap { $0.dates }.map { f.string(from: $0) })
        ).sorted()

        let xAxis = AXCategoricalDataAxisDescriptor(
            title: L("Snapshot Date"),
            categoryOrder: allDateStrings
        )
        let allValues = seriesList.flatMap(\.values)
        let minVal = allValues.min() ?? 0
        let maxVal = allValues.max() ?? 100
        let yAxis = AXNumericDataAxisDescriptor(
            title: L("Percentage"),
            range: min(minVal * 0.9, 0.0)...max(maxVal * 1.1, 1.0),
            gridlinePositions: []
        ) { percentFormat.text($0) }

        let seriesData = seriesList.map { s -> AXDataSeriesDescriptor in
            let sF = SummaryJSONParser.dateFormatter
            return AXDataSeriesDescriptor(
                name: s.name,
                isContinuous: true,
                dataPoints: zip(s.dates, s.values).map { AXDataPoint(x: sF.string(from: $0), y: $1) }
            )
        }

        return AXChartDescriptor(
            title: title,
            summary: nil,
            xAxis: xAxis, yAxis: yAxis, additionalAxes: [], series: seriesData
        )
    }
}

// MARK: - Sector / Donut Chart Descriptor

/// A device count as spoken: two whole strings, so a count of one reads "1 device" (a suffix on
/// the number would read "1 devices" and could not be translated as a plural).
func deviceCountText(_ value: Double) -> String {
    guard let count = wholeInt(value) else { return descriptorNumber(value) }
    return count == 1 ? L("\(count) device") : L("\(count) devices")
}

/// For pie and donut charts — e.g. macOS distribution.
struct SectorChartDescriptor: AXChartDescriptorRepresentable {
    struct Slice {
        let label: String
        let value: Double
    }
    let title: String
    /// A suffix for a figure that has one ("%"); a count with a noun sets `valueText` instead.
    let unit: String
    /// Prints a whole value with its unit, replacing the number and the `unit` suffix.
    var valueText: (@Sendable (Double) -> String)?
    let slices: [Slice]
    var percentFormat: PercentFormat = .standard

    /// The number as printed; a "%" unit goes through the workspace's format.
    private func number(_ value: Double) -> String {
        unit == "%" ? percentFormat.numberText(value) : descriptorNumber(value)
    }

    /// One value as spoken, with its unit.
    private func spoken(_ value: Double) -> String {
        valueText?(value) ?? "\(number(value))\(unit)"
    }

    func makeChartDescriptor() -> AXChartDescriptor {
        let xAxis = AXCategoricalDataAxisDescriptor(
            title: L("Category"),
            categoryOrder: slices.map(\.label)
        )
        let maxVal = slices.map(\.value).max() ?? 1
        let yAxis = AXNumericDataAxisDescriptor(
            title: unit.isEmpty ? L("Count") : unit,
            range: 0...max(maxVal * 1.1, 1.0),
            gridlinePositions: []
        ) { self.spoken($0) }

        let series = AXDataSeriesDescriptor(
            name: title,
            isContinuous: false,
            dataPoints: slices.map { AXDataPoint(x: $0.label, y: $0.value) }
        )
        let summary = slices
            .map { "\($0.label): \(spoken($0.value))" }
            .joined(separator: "; ")

        return AXChartDescriptor(
            title: title,
            summary: summary,
            xAxis: xAxis, yAxis: yAxis, additionalAxes: [], series: [series]
        )
    }
}

// MARK: - Bar Distribution Chart Descriptor

/// For horizontal/vertical bar charts showing counts or percentages per category.
struct BarDistributionChartDescriptor: AXChartDescriptorRepresentable {
    struct Bar {
        let label: String
        let value: Double
    }
    let title: String
    let unit: String
    /// Prints a whole value with its unit, replacing the number and the `unit` suffix.
    var valueText: (@Sendable (Double) -> String)?
    let bars: [Bar]

    /// One value as spoken, with its unit.
    private func spoken(_ value: Double) -> String {
        valueText?(value) ?? ((wholeInt(value).map(String.init) ?? "—") + unit)
    }

    func makeChartDescriptor() -> AXChartDescriptor {
        let xAxis = AXCategoricalDataAxisDescriptor(
            title: L("Category"),
            categoryOrder: bars.map(\.label)
        )
        let maxVal = bars.map(\.value).max() ?? 1
        let yAxis = AXNumericDataAxisDescriptor(
            title: L("Count"),
            range: 0...max(maxVal * 1.1, 1.0),
            gridlinePositions: []
        ) { self.spoken($0) }

        let series = AXDataSeriesDescriptor(
            name: title,
            isContinuous: false,
            dataPoints: bars.map { AXDataPoint(x: $0.label, y: $0.value) }
        )
        let summary = bars
            .map { "\($0.label): \(spoken($0.value))" }
            .joined(separator: "; ")

        return AXChartDescriptor(
            title: title,
            summary: summary,
            xAxis: xAxis, yAxis: yAxis, additionalAxes: [], series: [series]
        )
    }
}

// MARK: - Stacked Bar Chart Descriptor

/// For stacked bar charts — e.g. compliance band distribution over time.
struct StackedBarChartDescriptor: AXChartDescriptorRepresentable {
    struct Band {
        let name: String
        let dateLabels: [String]
        let values: [Int]
    }
    let title: String
    let dateLabels: [String]
    let bands: [Band]

    func makeChartDescriptor() -> AXChartDescriptor {
        let xAxis = AXCategoricalDataAxisDescriptor(
            title: L("Snapshot Date"),
            categoryOrder: dateLabels
        )
        let allValues = bands.flatMap(\.values).map(Double.init)
        let maxVal = allValues.max() ?? 1
        let yAxis = AXNumericDataAxisDescriptor(
            title: L("Device Count"),
            range: 0...max(maxVal * 1.1, 1.0),
            gridlinePositions: []
        ) { wholeInt($0).map { L("\($0) devices") } ?? "—" }

        let seriesData = bands.map { band in
            AXDataSeriesDescriptor(
                name: band.name,
                isContinuous: false,
                dataPoints: zip(band.dateLabels, band.values).map {
                    AXDataPoint(x: $0, y: Double($1))
                }
            )
        }

        return AXChartDescriptor(
            title: title,
            summary: nil,
            xAxis: xAxis, yAxis: yAxis, additionalAxes: [], series: seriesData
        )
    }
}
