import PDFKit
import XCTest
@testable import JamfReports

// MARK: - PDFExporterTests

extension PDFExporter.PrintLimits {
    /// For tests that print through WebKit itself: the app's limits sit well above what a quiet
    /// Mac needs, and a loaded one has run a small report past them (164 s against 120 s), so
    /// a slow print is not a failure of what the test checks.
    static let patient = PDFExporter.PrintLimits(load: .seconds(300), print: .seconds(300))
}

/// Tests for PDFExporter HTML-to-PDF conversion via WKWebView.createPDF.
///
/// All tests run on the main actor because WKWebView is main-thread-only.
/// A 15-second test timeout guards against WKWebView load hangs.
@MainActor
final class PDFExporterTests: XCTestCase {

    private nonisolated(unsafe) var outputDir: URL!

    override func setUpWithError() throws {
        outputDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PDFExporterTests_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: outputDir)
    }

    // MARK: - Tests

    /// A minimal HTML document must produce a file whose first five bytes are `%PDF-`.
    func testExportSimpleHTMLProducesValidPDF() async throws {
        let html = "<html><body><h1>Hello, Compliance</h1></body></html>"
        let dest = outputDir.appendingPathComponent("simple.pdf")

        try await PDFExporter.export(htmlString: html, to: dest, limits: .patient)

        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path),
                      "PDF file should exist at \(dest.path)")
        let magic = try Data(contentsOf: dest).prefix(5)
        XCTAssertEqual(String(bytes: magic, encoding: .ascii), "%PDF-",
                       "Output should begin with PDF magic bytes")
    }

    /// An empty HTML string is permissive — WKWebView loads it without error and
    /// produces a valid (possibly blank) PDF rather than throwing.
    func testExportEmptyHTMLStringProducesFile() async throws {
        let dest = outputDir.appendingPathComponent("empty.pdf")

        try await PDFExporter.export(htmlString: "", to: dest, limits: .patient)

        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.path),
                      "PDF file should exist even for empty HTML")
    }

    /// Generated PDFs must exceed 1 KB — a valid PDF with any content will be larger.
    func testPDFFileIsNonZeroSize() async throws {
        let html = """
        <html>
        <head><style>body { font-family: sans-serif; }</style></head>
        <body>
          <h1>Jamf Instance Report</h1>
          <table>
            <tr><th>Device</th><th>Status</th></tr>
            <tr><td>MacBook-001</td><td>Compliant</td></tr>
          </table>
        </body>
        </html>
        """
        let dest = outputDir.appendingPathComponent("sized.pdf")

        try await PDFExporter.export(htmlString: html, to: dest, limits: .patient)

        let size = (try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0
        XCTAssertGreaterThan(size, 1024, "PDF must be larger than 1 KB, got \(size) bytes")
    }

    /// The exporter should create intermediate directories if the destination path
    /// does not yet exist.
    func testExportCreatesIntermediateDirectories() async throws {
        let nested = outputDir
            .appendingPathComponent("a/b/c", isDirectory: true)
            .appendingPathComponent("report.pdf")
        let html = "<html><body>Nested</body></html>"

        try await PDFExporter.export(htmlString: html, to: nested, limits: .patient)

        XCTAssertTrue(FileManager.default.fileExists(atPath: nested.path),
                      "File should exist after creating intermediate directories")
    }

    // MARK: - Content check

    /// A print WebKit calls done but that left no bytes must fail, not become a report.
    func testRequirePDFRefusesAnEmptyFile() {
        XCTAssertThrowsError(try PDFExporter.requirePDF(Data())) { error in
            XCTAssertEqual(
                error.localizedDescription,
                "PDF export failed during render: the print operation wrote an empty file")
        }
    }

    /// Bytes that are not a PDF (a stalled print's leftovers, an HTML error page, a header cut
    /// short) fail with the same error.
    func testRequirePDFRefusesBytesWithoutAPDFHeader() {
        for bytes in ["<html>stalled</html>", "%PDF", " %PDF-1.4", "PDF-1.7"] {
            XCTAssertThrowsError(try PDFExporter.requirePDF(Data(bytes.utf8)), bytes) { error in
                XCTAssertEqual(
                    error.localizedDescription,
                    "PDF export failed during render: "
                        + "the print operation wrote a file that is not a PDF")
            }
        }
    }

    func testRequirePDFAcceptsAPDFHeader() throws {
        try PDFExporter.requirePDF(Data("%PDF-1.7\n%%EOF\n".utf8))
        try PDFExporter.requirePDF(Data("%PDF-".utf8))
    }

    /// The write step is where the check bites: bad bytes create no file, not even the folder,
    /// and leave a report already at the path as it was.
    func testWritePDFKeepsOutBadBytesAndLeavesAnExistingFileAlone() throws {
        let fresh = outputDir.appendingPathComponent("new-folder/report.pdf")
        XCTAssertThrowsError(try PDFExporter.writePDF(data: Data(), to: fresh))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: fresh.deletingLastPathComponent().path))

        let existing = outputDir.appendingPathComponent("report.pdf")
        let good = Data("%PDF-1.7\nold report".utf8)
        try PDFExporter.writePDF(data: good, to: existing)
        XCTAssertThrowsError(try PDFExporter.writePDF(data: Data("<html>".utf8), to: existing))
        XCTAssertEqual(try Data(contentsOf: existing), good)
    }

    /// `export` is the path every report takes: a print that left empty or non-PDF bytes must
    /// make it throw the render error and create nothing, not only fail `writePDF` on its own.
    func testExportRefusesWhatAnEmptyOrStalledPrintLeftAndCreatesNothing() async throws {
        let fresh = outputDir.appendingPathComponent("new-folder/report.pdf")
        for (label, bytes) in [("empty", Data()), ("html", Data("<html>stalled</html>".utf8))] {
            do {
                try await PDFExporter.export(
                    htmlString: "<p>x</p>", to: fresh, render: { _, _ in bytes })
                XCTFail("\(label): export wrote a report from bytes that are not a PDF")
            } catch let error as PDFExporter.PDFExportError {
                guard case .renderFailed = error else { return XCTFail("\(label): \(error)") }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path), label)
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: fresh.deletingLastPathComponent().path), label)
        }
    }

    /// A refused print leaves the report already at the path as it was.
    func testExportKeepsAnExistingReportWhenThePrintIsRefused() async throws {
        let existing = outputDir.appendingPathComponent("report.pdf")
        let good = Data("%PDF-1.7\nold report".utf8)
        try await PDFExporter.export(htmlString: "<p>x</p>", to: existing, render: { _, _ in good })
        do {
            try await PDFExporter.export(
                htmlString: "<p>x</p>", to: existing, render: { _, _ in Data() })
            XCTFail("export replaced a report with an empty print")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: existing), good)
    }

    /// The render step gets the HTML and the paper size `export` was given.
    func testExportHandsTheRenderStepTheHTMLAndPaperSize() async throws {
        let seen = ExportProbeBox()
        let dest = outputDir.appendingPathComponent("probe.pdf")
        try await PDFExporter.export(
            htmlString: "<p>probe</p>", to: dest, paperSize: CGSize(width: 100, height: 200),
            render: { html, size in
                seen.html = html
                seen.size = size
                return Data("%PDF-1.7\n".utf8)
            })
        XCTAssertEqual(seen.html, "<p>probe</p>")
        XCTAssertEqual(seen.size, CGSize(width: 100, height: 200))
    }

    // MARK: - Print callback

    private let paper = CGSize(width: 612, height: 792)

    /// AppKit keeps the print delegate unretained and messages it when the operation ends, however
    /// late. A print that ends after its timeout must still reach a live delegate (a freed one is
    /// a crash some time after the export failed), which then lets go of itself and removes the
    /// file the print wrote after the export had cleaned up. The probe ends the print only once
    /// the export has thrown, so "late" does not depend on how fast the Mac runs.
    func testAPrintThatEndsAfterItsTimeoutReachesALiveDelegateAndLeavesNoFile() async throws {
        let probe = LatePrintProbe(endsOnRelease: true, success: true, writesFile: true)
        do {
            _ = try await PDFExporter.printToPDF(
                "<p>x</p>", paper, limits: .init(load: .seconds(300), print: .milliseconds(50)),
                printStep: probe.step)
            XCTFail("a print that outlasted its limit returned a PDF")
        } catch PDFExporter.PDFExportError.timeout {}
        probe.release()
        let messaged = await eventually { probe.messaged }
        XCTAssertTrue(messaged, "the probe never sent its message")
        XCTAssertEqual(probe.delegateAliveWhenTheOperationEnded, true,
                       "the delegate was freed before the operation messaged it")
        let url = try XCTUnwrap(probe.printURL)
        let settled = await eventually {
            probe.delegate == nil && !FileManager.default.fileExists(atPath: url.path)
        }
        XCTAssertTrue(settled)
        XCTAssertNil(probe.delegate, "the delegate is still held after the one message it waits for")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "the print's late file was left in the temp folder")
    }

    /// A print that ends in time hands back the file it wrote, and the delegate lets go of itself.
    func testAPrintThatEndsInTimeReturnsItsFile() async throws {
        let probe = LatePrintProbe(endsOnRelease: false, success: true, writesFile: true)
        let data = try await PDFExporter.printToPDF(
            "<p>x</p>", paper, limits: .init(load: .seconds(300), print: .seconds(20)),
            printStep: probe.step)
        XCTAssertEqual(data, LatePrintProbe.bytes)
        let url = try XCTUnwrap(probe.printURL)
        let settled = await eventually { probe.delegate == nil }
        XCTAssertTrue(settled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// A message that comes twice (two hops queued before the first runs) finds the caller already
    /// resumed: one result, no second resume, and the delegate still lets go of itself.
    func testASecondMessageFromTheOperationChangesNothing() async throws {
        let probe = LatePrintProbe(
            endsOnRelease: false, success: true, writesFile: true, messages: 2)
        let data = try await PDFExporter.printToPDF(
            "<p>x</p>", paper, limits: .init(load: .seconds(300), print: .seconds(20)),
            printStep: probe.step)
        XCTAssertEqual(data, LatePrintProbe.bytes)
        let settled = await eventually { probe.delegate == nil }
        XCTAssertTrue(settled)
    }

    /// An operation that reports failure fails the export as a render failure, even when it left a
    /// file: the file is a part of a PDF, so it is not read and not kept.
    func testAPrintThatReportsFailureFailsTheExport() async throws {
        let probe = LatePrintProbe(endsOnRelease: false, success: false, writesFile: true)
        do {
            _ = try await PDFExporter.printToPDF(
                "<p>x</p>", paper, limits: .init(load: .seconds(300), print: .seconds(20)),
                printStep: probe.step)
            XCTFail("a print that reported failure returned a PDF")
        } catch let error as PDFExporter.PDFExportError {
            guard case .renderFailed(let detail) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(detail, "the print operation did not complete")
        }
        let url = try XCTUnwrap(probe.printURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path),
                       "the part of a PDF a failed print left was kept")
    }

    private func printFileRemovalLines() -> Int {
        LogBuffer.shared.snapshot(minLevel: .debug, limit: 2000)
            .filter { $0.message.hasPrefix("PDF print file not removed") }.count
    }

    /// The print file holds the report's data: a file that is already gone is the normal case and
    /// says nothing, but one that cannot be removed is logged, without its folder.
    func testAPrintFileThatCannotBeRemovedIsLoggedAndOneThatIsGoneIsNot() throws {
        let folder = outputDir.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("print.pdf")
        try Data("%PDF-".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        try XCTSkipIf(FileManager.default.isWritableFile(atPath: folder.path),
                      "a folder that stays writable cannot refuse the removal")

        let before = printFileRemovalLines()
        PDFExporter.removePrintFile(file)
        XCTAssertEqual(printFileRemovalLines(), before + 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let line = LogBuffer.shared.snapshot(minLevel: .debug, limit: 2000).last {
            $0.message.hasPrefix("PDF print file not removed")
        }?.message ?? ""
        XCTAssertFalse(line.contains(folder.path), line)

        PDFExporter.removePrintFile(outputDir.appendingPathComponent("never-existed.pdf"))
        XCTAssertEqual(printFileRemovalLines(), before + 1)
    }

    // MARK: - Pagination

    private func exportedDocument(_ html: String, name: String) async throws -> PDFDocument {
        let dest = outputDir.appendingPathComponent(name)
        try await PDFExporter.export(htmlString: html, to: dest, limits: .patient)
        return try XCTUnwrap(PDFDocument(url: dest), "no readable PDF at \(dest.path)")
    }

    /// The first page holding `marker`. When none does, the failure names the page count and
    /// the text length of every page and the PDF is copied out of the test's temp folder
    /// (removed at tear-down) so a load-sensitive failure can be opened afterwards.
    private func pageText(
        containing marker: String, in doc: PDFDocument, name: String
    ) throws -> String {
        let texts = (0..<doc.pageCount).map { doc.page(at: $0)?.string ?? "" }
        if let hit = texts.first(where: { $0.contains(marker) }) { return hit }
        let kept = FileManager.default.temporaryDirectory
            .appendingPathComponent("PDFExporterTests-failures", isDirectory: true)
        try? FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        let copy = kept.appendingPathComponent("\(UUID().uuidString)-\(name)")
        try? FileManager.default.copyItem(at: outputDir.appendingPathComponent(name), to: copy)
        struct MarkerMissing: Error, CustomStringConvertible { let description: String }
        throw MarkerMissing(description: "no page of \(name) holds \"\(marker)\": "
            + "\(doc.pageCount) pages, text lengths \(texts.map(\.count)), "
            + "PDF kept at \(copy.path)")
    }

    /// A document longer than a page fills as many pages as it needs, each with text, and
    /// its last line lands on the last page (the export held only the first page before).
    func testALongDocumentFillsSeveralPages() async throws {
        let rows = (1...200).map { "<p>Row \($0) of the long report</p>" }.joined()
        let doc = try await exportedDocument(
            "<html><body>\(rows)<p>END-OF-REPORT</p></body></html>", name: "long.pdf")
        XCTAssertGreaterThan(doc.pageCount, 3)
        for index in 0..<doc.pageCount {
            XCTAssertFalse((doc.page(at: index)?.string ?? "").isEmpty, "page \(index) is blank")
        }
        XCTAssertTrue(doc.page(at: doc.pageCount - 1)?.string?.contains("END-OF-REPORT") == true)
    }

    /// The template's page breaks (`ReportEngine.applyPagination`) start a new page.
    func testACSSPageBreakStartsANewPage() async throws {
        let html = """
        <html><head><style>section { page-break-after: always; }
        section:last-of-type { page-break-after: avoid; }</style></head>
        <body><section>First section</section><section>Second section</section></body></html>
        """
        let doc = try await exportedDocument(html, name: "breaks.pdf")
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertTrue(doc.page(at: 0)?.string?.contains("First section") == true)
        XCTAssertTrue(doc.page(at: 1)?.string?.contains("Second section") == true)
    }

    /// One section per page: the summary blocks share the first page and each detail group
    /// starts its own, with no empty page after the last.
    func testSectionPerPageKeepsTheSummaryTogetherAndGivesEachGroupAPage() async throws {
        func group(_ name: String) -> String {
            "<section class=\"group-section\"><details class=\"group\" open>" +
                "<summary>\(name)</summary><p>\(name) body</p></details></section>"
        }
        let html = ReportEngine.applyPagination(html: """
            <html><head></head><body><main>
            <section class="summary-block"><p>At a glance</p></section>
            <section class="summary-block"><p>Needs attention</p></section>
            \(group("Security group"))\(group("Patching group"))
            </main></body></html>
            """, strategy: .sectionPerPage)
        let doc = try await exportedDocument(html, name: "section-per-page.pdf")
        XCTAssertEqual(doc.pageCount, 3)
        let first = doc.page(at: 0)?.string ?? ""
        XCTAssertTrue(first.contains("At a glance") && first.contains("Needs attention"))
        XCTAssertTrue(doc.page(at: 1)?.string?.contains("Security group body") == true)
        XCTAssertTrue(doc.page(at: 2)?.string?.contains("Patching group body") == true)
    }

    /// With the report's print CSS, a block shorter than a page is not split by a page break:
    /// whichever height the spacer puts the heading at, it stays on a page with its table's
    /// header and first row. (Without the rule the heading fell alone, or with only the
    /// header row, at the foot of a page for spacers of about 800 to 840 points.)
    func testAShortBlockKeepsItsHeadingWithItsTable() async throws {
        let css = HtmlReport(config: ReportConfig().withDefaults(), dataDir: outputDir)
            .buildCSS(accentColor: "#2D5EA2")
        let rows = (1...12).map { "<tr><td>row-\($0)</td><td>cell</td></tr>" }.joined()
        for spacer in stride(from: 760, through: 880, by: 12) {
            let html = """
            <html><head>\(css)</head><body><main>
            <div style="height:\(spacer)px"></div>
            <div class="block"><h3>BLOCK-HEADING</h3>
            <table class="data-table"><thead><tr><th>HEAD-CELL</th><th>x</th></tr></thead>
            <tbody>\(rows)</tbody></table></div></main></body></html>
            """
            let doc = try await exportedDocument(html, name: "heading-\(spacer).pdf")
            let page = try pageText(containing: "BLOCK-HEADING", in: doc,
                                    name: "heading-\(spacer).pdf")
            XCTAssertTrue(page.contains("HEAD-CELL") && page.contains("row-1"),
                          "the block was split after its heading (spacer \(spacer))")
        }
    }

    /// A detail group's heading stays on the page with the start of its body, also when the
    /// first block (a chart and its daily-values table, like the Trends group's) is nearly a
    /// page tall: the block is shorter than a page but not than what the heading leaves.
    func testAGroupHeadingStaysWithItsFirstBlock() async throws {
        let css = HtmlReport(config: ReportConfig().withDefaults(), dataDir: outputDir)
            .buildCSS(accentColor: "#2D5EA2")
        let chart = """
        <svg viewBox="0 0 620 220" class="history-svg"><rect width="620" height="220" fill="#ccc"/></svg>
        """
        for count in stride(from: 14, through: 40, by: 1) {
            let rows = (1...count).map { "<tr><td>row-\($0)</td><td>cell</td></tr>" }.joined()
            let html = ReportEngine.applyPagination(html: """
                <html><head>\(css)</head><body><main>
                <section class="group-section"><details class="group" open>
                <summary><span class="grp-title">TRENDS-HEADING</span>
                <span class="grp-sum"> - 13 days of history</span></summary>
                <div class="group-body"><div class="block" id="timeline"><h3>CHART-TITLE</h3>
                <p class="timeline-note">13 snapshots</p>\(chart)
                <details class="show-all" open><summary>Daily values</summary>
                <table class="data-table"><thead><tr><th>Date</th><th>x</th></tr></thead>
                <tbody>\(rows)</tbody></table></details></div></div>
                </details></section></main></body></html>
                """, strategy: .sectionPerPage)
            let doc = try await exportedDocument(html, name: "group-heading-\(count).pdf")
            let page = try pageText(containing: "TRENDS-HEADING", in: doc,
                                    name: "group-heading-\(count).pdf")
            XCTAssertTrue(page.contains("CHART-TITLE"),
                          "the group heading was left without its body (\(count) rows)")
        }
    }

    /// Backgrounds print: the report's bars and severity pills are background colours.
    func testBackgroundColoursPrint() async throws {
        let html = """
        <html><body style="margin:0"><div style="background:#ff0000;height:300px">\
        </div></body></html>
        """
        let doc = try await exportedDocument(html, name: "background.pdf")
        let page = try XCTUnwrap(doc.page(at: 0))
        let image = page.thumbnail(of: CGSize(width: 612, height: 792), for: .mediaBox)
        let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init))
        // A point inside the div: below the half-inch top margin, in the middle of the page.
        let x = bitmap.pixelsWide / 2
        let y = bitmap.pixelsHigh * 150 / 792
        let colour = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(colour.redComponent, 0.8)
        XCTAssertLessThan(colour.greenComponent, 0.3, "the background did not print")
    }
}

/// Stands in for WebKit's print: the operation "ends" when the test releases it (or at once), as
/// AppKit would message the delegate it keeps unretained, so only `weak` references to it are
/// kept here.
@MainActor
private final class LatePrintProbe {
    static let bytes = Data("%PDF-1.7\nprobe".utf8)

    private let endsOnRelease: Bool
    private let success: Bool
    private let writesFile: Bool
    private let messages: Int
    private let gate = AsyncStream.makeStream(of: Void.self)
    private(set) weak var delegate: PrintDelegate?
    private(set) var printURL: URL?
    private(set) var delegateAliveWhenTheOperationEnded: Bool?
    private(set) var messaged = false

    init(endsOnRelease: Bool, success: Bool, writesFile: Bool, messages: Int = 1) {
        self.endsOnRelease = endsOnRelease
        self.success = success
        self.writesFile = writesFile
        self.messages = messages
    }

    var step: PDFExporter.PrintStep {
        { [self] operation, _, delegate in
            self.delegate = delegate
            printURL = operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] as? URL
            Task { @MainActor in
                if endsOnRelease { for await _ in gate.stream { break } }
                delegateAliveWhenTheOperationEnded = self.delegate != nil
                if writesFile, let printURL { try? Self.bytes.write(to: printURL) }
                for _ in 0..<messages {
                    self.delegate?.printOperationDidRun(operation, success: success, contextInfo: nil)
                }
                messaged = true
            }
        }
    }

    func release() { gate.continuation.yield() }
}

/// Polls until `condition` holds and says whether it did. Once the export has returned only
/// main-actor hops remain, so the limit is far above what they need and short enough that a
/// regression fails in seconds.
@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// What the injected render step saw, read back after `export` returns.
private final class ExportProbeBox: @unchecked Sendable {
    var html: String?
    var size: CGSize?
}
