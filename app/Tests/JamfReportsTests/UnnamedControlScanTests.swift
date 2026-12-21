import Foundation
import XCTest
@testable import JamfReports

/// A control VoiceOver cannot name reads as "button", "popup button" or "toggle". The house
/// button speaks its title, a `Picker` its title (drawn or hidden), and `PNPToggle` its `label`,
/// so an empty title is an unnamed control. A visible label beside a control does not name it:
/// it is a sibling, not the control's own. The compiler holds `PNPToggle`'s label; this reads
/// the sources for the empty titles it cannot see, in every folder of the app.
final class UnnamedControlScanTests: XCTestCase {

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
    }

    private static let pickerPattern = #"\b(Date)?Picker\(\s*""\s*[,)]"#
    private static let togglePattern = #"\b(Toggle|Stepper|TextField|SecureField)\(\s*""\s*[,)]"#
    private static let buttonPattern = #"PNPButton\(\s*title:\s*""\s*[,)]"#

    /// The 1-based numbers of the `lines` matching `pattern`; with `named`, not those with that
    /// text within the next ten lines (a control may take its name from a modifier rather than
    /// its title). The scan and its fixtures call this one function.
    private func matches(
        _ pattern: String, in lines: [String], unlessNamedBy named: String? = nil
    ) throws -> [Int] {
        let regex = try NSRegularExpression(pattern: pattern)
        var found: [Int] = []
        for (index, line) in lines.enumerated()
        where regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
            let after = lines[index..<min(lines.count, index + 11)]
            if let named, after.contains(where: { $0.contains(named) }) { continue }
            found.append(index + 1)
        }
        return found
    }

    private func hits(_ pattern: String, unlessNamedBy named: String? = nil) throws -> [String] {
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        XCTAssertGreaterThan(files.count, 200, "the scan found no sources")
        var found: [String] = []
        for file in files.sorted(by: { $0.path < $1.path }) {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            found += try matches(pattern, in: lines, unlessNamedBy: named)
                .map { "\(file.lastPathComponent):\($0)" }
        }
        return found
    }

    // MARK: - Fixtures: a scan that matches nothing would pass the three tests below

    func testEachPatternMatchesAKnownBadLine() throws {
        XCTAssertEqual(try matches(Self.pickerPattern, in: [#"Picker("", selection: $x) {"#]), [1])
        XCTAssertEqual(
            try matches(Self.pickerPattern, in: [#"DatePicker("", selection: $d)"#]), [1])
        for control in ["Toggle", "Stepper", "TextField", "SecureField"] {
            XCTAssertEqual(
                try matches(Self.togglePattern, in: [#"\#(control)("", text: $t)"#]), [1], control)
        }
        XCTAssertEqual(
            try matches(Self.buttonPattern, in: [#"PNPButton(title: "", action: go)"#]), [1])
        XCTAssertEqual(try matches(Self.buttonPattern, in: [#"PNPButton(title: "") {"#]), [1])
    }

    func testEachPatternPassesAKnownGoodLine() throws {
        XCTAssertEqual(
            try matches(Self.pickerPattern, in: [#"Picker("Name", selection: $x) {"#]), [])
        XCTAssertEqual(try matches(Self.togglePattern, in: [#"Toggle("Name", isOn: $on)"#]), [])
        XCTAssertEqual(
            try matches(Self.buttonPattern, in: [#"PNPButton(title: "Save", action: go)"#]), [])
    }

    /// A control that takes its name from a modifier within the next ten lines is named.
    func testAModifierWithinTenLinesNamesAnEmptyTitle() throws {
        let named = [#"Toggle("", isOn: $on)"#] + Array(repeating: "x", count: 9)
            + [".accessibilityLabel(L(\"Name\"))"]
        XCTAssertEqual(
            try matches(Self.togglePattern, in: named, unlessNamedBy: ".accessibilityLabel("), [])
        let tooFar = [#"Toggle("", isOn: $on)"#] + Array(repeating: "x", count: 10)
            + [".accessibilityLabel(L(\"Name\"))"]
        XCTAssertEqual(
            try matches(Self.togglePattern, in: tooFar, unlessNamedBy: ".accessibilityLabel("), [1])
    }

    func testNoPickerHasAnEmptyTitle() throws {
        XCTAssertEqual(try hits(Self.pickerPattern), [])
    }

    func testNoToggleStepperOrFieldHasAnEmptyTitle() throws {
        XCTAssertEqual(
            try hits(Self.togglePattern, unlessNamedBy: ".accessibilityLabel("),
            [])
    }

    func testNoButtonHasAnEmptyTitle() throws {
        XCTAssertEqual(try hits(Self.buttonPattern), [])
    }
}
