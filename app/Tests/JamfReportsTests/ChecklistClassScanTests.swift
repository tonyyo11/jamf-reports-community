import XCTest

/// Review-checklist classes 5 and 20 found by grep, held as tests so a reviewer need not catch
/// them (`docs/superpowers/review-checklist.md`). A count above its baseline fails; fix the new
/// site, or add it to `ChecklistScanBaselines` with the reason in the PR body. Class 2 is left to
/// review: 965 of its 1,006 hits carry no comment and the grep cannot tell decoded data from a UI
/// default, so a baseline would pin noise.
final class ChecklistClassScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// Matches per Swift file under `folder`, comment lines dropped as `PercentFormatTests` does.
    private func counts(_ pattern: String, in folder: String = "") throws -> [String: Int] {
        let regex = try NSRegularExpression(pattern: pattern)
        let root = Self.sources.appendingPathComponent(folder, isDirectory: true)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let file = root.appendingPathComponent(relative)
            let text = try String(contentsOf: file, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.drop { $0 == " " }.hasPrefix("//") }
                .joined(separator: "\n")
            let hits = regex.numberOfMatches(
                in: text, range: NSRange(location: 0, length: text.utf16.count))
            if hits > 0 { found[folder.isEmpty ? relative : "\(folder)/\(relative)"] = hits }
        }
        return found
    }

    private func assertNoGrowth(
        _ found: [String: Int], _ baseline: [String: Int], _ advice: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let grown = found.filter { $0.value > baseline[$0.key, default: 0] }
            .map { "\($0.key): \($0.value) (baseline \(baseline[$0.key, default: 0]))" }.sorted()
        XCTAssertTrue(grown.isEmpty, "\(advice)\n" + grown.joined(separator: "\n"),
                      file: file, line: line)
    }

    /// Class 5: a workspace read without `BoundedFile` follows links and pipes and has no size cap.
    func testNoRawFileReadAppearsOutsideTheBaseline() throws {
        assertNoGrowth(
            try counts(
                #"Data\(contentsOf|String\(contentsOf|contents\(atPath|contentsOfDirectory"#),
            ChecklistScanBaselines.rawFileReads,
            "read a workspace file through BoundedFile or confinedFolder (class 5)")
    }

    /// Membership by keys: a per-row Mac screen asks the keys which Macs the summary leaves out,
    /// so a list and the summary agree. Reading the record's own managed text, or the Managed-off
    /// reading, to decide who is left out brings back the two-rules split.
    func testNoScreenLeavesAMacOutByTheRecordsOwnFlag() throws {
        assertNoGrowth(
            try counts(
                #"BinaryMissing\.(managed|isUnmanaged)\([^)]*managedState|keeps\(managedText"#),
            ChecklistScanBaselines.ownFlagMembership,
            "ask UnmanagedKeys through FleetScope.partition(_:keys:) or keeps(_:keys:)")
        assertNoGrowth(
            try counts(#"\.reading\(\.managed, *\.off\)"#),
            ChecklistScanBaselines.managedOffReadings,
            "membership is FleetScope.keptPredicate, not the Managed-off reading")
    }

    /// Class 20: fonts, colors and radii come from `Theme`, so one change reaches every screen.
    func testNoLiteralFontColorOrRadiusAppearsInViews() throws {
        assertNoGrowth(
            try counts(#"\.font\(\.system\(size:"#, in: "Views"),
            ChecklistScanBaselines.literalFonts, "use Theme.Fonts (class 20)")
        assertNoGrowth(
            try counts(#"Color\(hex:|cornerRadius: *[0-9]"#, in: "Views"),
            ChecklistScanBaselines.literalColorsAndRadii,
            "use Theme.Colors and the radii in Theme.Metrics (class 20)")
    }
}
