import Foundation
import XCTest
@testable import JamfReports

/// The guard against a typed list reader that fails on a `null` file. A command can print `null`
/// for an empty list (captured for Jamf School; Jamf Pro's computer list printed `[]`, and Go
/// prints a nil slice as `null`, so each command is its own case), and `JSONDecoder` refuses a
/// top-level `null` for an array, so every decode of a list a collect saved passes its bytes
/// through `Data.nullAsEmptyList`, directly, through `ReportEngine.listBytes` (which keeps `null`
/// unreadable for the kinds of `emptyIsNeverNullKinds`, the Jamf Pro computers among them), or by
/// `LenientElement.rows(at:nullIsEmpty: true)`. A decode of a list type, or of a type held in a
/// variable, and a `LenientElement<…>.rows` call that does neither is listed here with the reason
/// it stays strict; a new one fails this test until it takes the helper or is listed.
final class NullListDecodeScanTests: XCTestCase {

    private static let strict: [String: (calls: Int, why: String)] = [
        "Engine/ChangeFilterResolver.swift": (1, "patch-device-failures is written by the app, with `[]` for a clean scan, so `null` is a damaged file, not a scan with no failures"),
        "Engine/BackupDiffModel.swift": (1, "own rule: a non-array shows the raw output, not \"no changes\""),
        "Engine/DeviceScanDecoders.swift": (1, "a field inside an object, not a top-level list"),
        "Engine/CoreDashboard.swift": (1, "isUpdateScan's decode of the update-failures envelope, from a tree `JSONSerialization.isValidJSONObject` accepted, which a `null` file is not"),
        "Engine/DeviceScanPasses.swift": (1, "the scan's earlier rows, written by the app from an encoder, which prints `[]`"),
        "Engine/JamfCLIDecoder.swift": (4, "a field of an object (1); the two salvage slices the app trimmed and closed itself (2); LenientElement.rows(in:)'s own decode, where `rows(at:)` applies the helper for jamf-cli lists and the `rows(in:)` callers read app-written or already normalized data (1)"),
        "Engine/ReportEngine+LatestCopy.swift": (1, "Latest's list of copies, a dictionary the app "
            + "writes: `null` is an unreadable list, so nothing there is replaced"),
        "Engine/PatchFailureDrift.swift": (1, "patch-device-failures is written by the app, with `[]` for a clean scan, so `null` is a damaged file; read as no rows it would show every failure clearing at once"),
        "Engine/ReportEngine.swift": (3, "the patch release walk: an empty title list writes an empty patch-release-dates file and drops the carried patch-version-dates rows, so a `null` patch-status keeps skipping the walk (1); the daily summary's device-compliance and inventory-summary, where a `null` list leaves the stale count and OS share unknown, as before, and `[]` stays a measured zero (2)"),
        "Models/ChangeLog.swift": (1, "one object per line of the app's own change log"),
        "Models/DemoData+Security.swift": (1, "demo rows the app builds itself"),
        "Models/SecurityCloudSummaryFigures.swift": (1, "security-risk is saved by the app after reducingSecurityRisk, which writes `[]` for a `null` answer, so `null` there is damage"),
        "Services/CLIBridge.swift": (1, "validate stdout: `null` is no verdict and keeps the exit code"),
        "Services/CommandCatalog.swift": (1, "the bundled catalog, never jamf-cli output"),
        "Services/ComplianceBenchmarksService.swift": (3, "reads the benchmark payload the app merged itself, which is never `null`"),
        "Services/ConnectionStore.swift": (1, "an app-written file"),
        "Services/DuplicateSerialService.swift": (1, "duplicate-serials is captured printing `[]` for no duplicates, and \"no duplicates\" is a verdict the screen states, so a `null` file is unreadable"),
        "Services/DDMDeviceStatusService.swift": (1, "ddm-device-status is written by the app's device scan from an encoder, which prints `[]`"),
        "Services/GroupInventoryService.swift": (2, "the mobile searches print an envelope, so `null` is a damaged file (1); the Analyze Groups list has no captured empty form: `[]` is an analysis that found no unused group, and a `null` file is not read, never \"nothing unused\""),
        "Services/LegacyResidueLog.swift": (1, "an app-written dictionary, not a list"),
        "Services/MDMCommandHealthService.swift": (1, "mdm-command-health is written by the app's device scan from an encoder, which prints `[]`"),
        "Services/PatchReleaseDateService+Versions.swift": (1, "the patch-version-dates sidecar, written by the app from an encoder, where a `null` file must stay unreadable"),
        "Services/PatchReleaseDateService.swift": (1, "patch-release-dates is written by the app's walk from an encoder, and not at all when no title answered"),
        "Services/PatchStatusService.swift": (1, "patch-device-failures is written by the app, with `[]` for a clean scan: `[]` is a scan with no failures, `null` a damaged file"),
        "Services/ProfileService.swift": (1, "live `config list` stdout; a failed read fails toward collecting"),
        "Services/ScheduleStore.swift": (1, "an app-written file"),
        "Services/TrendStore+StaleRecount.swift": (2, "an app-written dictionary, not a list (1); the compliance rows of a recount, where a `null` snapshot is passed over for an earlier one and `[]` stays a measured zero (1)"),
        "Models/AuditRows.swift": (1, "`AuditRows.newest`, the audit screen's one read of the newest audit or group-analysis snapshot: `null` is no list, so it is `.notRead`, never an empty audit"),
        "Views/AuditView.swift": (3, "reads CLIBridge.cachedJSONSnapshots, which returns a `null` file as its own bytes: the newest snapshot, which no list decode accepts, so it reads as not read (the audit and group analysis go through `AuditRows.newest`; these are the older audit, the Platform audit and the groups list)"),
    ]

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
    }

    /// The decodes in `text` of a list literal (`.decode([T].self, from: …)`) or of a type held in a
    /// variable (`.decode(type, from: …)`), and the `LenientElement<…>.rows(` calls, whose
    /// arguments never name `nullAsEmptyList` or `nullIsEmpty: true`. A comment line is not a
    /// decode. `listBytes` is the registry's own routing: no rows for `null`, except for a kind
    /// of `emptyIsNeverNullKinds`.
    static func unroutedDecodes(
        in text: String, routes: [String] = ["nullAsEmptyList", "listBytes", "nullIsEmpty: true"]
    ) throws -> Int {
        let start = try NSRegularExpression(
            pattern: #"\.decode\(\s*(\[|[a-z]\w*\s*,\s*from:)|LenientElement<\w+>\.rows\("#)
        let ns = text as NSString
        var unrouted = 0
        for match in start.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let line = ns.lineRange(for: NSRange(location: match.range.location, length: 0))
            let before = ns.substring(with: line).trimmingCharacters(in: .whitespaces)
            if before.hasPrefix("//") { continue }
            var depth = 1
            var end = match.range.location + match.range.length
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
            if !routes.contains(where: call.contains) { unrouted += 1 }
        }
        return unrouted
    }

    private func countsByFile(_ count: (String) throws -> Int) throws -> [String: Int] {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: sources.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let count = try count(String(
                contentsOf: sources.appendingPathComponent(relative), encoding: .utf8))
            if count > 0 { found[relative] = count }
        }
        return found
    }

    /// The decodes that take the bare list alone: a file the app writes, or no list of
    /// jamf-cli's. The reasons are those of `strict`.
    private static let bareOnly: [String: Int] = [
        "Engine/BackupDiffModel.swift": 1,
        "Engine/ChangeFilterResolver.swift": 1,
        "Engine/CoreDashboard.swift": 1,
        "Engine/DeviceScanDecoders.swift": 1,
        "Engine/DeviceScanPasses.swift": 1,
        "Engine/JamfCLIDecoder.swift": 3,
        "Engine/PatchFailureDrift.swift": 1,
        "Engine/ReportEngine+LatestCopy.swift": 1,
        "Models/ChangeLog.swift": 1,
        "Models/DemoData+Security.swift": 1,
        "Models/SecurityCloudSummaryFigures.swift": 1,
        "Services/CLIBridge.swift": 1,
        "Services/CommandCatalog.swift": 1,
        "Services/ConnectionStore.swift": 1,
        "Services/DDMDeviceStatusService.swift": 1,
        "Services/LegacyResidueLog.swift": 1,
        "Services/MDMCommandHealthService.swift": 1,
        "Services/PatchReleaseDateService.swift": 1,
        "Services/PatchStatusService.swift": 1,
        "Services/ProfileService.swift": 1,
        "Services/ScheduleStore.swift": 1,
        "Services/TrendStore+StaleRecount.swift": 1,
    ]

    /// Every other list decode also takes a list in its envelope. `LenientElement.rows` unwraps
    /// one itself.
    func testEveryTypedListDecodeTakesAnEnvelopeOrIsListed() throws {
        let found = try countsByFile {
            try Self.unroutedDecodes(in: $0, routes: [
                "unwrappingResults", "nullAsEmptyList", "listBytes", "LenientElement<",
            ])
        }
        XCTAssertEqual(
            found, Self.bareOnly,
            "a typed list decode that fails on an envelope: pass `data.unwrappingResults`")
    }

    func testEveryTypedListDecodeTakesNullAsEmptyOrIsListed() throws {
        let found = try countsByFile { try Self.unroutedDecodes(in: $0) }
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
            let e = LenientElement<Row>.rows(at: url, logging: .collect, nullIsEmpty: true)
            let f = LenientElement<Row>.rows(at: url, logging: .collect, nullIsEmpty: false)
            let g = try JSONDecoder().decode(
                [Row].self, from: ReportEngine.listBytes(data, kinds: ["computers"]))
            """), 3)
    }
}
