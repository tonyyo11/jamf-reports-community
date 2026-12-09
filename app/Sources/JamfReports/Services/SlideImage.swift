import Foundation

/// A chart Present draws as an image, in English, dated by the data it was drawn from (spec §7).
enum SlideChart {
    case adoption(AdoptionSlide)
}

/// The workbook's macOS adoption chart.
struct AdoptionSlide {
    let data: BarChartData
    let footnote: String
    let asOf: Date
}

enum SlideImage {
    static func chart(from figures: AdoptionFigures) -> SlideChart {
        Localization.english {
            .adoption(AdoptionSlide(
                data: OSAdoptionChart.chartData(figures.bars),
                footnote: OSAdoptionChart.footnote(figures.bars, hasFeed: figures.hasFeed),
                asOf: figures.asOf))
        }
    }

    /// Nil when there is nothing to draw.
    static func render(_ chart: SlideChart) -> Data? {
        Localization.english {
            switch chart {
            case .adoption(let slide):
                ChartRenderer.barChart(
                    data: slide.data, yAxis: .percent, title: "macOS Adoption by Major Version",
                    yLabel: "Percent of Macs", footnote: slide.footnote, asOf: slide.asOf)
            }
        }
    }
}
