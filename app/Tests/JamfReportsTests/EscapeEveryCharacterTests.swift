import XCTest
import ZIPFoundation
@testable import JamfReports

/// Every escape covers every one of its characters. Results are compared by unicode scalar.
final class EscapeEveryCharacterTests: XCTestCase {
    private static let followers = ["", "a", "\u{301}", "\u{FE0F}", "\u{34F}", "\u{200D}"]

    private func assertScalars(
        _ got: String, _ want: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(Array(got.unicodeScalars), Array(want.unicodeScalars), got.debugDescription,
                       file: file, line: line)
    }

    /// `escape("x" + raw + next)` is `"x" + escaped + next`, inside `wrap` when the escape quotes.
    private func check(
        _ pairs: [(raw: String, escaped: String)], wrap: String = "",
        file: StaticString = #filePath, line: UInt = #line, _ escape: (String) throws -> String
    ) rethrows {
        for (raw, escaped) in pairs {
            for next in Self.followers {
                assertScalars(try escape("x" + raw + next), wrap + "x" + escaped + next + wrap,
                              file: file, line: line)
            }
        }
    }

    func testCSVFields() {
        check([("\"", "\"\"")], wrap: "\"") { CSVFields.csvField($0) }
    }

    func testHTML() {
        check([("&", "&amp;"), ("<", "&lt;"), (">", "&gt;"), ("\"", "&quot;"), ("'", "&#39;")]) {
            HtmlSectionFormatters.escapeHTML($0)
        }
    }

    func testShellWord() {
        check([("'", #"'\''"#)], wrap: "'") { ProfileName.shellWord($0) }
    }

    func testWebhookText() {
        check([("&", "&amp;"), ("<", "&lt;"), (">", "&gt;")]) { WebhookNotifier.sanitize($0) }
    }

    func testScaffoldYAML() {
        check([
            ("\\", "\\\\"), ("\"", "\\\""), ("\n", "\\n"), ("\r", "\\r"), ("\t", "\\t"),
            ("\u{2028}", "\\u2028"), ("\u{2029}", "\\u2029"), ("\u{85}", "\\u0085"),
            ("\u{0B}", "\\u000B"), ("\u{0C}", "\\u000C"),
        ]) { ScaffoldService.yamlEscape($0) }
    }

    /// The workbook's XML is well formed and holds the text that was written.
    func testWorkbookText() throws {
        let text = ["&", "<", ">", "\"", "'"].flatMap { mark in
            Self.followers.map { "x" + mark + $0 }
        }.joined(separator: " ")
        let workbook = Workbook()
        workbook.addSheet("Sheet1").write(text, row: 0, col: 0)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("EscapeEveryCharacter-\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        try workbook.write(to: url)
        let archive = try Archive(url: url, accessMode: .read)
        var data = Data()
        _ = try archive.extract(try XCTUnwrap(archive["xl/sharedStrings.xml"])) { data.append($0) }
        let xml = try XMLDocument(data: data)
        let node = try xml.nodes(forXPath: "//*[local-name()='t']").first
        assertScalars(try XCTUnwrap(node?.stringValue), text)
    }

    private static let marks = ["\"", "'", "\\", "\n", "\r", "\r\n", ":", "#", ",", "\\\"", "''"]
    private static let tails = ["b", ": b", " #b", "\nzz: 1", "", "\"", "'"]

    /// A saved key stays one setting with its value, and a second save writes the same text.
    func testSavedKeys() throws {
        func save(_ entries: [YAMLCodec.YAMLEntry]) throws -> String {
            try YAMLCodec.encode(
                .init(originalText: "", root: .mapping(.init(entries: entries))),
                replacingTopLevelKeys: Set(entries.map(\.key)))
        }
        for mark in Self.marks {
            for next in Self.followers {
                for tail in Self.tails {
                    let text = try save(
                        [.init(key: "x" + mark + next + tail, value: .scalar(.int(1)))])
                    let read = try XCTUnwrap(YAMLCodec.decode(text).root.mapping).entries
                    XCTAssertEqual(read.map(\.value), [.scalar(.int(1))], text.debugDescription)
                    assertScalars(try save(read), text)
                }
            }
        }
    }

    /// A saved value reads back as it was typed, a line break as its two-character escape, and
    /// no value changes how many settings the file holds.
    func testSavedSettings() throws {
        for mark in Self.marks {
            for next in Self.followers {
                for tail in Self.tails {
                    let value = "x" + mark + next + tail
                    let root = YAMLCodec.YAMLMapping(entries: [
                        .init(key: "first", value: .scalar(.string(value))),
                        .init(key: "second", value: .scalar(.int(1))),
                    ])
                    let saved = try YAMLCodec.encode(
                        .init(originalText: "", root: .mapping(root)),
                        replacingTopLevelKeys: ["first", "second"])
                    let read = try XCTUnwrap(YAMLCodec.decode(saved).root.mapping)
                    XCTAssertEqual(read.entries.map(\.key), ["first", "second"], saved)
                    guard case .scalar(.string(let got))? = read.value(for: "first") else {
                        XCTFail("not text: \(saved.debugDescription)")
                        continue
                    }
                    let shown = String(String.UnicodeScalarView(value.unicodeScalars.flatMap {
                        $0 == "\n" ? Array("\\n".unicodeScalars)
                            : $0 == "\r" ? Array("\\r".unicodeScalars) : [$0]
                    }))
                    assertScalars(got, shown)
                }
            }
        }
    }

    /// The address is taken out of every other line of a backup copy.
    func testBackupCopy() {
        let url = "https://hooks.example.com/token-1"
        for next in Self.followers {
            let copy = ConfigService.scrubbedForBackup(
                Data("notify:\n  url: \"\(url)\"\n# old: \(url)\(next)\n".utf8))
            XCTAssertNil(copy.range(of: Data("token".utf8)), next.debugDescription)
        }
    }

    private static let addressKeys = [("notify", "url"), ("output", "timestamp_authority")]

    func testBackupCopyOfEachAddress() {
        let url = "https://hooks.example.com/token-1"
        for (section, key) in Self.addressKeys {
            for next in Self.followers {
                let copy = ConfigService.scrubbedForBackup(
                    Data("\(section):\n  \(key): \"\(url)\"\n# old: \(url)\(next)\n".utf8))
                XCTAssertNil(
                    copy.range(of: Data("token".utf8)), "\(section) \(next.debugDescription)")
            }
        }
    }

    /// The comment's address is taken out too, and the text beside it stays as typed.
    func testBackupCopyComment() {
        let url = "https://hooks.example.com/caf\u{E9}/token-1"
        let forms = [url, url.decomposedStringWithCanonicalMapping]
        for (section, key) in Self.addressKeys {
            for (typed, noted) in [(forms[0], forms[1]), (forms[1], forms[0])] {
                let file = "\(section):\n  \(key): \"\(typed)\"\n"
                    + "# caf\u{E9} \(noted) cafe\u{301}\n"
                let copy = String(
                    decoding: ConfigService.scrubbedForBackup(Data(file.utf8)), as: UTF8.self)
                assertScalars(
                    copy.components(separatedBy: "\n").dropLast().last ?? "",
                    "# caf\u{E9} <removed> cafe\u{301}")
            }
        }
    }

    /// Every line of a check row after the first is indented.
    func testCheckRowLines() {
        for next in Self.followers {
            assertScalars(CLIRun.rowText("x\n" + next),
                          "x\n            " + CLIRun.terminalSafe(next))
        }
    }

    /// The IDs typed at setup are taken out of jamf-cli's answer.
    @MainActor
    func testSetupAnswers() {
        let flow = OnboardingFlow()
        flow.clientID = "client-12345"
        flow.protectClientID = "client-12345"
        flow.schoolNetworkID = "network-4242"
        flow.schoolPlatformTenantID = "tenant-abcdef"
        flow.schoolPlatformClientID = "client-12345"
        for next in Self.followers {
            let answer = "x client-12345" + next, shown = "x [redacted]" + next
            assertScalars(flow.redactedCredentialOutput(answer), shown)
            assertScalars(flow.protectRedactedOutput(answer), shown)
            assertScalars(flow.schoolRedactedOutput(answer), shown)
            assertScalars(flow.schoolRedactedOutput("x network-4242" + next), shown)
            assertScalars(flow.schoolRedactedOutput("x tenant-abcdef" + next), shown)
            assertScalars(
                OnboardingFlow.redactedPlatformOutput(
                    answer, clientID: "client-12345", clientSecret: Data()), shown)
        }
    }

    @MainActor
    func testSetupAnswerIDs() {
        let id = "client-caf\u{E9}-1"
        let forms = [id, id.decomposedStringWithCanonicalMapping]
        for (typed, answered) in [(forms[0], forms[1]), (forms[1], forms[0])] {
            let answer = "caf\u{E9} \(answered) cafe\u{301}"
            let shown = "caf\u{E9} [redacted] cafe\u{301}"
            let flow = OnboardingFlow()
            flow.clientID = typed
            flow.protectClientID = typed
            flow.schoolNetworkID = typed
            assertScalars(flow.redactedCredentialOutput(answer), shown)
            assertScalars(flow.protectRedactedOutput(answer), shown)
            assertScalars(flow.schoolRedactedOutput(answer), shown)
            assertScalars(
                OnboardingFlow.redactedPlatformOutput(
                    answer, clientID: typed, clientSecret: Data()), shown)
        }
    }
}
