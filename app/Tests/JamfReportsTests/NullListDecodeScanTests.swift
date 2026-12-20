import Foundation
import XCTest
@testable import JamfReports

/// The guard against a typed list reader that fails on a `null` file. jamf-cli prints `null` for an
/// empty list (captured for Jamf School; Jamf Pro is inferred from the same Go slice and not
/// captured), and `JSONDecoder` refuses a top-level `null` for an array, so every decode of a
/// list a collect saved passes its bytes through `Data.nullAsEmptyList`. A decode of a list type,
/// or of a type held in a variable, that does not is listed here with the reason it stays strict;
/// a new one fails this test until it takes the helper or is listed.
final class NullListDecodeScanTests: XCTestCase {

    private static let strict: [String: (calls: Int, why: String)] = [
        "Engine/BackupDiffModel.swift": (1, "own rule: a non-array shows the raw output, not \"no changes\""),
        "Engine/DeviceScanDecoders.swift": (1, "a field inside an object, not a top-level list"),
        "Engine/DeviceScanPasses.swift": (1, "the scan's earlier rows, written by the app from an encoder, which prints `[]`"),
        "Engine/JamfCLIDecoder.swift": (4, "a field of an object (1); the two salvage slices the app trimmed and closed itself (2); LenientElement.rows, whose callers include the app-written patch-version-dates sidecar, where a null file must stay unreadable (1, needs its own design)"),
        "Models/ChangeLog.swift": (1, "one object per line of the app's own change log"),
        "Models/DemoData+Security.swift": (1, "demo rows the app builds itself"),
        "Services/CLIBridge.swift": (1, "validate stdout: `null` is no verdict and keeps the exit code"),
        "Services/CommandCatalog.swift": (1, "the bundled catalog, never jamf-cli output"),
        "Services/ConnectionStore.swift": (1, "an app-written file"),
        "Services/DDMDeviceStatusService.swift": (1, "ddm-device-status is written by the app's device scan from an encoder, which prints `[]`"),
        "Services/LegacyResidueLog.swift": (1, "an app-written dictionary, not a list"),
        "Services/MDMCommandHealthService.swift": (1, "mdm-command-health is written by the app's device scan from an encoder, which prints `[]`"),
        "Services/PatchReleaseDateService.swift": (1, "patch-release-dates is written by the app's walk from an encoder, and not at all when no title answered"),
        "Services/ProfileService.swift": (1, "live `config list` stdout; a failed read fails toward collecting"),
        "Services/ScheduleStore.swift": (1, "an app-written file"),
        "Services/TrendStore+StaleRecount.swift": (1, "an app-written dictionary, not a list"),
        "Views/AuditView.swift": (4, "reads CLIBridge.cachedJSONSnapshots, which returns a `null` file as `[]`"),
    ]

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
    }

    /// The decodes in `text` of a list literal (`.decode([T].self, from: …)`) or of a type held in a
    /// variable (`.decode(type, from: …)`) whose arguments never name `nullAsEmptyList`. A comment
    /// line is not a decode.
    static func unroutedDecodes(in text: String) throws -> Int {
        let start = try NSRegularExpression(pattern: #"\.decode\(\s*(\[|[a-z]\w*\s*,\s*from:)"#)
        let ns = text as NSString
        var unrouted = 0
        for match in start.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let line = ns.lineRange(for: NSRange(location: match.range.location, length: 0))
            let before = ns.substring(with: line).trimmingCharacters(in: .whitespaces)
            if before.hasPrefix("//") { continue }
            var depth = 1
            var end = match.range.location + ".decode(".utf16.count
            while end < ns.length, depth > 0 {
                switch ns.character(at: end) {
                case 0x28: depth += 1
                case 0x29: depth -= 1
                default: break
                }
                end += 1
            }
            let call = ns.substring(with: NSRange(
                location: match.range.location, length: end - match.range.location))
            if !call.contains("nullAsEmptyList") { unrouted += 1 }
        }
        return unrouted
    }

    func testEveryTypedListDecodeTakesNullAsEmptyOrIsListed() throws {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: sources.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let text = try String(
                contentsOf: sources.appendingPathComponent(relative), encoding: .utf8)
            let count = try Self.unroutedDecodes(in: text)
            if count > 0 { found[relative] = count }
        }
        let listed = Self.strict.mapValues(\.calls)
        let extra = found.filter { listed[$0.key] != $0.value }.keys.sorted()
        XCTAssertEqual(extra, [],
                       "a typed list decode that fails on `null`: pass `data.nullAsEmptyList`, or list it with its reason")
        let gone = listed.filter { found[$0.key] != $0.value }.keys.sorted()
        XCTAssertEqual(gone, [], "no longer strict: drop it from the list")
    }

    /// The scan itself: a routed decode, a plain one and a comment.
    func testTheScanSeesAPlainDecodeAndNotARoutedOneOrAComment() throws {
        XCTAssertEqual(try Self.unroutedDecodes(in: """
            let a = try? JSONDecoder().decode([Row].self, from: data)
            let b = try? JSONDecoder().decode(
                [Row].self, from: data.nullAsEmptyList)
            // JSONDecoder().decode([Row].self, from: data)
            let c = try JSONDecoder().decode(type, from: raw)
            let d = try JSONDecoder().decode(Config.self, from: raw)
            """), 2)
    }
}
