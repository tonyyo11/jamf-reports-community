import XCTest

/// The read seam's ratchet: every place that picks the newest snapshot of a kind or reads it
/// without `SnapshotKindRow`/`SnapshotRead` is counted per file, and a count may fall but not rise
/// (review checklist, snapshot-read class). A new reader goes through the seam; one that cannot
/// yet is added to `SnapshotReadScanBaselines` with the reason in the PR body. The pattern is
/// the entry points to a snapshot, not every `JSONSerialization` or `readLogged` call, which
/// would also pin config and backup documents that are not snapshots.
///
/// A second count, in `Services/` and `Views/`, holds a `try?` or `subpaths(atPath:)` answered
/// with `?? []` or `?? [:]` in one statement, and `loadOrEmpty()`, whatever is read: the new sites
/// of this class were not snapshot readers. It does not see a `guard` or `catch` that returns
/// empty, nor `?? []` on a helper that returns nil.
final class SnapshotReadSeamScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// Newest-file pickers, the bounded snapshot readers, the lenient row decoder and the
    /// null-as-empty-list rewrite.
    static let entryPoint = [
        #"newestJSONFile\("#, #"newestSnapshotFile\("#, #"newestSnapshotURL\("#,
        #"readSnapshotLogged\("#, #"readNewestSnapshotLogged\("#, #"LenientElement<"#,
        #"nullAsEmptyList"#,
    ].joined(separator: "|")

    /// Matches per Swift file under `root`, one per call (`ChecklistClassScanTests.hits`).
    static func counts(under root: URL) throws -> [String: Int] {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: root.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let source = try String(
                contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
            let hits = try ChecklistClassScanTests.hits(entryPoint, in: source)
            if hits > 0 { found[relative] = hits }
        }
        return found
    }

    /// The files whose count rose above the baseline, or that the baseline does not list.
    static func growth(_ found: [String: Int], _ baseline: [String: Int]) -> [String] {
        found.filter { $0.value > baseline[$0.key, default: 0] }
            .map { "\($0.key): \($0.value) (baseline \(baseline[$0.key, default: 0]))" }.sorted()
    }

    func testNoSnapshotReadEntryPointAppearsOutsideTheBaseline() throws {
        let found = try Self.counts(under: Self.sources)
        // A tree walk that found nothing passes the growth check on its own.
        XCTAssertFalse(found.isEmpty, "the scan found no snapshot read in the whole tree")
        XCTAssertNotNil(found["Services/SnapshotKindRow.swift"], "the scan is rooted off the tree")
        let grown = Self.growth(found, SnapshotReadScanBaselines.entryPoints)
        XCTAssertTrue(
            grown.isEmpty,
            "read the kind through SnapshotKindRow.readNewest and branch on SnapshotRead; a reader "
                + "that cannot yet is added to SnapshotReadScanBaselines with the reason\n"
                + grown.joined(separator: "\n"))
    }

    // MARK: - A read that did not happen, answered as empty

    /// A `try?` or a folder listing whose failure is answered with `[]` or `[:]`, and the
    /// schedule store's `loadOrEmpty()`.
    static let emptyRead = [
        #"try\?.*?\?\?\s*\[:?\]"#,
        #"subpaths\(atPath.*?\?\?\s*\[\]"#,
        #"loadOrEmpty\("#,
    ].joined(separator: "|")

    static let emptyReadAdvice = "Read through the seam that keeps not-read apart from empty "
        + "(`SnapshotKindRow.readNewest` or the reader beside it), draw not-read as a dash or "
        + "'could not be read' with an attention item; never [], 0 or 'never collected'. If this "
        + "read is safe, add it to SnapshotReadScanBaselines with the reason in the PR body."

    /// `source` one statement to an entry, with the line each starts on, comment lines dropped.
    /// A line is carried on while a `(` or `[` is open, or across `??` or a leading dot, since
    /// the 100-column limit wraps most of these reads. A `{` ends that, so the statements of a
    /// closure stay apart.
    static func statements(in source: String) -> [(line: Int, text: String)] {
        var text = source.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in
                line.drop { $0 == " " }.hasPrefix("//") ? "" : line
            }
            .joined(separator: "\n")
        // A multi-line string is emptied, its line breaks kept: its brackets are text.
        while let block = text.range(of: "\"\"\"[\\s\\S]*?\"\"\"", options: .regularExpression) {
            let breaks = String(text[block].filter { $0 == "\n" })
            text.replaceSubrange(block, with: "\"\"" + breaks)
        }
        var found: [(line: Int, text: String)] = []
        var open: [Character] = []
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let bracketOpen = open.last == "(" || open.last == "["
            let chained = line.hasPrefix("??") || line.hasPrefix(".")
            let carriesOn = bracketOpen || chained || found.last?.text.hasSuffix("??") == true
            if carriesOn, !found.isEmpty {
                found[found.count - 1].text += " " + line
            } else {
                found.append((index + 1, line))
            }
            // Brackets in a string or a trailing comment do not count.
            let code = line.replacingOccurrences(
                of: #""(\\.|[^"\\])*""#, with: "\"\"", options: .regularExpression)
            for character in code.components(separatedBy: "//")[0] {
                if "([{".contains(character) {
                    open.append(character)
                } else if ")]}".contains(character), !open.isEmpty {
                    open.removeLast()
                }
            }
        }
        return found
    }

    /// Each match in `source`, as `name:line: text`: the line its statement starts on, and the
    /// end of the statement's text up to the match.
    static func emptyReads(in source: String, named name: String) throws -> [String] {
        let pattern = try NSRegularExpression(pattern: emptyRead)
        return statements(in: source).flatMap { statement in
            let text = statement.text
            let range = NSRange(text.startIndex..., in: text)
            return pattern.matches(in: text, range: range).map { match in
                let end = Range(match.range, in: text)?.upperBound ?? text.endIndex
                return "\(name):\(statement.line): \(text[..<end].suffix(110))"
            }
        }
    }

    /// The matches per Swift file of `Services/` and `Views/` under `root`.
    static func emptyReads(under root: URL) throws -> [String: [String]] {
        var found: [String: [String]] = [:]
        for folder in ["Services", "Views"] {
            let walker = try XCTUnwrap(FileManager.default.enumerator(
                atPath: root.appendingPathComponent(folder).path))
            for case let relative as String in walker where relative.hasSuffix(".swift") {
                let name = "\(folder)/\(relative)"
                let source = try String(
                    contentsOf: root.appendingPathComponent(name), encoding: .utf8)
                let hits = try emptyReads(in: source, named: name)
                if !hits.isEmpty { found[name] = hits }
            }
        }
        return found
    }

    func testNoReadIsAnsweredAsEmptyOutsideTheBaseline() throws {
        let found = try Self.emptyReads(under: Self.sources)
        // A tree walk that found nothing passes the growth check on its own.
        XCTAssertNotNil(found["Services/ScheduleStore.swift"], "the scan is rooted off the tree")
        XCTAssertNotNil(found["Views/ConfigView.swift"], "the scan no longer walks Views/")
        let grown = Self.growth(found.mapValues(\.count), SnapshotReadScanBaselines.emptyReads)
            .map { summary -> String in
                let hits = found[String(summary.prefix { $0 != ":" })] ?? []
                return ([summary + ". The new one is among:"] + hits).joined(separator: "\n")
            }
        XCTAssertTrue(
            grown.isEmpty, "\n" + grown.joined(separator: "\n") + "\n" + Self.emptyReadAdvice)
    }

    func testEachEmptyReadShapeMatchesAKnownBadLineWrappedOrNot() throws {
        for source in [
            "let names = fm.subpaths(atPath: dir.path) ?? []",
            "let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []",
            "let records = ScheduleStore().loadOrEmpty()",
            "let rows = (try? reader.rows(url)) ?? []",
            "let map = url.flatMap { try? read($0) } ?? [:]",
            """
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles])) ?? []
            """,
            """
            let rows = (try? dataDir(for: profile))
                .map { load($0) }
                ?? []
            """,
            """
            let rows = (try? read(matching: "))",
                limit: 1)) ?? []
            """,
            """
            let rows = (try? read(url, // the list, as in a))
                limit: 1)) ?? []
            """,
            """
            let rows = (try? read(url)) ??
                []
            """,
        ] {
            XCTAssertEqual(try Self.emptyReads(in: source, named: "A").count, 1, source)
        }
    }

    func testAnEmptyDefaultWithNoFailedReadBeforeItIsNotCounted() throws {
        for source in [
            "let rows = snapshot?.rows ?? []",
            "// let rows = (try? read()) ?? []",
            #"""
            run(id: 1,
                text: """
                a line
                """)
            let a = try? read()
            let b = list ?? []
            """#,
            """
            values.forEach {
                try? remove($0)
                log(names[$0] ?? [])
            }
            """,
        ] {
            XCTAssertEqual(try Self.emptyReads(in: source, named: "A"), [], source)
        }
    }

    func testAHitNamesTheLineItsStatementStartsOn() throws {
        let source = """
            import Foundation
            // why
            let names = (try? fm.contentsOfDirectory(
                atPath: dir.path)) ?? []
            """
        XCTAssertEqual(
            try Self.emptyReads(in: source, named: "A.swift"),
            ["A.swift:3: let names = (try? fm.contentsOfDirectory( atPath: dir.path)) ?? []"])
    }

    // MARK: - Fixtures: growth only fails above a baseline, so a pattern that matched nothing
    // would pass the scan above.

    func testEachEntryPointMatchesAKnownBadLine() throws {
        for line in [
            "let url = FileManager.newestJSONFile(in: folder)",
            "let url = fm.newestSnapshotFile(kind: \"x\", in: dir)",
            "let url = FileManager.newestSnapshotURL(kind: \"x\", in: dir)",
            "let data = BoundedFile.readSnapshotLogged(url)",
            "let data = BoundedFile.readNewestSnapshotLogged(kind: \"x\", in: dir)",
            "let rows = try decoder.decode([LenientElement<Row>].self, from: data)",
            "decode([Row].self, from: data.nullAsEmptyList)",
        ] {
            XCTAssertEqual(try ChecklistClassScanTests.hits(Self.entryPoint, in: line), 1, line)
        }
    }

    func testTheCountIsPerCallAndNotPerBlockAndCommentsAreSkipped() throws {
        let source = """
            // a comment naming newestJSONFile( is not a call
            let a = FileManager.newestJSONFile(in: x), b = FileManager.newestJSONFile(in: y)
            let c = BoundedFile.readSnapshotLogged(url)
            """
        XCTAssertEqual(try ChecklistClassScanTests.hits(Self.entryPoint, in: source), 3)
        XCTAssertEqual(try ChecklistClassScanTests.hits(Self.entryPoint, in: "let x = 1"), 0)
    }

    func testGrowthNamesAFileOverItsBaselineAndAFileTheBaselineLacks() {
        XCTAssertEqual(Self.growth(["A.swift": 2], ["A.swift": 1]), ["A.swift: 2 (baseline 1)"])
        XCTAssertEqual(Self.growth(["B.swift": 1], [:]), ["B.swift: 1 (baseline 0)"])
        XCTAssertEqual(Self.growth(["A.swift": 1], ["A.swift": 2]), [], "a count may fall")
        XCTAssertEqual(Self.growth([:], ["A.swift": 2]), [], "a site removed is not growth")
    }
}
