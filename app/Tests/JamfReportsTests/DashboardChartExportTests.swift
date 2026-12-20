import ImageIO
import SwiftUI
import XCTest
@testable import JamfReports

/// Tests for `DashboardChartExport.filename(for:profile:)` and its `sanitize`
/// helper (exercised indirectly through the public `filename` function).
///
/// The class is `@MainActor` because `DashboardChartExport` is a `@MainActor`
/// enum and `filename` is MainActor-isolated via `dateStampFormatter`.
@MainActor
final class DashboardChartExportTests: XCTestCase {

    // Timestamp component format for regex assertions (date + time since the
    // export-collision fix — exports a second apart must not overwrite).
    private let datePattern = #"\d{4}-\d{2}-\d{2}_\d{6}"#

    // MARK: - Normal label + profile produces expected structure

    func testNormalLabelAndProfile() {
        let result = DashboardChartExport.filename(for: "Fleet Overview", profile: "acme")
        XCTAssert(
            result.hasPrefix("acme-Fleet-Overview-"),
            "Expected 'acme-Fleet-Overview-<date>.png', got '\(result)'"
        )
        XCTAssert(result.hasSuffix(".png"))
        XCTAssertFalse(result.contains("--"), "No consecutive hyphens: \(result)")
    }

    func testResultMatchesDatePattern() throws {
        let result = DashboardChartExport.filename(for: "OS Versions", profile: "org")
        let regex = try NSRegularExpression(
            pattern: #"^org-OS-Versions-\d{4}-\d{2}-\d{2}_\d{6}\.png$"#
        )
        let range = NSRange(result.startIndex..., in: result)
        XCTAssertNotNil(
            regex.firstMatch(in: result, range: range),
            "Filename '\(result)' did not match expected pattern"
        )
    }

    // MARK: - Slashes and spaces become hyphens, not consecutive

    func testSlashesAndSpacesBecomeHyphens() {
        let result = DashboardChartExport.filename(for: "Top/Level Charts", profile: "org")
        XCTAssertFalse(result.contains("/"), "Slashes must be sanitized")
        XCTAssertFalse(result.contains("--"), "No consecutive hyphens after sanitization")
        XCTAssert(result.hasSuffix(".png"))
    }

    func testSpacesInLabelBecomeHyphens() {
        let result = DashboardChartExport.filename(for: "Security Posture", profile: "acme")
        XCTAssert(result.contains("Security-Posture"), "Spaces become hyphens: \(result)")
    }

    // MARK: - Path traversal input produces clean output

    func testPathTraversalInputNoLeadingDots() {
        // "../../etc" → slashes removed → "..-..-etc" → collapse → "..-.-etc" → trim dots/hyphens
        let result = DashboardChartExport.filename(for: "../../etc", profile: "acme")
        XCTAssertFalse(result.hasPrefix("."), "Must not start with a dot: \(result)")
        XCTAssertFalse(result.contains("--"), "No consecutive hyphens: \(result)")
        XCTAssert(result.hasSuffix(".png"))
    }

    func testInputWithLeadingDotsNoHiddenFile() {
        let result = DashboardChartExport.filename(for: ".hidden", profile: "org")
        XCTAssertFalse(result.hasPrefix("."), "Leading dot must be stripped: \(result)")
    }

    // MARK: - Empty profile omits leading profile segment

    func testEmptyProfileOmitsProfileSegment() throws {
        let result = DashboardChartExport.filename(for: "Patch Status", profile: "")
        let regex = try NSRegularExpression(
            pattern: #"^Patch-Status-\d{4}-\d{2}-\d{2}_\d{6}\.png$"#
        )
        let range = NSRange(result.startIndex..., in: result)
        XCTAssertNotNil(
            regex.firstMatch(in: result, range: range),
            "Empty profile must omit profile segment; got '\(result)'"
        )
        XCTAssertFalse(result.hasPrefix("-"), "Must not start with a hyphen: \(result)")
    }

    // MARK: - Repeated special characters collapse to single hyphen

    func testRepeatedSpecialCharactersCollapse() {
        // Multiple consecutive spaces/symbols become one hyphen.
        let result = DashboardChartExport.filename(for: "A   B", profile: "org")
        XCTAssertFalse(result.contains("--"), "Repeated separators must collapse: \(result)")
        XCTAssert(result.contains("A-B"), "Should produce 'A-B' segment: \(result)")
    }

    func testManyConsecutiveHyphensInInput() {
        let result = DashboardChartExport.filename(for: "A---B", profile: "org")
        XCTAssertFalse(result.contains("--"), "Must collapse: \(result)")
        XCTAssert(result.contains("A-B"), "Should produce 'A-B': \(result)")
    }

    // MARK: - Output always ends with .png

    func testAlwaysHasPngExtension() {
        let result = DashboardChartExport.filename(for: "Any Label", profile: "p")
        XCTAssert(result.hasSuffix(".png"))
    }

    func testTheDefaultFooterNamesTheSourceItIsGiven() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(
            DashboardExportCanvas<EmptyView>.footer(source: "CSV export", now: now),
            "Source: CSV export · Generated 2027-01-15 08:00 UTC")
        XCTAssertEqual(
            DashboardExportCanvas<EmptyView>.footer(source: FigureSource.jamfCLI, now: now),
            "Source: jamf-cli snapshots · Generated 2027-01-15 08:00 UTC")
    }

    /// A canvas given no source says nothing a reader could take for a measured one.
    func testACanvasGivenNoSourceNamesSavedSummaries() {
        let canvas = DashboardExportCanvas(title: "T", subtitle: nil, footnote: nil) {
            Color.clear
        }
        XCTAssertEqual(canvas.source, "saved summaries")
    }

    /// Writes the export canvas with a CSV source to `JRC_CHART_PREVIEW_DIR` for a person to look
    /// at. Skipped unless that names a folder.
    func testWriteTheExportCanvasWhenAsked() throws {
        guard let dir = ProcessInfo.processInfo.environment["JRC_CHART_PREVIEW_DIR"], !dir.isEmpty
        else { throw XCTSkip("set JRC_CHART_PREVIEW_DIR to write the export canvas") }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for (name, source) in [("csv", "CSV export"), ("jamf-cli", FigureSource.jamfCLI)] {
            let png = DashboardChartExport.png(
                DashboardExportCanvas(
                    title: "Stale devices", subtitle: "2026-12-01 → 2026-12-05", footnote: nil,
                    source: source) { Color.clear })
            try XCTUnwrap(png).write(to: out.appendingPathComponent("export-canvas-\(name).png"))
        }
        // The Patch Titles table at the most rows the export draws, under its footer.
        let capped = Self.patchRows(PatchView.pngExportRowCap)
        let cappedPNG = DashboardChartExport.png(
            DashboardExportCanvas(
                title: "Patch Titles", subtitle: "Fleet patch compliance summary",
                footnote: nil, source: FigureSource.named(FigureSource.jamfCLI, demo: true)) {
                    PatchTitlesTableExport(titles: Array(capped), omitted: 7)
                })
        try XCTUnwrap(cappedPNG).write(
            to: out.appendingPathComponent("export-canvas-patch-titles-capped.png"))
        // The Patch Titles table under its footer, live and in demo mode.
        let titles = DemoData.patchStatus.titles.prefix(6)
        for (name, demo) in [("patch-titles-live", false), ("patch-titles-demo", true)] {
            let png = DashboardChartExport.png(
                DashboardExportCanvas(
                    title: "Patch Titles", subtitle: "Fleet patch compliance summary",
                    footnote: nil, source: FigureSource.named(FigureSource.jamfCLI, demo: demo)) {
                        PatchTitlesTableExport(titles: Array(titles), omitted: 0)
                    })
            try XCTUnwrap(png).write(to: out.appendingPathComponent("export-canvas-\(name).png"))
        }
        // The explicit footnote of an export that names a report command, live and in demo mode.
        for (name, demo) in [("footnote-live", false), ("footnote-demo", true)] {
            let source = FigureSource.named("pro report security", demo: demo)
            let png = DashboardChartExport.png(
                DashboardExportCanvas(
                    title: "Compliance Bands", subtitle: "Compliance Posture",
                    footnote: "Source: \(source) · 12 devices banded by control-gap count") {
                        Color.clear
                    })
            try XCTUnwrap(png).write(to: out.appendingPathComponent("export-canvas-\(name).png"))
        }
    }

    /// RGBA pixels of a PNG, top row first, with its pixel size.
    private func pixels(_ png: Data) throws -> (bytes: [UInt8], width: Int, height: Int) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (bytes, w, h)
    }

    /// Rows with a title and a version far wider than their columns, as the longest real ones.
    private static func patchRows(_ count: Int) -> [PatchStatusRow] {
        (0..<count).map { index in
            PatchStatusRow(
                title: "An application title far longer than its column, number \(index)",
                id: "t\(index)", onLatest: 1_100, onOther: 134, total: 1_234,
                latest: "2024.12.3.1234567-beta.2.rc1", compliancePct: "89.1%")
        }
    }

    /// The Patch Titles table sits between the canvas's title and its source footer, at the most
    /// rows the export draws with the "not shown" line under them: the title and the footer
    /// have ink on the same pixel rows as the canvas drawn with no table at all (anti-aliasing
    /// differs a little between two renders, so the rows are compared, not the pixels). The
    /// table used to carry a 848x448 frame of its own and paint over both.
    func testThePatchTitlesExportKeepsTheCanvasHeaderAndFooter() throws {
        let rows = Self.patchRows(PatchView.pngExportRowCap)
        func canvas(
            _ titles: [PatchStatusRow], omitted: Int
        ) throws -> (bytes: [UInt8], width: Int) {
            let png = DashboardChartExport.png(DashboardExportCanvas(
                title: "Patch Titles", subtitle: "Fleet patch compliance summary",
                footnote: "Source: demo data · Generated 2027-01-15 08:00 UTC") {
                    PatchTitlesTableExport(titles: titles, omitted: omitted)
                })
            let (bytes, width, _) = try pixels(try XCTUnwrap(png))
            return (bytes, width)
        }
        let full = try canvas(rows, omitted: 7)
        let noLine = try canvas(rows, omitted: 0)
        let empty = try canvas([], omitted: 0)
        XCTAssertEqual(full.width, empty.width)
        let rowBytes = full.width * 4
        /// The pixel rows in `rows` with any pixel clearly off the canvas's background.
        func inkRows(_ image: (bytes: [UInt8], width: Int), in rows: Range<Int>) -> [Int] {
            rows.filter { y in
                (0..<image.width).contains { x in
                    let i = y * rowBytes + x * 4
                    return abs(Int(image.bytes[i]) - 248) > 40
                        || abs(Int(image.bytes[i + 1]) - 250) > 40
                }
            }
        }
        // The table is drawn between them: the band holds more ink with the rows than with the
        // header alone, and the "not shown" line adds ink under the rows that the same rows
        // without it lack.
        let band = (76 * 2)..<((448 - 40) * 2)
        let headerInk = inkRows(empty, in: band)
        let tableInk = inkRows(noLine, in: band)
        XCTAssertGreaterThan(
            tableInk.count, headerInk.count + 100, "the rows draw more than the header")
        let lineInk = inkRows(full, in: band)
        XCTAssertGreaterThan(
            lineInk.count, tableInk.count, "the omitted titles line draws under the rows")
        XCTAssertGreaterThan(
            try XCTUnwrap(lineInk.last), try XCTUnwrap(tableInk.last), "and sits below the last row")
        // Points to pixels at 2x: the title is the top 76 points, the footer the bottom 40.
        for (name, rows) in [("title", 0..<(76 * 2)), ("footer", ((448 - 40) * 2)..<(448 * 2))] {
            let expected = inkRows(empty, in: rows)
            XCTAssertFalse(expected.isEmpty, "the canvas draws its \(name)")
            XCTAssertEqual(inkRows(full, in: rows), expected, "the table covers the \(name)")
        }
    }

    /// The count texts an exported image prints: the digits grouped in English, and a singular
    /// for one, the same on every export (the slide's range line, the Trends subtitle, the
    /// adoption footnote, the table's "not shown" line and the totals under the donuts).
    func testExportCountTextsGroupDigitsAndSaySingularForOne() throws {
        XCTAssertEqual(DashboardChartExport.counted(1, "device", "devices"), "1 device")
        XCTAssertEqual(DashboardChartExport.counted(0, "device", "devices"), "0 devices")
        XCTAssertEqual(DashboardChartExport.counted(1_234, "plan", "plans"), "1,234 plans")
        let first = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-06T12:00:00Z"))
        let last = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-05T12:00:00Z"))
        XCTAssertEqual(
            DashboardChartExport.snapshotRange(first: first, last: last, count: 30),
            "\(SummaryJSONParser.dateFormatter.string(from: first)) → "
                + "\(SummaryJSONParser.dateFormatter.string(from: last)) · 30 snapshots")
        XCTAssertTrue(
            DashboardChartExport.snapshotRange(first: first, last: last, count: 1_234)
                .hasSuffix("· 1,234 snapshots"))
        XCTAssertTrue(
            DashboardChartExport.snapshotRange(first: first, last: first, count: 1)
                .hasSuffix("· 1 snapshot"))
        XCTAssertEqual(PatchTitlesTableExport.omittedLine(1), "+ 1 more title not shown")
        XCTAssertEqual(PatchTitlesTableExport.omittedLine(7), "+ 7 more titles not shown")
        XCTAssertEqual(
            PatchTitlesTableExport.omittedLine(1_234), "+ 1,234 more titles not shown")
        func bar(_ macs: Int) -> OSAdoptionChart.Bar {
            OSAdoptionChart.Bar(
                major: 26, label: "macOS 26", macs: macs, onLatest: nil, latest: nil)
        }
        XCTAssertEqual(
            OSAdoptionChart.footnote([bar(12_345)], hasFeed: false),
            "Share of all 12,345 Macs; no SOFA feed cached, so latest releases are not shown.")
        XCTAssertTrue(
            OSAdoptionChart.footnote([bar(1)], hasFeed: true).hasPrefix("Share of all 1 Mac;"))
    }

    /// The Extension Attributes value export's footer names its source and its rows, and its
    /// canvas renders live and in demo mode (written for a person to look at when asked).
    func testTheValueExportFooterNamesItsSourceAndRows() throws {
        XCTAssertEqual(DashboardChartExport.count(1_234), "1,234")
        XCTAssertEqual(DashboardChartExport.count(999), "999")
        XCTAssertEqual(DashboardChartExport.count(1_234_567), "1,234,567")
        XCTAssertEqual(
            BarChartExportView.footerText(source: "ea-results", rows: 1_234),
            "Source: ea-results · Rows: 1,234")
        XCTAssertEqual(
            BarChartExportView.footerText(
                source: FigureSource.named("ea-results", demo: true), rows: 12),
            "Source: demo data · Rows: 12")
        guard let dir = ProcessInfo.processInfo.environment["JRC_CHART_PREVIEW_DIR"], !dir.isEmpty
        else { return }
        let out = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for (name, demo) in [("live", false), ("demo", true)] {
            let png = DashboardChartExport.png(BarChartExportView(
                distribution: .init(
                    eaName: "FileVault Status",
                    top: [.init(value: "Enabled", count: 1_102),
                          .init(value: "Disabled", count: 98)],
                    otherCount: 34, distinctValueCount: 3),
                totalDevices: 1_234, totalRowCount: 1_234,
                snapshotDate: Date(timeIntervalSince1970: 1_796_000_000),
                source: FigureSource.named("ea-results", demo: demo)))
            try XCTUnwrap(png).write(to: out.appendingPathComponent("ea-value-export-\(name).png"))
        }
    }

    // MARK: - An exported image is output, so it is English

    /// `L` text and the locale `Text` literals read, as the export renders them, and on screen.
    func testAnExportedImageRendersEnglishWhileTheScreenStaysLocalized() throws {
        let seen = ExportProbe.Seen()
        let data = Localization.$isPseudo.withValue(true) {
            XCTAssertTrue(L("x").contains("\u{27E6}"), "the seam marks text in this scope")
            let png = DashboardChartExport.png(
                DashboardExportCanvas(title: "T", subtitle: nil, footnote: nil) {
                    ExportProbe(seen: seen)
                })
            XCTAssertTrue(L("x").contains("\u{27E6}"), "the screen keeps the app's language")
            return png
        }
        XCTAssertFalse(try XCTUnwrap(data).isEmpty)
        XCTAssertEqual(seen.text, "Measured differently")
        XCTAssertEqual(seen.language, "en")
    }
}

/// Records what a view inside the export reads while it renders.
private struct ExportProbe: View {
    final class Seen { var text: String?; var language: String? }
    let seen: Seen
    @Environment(\.locale) private var locale

    var body: some View {
        seen.text = L("Measured differently")
        seen.language = locale.language.languageCode?.identifier
        return Text(seen.text ?? "")
    }
}

