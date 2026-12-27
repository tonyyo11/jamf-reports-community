import XCTest

/// `tickerRecordPath` is what an administrator reads before removing the old-name link (wiki
/// page 15). It has read "moved" for a record that had not moved twice, so one function,
/// `RenameUpgrade.keepRecord`, writes and forgets it.
final class RenameRecordScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources", isDirectory: true)

    /// The line numbers of `source` that reach the record other than to read it, outside
    /// `keepRecord`.
    static func strayWrites(in source: String) -> [Int] {
        var opened = 0  // the line `keepRecord` starts on, while inside it
        var found: [Int] = []
        for (index, raw) in source.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("//") || line.hasPrefix("static let recordPathKey =") { continue }
            if line.contains("func keepRecord(") { opened = index + 1 }
            if opened > 0 {
                if raw == "    }" { opened = 0 }
                continue
            }
            let rest = line.replacingOccurrences(
                of: #"string\(forKey: (RenameUpgrade\.)?recordPathKey\)"#, with: "",
                options: .regularExpression)
            if rest.contains("recordPathKey") || rest.contains("\"tickerRecordPath\"") {
                found.append(index + 1)
            }
        }
        // Its end was not found, so nothing after it was read.
        if opened > 0 { found.append(opened) }
        return found
    }

    func testTheScanSeesAWriteAndAllowsARead() {
        let read = "let a = defaults.string(forKey: recordPathKey)"
        let keeper = "    func keepRecord() {\n        d.removeObject(forKey: recordPathKey)\n    }"
        XCTAssertEqual(Self.strayWrites(in: read + "\n" + keeper), [])
        XCTAssertEqual(
            Self.strayWrites(in: keeper + "\nd.removeObject(forKey: recordPathKey)"), [4])
        XCTAssertEqual(Self.strayWrites(in: #"d.set(x, forKey: "tickerRecordPath")"#), [1])
        // An end it cannot find leaves the rest unread, so that is reported too.
        XCTAssertEqual(Self.strayWrites(in: "func keepRecord() {\n        }"), [1])
        XCTAssertEqual(
            Self.strayWrites(in: "d.set(d.string(forKey: recordPathKey), forKey: recordPathKey)"),
            [1])
    }

    func testOnlyKeepRecordWritesTheRecord() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.sources, includingPropertiesForKeys: nil))
        var found: [String] = []
        var visited = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            visited += 1
            let source = try String(contentsOf: url, encoding: .utf8)
            found += Self.strayWrites(in: source).map { "\(url.lastPathComponent):\($0)" }
        }
        XCTAssertGreaterThan(visited, 50, "the walk of Sources visited nothing")
        XCTAssertTrue(
            found.isEmpty,
            "\(found.joined(separator: ", ")) writes tickerRecordPath outside keepRecord. An "
                + "administrator reads it before removing the old-name link: call "
                + "RenameUpgrade.keepRecord, and pass a path only where this launch knows the "
                + "background item is this app's.")
    }
}
