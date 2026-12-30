import XCTest

/// Review-checklist classes 5, 13 and 20 found by grep, held as tests so a reviewer need not catch
/// them (`docs/superpowers/review-checklist.md`). A count above its baseline fails; fix the new
/// site, or add it to `ChecklistScanBaselines` with the reason in the PR body. Class 2 is left to
/// review: 965 of its 1,006 hits carry no comment and the grep cannot tell decoded data from a UI
/// default, so a baseline would pin noise.
final class ChecklistClassScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    private static let rawFileRead =
        #"Data\(contentsOf|String\(contentsOf|contents\(atPath|contentsOfDirectory"#
    private static let ownFlagMembership =
        #"BinaryMissing\.(managed|isUnmanaged)\([^)]*managedState|keeps\(managedText"#
    private static let managedOffReading = #"\.reading\(\.managed, *\.off\)"#
    private static let wholeFolderRemoval = #"\.removeItem\(|AtomicInstall\.discard\("#
    /// A replacement that writes an escape spelled out in the call (`&…;`, a backslash pair, a
    /// quote doubled or closed) with neither `.literal` nor `.regularExpression`. An escape kept in
    /// a constant, or built character by character, is left to review.
    private static let escapeWithoutLiteral =
        ##"with: *#?"(&[A-Za-z#0-9]+;|\\\\|\\"(\\"|(?="#))|''|'\\{1,2}'')[^"\n]*(\\"[^"\n]*)?"##
        + ##""#?\s*(\)|,\s*options:(?! *\[?\.(literal|regularExpression)))"##
    private static let literalFont = #"\.font\(\.system\(size:"#
    private static let literalColorOrRadius = #"Color\(hex:|cornerRadius: *[0-9]"#
    private static let redrawsEveryFrame =
        #"repeatForever|\.repeatCount\(|TimelineView\(\.animation"#

    /// The matches of `pattern` in `source`, comment lines dropped as `PercentFormatTests` does.
    /// The scan and its fixtures call this one function.
    static func hits(_ pattern: String, in source: String) throws -> Int {
        let text = source.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.drop { $0 == " " }.hasPrefix("//") }
            .joined(separator: "\n")
        return try NSRegularExpression(pattern: pattern)
            .numberOfMatches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }

    /// Matches per Swift file under `folder`.
    private func counts(_ pattern: String, in folder: String = "") throws -> [String: Int] {
        let root = Self.sources.appendingPathComponent(folder, isDirectory: true)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let file = root.appendingPathComponent(relative)
            let hits = try Self.hits(pattern, in: String(contentsOf: file, encoding: .utf8))
            if hits > 0 { found[folder.isEmpty ? relative : "\(folder)/\(relative)"] = hits }
        }
        return found
    }

    private func assertNoGrowth(
        _ found: [String: Int], _ baseline: [String: Int], _ advice: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        // A tree walk that found nothing passes the growth check below on its own.
        XCTAssertFalse(found.isEmpty && !baseline.isEmpty,
                       "the scan found no file where the baseline lists \(baseline.count)",
                       file: file, line: line)
        let grown = found.filter { $0.value > baseline[$0.key, default: 0] }
            .map { "\($0.key): \($0.value) (baseline \(baseline[$0.key, default: 0]))" }.sorted()
        XCTAssertTrue(grown.isEmpty, "\(advice)\n" + grown.joined(separator: "\n"),
                      file: file, line: line)
    }

    /// Class 5: a workspace read without `BoundedFile` follows links and pipes and has no size cap.
    func testNoRawFileReadAppearsOutsideTheBaseline() throws {
        assertNoGrowth(
            try counts(Self.rawFileRead),
            ChecklistScanBaselines.rawFileReads,
            "read a workspace file through BoundedFile or confinedFolder (class 5)")
    }

    /// Membership by keys: a per-row Mac screen asks the keys which Macs the summary leaves out,
    /// so a list and the summary agree. Reading the record's own managed text, or the Managed-off
    /// reading, to decide who is left out brings back the two-rules split.
    func testNoScreenLeavesAMacOutByTheRecordsOwnFlag() throws {
        assertNoGrowth(
            try counts(Self.ownFlagMembership),
            ChecklistScanBaselines.ownFlagMembership,
            "ask UnmanagedKeys through FleetScope.partition(_:keys:) or keeps(_:keys:)")
        assertNoGrowth(
            try counts(Self.managedOffReading),
            ChecklistScanBaselines.managedOffReadings,
            "membership is FleetScope.keptPredicate, not the Managed-off reading")
    }

    /// Class 13: another Mac can write to the report and archive folders, so what is in a folder at
    /// the removal is not what was looked at before it. `removeItem` takes both. Three sites had
    /// that gap in 3.0.
    func testNoReportFolderIsRemovedWithWhateverItHolds() throws {
        let found = try counts(Self.wholeFolderRemoval, in: "Engine")
        XCTAssertFalse(found.isEmpty, "the scan found no removal at all")
        let baseline = ChecklistScanBaselines.wholeFolderRemovals
        for (path, count) in found where count > baseline[path, default: 0] {
            let sites = try removals(in: path).joined(separator: "\n")
            XCTFail("""
                \(path) removes a file or folder in \(count) places, \(baseline[path, default: 0]) \
                of them known:
                \(sites)
                Another Mac can write to the report and archive folders, and a removal takes what \
                came in since the last look. For such a folder: read its names, rename it aside, \
                compare, then remove only those names with AtomicInstall.removeFolder(_:holding:). \
                ReportEngine.removeArchived is the example.
                A single file, or a staging folder this run made, is safe: raise the count in \
                ChecklistScanBaselines.wholeFolderRemovals with the reason beside it, and give the \
                reason in the PR body.
                """)
        }
    }

    /// Each removal in the file at `path` as `<path>:<line>  <code>`.
    private func removals(in path: String) throws -> [String] {
        try String(contentsOf: Self.sources.appendingPathComponent(path), encoding: .utf8)
            .components(separatedBy: "\n").enumerated()
            .filter { try Self.hits(Self.wholeFolderRemoval, in: $0.element) > 0 }
            .map { "\(path):\($0.offset + 1)  \($0.element.trimmingCharacters(in: .whitespaces))" }
    }

    /// The count must equal the baseline: a site that goes away lowers it, so none can take its
    /// place unseen.
    func testEveryEscapeIsLiteral() throws {
        XCTAssertEqual(
            try counts(Self.escapeWithoutLiteral), ChecklistScanBaselines.escapesWithoutLiteral,
            "add options: .literal to a replacement that escapes")
    }

    /// Class 20: fonts, colors and radii come from `Theme`, so one change reaches every screen.
    func testNoLiteralFontColorOrRadiusAppearsInViews() throws {
        assertNoGrowth(
            try counts(Self.literalFont, in: "Views"),
            ChecklistScanBaselines.literalFonts, "use Theme.Fonts (class 20)")
        assertNoGrowth(
            try counts(Self.literalColorOrRadius, in: "Views"),
            ChecklistScanBaselines.literalColorsAndRadii,
            "use Theme.Colors and the radii in Theme.Metrics (class 20)")
    }

    /// SwiftUI advances the whole window's view graph on every frame of these, idle or not. It
    /// came back once after `LayerPulse` was written for it, so there is no baseline.
    func testNoSwiftUIAnimationRepeatsWhileTheAppIsIdle() throws {
        XCTAssertEqual(
            try counts(Self.redrawsEveryFrame), [:],
            "a SwiftUI repeating animation redraws the whole window on every frame: use the "
                + "layer pulse in Theme/LayerPulse.swift")
    }

    // MARK: - Fixtures: assertNoGrowth only fails above a baseline, so a pattern that matched
    // nothing would pass every test above.

    func testEachPatternMatchesAKnownBadLine() throws {
        let bad: [(String, String)] = [
            (Self.rawFileRead, "let d = try Data(contentsOf: url)"),
            (Self.rawFileRead, "let s = try String(contentsOf: url, encoding: .utf8)"),
            (Self.rawFileRead, "let d = FileManager.default.contents(atPath: path)"),
            (Self.rawFileRead, "let l = try fm.contentsOfDirectory(at: dir)"),
            (Self.ownFlagMembership, "BinaryMissing.isUnmanaged(r, managedState: row.managed)"),
            (Self.ownFlagMembership, "rows.filter { scope.keeps(managedText: $0.managed) }"),
            (Self.managedOffReading, "if row.reading(.managed, .off) { skip() }"),
            (Self.wholeFolderRemoval, "try FileManager.default.removeItem(at: folder)"),
            (Self.wholeFolderRemoval, "AtomicInstall.discard(old)"),
            (Self.escapeWithoutLiteral, #"s.replacingOccurrences(of: "&", with: "&amp;")"#),
            (Self.escapeWithoutLiteral, #"s.replacingOccurrences(of: "\"", with: "\"\"")"#),
            (Self.escapeWithoutLiteral, #"s.replacingOccurrences(of: "\"", with: "\\\"")"#),
            (Self.escapeWithoutLiteral, #"s.replacingOccurrences(of: "\n", with: "\\n")"#),
            (Self.escapeWithoutLiteral, ##"s.replacingOccurrences(of: "'", with: #"'\''"#)"##),
            (Self.escapeWithoutLiteral, #"s.replacingOccurrences(of: "'", with: "'\\''")"#),
            (Self.escapeWithoutLiteral, ##"s.replacingOccurrences(of: "“", with: #"\""#)"##),
            (Self.escapeWithoutLiteral, #"s.replacing("&", with: "&#X26;")"#),
            (Self.escapeWithoutLiteral, "s.replacingOccurrences(of: a, with: \"&lt;\"\n)"),
            (Self.escapeWithoutLiteral,
             #"s.replacingOccurrences(of: a, with: "&lt;", options: .caseInsensitive)"#),
            (Self.literalFont, "Text(x).font(.system(size: 12, weight: .medium))"),
            (Self.literalColorOrRadius, "Rectangle().fill(Color(hex: 0x111827))"),
            (Self.literalColorOrRadius, "RoundedRectangle(cornerRadius: 8)"),
            (Self.redrawsEveryFrame, ".easeInOut(duration: 1).repeatForever(autoreverses: true)"),
            (Self.redrawsEveryFrame, "Animation.linear.repeatCount(100, autoreverses: false)"),
            (Self.redrawsEveryFrame, "TimelineView(.animation) { context in"),
        ]
        for (pattern, line) in bad {
            XCTAssertEqual(try Self.hits(pattern, in: line), 1, line)
        }
    }

    func testEachPatternPassesAKnownGoodLine() throws {
        let good: [(String, String)] = [
            (Self.rawFileRead, "let d = try BoundedFile.read(url, limit: limit)"),
            (Self.ownFlagMembership, "let kept = FleetScope.partition(rows, keys: keys)"),
            (Self.managedOffReading, "if row.reading(.managed, .on) { count += 1 }"),
            (Self.wholeFolderRemoval, "try AtomicInstall.removeFolder(url, holding: names)"),
            (Self.escapeWithoutLiteral,
             #"s.replacingOccurrences(of: "&", with: "&amp;", options: .literal)"#),
            (Self.escapeWithoutLiteral,
             #"s.replacingOccurrences(of: "[&]", with: "&amp;", options: .regularExpression)"#),
            (Self.escapeWithoutLiteral, #"s.replacingOccurrences(of: "_", with: " ")"#),
            (Self.literalFont, "Text(x).font(Theme.Fonts.mono(12))"),
            (Self.literalFont, "Text(x).font(.callout)"),
            (Self.literalColorOrRadius, "Rectangle().fill(Theme.Colors.fg)"),
            (Self.literalColorOrRadius, "RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius)"),
            (Self.redrawsEveryFrame, "group.repeatCount = .infinity"),
            (Self.redrawsEveryFrame, "TimelineView(.everyMinute) { context in"),
        ]
        for (pattern, line) in good {
            XCTAssertEqual(try Self.hits(pattern, in: line), 0, line)
        }
    }

    /// A comment that quotes the call is not the call; an indented one is dropped too.
    func testACommentLineIsNotAHit() throws {
        let source = """
            // let d = try Data(contentsOf: url)
                /// `Color(hex:)` is the literal spelling
            let d = try Data(contentsOf: url)
            """
        XCTAssertEqual(try Self.hits(Self.rawFileRead, in: source), 1)
        XCTAssertEqual(try Self.hits(Self.literalColorOrRadius, in: source), 0)
    }
}
