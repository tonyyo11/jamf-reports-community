import XCTest

/// A test that prints a report through real WebKit runs under the limits it is given. The
/// standard ones (10 s to load, 120 s to print) suit a person waiting for a report; a Mac busy
/// with the rest of the suite can pass them, and the timeout then fails a test that is not about
/// time. So every test call of `ReportEngine.generatePDF`, `PDFExporter.printToPDF` and
/// `PDFExporter.export` names its `limits:` (`.patient` for real WebKit) or supplies the bytes
/// itself with `render:`.
///
/// `CLIBridge.generatePDF` takes no limits and is not scanned: its test calls refuse the slug or
/// the destination before any print, or ignore the print's outcome (`try?`).
final class PDFPrintLimitScanTests: XCTestCase {
    private static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

    func testEveryTestPrintNamesItsLimitsOrSuppliesTheBytes() throws {
        let call = try NSRegularExpression(
            pattern: #"(?:ReportEngine\.generatePDF|PDFExporter\.(?:printToPDF|export))\("#)
        var sites = 0
        var strays: [String] = []
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.tests, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let chars = Array(text.utf16)
            for match in call.matches(in: text, range: NSRange(location: 0, length: chars.count)) {
                sites += 1
                let start = match.range.upperBound
                var depth = 1
                var end = start
                while end < chars.count, depth > 0 {
                    if chars[end] == 0x28 { depth += 1 }  // "("
                    if chars[end] == 0x29 { depth -= 1 }  // ")"
                    end += 1
                }
                let arguments = (text as NSString).substring(
                    with: NSRange(location: start, length: end - start))
                if !arguments.contains("limits:"), !arguments.contains("render:") {
                    let line = chars[..<match.range.location].filter { $0 == 10 }.count + 1
                    strays.append("\(url.lastPathComponent):\(line)")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(sites, 15, "the scan found the test print calls")
        XCTAssertEqual(strays, [], "a test print under the standard limits; pass `.patient`")
    }
}
