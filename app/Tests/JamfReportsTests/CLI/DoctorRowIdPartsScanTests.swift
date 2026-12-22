import Foundation
import XCTest
@testable import JamfReports

/// A finding's `id` that `check --json` prints masks the parts a row declares in `idParts` and
/// keeps every other character (`CheckMasker.maskID`). A row that builds its id from a name in a
/// file and leaves `idParts` empty prints that name as it is, so every such id is declared.
final class DoctorRowIdPartsScanTests: XCTestCase {

    /// Ids whose interpolation is a config key the app itself names, not text a file chose.
    private static let fixedKeyIds = ["config.value."]

    func testEveryIdBuiltFromFileTextDeclaresItsParts() throws {
        let services = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Services")
        let files = try FileManager.default.contentsOfDirectory(atPath: services.path)
            .filter { $0.hasPrefix("ConfigDoctorService") && $0.hasSuffix(".swift") }
        XCTAssertFalse(files.isEmpty, "the scan found no Doctor files")
        let idLine = try NSRegularExpression(pattern: #"\b(?:id: |let id = )"[^"]*\\\(([^)]*)\)"#)
        var sites = 0
        for file in files {
            let lines = try String(contentsOf: services.appendingPathComponent(file), encoding: .utf8)
                .components(separatedBy: "\n")
            for (number, line) in lines.enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                guard let hit = idLine.firstMatch(in: line, range: range),
                      let inner = Range(hit.range(at: 1), in: line) else { continue }
                // A row's own position in a list is a number, not text from a file.
                if line[inner].hasPrefix("index") { continue }
                if Self.fixedKeyIds.contains(where: line.contains) { continue }
                sites += 1
                let window = lines[number..<min(number + 3, lines.count)].joined(separator: "\n")
                // What follows `idParts` must name the value the id interpolates, so a
                // neighbouring row's declaration does not stand in for this one's.
                let declared = window.range(of: "idParts").map { String(window[$0.upperBound...]) }
                XCTAssertTrue(declared?.contains(String(line[inner])) == true,
                              "\(file):\(number + 1) builds an id from file text without declaring it in idParts")
            }
        }
        XCTAssertGreaterThanOrEqual(sites, 10, "the scan matched too few sites to be reading them")
    }
}
