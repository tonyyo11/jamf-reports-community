import Foundation
import XCTest
@testable import JamfReports

/// A control VoiceOver cannot name reads as "button", "popup button" or "toggle". The house
/// button speaks its title, a `Picker` its title (drawn or hidden), and `PNPToggle` its `label`,
/// so an empty title is an unnamed control. A visible label beside a control does not name it:
/// it is a sibling, not the control's own. The compiler holds `PNPToggle`'s label; this reads
/// the sources for the two empty titles it cannot see.
final class UnnamedControlScanTests: XCTestCase {

    private var views: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
    }

    private func hits(_ pattern: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: pattern)
        let files = FileManager.default.enumerator(at: views, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertGreaterThan(files.count, 50, "the scan found no view sources")
        var found: [String] = []
        for file in files.sorted(by: { $0.path < $1.path }) {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated()
            where regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                found.append("\(file.lastPathComponent):\(index + 1)")
            }
        }
        return found
    }

    func testNoPickerHasAnEmptyTitle() throws {
        XCTAssertEqual(try hits(#"\b(Date)?Picker\(\s*""\s*[,)]"#), [])
    }

    func testNoButtonHasAnEmptyTitle() throws {
        XCTAssertEqual(try hits(#"PNPButton\(\s*title:\s*""\s*[,)]"#), [])
    }
}
