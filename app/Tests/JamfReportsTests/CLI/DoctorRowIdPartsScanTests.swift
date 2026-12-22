import Foundation
import XCTest
@testable import JamfReports

/// A finding's `id` that `check --json` prints masks the parts a row declares in `idParts` and
/// keeps every other character (`CheckMasker.maskID`). A row that builds its id from a name in a
/// file and leaves `idParts` empty prints that name as it is, unless the id holds more than the
/// fixed alphabet, so every such id is declared.
final class DoctorRowIdPartsScanTests: XCTestCase {

    /// Ids whose interpolation is a config key the app itself names, not text a file chose.
    private static let fixedKeyIds = ["config.value."]

    private static let idLine = try! NSRegularExpression(
        pattern: #"\b(?:id: |let id = )"[^"]*\\\(([^)]*)\)"#)

    /// The ids `lines` build from text, by line number (from 1), each with whether `idParts` within
    /// the next two lines names what it interpolates.
    static func idSites(in lines: [String]) -> [(number: Int, declared: Bool)] {
        var sites: [(number: Int, declared: Bool)] = []
        for (number, line) in lines.enumerated() {
            let range = NSRange(line.startIndex..., in: line)
            guard let hit = idLine.firstMatch(in: line, range: range),
                  let inner = Range(hit.range(at: 1), in: line) else { continue }
            // A row's own position in a list is a number, not text from a file.
            if line[inner].hasPrefix("index") { continue }
            if fixedKeyIds.contains(where: line.contains) { continue }
            let window = lines[number..<min(number + 3, lines.count)].joined(separator: "\n")
            // What follows `idParts` must name the value the id interpolates, so a
            // neighbouring row's declaration does not stand in for this one's.
            let declared = window.range(of: "idParts").map { String(window[$0.upperBound...]) }
            sites.append((number + 1, declared?.contains(String(line[inner])) == true))
        }
        return sites
    }

    static func undeclaredIDSites(in lines: [String]) -> [Int] {
        idSites(in: lines).filter { !$0.declared }.map(\.number)
    }

    /// Every source file that builds a `DoctorRow`, wherever it lives.
    private func doctorRowFiles() throws -> [URL] {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports")
        let walker = try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil))
        return walker.compactMap { $0 as? URL }.filter {
            $0.pathExtension == "swift"
                && ((try? String(contentsOf: $0, encoding: .utf8))?.contains("DoctorRow(") == true)
        }
    }

    func testEveryIdBuiltFromFileTextDeclaresItsParts() throws {
        let files = try doctorRowFiles()
        XCTAssertGreaterThanOrEqual(files.count, 5, "the scan found too few Doctor files")
        var sites = 0
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            sites += Self.idSites(in: lines).count
            for number in Self.undeclaredIDSites(in: lines) {
                XCTFail("\(file.lastPathComponent):\(number) builds an id from file text without "
                        + "declaring it in idParts")
            }
        }
        XCTAssertGreaterThanOrEqual(sites, 10, "the scan matched too few sites to be reading them")
    }

    /// The scan can fail: a row that builds its id from a name and declares nothing is found, and
    /// a row that declares the name, or another row's declaration, is judged as it is.
    func testTheScanFindsAnIdThatDeclaresNothing() {
        let bare = [#"DoctorRow(id: "custom_ea.\(ea.name).true_value", severity: .warn,"#,
                    "title: t, detail: d, hint: nil)"]
        XCTAssertEqual(Self.undeclaredIDSites(in: bare), [1])
        let declared = [
            #"DoctorRow(id: "custom_ea.\(ea.name).x", idParts: [ea.name], severity: .warn,"#]
        XCTAssertEqual(Self.undeclaredIDSites(in: declared), [])
        let neighbours = [#"DoctorRow(id: "a.\(one)", idParts: [two], severity: .warn,"#]
        XCTAssertEqual(
            Self.undeclaredIDSites(in: neighbours), [1], "the wrong name is no declaration")
        let position = [#"DoctorRow(id: "alerts.rule.\(index)", severity: .fail,"#]
        XCTAssertEqual(Self.undeclaredIDSites(in: position), [])
    }
}
