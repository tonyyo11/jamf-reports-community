import Foundation
import Testing

/// `.help(shown ? text : "…")` with a `String` on one side types the literal as a `String` too,
/// and SwiftUI shows a `String` verbatim, so the wording stays English in every language. The
/// literal needs `L("…")`. Two literals are fine (both stay localizable) and so is an empty one.
/// The same holds for an accessibility label, hint or value, and for `Text(…)` itself.
struct UntranslatedTernaryScanTests {
    private static let openers = [
        ".help(", ".accessibilityLabel(", ".accessibilityHint(", ".accessibilityValue(", "Text(",
    ]

    @Test func aTooltipOrSpokenTernaryDoesNotLeaveALiteralArmUntranslated() throws {
        let root = LocalizationCatalogTests.appDirectory
            .appendingPathComponent("Sources/JamfReports")
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var found: [String] = []
        var scanned = 0
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            scanned += 1
            found += Self.offenders(
                in: try String(contentsOf: url, encoding: .utf8), file: url.lastPathComponent)
        }
        #expect(scanned > 200, "the scan found no sources")
        #expect(found.isEmpty, "wrap the literal arm in L(\"…\"): \(found)")
    }

    /// The calls in `source` whose ternary leaves a literal arm unwrapped. The scan and its
    /// fixtures call this one function.
    private static func offenders(in source: String, file: String) -> [String] {
        let text = Array(source)
        var found: [String] = []
        for opener in openers {
            for argument in arguments(of: opener, in: text) {
                guard let arms = ternaryArms(argument) else { continue }
                let literals = arms.map(textLiteral)
                let isLiteral = arms.map { $0.first == "\"" }
                if (literals[0] && !isLiteral[1]) || (literals[1] && !isLiteral[0]) {
                    found.append("\(file): \(String(argument.prefix(90)))")
                }
            }
        }
        return found
    }

    // Fixtures: a scan that matches nothing would pass the test above.

    @Test func theScanFlagsAKnownBadTernaryUnderEveryOpener() {
        for opener in Self.openers {
            let bad = "view\(opener)shown ? \"Hide the panel\" : name)"
            #expect(Self.offenders(in: bad, file: "Bad.swift").count == 1, "\(opener)")
            let flipped = "view\(opener)shown ? name : \"Show the panel\")"
            #expect(Self.offenders(in: flipped, file: "Bad.swift").count == 1, "\(opener)")
        }
    }

    /// `Text` is an opener of its own; the loop above would not miss it if it were dropped.
    @Test func theScanFlagsALiteralArmInText() {
        let bad = "Text(path.isEmpty ? \"(value)\" : path)"
        #expect(Self.offenders(in: bad, file: "Bad.swift").count == 1)
    }

    @Test func theScanPassesKnownGoodTernaries() {
        let good = [
            ".help(shown ? L(\"Hide the panel\") : name)",
            ".help(shown ? \"Hide the panel\" : \"Show the panel\")",
            ".help(shown ? \"\" : name)",
            ".accessibilityLabel(on ? name : \"—\")",
            ".help(name)",
            "// .help(shown ? \"Hide the panel\" : name)",
        ]
        for line in good {
            #expect(Self.offenders(in: line, file: "Good.swift").isEmpty, "\(line)")
        }
    }

    /// The text between the parentheses of every call that opens with `opener`.
    private static func arguments(of opener: String, in text: [Character]) -> [[Character]] {
        let pattern = Array(opener)
        var result: [[Character]] = []
        var i = 0
        while i + pattern.count <= text.count {
            if text[i] == "\"" { i = endOfString(text, from: i); continue }
            if startsComment(text, at: i) { i = endOfLine(text, from: i); continue }
            if Array(text[i..<(i + pattern.count)]) == pattern {
                let open = i + pattern.count - 1
                let end = endOfParens(text, from: open)
                if end - 1 > open + 1 { result.append(Array(text[(open + 1)..<(end - 1)])) }
                i = open + 1
            } else {
                i += 1
            }
        }
        return result
    }

    /// The two arms of a ternary that is the whole argument, trimmed, or nil for anything else
    /// (no ternary, or a ternary inside another).
    private static func ternaryArms(_ argument: [Character]) -> [[Character]]? {
        var depth = 0, i = 0, nested = 0
        var question: Int?, colon: Int?
        while i < argument.count {
            let c = argument[i]
            if c == "\"" { i = endOfString(argument, from: i); continue }
            if startsComment(argument, at: i) { i = endOfLine(argument, from: i); continue }
            if "([{".contains(c) { depth += 1 } else if ")]}".contains(c) { depth -= 1 }
            else if depth == 0, c == "?", i > 0, i + 1 < argument.count,
                    argument[i - 1].isWhitespace, argument[i + 1].isWhitespace {
                if question == nil { question = i } else { nested += 1 }
            } else if depth == 0, c == ":", question != nil, colon == nil { colon = i }
            i += 1
        }
        guard let question, let colon, nested == 0 else { return nil }
        func trimmed(_ part: ArraySlice<Character>) -> [Character] {
            Array(String(part).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return [trimmed(argument[(question + 1)..<colon]), trimmed(argument[(colon + 1)...])]
    }

    /// True for one string literal that holds a letter: not `""` and not a dash.
    private static func textLiteral(_ arm: [Character]) -> Bool {
        guard arm.first == "\"", endOfString(arm, from: 0) == arm.count else { return false }
        return arm.contains(where: \.isLetter)
    }

    private static func startsComment(_ text: [Character], at i: Int) -> Bool {
        i + 1 < text.count && text[i] == "/" && text[i + 1] == "/"
    }

    private static func startsTripleQuote(_ text: [Character], at i: Int) -> Bool {
        i + 2 < text.count && text[i] == "\"" && text[i + 1] == "\"" && text[i + 2] == "\""
    }

    private static func endOfLine(_ text: [Character], from start: Int) -> Int {
        var i = start
        while i < text.count, text[i] != "\n" { i += 1 }
        return i
    }

    /// The index just past the string literal that opens at `start`, interpolations included.
    private static func endOfString(_ text: [Character], from start: Int) -> Int {
        if startsTripleQuote(text, at: start) {
            var i = start + 3
            while i < text.count, !startsTripleQuote(text, at: i) { i += 1 }
            return min(i + 3, text.count)
        }
        var i = start + 1
        while i < text.count {
            if text[i] == "\\", i + 1 < text.count {
                i = text[i + 1] == "(" ? endOfParens(text, from: i + 1) : i + 2
            } else if text[i] == "\"" {
                return i + 1
            } else {
                i += 1
            }
        }
        return text.count
    }

    /// The index just past the `)` that closes the `(` at `open`.
    private static func endOfParens(_ text: [Character], from open: Int) -> Int {
        var depth = 0, i = open
        while i < text.count {
            let c = text[i]
            if c == "\"" { i = endOfString(text, from: i); continue }
            if startsComment(text, at: i) { i = endOfLine(text, from: i); continue }
            if c == "(" { depth += 1 } else if c == ")" {
                depth -= 1
                if depth == 0 { return i + 1 }
            }
            i += 1
        }
        return text.count
    }
}
