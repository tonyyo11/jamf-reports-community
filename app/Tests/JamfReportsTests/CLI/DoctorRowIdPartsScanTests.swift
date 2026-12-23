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

    /// The text of an id's string literal, after `id: ` or `let id = `.
    private static let idLiteral = try! NSRegularExpression(
        pattern: #"\b(?:id: |let id = )"((?:[^"\\]|\\.)*)""#)

    /// Each `\(...)` in a literal, one level of parentheses inside.
    private static let interpolation = try! NSRegularExpression(
        pattern: #"\\\(((?:[^()]|\([^()]*\))*)\)"#)

    /// The names a row declares in the first `idParts: [...]` of `text`, whole tokens, one for
    /// each place its id holds one.
    private static func declaredParts(in text: String) -> [String] {
        guard let key = text.range(of: #"idParts(?:: | = )\["#, options: .regularExpression),
              let end = text[key.upperBound...].firstIndex(of: "]") else { return [] }
        return text[key.upperBound..<end].split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The ids `lines` build from text, by line number (from 1), each with whether the
    /// `idParts` within the next two lines names every value the id interpolates.
    static func idSites(in lines: [String]) -> [(number: Int, declared: Bool)] {
        var sites: [(number: Int, declared: Bool)] = []
        for (number, line) in lines.enumerated() {
            let whole = NSRange(line.startIndex..., in: line)
            guard let hit = idLiteral.firstMatch(in: line, range: whole),
                  let literalRange = Range(hit.range(at: 1), in: line) else { continue }
            let literal = String(line[literalRange])
            let inner = NSRange(literal.startIndex..., in: literal)
            let values = interpolation.matches(in: literal, range: inner).compactMap {
                Range($0.range(at: 1), in: literal).map { String(literal[$0]) }
            }
            // A row's own position in a list is a number, not text from a file, and the keys of
            // the `config.value.` family are the ones this app names.
            let fixedKey = fixedKeyIds.contains { literal.hasPrefix($0) }
            let fromText = fixedKey ? [] : values.filter {
                $0.range(of: #"^index( \+ \d+)?$"#, options: .regularExpression) == nil
            }
            guard !fromText.isEmpty else { continue }
            let window = lines[number..<min(number + 3, lines.count)].joined(separator: "\n")
            let declared = declaredParts(in: window)
            sites.append((number + 1, fromText.sorted() == declared.sorted()))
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
        XCTAssertGreaterThanOrEqual(sites, 8, "the scan matched too few sites to be reading them")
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
        let counted = [#"DoctorRow(id: "alerts.rule.\(index + 1)", severity: .fail,"#]
        XCTAssertEqual(Self.undeclaredIDSites(in: counted), [])
        let named = [#"DoctorRow(id: "alerts.rule.\(indexName)", severity: .fail,"#]
        XCTAssertEqual(Self.undeclaredIDSites(in: named), [1], "only `index` itself is a position")
    }

    /// `maskID` masks each declared part once, so a name an id holds twice is declared twice, and a
    /// part the id does not hold would hide the rest of the id.
    func testTheScanCountsThePlacesAnIdHoldsAName() {
        let twice = #"DoctorRow(id: "x.\(a).\(a)", idParts: [a], severity: .warn,"#
        XCTAssertEqual(Self.undeclaredIDSites(in: [twice]), [1], "the second `a` is not declared")
        let both = #"DoctorRow(id: "x.\(a).\(a)", idParts: [a, a], severity: .warn,"#
        XCTAssertEqual(Self.undeclaredIDSites(in: [both]), [])
        let extra = #"DoctorRow(id: "x.\(a)", idParts: [a, b], severity: .warn,"#
        XCTAssertEqual(Self.undeclaredIDSites(in: [extra]), [1], "`b` is not in the id")
    }

    /// An id with two interpolations is declared only when both are, whole token for whole token.
    func testTheScanHoldsEveryInterpolationAndWholeTokensOnly() {
        let one = [#"DoctorRow(id: "x.\(a).\(b)", idParts: [b], severity: .warn,"#]
        XCTAssertEqual(Self.undeclaredIDSites(in: one), [1], "`a` is not declared")
        let both = [#"DoctorRow(id: "x.\(a).\(b)", idParts: [a, b], severity: .warn,"#]
        XCTAssertEqual(Self.undeclaredIDSites(in: both), [])
        let empty = [#"DoctorRow(id: "x.\(ea.name)", idParts: [], title: ea.name,"#]
        XCTAssertEqual(Self.undeclaredIDSites(in: empty), [1], "a name outside the list is not one")
        let prefix = [#"DoctorRow(id: "x.\(k)", idParts: [key], severity: .warn,"#]
        XCTAssertEqual(Self.undeclaredIDSites(in: prefix), [1], "`k` is not `key`")
    }
}
