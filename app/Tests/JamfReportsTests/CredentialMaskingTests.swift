import XCTest
@testable import JamfReports

/// What leaves the app as text (a copied backup comparison, a shared run log, the diagnostic
/// bundle, AI input) hides a password whatever stands around it. Every value is made up.
final class CredentialMaskingTests: XCTestCase {
    private let begin = "-----BEGIN PRIVATE KEY-----"
    private let body = String(repeating: "MIIEowIBAAKCAQEA", count: 4)
    private var root: URL!
    private var saved: [(String, String?)] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-masking-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = folder
        // Names to hide are read from the workspaces: none here, never this Mac's.
        let keys = ["JRC_TEST_WORKSPACES_ROOT", "XDG_CONFIG_HOME"]
        saved = keys.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        for key in keys { setenv(key, folder.path, 1) }
    }

    override func tearDownWithError() throws {
        for (key, value) in saved {
            if let value { setenv(key, value, 1) } else { unsetenv(key) }
        }
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    // MARK: - The ways out

    private func payload(_ old: String, _ new: String, field: String = "s") throws -> Data {
        try JSONSerialization.data(withJSONObject: [[
            "change": "modified", "field": field, "name": "Object", "resource": "scripts",
            "old_value": old, "new_value": new,
        ]])
    }

    /// The Summary and the raw copy of one changed text.
    private func copies(_ new: String, old: String = "", field: String = "s") throws -> [String] {
        let data = try payload(old, new, field: field)
        let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
        return [true, false].map {
            let copied = BackupDiffModel.copyText(
                summary: $0, groups: groups, raw: String(decoding: data, as: UTF8.self),
                profile: nil).text
            XCTAssertTrue(copied.contains("Object"), "a copy that lost the diff hides everything")
            return copied
        }
    }

    private func textCopy(_ text: String) -> String {
        BackupDiffModel.copyText(summary: false, groups: [], raw: text, profile: nil).text
    }

    private func shared(_ text: String) -> String {
        LogRedactor.redactedForSharing(text, profile: nil)
    }

    /// `text` as the bundle's log collector stages it.
    private func bundled(_ text: String) throws -> String {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let logs = folder.appendingPathComponent("from", isDirectory: true)
        let staging = folder.appendingPathComponent("into", isDirectory: true)
        for url in [logs, staging] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data(text.utf8).write(to: logs.appendingPathComponent("run.log"))
        let entries = DiagnosticBundleService.collectLogs(
            from: logs, into: staging, redactor: DiagnosticRedactor(), days: 7, now: Date())
        XCTAssertNil(entries.first?.skipped)
        return try String(
            contentsOf: staging.appendingPathComponent("logs/run.log"), encoding: .utf8)
    }

    private func excerpt(_ text: String) -> String {
        RunFailureInput.redactedExcerpt(from: text, profile: nil)
    }

    /// A made-up secret in the plainest form goes through every exit: one that returns its text
    /// unchanged fails here, whatever the rules say.
    func testEveryExitHidesAPlainPassword() throws {
        let text = "step one\ndb_password=hunter2x9\nstep two"
        let outs = try copies(text) + [textCopy(text), shared(text), try bundled(text), excerpt(text)]
        XCTAssertEqual(outs.count, 6)
        for (index, out) in outs.enumerated() {
            XCTAssertFalse(out.contains("hunter2"), "exit \(index): \(out)")
            XCTAssertTrue(out.contains("step two"), "exit \(index): \(out)")
        }
    }

    // MARK: - Behind a private key

    /// A value that runs to the end of its line takes no later name of that line with it.
    func testAValueThatGoesOnOnTheNextLineIsHiddenBehindAnotherOne() throws {
        for end in ["\n", "\r\n"] {
            for first in ["abc@host", "x</a"] {
                for name in ["password", "adminPw", "DB_PASSWORD"] {
                    let text = "\(begin)\n\(body)\nserviceAccountPass=\(first) \(name)=\\\n"
                        + "  hunter2 --x\nexit 1"
                    let ended = text.replacingOccurrences(of: "\n", with: end)
                    for copied in try copies(ended) + [textCopy(ended)] {
                        XCTAssertFalse(copied.contains("hunter2"), "\(ended)\n\(copied)")
                        XCTAssertTrue(copied.contains("exit 1"), "\(ended)\n\(copied)")
                    }
                }
            }
        }
    }

    /// A password behind a cut-off key, and the key's own last line, are hidden to their end.
    func testAPasswordBehindACutOffKeyIsHiddenToItsEnd() throws {
        let forty = String(repeating: "M", count: 40)
        for text in [
            "\(begin)      \(forty)\nserviceAccountPass=abc@hunter2\nexit 1",
            "\(begin)\n\(forty)\nAAMIIEowIBAAKCAQEAhunter2MIIEowIBAAKaPw=\(begin)\n\(forty)\nexit 1",
        ] {
            for end in ["\n", "\r\n", "\r"] {
                let ended = text.replacingOccurrences(of: "\n", with: end)
                for copied in try copies(ended) + [textCopy(ended)] {
                    XCTAssertFalse(copied.contains("hunter2"), "\(ended)\n\(copied)")
                    XCTAssertTrue(copied.contains("exit 1"), "\(ended)\n\(copied)")
                }
            }
        }
    }

    /// Two keys, the first one cut off: what stands behind the second is hidden, however the
    /// first one is written.
    func testWhatStandsBehindTheSecondKeyIsHidden() throws {
        for gap in ["\n", " ", "      "] {
            for (name, first) in [
                ("its name on its own line", "tool \(begin)\(gap)\(body)\n"),
                ("in quotes", "tool --key \"\(begin)\(gap)\(body)\" "),
                ("with a header", "tool \(begin)\(gap)\(body)\nProc-Type: 4,ENCRYPTED\n"),
                ("line ends in hex", "tool \(begin)&#xA;\(body)&#xA;"),
                ("line ends in decimal", "tool \(begin)&#10;\(body)&#10;"),
            ] {
                let text = "\(first)clientCertificatePassword=\(begin)\n\(body) -P abc@hunter2\nexit 1"
                for copied in try copies(text) {
                    XCTAssertFalse(copied.contains("hunter2"), "\(name), \(gap.count)\n\(copied)")
                    XCTAssertTrue(copied.contains("exit 1"), "\(name), \(gap.count)\n\(copied)")
                }
            }
        }
    }

    /// A cut-off key whose line ends are written as character references.
    func testAKeyWithWrittenLineEndsIsHidden() throws {
        for end in ["&#xA;", "&#10;", "&#13;&#10;", "&#9;"] {
            for copied in try copies("\(begin)\(end)\(body)hunter2\(end)\nexit 1") {
                XCTAssertFalse(copied.contains("hunter2"), "\(end)\n\(copied)")
                XCTAssertTrue(copied.contains("exit 1"), "\(end)\n\(copied)")
            }
        }
    }

    func testAPGPPrivateKeyIsHidden() throws {
        let line = String(repeating: "lQdGBF", count: 9)
        let start = "-----BEGIN PGP PRIVATE KEY BLOCK-----\nVersion: GnuPG v2\n\n"
        for text in [
            "\(start)hunter2\(line)\n=abcd\n-----END PGP PRIVATE KEY BLOCK-----\nexit 1",
            "\(start)hunter2\(line)\nhunter2\(line)\nexit 1",
        ] {
            for copied in try copies(text) {
                XCTAssertFalse(copied.contains("hunter2"), copied)
                XCTAssertTrue(copied.contains("exit 1"), copied)
            }
        }
    }

    /// A private key that got into a log: whole, cut off, or one of PGP's.
    private func keyLogs(end: String = "\n") -> [(String, String)] {
        let pgp = "-----BEGIN PGP PRIVATE KEY BLOCK-----\nVersion: GnuPG v2\n\n"
        let line = String(repeating: "lQdGBF", count: 9)
        return [
            ("whole", "\(begin)\n\(body)\nhunter2\(body)\n-----END PRIVATE KEY-----"),
            ("cut off", "\(begin)\n\(body)\nhunter2\(body)"),
            ("PGP", "\(pgp)hunter2\(line)\n=abcd\n-----END PGP PRIVATE KEY BLOCK-----"),
            ("PGP, cut off", "\(pgp)hunter2\(line)\nhunter2\(line)"),
        ].map { name, key in
            let text = "[error] request failed: \(key)\n[info] step two"
            return (name, text.replacingOccurrences(of: "\n", with: end))
        }
    }

    private func assertHidesKeys(
        line: UInt = #line, _ exit: (String) throws -> String
    ) rethrows {
        for end in ["\n", "\r\n"] {
            for (name, text) in keyLogs(end: end) {
                let out = try exit(text)
                XCTAssertFalse(out.contains("hunter2"), "\(name)\n\(out)", line: line)
                XCTAssertTrue(out.contains("step two"), "\(name)\n\(out)", line: line)
            }
        }
    }

    func testASharedLogHidesAPrivateKey() { assertHidesKeys(shared) }

    func testTheBundlesLogHidesAPrivateKey() throws { try assertHidesKeys(bundled) }

    func testAWebhookCardHidesAPrivateKey() {
        assertHidesKeys { error in
            let facts = failureFacts(
                detail: .full, profile: "lab", mode: .jamfCLIOnly, errorDescription: error,
                scopeIDs: { _ in [] })
            return facts.first { $0.label == "Error" }?.value ?? "no error in the card"
        }
    }

    func testAIInputHidesAPrivateKey() { assertHidesKeys(excerpt) }

    /// On one line, its line ends written out, as an error's JSON holds it.
    func testAPrivateKeyInAJSONTextIsHidden() throws {
        for (name, text) in keyLogs() {
            let json = DiagnosticRedactor().redactJSON(["message": text])
            XCTAssertFalse("\(json)".contains("hunter2"), "\(name)\n\(json)")
            let line = try String(
                decoding: JSONSerialization.data(withJSONObject: ["message": text]), as: UTF8.self)
            for out in [shared(line), try bundled(line)] {
                XCTAssertFalse(out.contains("hunter2"), "\(name)\n\(out)")
            }
        }
    }

    /// The rules for serials, addresses and names run before the one for keys and can change a
    /// key's lines: random ones are hidden all the same.
    func testAKeyOfAnyLettersIsHiddenInASharedLog() {
        var seed: UInt64 = 20_261_228
        let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        var shown = 0
        for _ in 0..<400 {
            let lines = (0..<6).map { _ in
                String((0..<64).map { _ in
                    seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    return letters[Int(seed >> 58)]
                })
            }
            let out = shared(([begin] + lines + ["[info] step two"]).joined(separator: "\n"))
            shown += lines.contains { out.contains($0.suffix(16)) } ? 1 : 0
        }
        XCTAssertEqual(shown, 0)
    }

    /// A name that stands right behind a key's letters keeps its value hidden.
    func testANameBehindAKeysLettersKeepsItsValueHidden() throws {
        let value = String(repeating: "M", count: 27) + "@hunter2"
        for name in ["token_old: \"\(value)\"", "private_key: '\(value)'", "token:\n/\(value)"] {
            let text = "\(begin)\n\(body)\(name)\n[info] step two"
            for out in [shared(text), try bundled(text)] {
                XCTAssertFalse(out.contains("hunter2"), "\(name)\n\(out)")
                XCTAssertTrue(out.contains("step two"), "\(name)\n\(out)")
            }
        }
    }

    // MARK: - Names

    /// A name with a word behind the one that makes it a credential.
    private let names = [
        "DB_PASSWORD_PROD", "clientSecretNew", "password_acme", "smb-token-old", "api_key_backup",
        "PASSWORD_CHANGE_SVC", "token_check_service", "password_date_2026", "secret_sharing_acct",
        "SECRET_SCOPE_PROD", "TOKEN_REQUESTS_PROD", "password_method_ldap", "password_auto_enroll",
    ]

    func testANameWithAWordBehindIsACredentialInAComparison() throws {
        for name in names + ["db_pass_prod"] {
            let forms = [
                "\(name): hunter2x9", "\(name)=\"hunter2x9\"", "tool --\(name)=hunter2x9",
                "<key>\(name)</key>\n<string>hunter2x9</string>", #"{"\#(name)":"hunter2x9"}"#,
            ]
            for form in forms {
                for copied in try copies("line\n" + form) + copies(form) {
                    XCTAssertFalse(copied.contains("hunter2"), "\(form)\n\(copied)")
                }
            }
            for copied in try copies("hunter2x9", old: "hunter2x8", field: name) {
                XCTAssertFalse(copied.contains("hunter2"), "\(name)\n\(copied)")
            }
            for copied in try copies(#"{"\#(name)":48151623}"#, old: #"{"\#(name)":48151624}"#) {
                XCTAssertFalse(copied.contains("4815162"), "\(name)\n\(copied)")
            }
        }
        for option in ["--db_password hunter2x9", "--db_password_prod hunter2x9"] {
            for copied in try copies("tool \(option) run") {
                XCTAssertFalse(copied.contains("hunter2"), "\(option)\n\(copied)")
            }
        }
    }

    func testANameWithAWordBehindIsACredentialInLogsAndTheBundle() throws {
        for name in names + ["smb_secret", "passphrase", "db_password"] {
            for form in [
                "\(name)=hunter2x9", "\(name): 'hunter2, x9'", "tool --\(name) hunter2x9 run",
                "<key>\(name)</key>\n<string>hunter2x9</string>",
            ] {
                let text = "line\n\(form)\nend"
                for out in [shared(text), try bundled(text), excerpt(text)] {
                    XCTAssertFalse(out.contains("hunter2"), "\(form)\n\(out)")
                    XCTAssertTrue(out.hasSuffix("end"), "\(form)\n\(out)")
                }
            }
            let json = DiagnosticRedactor().redactJSON([name: "hunter2x9", "count": 3])
            XCTAssertFalse("\(json)".contains("hunter2"), name)
            XCTAssertTrue("\(json)".contains("3"), name)
        }
        // A harmless setting in quotes does not take the name inside it along.
        let nested = shared(#"value: "{a=1, server_token_prod=hunter2x9}""#)
        XCTAssertFalse(nested.contains("hunter2"), nested)
    }

    /// Ordinary settings are not blanked.
    func testOrdinarySettingsStayReadable() throws {
        for (name, value) in [
            ("password_policy", "strictest"), ("passwordMinLength", "fourteen"),
            ("PASSWORD_FILE", "example-file"),
            ("key_value", "ordinary-1"), ("bypass_new", "ordinary-2"), ("password_prod", "true"),
            ("password_prod", "false"),
        ] {
            let text = "line\n\(name)=\(value)\nend"
            for out in try copies(text) + [textCopy(text), shared(text), try bundled(text)] {
                XCTAssertTrue(out.contains("\(name)=\(value)"), "\(name)\n\(out)")
            }
        }
        for out in try copies("TOKEN_URL=example-page") {
            XCTAssertTrue(out.contains("TOKEN_URL=example-page"), out)
        }
    }

    // MARK: - Order and length

    /// Text is hidden more than once on its way out: no round shows what another hid.
    func testHidingTwiceShowsNothingMore() throws {
        let text = "--api_token_backup @hunter21~hunter22private_key_stage='x9(hunter23</hunter24'"
        let redactor = DiagnosticRedactor()
        let once = redactor.redactText(LogRedactor.redact(text))
        let twice = redactor.redactText(LogRedactor.redact(once))
        let runHistory = excerpt(LogRedactor.redact(text))
        for out in [once, twice, shared(shared(text)), try bundled(shared(text)), runHistory] {
            XCTAssertFalse(out.contains("hunter2"), out)
        }
    }

    /// The word behind a bearer token goes with it, as it did, whatever hides the token first.
    func testTheWordBehindABearerTokenStaysHidden() {
        let token = String(repeating: "a", count: 24)
        let text = "clientSecretNew=x Bearer\n\(token) hunter2abcdefghijklmno"
        for out in [textCopy(text), shared(text)] {
            XCTAssertFalse(out.contains("hunter2"), out)
        }
    }

    /// A long value, or a long gap, does not end the hiding of what follows it.
    func testALongRunDoesNotEndTheHidingOfWhatFollows() throws {
        let run = String(repeating: "a", count: 120_000)
        for (name, text) in [
            ("a word", "x=\(run.prefix(60_000))\ndb_password_prod=hunter2x9"),
            ("a payload", "payload: \(String(repeating: "Zm9vYmFy", count: 7_500))\n"
                + "db_password_prod=hunter2x9"),
            ("in quotes", "db_token_prod=\"\(run)\"\ndb_password_prod=hunter2x9"),
            ("blanks", "tool --x\(String(repeating: " ", count: 300_000))y\ntool --password hunter2x9"),
        ] {
            for out in try copies(text) + [textCopy(text), shared(text), try bundled(text)] {
                XCTAssertFalse(out.contains("hunter2"), "\(name): \(out.suffix(80))")
            }
        }
    }

    /// The files that hide text take no expression past `RedactionScan`. A key's own lines are
    /// looked at within its range, and hidden by the last step whether they are found or not.
    func testTheRedactorsReadOnlyThroughTheScanThatNoticesALimit() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        for file in [
            "Engine/BackupDiffModel", "Services/DiagnosticBundleService", "Services/LogRedactor",
            "Services/RunRecordLogins",
        ] {
            let text = try String(
                contentsOf: sources.appendingPathComponent(file + ".swift"), encoding: .utf8)
                .replacingOccurrences(of: "keyLine.matches(in:", with: "")
            for call in ["stringByReplacingMatches", "enumerateMatches", "\\w\\.matches\\(in:"] {
                XCTAssertNil(
                    text.range(of: call, options: .regularExpression),
                    "\(file) calls \(call): use RedactionScan.matches or .replacing, which "
                        + "withhold what an expression did not read")
            }
            XCTAssertTrue(text.contains("RedactionScan."), file)
        }
    }

    /// The same for the cut of macOS's sentences, which has a limit of its own.
    func testALineOfVeryManyErrorCodesIsWithheld() {
        let codes = String(repeating: " (NSCocoaErrorDomain 4)", count: 220_000)
        let text = "[macOS error] “Private Folder” is not there" + codes + "\nend"
        let out = DiagnosticRedactor().cutSystemSentences(text)
        XCTAssertFalse(out.contains("Private Folder"), String(out.prefix(200)))
        XCTAssertLessThan(out.count, text.count)
    }

    /// Big texts are read in bounded time and to their end.
    func testBigTextsAreReadToTheirEndInTime() throws {
        let last = "\ndb_password_prod=hunter2x9"
        let pairs = String(repeating: "db_password_prod=abcdefgh1 ", count: 37_000) + last
        let keys = String(repeating: "\(begin) \(body) ", count: 20_000) + last
        let clock = ContinuousClock()
        for (name, text) in [("pairs", pairs), ("keys on one line", keys)] {
            var outs: [String] = []
            let took = try clock.measure { outs = try copies(text) + [try bundled(text)] }
            XCTAssertLessThan(took, .seconds(120), name)
            for out in outs { XCTAssertFalse(out.contains("hunter2"), name) }
        }
        let changes = (0..<20_000).map { ["db_password_prod": "hunter2x\($0)", "n": "\($0)"] }
        let data = try JSONSerialization.data(withJSONObject: changes)
        var out = ""
        let took = clock.measure {
            out = BackupDiffModel.redactedRawText(String(decoding: data, as: UTF8.self), profile: nil)
        }
        XCTAssertLessThan(took, .seconds(120), "small changes")
        XCTAssertFalse(out.contains("hunter2"))
        XCTAssertTrue(out.contains("19999"))
    }

    // MARK: - Beside the older rules

    private struct Earlier: Decodable {
        let text: String
        /// The marks earlier versions of the rules hid in a comparison, and in logs.
        let comparison: [String]
        let logs: [String]
    }

    /// Made-up texts, each with what the rules before these hid in it: nothing of that shows now.
    func testNothingTheOlderRulesHidIsShown() throws {
        let file = TestFixtures.dir("masking/earlier-rules.json")
        // The file spells the marks of a key another way, so that no secret scanner stops at it.
        let written = try String(contentsOf: file, encoding: .utf8)
            .replacingOccurrences(of: "%BEGIN%", with: "-----BEGIN")
            .replacingOccurrences(of: "%END%", with: "-----END")
        let texts = try JSONDecoder().decode([Earlier].self, from: Data(written.utf8))
        // A sample without these forms would pass and prove nothing.
        let forms: [(String, String)] = [
            ("@ in a value", #"@hunter"#), ("</ in a value", #"</hunter"#),
            ("a value on the next line", #"[=:] ?\\\r?[\n\r]"#), ("CRLF", "\r\n"),
            ("CR", "\r(?!\n)"), ("a written line end", "KEY-----&#10;"),
            ("a cut-off key", #"(?s)KEY-----(?:(?!-----).)*(?:-----BEGIN|\z)"#),
            ("two names on a line", #"(?m)^[^\r\n]*\w[=:][^\r\n]*\s[\w.-]+[=:]"#),
        ]
        for (form, pattern) in forms {
            let count = texts.filter {
                $0.text.range(of: pattern, options: .regularExpression) != nil
            }.count
            XCTAssertGreaterThanOrEqual(count, 5, form)
        }
        XCTAssertGreaterThan(texts.flatMap(\.comparison).count, 500)
        XCTAssertGreaterThan(texts.flatMap(\.logs).count, 100)
        for (index, item) in texts.enumerated() {
            for out in try copies(item.text) + [textCopy(item.text)] {
                XCTAssertEqual(item.comparison.filter(out.contains), [], "text \(index)")
            }
            for out in [shared(item.text), try bundled(item.text)] {
                XCTAssertEqual(item.logs.filter(out.contains), [], "text \(index)")
            }
        }
    }
}
