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

    /// Platform SSO's group of claim names: the credentials in it and beside it are hidden.
    func testCredentialsInATokenMappingAreHidden() throws {
        let json = #"{"TokenToUserMapping":{"AccountName":"short_name","password":"hunter2x9"}}"#
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        for out in try copies(json) + ["\(DiagnosticRedactor().redactJSON(object))"] {
            XCTAssertTrue(out.contains("short_name"), out)
            XCTAssertFalse(out.contains("hunter2"), out)
        }
        for name in ["TokenToUserMappingProd", "token_to_user_mapping_2"] {
            let other = #"{"\#(name)":{"AccountName":"hunter2x9"}}"#
            let object = try JSONSerialization.jsonObject(with: Data(other.utf8))
            for out in try copies(other) + ["\(DiagnosticRedactor().redactJSON(object))"] {
                XCTAssertFalse(out.contains("hunter2"), "\(name)\n\(out)")
            }
        }
    }

    /// Text that opens with brackets, a script's or a broken JSON's, hides its credentials.
    func testATextThatOpensWithBracketsHidesItsCredentials() throws {
        let tests = ["-f /tmp/x", "$a == 1", #""$x" =~ ^[0-9]+$"#, #"-n "$t" && -z $u"#, "! -d y"]
        let inner = [#"{"a":"#, #"  {"a":"#, #"[1, "#, #"[[ "#]
        for start in ["", " ", "\n\t"] {
            for test in tests {
                let line = "\(start)[[ \(test) ]] && run"
                let script = line + "\ndb_password=hunter2x9\nstep two"
                for out in try copies(script) + [textCopy(script)] {
                    XCTAssertFalse(out.contains("hunter2"), "\(script)\n\(out)")
                    XCTAssertTrue(out.contains("step two"), "\(script)\n\(out)")
                }
                // The test goes on behind its line.
                let open = "\(start)[[ \(test)\n]] {\"password\":\"\nhunter2x9\"}"
                for out in try copies(open) + [textCopy(open)] {
                    XCTAssertFalse(out.contains("hunter2"), "\(open)\n\(out)")
                }
            }
            for opening in inner {
                let broken = "\(start)[[ \(opening){\"password\":\"\nhunter2x9\"} ]]"
                for out in try copies(broken) + [textCopy(broken)] {
                    XCTAssertFalse(out.contains("hunter2"), "\(broken)\n\(out)")
                }
            }
        }
    }

    /// A list or an object under a credential's name goes whole from a bundle's file. The app's
    /// own counts stay readable.
    func testAListUnderACredentialsNameIsHiddenInTheBundlesJSON() throws {
        for name in ["db_password_prod", "clientSecretNew", "smb-token-old"] {
            for value: Any in [["hunter2x9"], ["v": "hunter2x9"], [["v": ["hunter2x9"]]]] {
                let out = "\(DiagnosticRedactor().redactJSON([name: value, "count": 3]))"
                XCTAssertFalse(out.contains("hunter2"), out)
                XCTAssertTrue(out.contains("3"), out)
            }
        }
        let counts = ["passwordOlderThanYear": 14, "passwordAgeUnknown": 2]
        XCTAssertEqual(DiagnosticRedactor().redactJSON(counts) as? [String: Int], counts)
    }

    /// Of the JSON the app itself puts in a bundle, every list and object is still one.
    func testTheAppsOwnJSONKeepsItsListsAndObjects() throws {
        let fixture = try FleetScopeWorkspace(profile: "masking-own-json", test: self)
        try fixture.install()
        try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        let folder = fixture.workspace.appendingPathComponent("snapshots/summaries")
        var files = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil).map { try Data(contentsOf: $0) }
        let command = SourceTiming.Command(
            kind: "computers", product: "pro", command: "pro computers list", outcome: .finished,
            exitCode: 0, wallSeconds: 2, callsSeen: 0, droppedLines: 0, throttleWaitSeconds: nil,
            approxBytesTotal: 0, nonSuccessCalls: 0, retriedCalls: 0, calls: [])
        files.append(try SourceTiming.encoder().encode(SourceTiming(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), jamfCLIVersion: "1.38.0",
            commands: [command])))
        files.append(Data("""
            {"profile":{"authMethod":"oauth2","credentials":[{"field":"client-id",
             "resolved":true,"fingerprint":"98f2"}]},"connectivity":{"statusCode":401}}
            """.utf8))
        /// The places of the lists and objects in `value`.
        func groups(_ value: Any, _ path: String = "") -> [String] {
            if let object = value as? [String: Any] {
                return [path] + object.sorted { $0.key < $1.key }
                    .flatMap { groups($0.value, path + "." + $0.key) }
            }
            guard let list = value as? [Any] else { return [] }
            return [path] + list.enumerated().flatMap { groups($1, path + ".\($0)") }
        }
        var count = 0
        for file in files {
            let object = try JSONSerialization.jsonObject(with: file)
            let before = groups(object)
            count += before.count
            XCTAssertEqual(groups(DiagnosticRedactor().redactJSON(object)), before)
        }
        XCTAssertGreaterThan(count, 10, "too little JSON to tell")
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
            let text = "step one\n\(text)\nstep two"
            for out in try copies(text) + [textCopy(text), shared(text), try bundled(text)] {
                XCTAssertFalse(out.contains("hunter2"), "\(name): \(out.suffix(80))")
                XCTAssertTrue(out.contains("step one"), "\(name): \(out.prefix(80))")
                XCTAssertTrue(out.contains("step two"), "\(name): \(out.suffix(80))")
            }
        }
    }

    /// An expression that stops at a run too long for it is noticed, and what it did not read is
    /// withheld. This one is written the way that has a limit.
    func testWhatAnExpressionDidNotReadIsWithheld() throws {
        let limited = try NSRegularExpression(pattern: #"(?:a|b)+c|password=(\w+)"#)
        let text = "password=x " + String(repeating: "ab", count: 4_000_000) + " password=hunter2"
        let scan = RedactionScan.matches(of: limited, in: text)
        XCTAssertEqual(scan.found.count, 1)
        XCTAssertEqual(scan.unread?.location, 10)
        XCTAssertEqual(
            RedactionScan.replacing(limited, in: text, withTemplate: "password=<$1>"),
            "password=<x>" + RedactionScan.unreadMark)
        let short = RedactionScan.matches(of: limited, in: "abab password=hunter2")
        XCTAssertNil(short.unread)
        XCTAssertEqual(short.found.count, 1)
        // One that did not compile has read nothing.
        XCTAssertEqual(RedactionScan.matches(of: nil, in: "a b").unread?.length, 3)
        XCTAssertEqual(
            RedactionScan.replacing(nil, in: "a b", withTemplate: ""), RedactionScan.unreadMark)
    }

    /// The last step of a shared log with a name's expression that stops, or that did not
    /// compile: what the others find behind that place brings no text back.
    func testTheLastStepWithholdsWhatOneOfItsExpressionsDidNotRead() throws {
        let names = DiagnosticRedactor.credentialNames
        let limited = try NSRegularExpression(pattern: #"(?:a|b)+c|(passphrase)="#)
        let text = "step one\npassphrase=hunter21 "
            + String(repeating: "ab", count: 4_000_000) + " db_password_prod=hunter2x9\nstep two"
        for patterns in [names + [limited], [limited] + names] {
            XCTAssertEqual(
                DiagnosticRedactor.hidingNamedCredentials(in: text, names: patterns),
                "step one\npassphrase=" + RedactionScan.unreadMark)
        }
        let short = "step one\ndb_password_prod=hunter2x9\nstep two"
        XCTAssertEqual(
            DiagnosticRedactor.hidingNamedCredentials(in: short),
            "step one\ndb_password_prod=REDACTED_CREDENTIAL\nstep two")
        XCTAssertEqual(
            DiagnosticRedactor.hidingNamedCredentials(in: short, names: names + [nil]),
            RedactionScan.unreadMark)
    }

    /// A very long tag, or very many backslashes, behind a value or a key.
    func testAVeryLongRunBehindAValueKeepsWhatFollowsHidden() throws {
        let tag = "step one\n<password>password=abc</password></"
            + String(repeating: "a", count: 1_000_000) + ">hunter2x9"
        let copied = textCopy(tag)
        XCTAssertFalse(copied.contains("hunter2"), String(copied.suffix(80)))
        XCTAssertTrue(copied.contains("step one"), String(copied.prefix(80)))
        let key = "step one\n\(begin)\n\(body)" + String(repeating: "\\", count: 1_000_000)
        for out in [textCopy(key), shared(key), try bundled(key)] {
            XCTAssertFalse(out.contains("MIIEowIBAAKCAQEA"), String(out.prefix(200)))
            XCTAssertTrue(out.contains("step one"), String(out.prefix(200)))
        }
    }

    /// In a release build one that does not compile withholds all it would have read.
    func testEveryBuiltInExpressionCompiles() {
        let comparison = BackupDiffModel.credentialTextPatterns + BackupDiffModel.scriptPatterns
            + BackupDiffModel.optionPattern + BackupDiffModel.repeatedKeyPatterns
            + [
                BackupDiffModel.credentialNamePattern, BackupDiffModel.writtenLineEnd,
                BackupDiffModel.behindTags, BackupDiffModel.keyBegin, BackupDiffModel.keyEnd,
            ]
        let shared = DiagnosticRedactor.credentialNames + [
            DiagnosticRedactor.keyLine, DiagnosticRedactor.NamedCredentials.quoted,
            DiagnosticRedactor.NamedCredentials.bare, LogRedactor.secondTokenPattern,
            AttentionItem.address,
        ]
        XCTAssertGreaterThan(comparison.count, 10)
        XCTAssertFalse((comparison + shared).contains { $0 == nil })
        let label = LaunchAgentWriter.labelPrefix + ".acme.daily"
        XCTAssertTrue(
            DiagnosticBundleService.hidingLegacyLabelProfiles(in: label)
                .hasSuffix("workspace-redacted.daily"))
    }

    /// Calls in the files that hide text which do not come through `RedactionScan`, by a part of
    /// their text.
    private let otherCalls: [(call: String, reason: String)] = [
        (#"(?:OLD)?PWD"#, "one value of 40 characters"),
        (#"\d{1,6}"#, "one value of 40 characters"),
        (#"(?:true|false|yes|no)["']?[\s"#, "a value's start; not found means hidden"),
        (#"(?:true|false|"\s*(?:true"#, "one value of 40 characters; not found means hidden"),
        (#"\[ (?![\s]*[{\["#, "the start of a text, in sets of one step"),
        (#"^&#(?:x0*"#, "8 characters"),
        (".firstMatch(in: text as String, options: .anchored, range: near)",
         "99 characters"),
        ("of: Self.errorCode", "counts a folder's letters and hides nothing"),
        (#"(?:\(leadingMarkers))\\] "#, "the marker a line starts with"),
        (#"^-?[0-9]+"#, "one setting of config.yaml"),
        (#"^[0-9]{4}-"#, "one setting of config.yaml"),
        (#"^[A-Za-z0-9_.-][A-Za-z0-9 _.-]{0,31}$"#, "32 characters"),
        (#""^" + $0.host + "$""#, "one host name"),
        (#"\p{Cc}"#, "one character each"),
        ("(pattern: pattern, options: options) else", "stops the app with a message"),
        (#"DiagnosticRedactor.leadingMarkers + ")\\]""#, "the marker a line starts with"),
    ]

    /// The files that hide text take no other expression past `RedactionScan`.
    func testTheRedactorsReadOnlyThroughTheScanThatNoticesALimit() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        // Each up to its closing parenthesis' line, so that the expression is part of the find.
        let calls = try NSRegularExpression(
            pattern: #"(?:stringByReplacingMatches|enumerateMatches|numberOfMatches"#
                + #"|rangeOfFirstMatch)"#
                + #"|(?<!RedactionScan)\??\.(?:matches|firstMatch)\((?=in:|of:)[^\n]*"#
                + #"|(?:range|replacingOccurrences)\(\s*of:"#
                + #"(?:(?!\b(?:range|replacingOccurrences)\()"#
                + #"[\s\S]){0,220}?\.regularExpression|try\? NSRegularExpression[^\n]*"#)
        var used: Set<Int> = []
        for file in [
            "Engine/BackupDiffModel", "Services/DiagnosticBundleService", "Services/LogRedactor",
            "Services/RunRecordLogins", "Models/AttentionItem",
        ] {
            let text = try String(
                contentsOf: sources.appendingPathComponent(file + ".swift"), encoding: .utf8)
            let found = calls.matches(in: text, range: NSRange(text.startIndex..., in: text))
            for call in found.compactMap({ Range($0.range, in: text) }).map({ String(text[$0]) }) {
                let known = otherCalls.indices.filter { call.contains(otherCalls[$0].call) }
                XCTAssertFalse(
                    known.isEmpty,
                    "\(file) calls \(call): use RedactionScan.matches or .replacing, which "
                        + "withhold what an expression did not read, and RedactionScan.compiled")
                used.formUnion(known)
            }
            XCTAssertTrue(text.contains("RedactionScan."), file)
        }
        for (index, call) in otherCalls.enumerated() where !used.contains(index) {
            XCTFail("no file has this call any more: \(call.call) (\(call.reason))")
        }
    }

    /// The same for the cut of macOS's sentences, which has a limit of its own.
    func testALineOfVeryManyErrorCodesIsWithheld() {
        let codes = String(repeating: " (NSCocoaErrorDomain 4)", count: 220_000)
        let text = "[macOS error] “Private Folder” is not there" + codes + "\nend"
        let out = DiagnosticRedactor().cutSystemSentences(text)
        XCTAssertFalse(out.contains("Private Folder"), String(out.prefix(200)))
        XCTAssertTrue(out.hasSuffix(RedactionScan.unreadMark), String(out.suffix(200)))
    }

    /// Every way out that ends in the last step of `DiagnosticRedactor.redactText`.
    private func lastStepExits() -> [(name: String, hide: (String) throws -> String)] {
        [
            ("bundle", bundled), ("shared copy and export", shared), ("AI input", excerpt),
            ("comparison that is no JSON", textCopy),
            ("webhook card", { error in
                failureFacts(
                    detail: .full, profile: "lab", mode: .jamfCLIOnly, errorDescription: error,
                    scopeIDs: { _ in [] }).first { $0.label == "Error" }?.value ?? ""
            }),
            ("Needs attention", { AttentionItem.cleaned($0, profile: "lab") }),
            ("fleet-reports.log", { text in
                consolidatedFailureLine(
                    group: ReportGroup(name: "lab", workspaces: []),
                    error: NSError(
                        domain: "t", code: 1, userInfo: [NSLocalizedDescriptionKey: text]))
            }),
            ("check", { CheckMasker().mask($0) }),
            ("check --json", { text in
                try CheckJSON.document(
                    profile: "lab",
                    report: DoctorReport(rows: [DoctorRow(
                        id: "a", severity: .warn, title: "t", detail: text, hint: nil)]),
                    masker: CheckMasker())
            }),
        ]
    }

    /// One long line without a blank, of names that each have a value: read once, not once per
    /// name.
    func testALongLineOfNamesIsReadInTimeByEveryExit() throws {
        let clock = ContinuousClock()
        for unit in ["a=1&", "k:v;", "AB:", "a=<(", "//a:b@", "${a-", "psk=x&"] {
            let text = String(repeating: unit, count: 40_000 / unit.count)
                + " db_password_prod=hunter2x9\nlast"
            for exit in lastStepExits() {
                var out = ""
                let took = try clock.measure { out = try exit.hide(text) }
                XCTAssertLessThan(took, .seconds(3), "\(unit) \(exit.name)")
                XCTAssertFalse(out.contains("hunter2"), "\(unit) \(exit.name)")
                // A Needs attention message is cut to its first characters.
                if exit.name == "Needs attention" {
                    XCTAssertFalse(out.isEmpty, unit)
                } else {
                    XCTAssertTrue(out.contains("last"), "\(unit) \(exit.name): \(out.suffix(80))")
                }
            }
        }
    }

    /// Big texts are read in bounded time and to their end.
    func testBigTextsAreReadToTheirEndInTime() throws {
        let last = "\ndb_password_prod=hunter2x9\nstep two"
        let pairs = String(repeating: "db_password_prod=abcdefgh1 ", count: 37_000) + last
        let keys = String(repeating: "\(begin) \(body) ", count: 20_000) + last
        let clock = ContinuousClock()
        for (name, text) in [("pairs", pairs), ("keys on one line", keys)] {
            var outs: [String] = []
            let took = try clock.measure { outs = try copies(text) + [try bundled(text)] }
            XCTAssertLessThan(took, .seconds(120), name)
            for out in outs {
                XCTAssertFalse(out.contains("hunter2"), name)
                XCTAssertTrue(out.contains("step two"), "\(name): \(out.suffix(80))")
            }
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
        /// The same for a text that is copied as it came.
        let textCopy: [String]?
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
        XCTAssertEqual(texts.compactMap(\.textCopy).joined().count, 40)
        XCTAssertGreaterThan(texts.flatMap(\.logs).count, 100)
        for (index, item) in texts.enumerated() {
            for out in try copies(item.text) + [textCopy(item.text)] {
                XCTAssertEqual(item.comparison.filter(out.contains), [], "text \(index)")
            }
            let copied = textCopy(item.text)
            XCTAssertEqual((item.textCopy ?? []).filter(copied.contains), [], "text \(index)")
            for out in [shared(item.text), try bundled(item.text)] {
                XCTAssertEqual(item.logs.filter(out.contains), [], "text \(index)")
            }
        }
    }
}
