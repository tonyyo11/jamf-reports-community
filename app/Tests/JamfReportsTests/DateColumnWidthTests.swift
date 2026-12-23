import AppKit
import SwiftUI
import XCTest

@testable import JamfReports

/// A table cell that shows `FileDisplay.shortDate` must hold it in every region measured here.
@MainActor
final class DateColumnWidthTests: XCTestCase {
    /// The cell's text starts inside the column.
    private let cellPadding: CGFloat = 12

    private let regions = [
        "en_US", "en_GB", "fr_FR", "fr_CA", "es_ES", "es_MX", "de_DE", "de_CH", "pt_BR", "it_IT",
        "ja_JP", "ko_KR", "zh_CN", "zh_TW", "ru_RU", "pl_PL", "nl_NL", "sv_SE", "da_DK", "nb_NO",
        "fi_FI", "tr_TR", "cs_CZ", "hu_HU", "el_GR", "vi_VN",
    ]

    func testEveryRegionsWidestDateFitsATableColumn() throws {
        let font = try mono(size: 11.5)
        for region in regions {
            let widest = widestShortDate(region, font: font)
            XCTAssertLessThanOrEqual(
                widest.width + cellPadding, FileDisplay.shortDateColumnWidth,
                "\(region): \(widest.text) is \(widest.width) pt")
        }
    }

    func testTheScheduleRunColumnsHoldTheWidestDate() {
        XCTAssertGreaterThanOrEqual(
            SchedulesView.nextRunWidth().min, FileDisplay.shortDateColumnWidth)
        XCTAssertGreaterThanOrEqual(
            SchedulesView.lastRunWidth(), FileDisplay.shortDateColumnWidth)
    }

    /// A table scrolls sideways, its row menu out of sight, when its columns ask for more than
    /// its card: here an 1100 pt window less the sidebar and the page padding.
    func testTheScheduleTableFitsAnElevenHundredPointWindow() {
        let card = 1100 - Theme.Metrics.sidebarWidthExpanded - 2 * Theme.Metrics.pagePadH
        XCTAssertLessThanOrEqual(
            PageTableMetrics.columnsWidth(SchedulesView.columnIdeals()), card)
    }

    /// The same card in every language the app ships: a longer header widens its column.
    func testTheScheduleTableFitsInEveryLanguage() throws {
        let card = 1100 - Theme.Metrics.sidebarWidthExpanded - 2 * Theme.Metrics.pagePadH
        for language in LocalizationCatalogTests.languages {
            let title = { (key: String) throws -> String in
                let entry = LocalizationCatalogTests.catalog.first { $0.key == key }
                return try XCTUnwrap(entry?.units[language]?.first?.value, "\(language) \(key)")
            }
            let ideals = SchedulesView.columnIdeals(
                nextRun: try title("Next Run"), lastRun: try title("Last Run"),
                outputs: try title("Outputs"))
            XCTAssertLessThanOrEqual(PageTableMetrics.columnsWidth(ideals), card, language)
        }
    }

    /// A free-text pill wider than its column is cut there, not drawn over the next cell.
    func testAPillTakesNoMoreThanItsColumn() {
        let pill = Pill(text: "a-very-long-profile-name-that-no-column-holds", tone: .gold)
            .truncatingWithHelp()
        let size = NSHostingController(rootView: pill)
            .sizeThatFits(in: CGSize(width: 90, height: 40))
        XCTAssertLessThanOrEqual(size.width, 90)
    }

    /// The Sources file list shows the numeric day in its 110 pt column.
    func testEveryRegionsDayFitsTheSourcesColumn() throws {
        let font = try mono(size: 11.5)
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        for region in regions {
            for month in 1...12 {
                let parts = DateComponents(year: 2026, month: month, day: 28, hour: 12)
                let date = try XCTUnwrap(calendar.date(from: parts))
                let text = FileDisplay.day(date, locale: Locale(identifier: region), timeZone: utc)
                let width = (text as NSString).size(withAttributes: [.font: font]).width
                XCTAssertLessThanOrEqual(width + cellPadding, 110, "\(region): \(text)")
            }
        }
    }

    /// Protect's Created and Last Connection cells are fixed frames in the system mono at caption
    /// size.
    func testEveryRegionsDayFitsTheProtectCells() throws {
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        let utc = TimeZone(identifier: "UTC") ?? .gmt
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        for region in regions {
            for month in [1, 10, 12] {
                let parts = DateComponents(year: 2026, month: month, day: 28, hour: 12)
                let date = try XCTUnwrap(calendar.date(from: parts))
                let text = FileDisplay.day(date, locale: Locale(identifier: region), timeZone: utc)
                let width = (text as NSString).size(withAttributes: [.font: font]).width
                XCTAssertLessThanOrEqual(
                    width, ProtectView.computerAgentWidths.lastConnection, "\(region): \(text)")
            }
        }
    }

    /// The run list is 260 pt: 20 of card and row padding each side, then the date beside the
    /// status pill (about 70 pt) at 10.5 pt.
    func testEveryRegionsWidestDateFitsARunListRow() throws {
        let font = try mono(size: 10.5)
        for region in regions {
            let widest = widestShortDate(region, font: font)
            XCTAssertLessThanOrEqual(widest.width, 150, "\(region): \(widest.text)")
        }
    }

    private func mono(size: CGFloat) throws -> NSFont {
        FontRegistry.registerBundledFonts()
        return try XCTUnwrap(NSFont(name: "IBMPlexMono-Regular", size: size))
    }

    /// Every month, a two-digit day and both halves of the day.
    private func widestShortDate(_ region: String, font: NSFont) -> (text: String, width: CGFloat) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        var widest = (text: "", width: CGFloat(0))
        for month in 1...12 {
            for hour in [0, 12, 22] {
                let parts = DateComponents(year: 2026, month: month, day: 28, hour: hour, minute: 58)
                guard let date = calendar.date(from: parts) else { continue }
                let text = FileDisplay.shortDate(
                    date, locale: Locale(identifier: region), timeZone: calendar.timeZone)
                let width = (text as NSString).size(withAttributes: [.font: font]).width
                if width > widest.width { widest = (text, width) }
            }
        }
        return widest
    }
}
