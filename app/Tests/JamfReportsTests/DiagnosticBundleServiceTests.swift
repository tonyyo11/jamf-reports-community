import Foundation
import XCTest
@testable import JamfReports

/// Parity tests for the native diagnostic-bundle port. These mirror the
/// Python `tests/test_diagnostic_bundle.py` assertions — credentials are always
/// redacted, PII is placeholdered by default, keep-flags scope correctly, and
/// the bundle structure/manifest are sound. The placeholder *digests* are not
/// asserted to equal Python's (the salt is per-instance random by design); the
/// *algorithm and behavior* are.
final class DiagnosticBundleServiceTests: XCTestCase {

    // A redactor with all PII off, to prove secrets are independent of PII flags.
    private func secretsOnlyRedactor() -> DiagnosticRedactor {
        DiagnosticRedactor(
            redactHostnames: false, redactSerials: false, redactEmails: false,
            redactDeviceNames: false, redactUsernames: false)
    }

    // MARK: - Secrets (always-on)

    /// A device named like a log marker leaves the marker a line starts with.
    func testAHarvestedNameSpelledLikeAMarkerLeavesTheMarker() throws {
        let data = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: data) }
        try Data(#"[{"computerName": "partial"}]"#.utf8)
            .write(to: data.appendingPathComponent("computers.json"))
        let redactor = DiagnosticRedactor()
        redactor.seedFromWorkspace(data)

        // The second line: a marker is only one at the start of a line, not of the text.
        let out = redactor.redactText("started\n[partial] partial did not report")

        XCTAssertTrue(out.hasPrefix("started\n[partial] "), out)
        XCTAssertFalse(out.components(separatedBy: "[partial] ").last?.contains("partial") ?? true,
                       out)

        // The classifier reads a marker in any case.
        try Data(#"[{"computerName": "WARN"}]"#.utf8)
            .write(to: data.appendingPathComponent("computers.json"))
        let upper = DiagnosticRedactor()
        upper.seedFromWorkspace(data)
        let kept = upper.redactText("[WARN] WARN did not report")
        XCTAssertTrue(kept.hasPrefix("[WARN] "), kept)
        XCTAssertFalse(kept.dropFirst("[WARN] ".count).contains("WARN"), kept)
    }

    /// A seeded name followed by punctuation takes the rest of its path component, and leaves a
    /// bracket that closes the sentence's.
    func testASyncFolderSuffixLeavesTheClosingBracketAndTheSentence() {
        let redactor = DiagnosticRedactor()
        redactor.seedWorkspaceNames(["Acme"])

        let out = redactor.redactText("disk (in ~/OneDrive - Acme, Inc) is offline")

        XCTAssertTrue(out.hasSuffix(") is offline"), out)
        XCTAssertFalse(out.contains("Inc"), out)
        let europe = redactor.redactText("see /Users/x/OneDrive - Acme (Europe)/file")
        XCTAssertFalse(europe.contains("Europe"), europe)
        XCTAssertTrue(europe.hasPrefix("see /Users/") && europe.hasSuffix("/file"), europe)
        let plural = redactor.redactText("see /Users/x/OneDrive - Acme & Sons’ Trust/file")
        XCTAssertFalse(plural.contains("Trust"), plural)
        XCTAssertTrue(plural.hasPrefix("see /Users/") && plural.hasSuffix("/file"), plural)
    }

    /// An organisation the app does not know still leaves whole: an apostrophe in the name, a
    /// percent-encoded URL, and a quoted name with no leading slash.
    func testAnUnseededSyncFolderNameLeavesWhole() {
        let redactor = DiagnosticRedactor()
        for (line, leftover) in [
            ("/Users/x/OneDrive - St Mary's Hospital/a", "Hospital"),
            ("file:///Users/x/OneDrive%20-%20Contoso%20Ltd/a", "Contoso"),
            ("the folder \"OneDrive - Contoso Ltd\" is gone", "Contoso"),
            ("the folder 'OneDrive - Contoso' is gone", "Contoso"),
            ("/Users/x/OneDrive - Contoso (UK) Pharma/a", "Pharma"),
            ("/Users/x/OneDrive - Acme Widgets (Europe) Holdings/a", "Holdings"),
            ("/Users/x/OneDrive - Students’ Union/a", "Union"),
            ("/Users/x/OneDrive - {Acme} Group/a", "Group"),
            ("/Users/x/OneDrive - ACME) Labs Group/a", "Labs"),
        ] {
            let out = redactor.redactText(line)

            XCTAssertFalse(out.contains(leftover), out)
            XCTAssertTrue(out.hasSuffix("is gone") || out.hasSuffix("/a"), out)
        }
    }

    /// A closing bracket with letters straight after it is the folder name's; one followed by a
    /// space and a lower-case word closes the sentence's.
    func testAnUnseededBracketIsReadByWhatFollowsIt() {
        let redactor = DiagnosticRedactor()
        for line in [
            "/Users/x/OneDrive - Acme)Finance/a", "see ~/OneDrive - Acme)Finance",
            "the folder \"OneDrive - Acme]Finance\" is gone",
            "/Users/x/OneDrive - Acme)4Finance/a", "/Users/x/OneDrive - Acme)_Finance/a",
            "/Users/x/OneDrive - Acme)&Finance/a",
        ] {
            let out = redactor.redactText(line)

            XCTAssertFalse(out.contains("Finance"), out)
        }
        let sentence = redactor.redactText("disk (in ~/OneDrive - Acme) is offline")
        XCTAssertFalse(sentence.contains("Acme"), sentence)
        XCTAssertTrue(sentence.hasSuffix(") is offline"), sentence)
    }

    func testCredentialsRedactedEvenWithAllPIIOff() {
        let r = secretsOnlyRedactor()
        let text = r.redactText(#"client_secret: "mustnotleak1234567""#)
        XCTAssertFalse(text.contains("mustnotleak1234567"))
        XCTAssertTrue(text.contains("REDACTED_CLIENT_SECRET"))
        // JSON-shaped secret: caught by the key-based JSON redactor.
        guard let json = r.redactJSON(["client_secret": "mustnotleak1234567"]) as? [String: Any]
        else { return XCTFail("not a dict") }
        XCTAssertEqual(json["client_secret"] as? String, "REDACTED_CLIENT_SECRET")
    }

    func testEachSecretPatternHitsItsToken() {
        let r = secretsOnlyRedactor()
        let cases: [(String, String)] = [
            (#"client_secret = "abcdefgh12345""#, "REDACTED_CLIENT_SECRET"),
            (#"client_id: "ABCDEF0123456789ABCD""#, "REDACTED_CLIENT_ID"),
            ("Authorization: Bearer abcdefghij0123456789XY", "REDACTED_BEARER"),
            ("token eyJhbGciOiJIUzI1.eyJzdWIiOiIxMjM0.SflKxwRJSMeKKF2QT4", "REDACTED_JWT"),
            (#"{"access_token": "longvalue"}"#, "REDACTED_ACCESS_TOKEN"),
            (#"{"refresh_token": "longvalue"}"#, "REDACTED_REFRESH_TOKEN"),
            (#"password: "hunter2x""#, "REDACTED_PASSWORD"),
            (#"api_key: "abcdefgh1234""#, "REDACTED_API_KEY"),
            ("Authorization: Basic dXNlcjpwYXNzd29yZA==", "REDACTED_BASIC_CREDENTIAL"),
            (#"webhook_url: "https://example.webhook.office.com/abc""#, "REDACTED_WEBHOOK_URL"),
        ]
        for (input, expected) in cases {
            XCTAssertTrue(r.redactText(input).contains(expected), "expected \(expected) for \(input)")
        }
    }

    /// The patterns once needed the key name followed straight by the colon, so a log line
    /// holding JSON text (a quoted key) passed through untouched.
    func testQuotedJSONKeysAreRedactedInFreeText() {
        let r = secretsOnlyRedactor()
        let cases: [(String, String, String)] = [
            (#"{"client_secret": "abcdefgh1234"}"#, "abcdefgh1234", "REDACTED_CLIENT_SECRET"),
            (#"{"client_secret":"abcdefgh1234"}"#, "abcdefgh1234", "REDACTED_CLIENT_SECRET"),
            (#"{"client_id": "ABCDEF0123456789ABCD"}"#, "ABCDEF0123456789ABCD",
             "REDACTED_CLIENT_ID"),
            (#"{"password": "hunter2x"}"#, "hunter2x", "REDACTED_PASSWORD"),
            (#"{"api_key": "abcdefgh1234"}"#, "abcdefgh1234", "REDACTED_API_KEY"),
            (#"{"apikey":"abcdefgh1234"}"#, "abcdefgh1234", "REDACTED_API_KEY"),
            (#"{"token": "abcdefgh1234"}"#, "abcdefgh1234", "REDACTED_TOKEN"),
            (#"{"session_token": "abcdefgh1234"}"#, "abcdefgh1234", "REDACTED_TOKEN"),
            (#"{"private_key": "abcdefgh1234"}"#, "abcdefgh1234", "REDACTED_TOKEN"),
            (#"{'client_secret': 'abcdefgh1234'}"#, "abcdefgh1234", "REDACTED_CLIENT_SECRET"),
        ]
        for (input, secret, marker) in cases {
            let out = r.redactText(input)
            XCTAssertFalse(out.contains(secret), "leaked in \(input): \(out)")
            XCTAssertTrue(out.contains(marker), "expected \(marker) for \(input): \(out)")
        }
    }

    func testUnquotedKeyFormsAreStillRedacted() {
        let r = secretsOnlyRedactor()
        let cases: [(String, String)] = [
            ("client_secret: abcdefgh1234", "REDACTED_CLIENT_SECRET"),
            ("client_id=ABCDEF0123456789ABCD", "REDACTED_CLIENT_ID"),
            ("password = hunter2x", "REDACTED_PASSWORD"),
            ("api_key: abcdefgh1234", "REDACTED_API_KEY"),
            ("token: abcdefgh1234", "REDACTED_TOKEN"),
            ("private_key: abcdefgh1234", "REDACTED_TOKEN"),
        ]
        for (input, marker) in cases {
            XCTAssertTrue(r.redactText(input).contains(marker), "expected \(marker): \(input)")
        }
    }

    func testNoOverRedaction() {
        let r = DiagnosticRedactor()
        let prose = r.redactText("User must enter a password to continue.")
        XCTAssertFalse(prose.contains("REDACTED"), "prose 'password' should not match the pattern")
        let number = r.redactText(#"{"expires_in": 3600, "totalDevices": 42}"#)
        XCTAssertTrue(number.contains("3600"))
        XCTAssertTrue(number.contains("42"))
    }

    // MARK: - PII placeholders

    func testPlaceholderPrefixesByCategory() {
        let r = DiagnosticRedactor()
        XCTAssertTrue(r.redactText("serial C02CDFGHJK here").contains("serial-"))
        XCTAssertTrue(r.redactText("mail john.doe@example.com").contains("email-"))
        XCTAssertTrue(r.redactText("visit https://acme.jamfcloud.com/x").contains("host-"))
        XCTAssertTrue(r.redactText("path /Users/jdoe/Library").contains("user-"))
    }

    func testHostnameRedactionPreservesScheme() {
        let r = DiagnosticRedactor()
        let out = r.redactText("server at https://acme.jamfcloud.com/api")
        XCTAssertTrue(out.contains("https://"))
        XCTAssertTrue(out.contains("host-"))
        XCTAssertFalse(out.contains("acme.jamfcloud.com"))
    }

    func testHomePathRedactionPreservesRemainder() {
        let r = DiagnosticRedactor()
        let out = r.redactText("/Users/jdoe/Library/Logs")
        XCTAssertTrue(out.hasPrefix("/Users/user-"))
        XCTAssertTrue(out.hasSuffix("/Library/Logs"))
    }

    func testSameValueStablePlaceholderWithinInstance() {
        let r = DiagnosticRedactor()
        let out = r.redactText("a john.doe@example.com b john.doe@example.com")
        let tokens = out.split(separator: " ").filter { $0.hasPrefix("email-") }
        XCTAssertEqual(tokens.count, 2)
        XCTAssertEqual(tokens[0], tokens[1])
    }

    func testDifferentInstancesDifferentPlaceholders() {
        // Per-instance random salt → digests must differ (matches Python).
        // Collision probability is ~1/2^32 per run — not a real flake concern.
        let a = DiagnosticRedactor().redactText("C02CDFGHJK")
        let b = DiagnosticRedactor().redactText("C02CDFGHJK")
        XCTAssertNotEqual(a, b)
    }

    // MARK: - Keep-flags

    func testKeepFlagsDisableCategoriesButNotSecrets() {
        let r = secretsOnlyRedactor()
        XCTAssertFalse(r.redactText("serial C02CDFGHJK").contains("serial-"))
        XCTAssertFalse(r.redactText("john.doe@example.com").contains("email-"))
        XCTAssertTrue(r.redactText(#"client_secret: "abcdefgh1234""#).contains("REDACTED_CLIENT_SECRET"))
    }

    func testKeepDeviceNamesIndependentOfUsernames() {
        let r = DiagnosticRedactor(redactDeviceNames: false, redactUsernames: true)
        let json: [String: Any] = ["computerName": "Mac-01", "username": "jdoe"]
        guard let out = r.redactJSON(json) as? [String: Any] else { return XCTFail("not a dict") }
        XCTAssertEqual(out["computerName"] as? String, "Mac-01")
        XCTAssertTrue((out["username"] as? String ?? "").hasPrefix("user-"))
    }

    /// 2.8.0 collects the user-and-location and disk-encryption sections; the
    /// phone key and the FileVault account list (an array) must placeholder too.
    func testWiderInventorySectionsRedactPhoneAndFileVaultUserList() {
        let r = DiagnosticRedactor()
        let json: [String: Any] = [
            "userAndLocation": ["phone": "555-0100", "realname": "Jane Doe"],
            "diskEncryption": [
                "fileVault2EnabledUserNames": ["jdoe", "admin"], "fileVault2Enabled": true,
            ],
        ]
        guard let out = r.redactJSON(json) as? [String: Any],
              let ual = out["userAndLocation"] as? [String: Any],
              let disk = out["diskEncryption"] as? [String: Any]
        else { return XCTFail("not a dict") }
        XCTAssertTrue((ual["phone"] as? String ?? "").hasPrefix("phone-"))
        XCTAssertTrue((ual["realname"] as? String ?? "").hasPrefix("user-"))
        let names = disk["fileVault2EnabledUserNames"] as? [String] ?? []
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix("user-") }, "got \(names)")
        XCTAssertEqual(disk["fileVault2Enabled"] as? Bool, true, "non-PII key must survive")
    }

    func testOperatorUserHostRedactedInSummaryJSON() {
        // operatorUserHost ("user@machine") is not caught by the email regex (no TLD)
        // or any other pattern; it must be covered by piiJSONKeys["operatoruserhost"].
        let r = DiagnosticRedactor()
        let json: [String: Any] = ["operatorUserHost": "jdoe@macbook-pro", "totalDevices": 3]
        guard let out = r.redactJSON(json) as? [String: Any] else { return XCTFail("not a dict") }
        XCTAssertTrue(
            (out["operatorUserHost"] as? String ?? "").hasPrefix("user-"),
            "operatorUserHost must be placeholdered; got: \(out["operatorUserHost"] ?? "nil")"
        )
        XCTAssertEqual(out["totalDevices"] as? Int, 3, "non-PII key must survive")
    }

    func testCollectedByHostRedactedInSummaryJSON() {
        // A shared-workspace summary.json records which Mac produced it under
        // "collectedByHost"; that hostname is PII and must placeholder like
        // every other host field, not leak through the generic "host" key.
        let r = DiagnosticRedactor()
        let json: [String: Any] = ["collectedByHost": "Some-Mac.local", "totalDevices": 3]
        guard let out = r.redactJSON(json) as? [String: Any] else { return XCTFail("not a dict") }
        XCTAssertTrue(
            (out["collectedByHost"] as? String ?? "").hasPrefix("host-"),
            "collectedByHost must be placeholdered; got: \(out["collectedByHost"] ?? "nil")"
        )
        XCTAssertEqual(out["totalDevices"] as? Int, 3, "non-PII key must survive")
    }

    func testUdidIpOrgAlwaysRedactedRegardlessOfKeepFlags() {
        let r = secretsOnlyRedactor() // every category keep-flag is off
        let json: [String: Any] = [
            "udid": "ABCDEF-12345", "ipAddress": "10.0.0.5", "department": "Engineering",
        ]
        guard let out = r.redactJSON(json) as? [String: Any] else { return XCTFail("not a dict") }
        XCTAssertTrue((out["udid"] as? String ?? "").hasPrefix("udid-"))
        XCTAssertTrue((out["ipAddress"] as? String ?? "").hasPrefix("ip-"))
        XCTAssertTrue((out["department"] as? String ?? "").hasPrefix("org-"))
    }

    // MARK: - JSON redaction

    func testJSONSensitiveKeyBecomesUppercasedToken() {
        let r = DiagnosticRedactor()
        let json: [String: Any] = ["access_token": "secret", "totalDevices": 42]
        guard let out = r.redactJSON(json) as? [String: Any] else { return XCTFail("not a dict") }
        XCTAssertEqual(out["access_token"] as? String, "REDACTED_ACCESS_TOKEN")
        XCTAssertEqual(out["totalDevices"] as? Int, 42)
    }

    func testJSONPIIKeyBecomesPlaceholder() {
        let r = DiagnosticRedactor()
        let json: [String: Any] = ["serialNumber": "C02CDFGHJK"]
        guard let out = r.redactJSON(json) as? [String: Any] else { return XCTFail("not a dict") }
        XCTAssertTrue((out["serialNumber"] as? String ?? "").hasPrefix("serial-"))
    }

    // MARK: - Seeding

    func testSeedingRedactsDeviceNamesInFreeText() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"{"computerName": "Johns-MacBook-Pro"}"#
            .write(to: dir.appendingPathComponent("a.json"), atomically: true, encoding: .utf8)

        let unseeded = DiagnosticRedactor()
        XCTAssertTrue(unseeded.redactText("log: Johns-MacBook-Pro crashed").contains("Johns-MacBook-Pro"))

        let seeded = DiagnosticRedactor()
        let count = seeded.seedFromWorkspace(dir)
        XCTAssertEqual(count, 1)
        let out = seeded.redactText("log: Johns-MacBook-Pro crashed")
        XCTAssertFalse(out.contains("Johns-MacBook-Pro"))
        XCTAssertTrue(out.contains("device-"))
    }

    /// The ADE list's `serialNumber` values and the prestage scope map's keys both seed the
    /// serials a bundle masks in logs.
    func testSafetyNetSerialsAreMaskedInLogs() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ade = dir.appendingPathComponent(ReportEngine.adeDevicesKind, isDirectory: true)
        let scope = dir.appendingPathComponent(ReportEngine.prestageScopeKind, isDirectory: true)
        for folder in [ade, scope] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try #"{"instances":1,"rows":[{"serialNumber":"C02ADEONLY01","model":"Mac mini"}]}"#
            .write(to: ade.appendingPathComponent("a.json"), atomically: true, encoding: .utf8)
        try #"{"serialsByPrestageId":{"C02SCOPEONLY1":"1"}}"#
            .write(to: scope.appendingPathComponent("s.json"), atomically: true, encoding: .utf8)
        let r = DiagnosticRedactor()
        _ = r.seedFromWorkspace(dir)
        let out = r.redactText("walked C02ADEONLY01 and C02SCOPEONLY1")
        XCTAssertFalse(out.contains("C02ADEONLY01"), out)
        XCTAssertFalse(out.contains("C02SCOPEONLY1"), "scope-map keys seed serials: \(out)")
        XCTAssertEqual(out.components(separatedBy: "serial-").count - 1, 2, out)
    }

    /// A staged JSON document's identifier-keyed map loses its keys to placeholders, and its
    /// values are redacted as any value is.
    func testAnIdentifierKeyedMapHasItsKeysRedactedInJSON() throws {
        let r = DiagnosticRedactor()
        let input: [String: Any] = ["serialsByPrestageId": ["C02KEYED00001": "1", "": "2"]]
        let out = try XCTUnwrap(r.redactJSON(input) as? [String: Any])
        let map = try XCTUnwrap(out["serialsByPrestageId"] as? [String: Any])
        XCTAssertNil(map["C02KEYED00001"])
        XCTAssertEqual(map.count, 2)
        XCTAssertTrue(map.keys.contains { $0.hasPrefix("serial-") }, "\(map)")
        XCTAssertEqual(map[""] as? String, "2", "an empty key stays")
        let off = DiagnosticRedactor(redactSerials: false)
        let kept = try XCTUnwrap(off.redactJSON(input) as? [String: Any])
        XCTAssertNotNil((kept["serialsByPrestageId"] as? [String: Any])?["C02KEYED00001"],
                        "serial redaction off keeps the keys")
    }

    /// Every snapshot map keyed by an identifier is named in the redactor's table. The reducers
    /// write `serialsByPrestageId` alone today; a new one joins this list and the table.
    func testEveryIdentifierKeyedSnapshotMapIsInTheTable() {
        XCTAssertEqual(Set(DiagnosticRedactor.identifierKeyedJSONKeys.keys),
                       ["serialsbyprestageid"])
        XCTAssertEqual(DiagnosticRedactor.identifierKeyedJSONKeys["serialsbyprestageid"], "serial")
    }

    func testLastReportedIPKeysBecomeIPPlaceholders() {
        let r = DiagnosticRedactor()
        let input: [String: Any] = [
            "lastIpAddress": "10.20.30.40",
            "lastReportedIp": "10.20.30.41",
            "lastReportedIpv4": "10.20.30.42",
        ]
        guard let out = r.redactJSON(input) as? [String: Any] else { return XCTFail("not a dict") }
        for (key, raw) in input {
            let value = out[key] as? String
            XCTAssertNotEqual(value, raw as? String, "\(key) not redacted")
            XCTAssertTrue(value?.hasPrefix("ip-") == true, "\(key): \(value ?? "nil")")
        }
    }

    /// `general.name` is a computer's name; a bare `name` key is not seeded because policies and
    /// profiles carry one too.
    func testSeedingTakesGeneralNameButNotOtherNames() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"""
        [{"general": {"name": "Johns-MacBook-Pro"}},
         {"name": "Install Firefox policy"}]
        """#.write(to: dir.appendingPathComponent("computers.json"),
                   atomically: true, encoding: .utf8)
        let r = DiagnosticRedactor()
        XCTAssertEqual(r.seedFromWorkspace(dir), 1)
        let out = r.redactText("Johns-MacBook-Pro ran Install Firefox policy")
        XCTAssertFalse(out.contains("Johns-MacBook-Pro"))
        XCTAssertTrue(out.contains("Install Firefox policy"))
    }

    /// A seeded "Main" once turned "Maintenance" into "org-xxxxtenance". Matching stays
    /// case-sensitive, as before.
    func testSeededLiteralsMatchWholeWordsOnly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"{"building": "Main", "computerName": "Mac-0042"}"#
            .write(to: dir.appendingPathComponent("a.json"), atomically: true, encoding: .utf8)
        let r = DiagnosticRedactor()
        XCTAssertEqual(r.seedFromWorkspace(dir), 2)

        let out = r.redactText("Maintenance window; Main building; main; Mac-0042x; (Mac-0042)")
        XCTAssertTrue(out.contains("Maintenance window"), "got: \(out)")
        XCTAssertFalse(out.contains("Main building"), "got: \(out)")
        XCTAssertTrue(out.contains("org-"), "got: \(out)")
        XCTAssertTrue(out.contains("; main;"), "case-sensitive match kept: \(out)")
        XCTAssertTrue(out.contains("Mac-0042x"), "got: \(out)")
        XCTAssertFalse(out.contains("(Mac-0042)"), "got: \(out)")
    }

    func testIPv4AddressesInFreeTextArePlaceholdered() {
        let r = DiagnosticRedactor()
        let out = r.redactText(
            "client 10.20.30.40 and https://192.168.1.5:8443/api; jamf-cli v1.2.3.4; "
            + "version 1.33.0; 999.1.1.1; 10.20.30.400; 1.2.3.4.5")
        XCTAssertFalse(out.contains("10.20.30.40 "), "got: \(out)")
        XCTAssertFalse(out.contains("192.168.1.5"), "got: \(out)")
        XCTAssertTrue(out.contains("https://ip-"), "got: \(out)")
        for kept in ["v1.2.3.4", "version 1.33.0", "999.1.1.1", "10.20.30.400", "1.2.3.4.5"] {
            XCTAssertTrue(out.contains(kept), "\(kept) changed: \(out)")
        }
    }

    func testSeedingHonorsMinLengthFloor() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try #"{"computerName": "Mac", "deviceName": "BigMacBookPro"}"#
            .write(to: dir.appendingPathComponent("a.json"), atomically: true, encoding: .utf8)

        let r = DiagnosticRedactor()
        XCTAssertEqual(r.seedFromWorkspace(dir), 2)
        let out = r.redactText("Mac and BigMacBookPro")
        XCTAssertFalse(out.contains("BigMacBookPro"), "len>=4 name should be seeded")
        XCTAssertTrue(out.contains("Mac "), "len<4 name should survive the floor")
    }

    /// A category used to keep only its 5000 longest literals, so on a large fleet the
    /// shortest names were never redacted. Past that size they spill into another regex.
    func testSeedingRedactsEveryLiteralPastTheChunkSize() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        var devices = (0...5_000).map { ["computerName": "Fleet-Mac-\($0)"] }
        devices.append(["computerName": "Kiwi"])
        try JSONSerialization.data(withJSONObject: devices)
            .write(to: dir.appendingPathComponent("a.json"))

        let r = DiagnosticRedactor()
        XCTAssertEqual(r.seedFromWorkspace(dir), 5_002)
        let out = r.redactText("log: Kiwi and Fleet-Mac-4999 crashed")
        XCTAssertFalse(out.contains("Kiwi"), "the shortest literal must be redacted too")
        XCTAssertFalse(out.contains("Fleet-Mac-4999"))
    }

    // MARK: - Scope IDs

    // The message shape is the tester's log line used in ConnectionCheckTests and
    // FailureCauseTests; the ID is a made-up value in the same position.
    private static let environmentID = "7c1e5a90-3b2d-4f68-9a14-d2e8b6f05c37"
    private static let notFoundLine =
        "[warn] benchmarks: API request failed with status 404 Not Found, traceId 0000000000000000 "
        + "(method=GET, url=https://us.api.jamfcloud.com/compliance-benchmarks/v1/benchmarks): "
        + "[ENVIRONMENT_NOT_FOUND] Environment '\(environmentID)' not found."

    func testSeededScopeIDIsPlaceholderedInErrorText() {
        let r = DiagnosticRedactor()
        r.seedScopeIDs([Self.environmentID])
        let out = r.redactText(Self.notFoundLine)
        XCTAssertFalse(out.contains(Self.environmentID))
        XCTAssertTrue(out.contains("Environment 'org-"), "got: \(out)")
        XCTAssertTrue(out.contains("' not found."), "the rest of the message stays readable")
    }

    func testSeededScopeIDMatchesAnyCaseWithOnePlaceholder() {
        let r = DiagnosticRedactor()
        r.seedScopeIDs([Self.environmentID])
        let lower = r.redactText("Environment '\(Self.environmentID)' not found.")
        let upper = r.redactText("Environment '\(Self.environmentID.uppercased())' not found.")
        XCTAssertFalse(upper.contains(Self.environmentID.uppercased()))
        XCTAssertEqual(lower, upper, "one ID is one placeholder, whatever its case")
    }

    /// Other UUIDs are identifiers the bundle's readers match up (a host's file under
    /// automation/hosts/ is named by its hardware UUID), so only the seeded IDs are removed.
    func testUnseededUUIDsAreLeftAlone() {
        let r = DiagnosticRedactor()
        r.seedScopeIDs([Self.environmentID])
        let hostID = "9B1D4E52-6A07-4C83-A1F9-0E3D7B58C246"
        let out = r.redactText("automation/hosts/\(hostID).json")
        XCTAssertTrue(out.contains(hostID), "got: \(out)")
        let unseeded = DiagnosticRedactor().redactText(Self.notFoundLine)
        XCTAssertTrue(unseeded.contains(Self.environmentID), "nothing is removed unless seeded")
    }

    /// The serial pattern matches a UUID's last segment when it is digits only, so the seeded ID
    /// has to be replaced before that pass runs.
    func testScopeIDWithADigitOnlyLastSegmentIsReplacedWhole() {
        let id = "5d3b9e70-2c14-4a86-b0f7-310584269731"
        let r = DiagnosticRedactor()
        r.seedScopeIDs([id])
        let out = r.redactText("Environment '\(id)' not found.")
        XCTAssertTrue(out.hasPrefix("Environment 'org-"), "got: \(out)")
        XCTAssertFalse(out.contains("serial-"), "got: \(out)")
        XCTAssertFalse(out.contains("5d3b9e70"), "got: \(out)")
    }

    func testScopeIDSeedIgnoresBlankAndTooShortValues() {
        let r = DiagnosticRedactor()
        r.seedScopeIDs(["", "   ", "ab"])
        XCTAssertEqual(r.redactText("ab and more"), "ab and more")
    }

    // The layout is the one ProfileSlugCaseTests reads. `config list` reports `tenant-id` and
    // `environment-id` as JSON keys; the same names in the YAML config file are inferred from
    // those, not seen in a Platform profile's file.
    private static let jamfCLIConfig = """
        default-profile: Acme
        profiles:
            Acme:
                url: https://acme.example.invalid
                auth-method: platform
                environment-id: "\(environmentID)"
            Other Tenant:
                url: https://other.example.invalid
                auth-method: platform
                tenant-id: 2f6a8c13-5d94-4be0-8c71-a9035e1d47b2  # legacy scope
            Plain:
                url: https://plain.example.invalid
                auth-method: oauth2
        """

    func testScopeIDsAreReadFromTheNamedProfilesBlockOnly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = dir.appendingPathComponent("config.yaml")
        try Self.jamfCLIConfig.write(to: config, atomically: true, encoding: .utf8)

        XCTAssertEqual(
            DiagnosticBundleService.scopeIDs(profile: "Acme", configURL: config),
            [Self.environmentID])
        XCTAssertEqual(
            DiagnosticBundleService.scopeIDs(profile: "Other Tenant", configURL: config),
            ["2f6a8c13-5d94-4be0-8c71-a9035e1d47b2"])
        XCTAssertEqual(DiagnosticBundleService.scopeIDs(profile: "Plain", configURL: config), [])
        XCTAssertEqual(DiagnosticBundleService.scopeIDs(profile: "Absent", configURL: config), [])
    }

    func testScopeIDsIncludeTheWorkspacesConnectedLogins() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = dir.appendingPathComponent("config.yaml")
        try Self.jamfCLIConfig.write(to: config, atomically: true, encoding: .utf8)
        let ids = DiagnosticBundleService.scopeIDs(
            profile: "Plain", configURL: config,
            connections: ConnectionStore(url: dir.appendingPathComponent("connections.json")),
            connectedProfiles: ["Acme"])
        XCTAssertEqual(ids, [Self.environmentID])
        let shared = LogRedactor.redactedForSharing(
            "[error] Environment '\(Self.environmentID)' not found", profile: "Plain",
            scopeIDs: { _ in ids }, serverHosts: { _ in [] }, localWorkspaces: { [] })
        XCTAssertFalse(shared.contains(Self.environmentID), shared)
    }

    func testScopeIDsAreEmptyWhenJamfCLIHasNoConfigFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(
            DiagnosticBundleService.scopeIDs(
                profile: "Acme", configURL: dir.appendingPathComponent("missing.yaml")),
            [])
    }

    func testBuildBundleRemovesSeededScopeIDsFromLogs() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try Self.notFoundLine.write(
            to: workspace.sources.logsDir.appendingPathComponent("collect.log"),
            atomically: true, encoding: .utf8)
        var sources = workspace.sources
        sources.scopeIDs = [Self.environmentID]
        let outputDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let zip = try DiagnosticBundleService.buildBundle(
            sources: sources, outputDir: outputDir,
            profileSlug: "scope", options: .init(), now: Date())
        let extracted = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: extracted) }
        try unzip(zip, into: extracted)

        let log = try String(
            contentsOf: extracted.appendingPathComponent("logs/collect.log"), encoding: .utf8)
        XCTAssertFalse(log.contains(Self.environmentID))
        XCTAssertTrue(log.contains("Environment 'org-"), "got: \(log)")
    }

    /// A workspace linked to another's folder bundles that folder's logs, which name either.
    func testABundleOfALinkedWorkspaceHidesTheOtherWorkspacesName() throws {
        let fm = FileManager.default
        let root = try makeTempDir()
        defer { try? fm.removeItem(at: root) }
        let real = root.appendingPathComponent("Quasarshield", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent("Zenithapi"), withDestinationURL: real)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let workspace = try makeWorkspace()
        defer { try? fm.removeItem(at: workspace.root) }
        try "[info] collecting for Quasarshield\n".write(
            to: workspace.sources.logsDir.appendingPathComponent("collect.log"),
            atomically: true, encoding: .utf8)
        var sources = workspace.sources
        sources.cliProfile = "Zenithapi"
        let outputDir = try makeTempDir()
        defer { try? fm.removeItem(at: outputDir) }

        let zip = try DiagnosticBundleService.buildBundle(
            sources: sources, outputDir: outputDir,
            profileSlug: "linked", options: .init(), now: Date())
        let extracted = try makeTempDir()
        defer { try? fm.removeItem(at: extracted) }
        try unzip(zip, into: extracted)

        let log = try String(
            contentsOf: extracted.appendingPathComponent("logs/collect.log"), encoding: .utf8)
        XCTAssertFalse(log.contains("Quasarshield"), log)
        XCTAssertTrue(log.contains("[info] collecting"), log)
    }

    /// The profile name is often the organisation's: no file name or content keeps it.
    func testBuildBundleReplacesTheWorkspaceNameEverywhere() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let label = "com.example.reports.Acme-School.cli-collect.20261019-120000.log"
        try ("[info] routing Acme-School → Jamf School collect\n"
            + "keychain:jamf-cli/Acme-School/api-key\n")
            .write(to: workspace.sources.logsDir.appendingPathComponent(label),
                   atomically: true, encoding: .utf8)
        var sources = workspace.sources
        sources.cliProfile = "Acme-School"
        let folderName = sources.workspaceName
        let outputDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let zip = try DiagnosticBundleService.buildBundle(
            sources: sources, outputDir: outputDir,
            profileSlug: "acme-school", options: .init(), now: Date())
        XCTAssertFalse(zip.lastPathComponent.lowercased().contains("acme"), zip.lastPathComponent)
        let extracted = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: extracted) }
        try unzip(zip, into: extracted)

        let files = FileManager.default.enumerator(at: extracted, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        let logs = files.filter { $0.path.contains("/logs/") && $0.path.contains("cli-collect") }
        XCTAssertEqual(logs.count, 1, "the label's profile part is replaced, not the rest")
        for file in files where !file.hasDirectoryPath {
            XCTAssertFalse(file.lastPathComponent.lowercased().contains("acme"), file.path)
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            XCTAssertFalse(text.lowercased().contains("acme-school"), file.lastPathComponent)
            XCTAssertFalse(text.contains(folderName), file.lastPathComponent)
        }
        let log = try String(contentsOf: try XCTUnwrap(logs.first), encoding: .utf8)
        XCTAssertTrue(log.contains("routing workspace-"), log)
    }

    /// Saves a Source timing result for `profile` naming `logins`, one command each, and
    /// removes it at teardown.
    private func saveTimingResult(logins: [String], profile: String) throws -> URL {
        let command = SourceTiming.Command(
            kind: "computers", product: "pro", command: "pro computers list",
            outcome: .finished, exitCode: 0, wallSeconds: 2, callsSeen: 0, droppedLines: 0,
            throttleWaitSeconds: nil, approxBytesTotal: 0, nonSuccessCalls: 0,
            retriedCalls: 0, calls: [])
        let record = SourceTiming(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), jamfCLIVersion: "1.38.0",
            commands: logins.map { login in
                var named = command
                named.login = login
                return named
            })
        let url = try SourceTimingService.fileURL(profile: profile)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SourceTiming.encoder().encode(record).write(to: url)
        addTeardownBlock { try? SourceTimingService.remove(profile: profile) }
        return url
    }

    /// The plan lines print a login. The config seed leaves out one of under 4 characters or one
    /// that is a log word, and a workspace nobody timed has no result, so the line is masked by
    /// position as well; a login the saved result names is a seed for every other line.
    func testBuildBundleHidesTheLoginsOfThePlanLinesWhateverSeedsHoldThem() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        var sources = workspace.sources
        sources.cliProfile = "Acme-School"
        sources.sourceTiming = try saveTimingResult(
            logins: ["IT", "Ridgeline-Protect"], profile: "Acme-School")
        try ("[plan] profile IT — collecting protect\n"
            + "[plan] profile prod — collecting protect\n"
            + "[plan] profile Ridgeline-Protect — collecting protect\n"
            + "[plan] Platform API kinds run as Fabrikam-Platform\n"
            + "[error] Ridgeline-Protect: HTTP 401\n")
            .write(to: workspace.sources.logsDir.appendingPathComponent("collect.log"),
                   atomically: true, encoding: .utf8)
        let outputDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let zip = try DiagnosticBundleService.buildBundle(
            sources: sources, outputDir: outputDir,
            profileSlug: "acme-school", options: .init(), now: Date())
        let extracted = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: extracted) }
        try unzip(zip, into: extracted)

        let lines = try String(
            contentsOf: extracted.appendingPathComponent("logs/collect.log"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 5, "\(lines)")
        for line in lines.prefix(3) {
            XCTAssertNotNil(
                line.range(
                    of: #"^\[plan\] profile workspace-[0-9a-f]{8} — collecting protect$"#,
                    options: .regularExpression), line)
        }
        XCTAssertNotNil(
            lines[3].range(
                of: "^" + NSRegularExpression.escapedPattern(
                    for: ReportEngine.platformRunsAsPlanPrefix) + "workspace-[0-9a-f]{8}$",
                options: .regularExpression), lines[3])
        XCTAssertEqual(lines[4].hasPrefix("[error] workspace-"), true, "the seed hides it elsewhere")
        // One placeholder per name: a seeded login reads the same on the plan line and elsewhere.
        XCTAssertEqual(
            lines[2].split(separator: " ")[2], lines[4].dropFirst("[error] ".count).prefix(18),
            "the plan line and the seed use one placeholder")
    }

    /// A login a saved result names and a Mac the collected data names, both made up.
    func testAChosenNameIsHiddenWholeInABundle() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        var sources = workspace.sources
        sources.cliProfile = "Acme-School"
        sources.sourceTiming = try saveTimingResult(
            logins: ["Cedar [macOS error] Ops"], profile: "Acme-School")
        try #"[{"computerName": "Ridge [macOS error] Mac"}]"#.write(
            to: sources.dataDir.appendingPathComponent("computers.json"),
            atomically: true, encoding: .utf8)
        // One log each: the first line cut short ends its log.
        let logs = [
            "collect.log": "[warn] Cedar [macOS error] Ops: not collected",
            "device.log": "[warn] Ridge [macOS error] Mac: not collected",
            "folder.log":
                #"[warn] output_dir "/opt/Larch [macOS error] Share" is not used: a link."#,
        ]
        for (name, line) in logs {
            try line.write(to: sources.logsDir.appendingPathComponent(name),
                           atomically: true, encoding: .utf8)
        }
        let outputDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let zip = try DiagnosticBundleService.buildBundle(
            sources: sources, outputDir: outputDir,
            profileSlug: "acme-school", options: .init(), now: Date())
        let extracted = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: extracted) }
        try unzip(zip, into: extracted)

        for name in logs.keys.sorted() {
            let log = try String(
                contentsOf: extracted.appendingPathComponent("logs/\(name)"), encoding: .utf8)
            XCTAssertTrue(log.contains("[macOS error]"), "\(name): \(log)")
            for part in ["Cedar", "Ops", "Ridge", "/opt/Larch", "Share"] {
                XCTAssertFalse(log.contains(part), "\(name) \(part): \(log)")
            }
        }
    }

    /// The mask reads the lines the engine writes (`collectPlanLines`), also after CRLF and for a
    /// login with spaces, and leaves a line it does not recognise to the seeds.
    func testThePlanLineMaskReadsTheEnginesOwnLines() {
        let engine = ReportEngine.collectPlanLines(profile: "Two Words", running: ["computers"])
        let text = (engine + ["\(ReportEngine.platformRunsAsPlanPrefix)Plat Form"])
            .joined(separator: "\r\n")
        let masked = DiagnosticRedactor().redactText(text)
        XCTAssertFalse(masked.contains("Two Words"), masked)
        XCTAssertFalse(masked.contains("Plat Form"), masked)
        XCTAssertTrue(masked.contains("— collecting 1 source"), masked)
        XCTAssertEqual(
            masked.components(separatedBy: "\r\n").count,
            text.components(separatedBy: "\r\n").count, "line breaks kept")
    }

    /// The seam every copy and export of a log goes through seeds the logins of the saved result
    /// and masks the plan lines, and leaves a marker alone when a login is named like one.
    func testASharedLogHidesTheLoginsOfTheSourceTimingResultAndKeepsItsMarkers() throws {
        _ = try saveTimingResult(logins: ["IT", "warn"], profile: "Acme-School")
        let shared = LogRedactor.redactedForSharing(
            "[warn] slow call\n[error] IT: HTTP 401\n[plan] profile warn — collecting protect",
            profile: "Acme-School", scopeIDs: { _ in [] }, serverHosts: { _ in [] },
            localWorkspaces: { [] })
        let lines = shared.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[0], "[warn] slow call", "a marker is not a login")
        XCTAssertTrue(lines[1].hasPrefix("[error] workspace-"), lines[1])
        XCTAssertTrue(lines[2].hasPrefix("[plan] profile workspace-"), lines[2])
        let other = LogRedactor.redactedForSharing(
            "[error] IT: HTTP 401", profile: "Another-One", scopeIDs: { _ in [] },
            serverHosts: { _ in [] }, localWorkspaces: { [] })
        XCTAssertEqual(other, "[error] IT: HTTP 401", "another workspace's result seeds nothing")
    }

    /// A profile name may hold the words that end it on the plan line; all of it is masked.
    func testAPlanLineMasksAProfileNamedLikeTheLineItself() {
        let text = "[plan] profile Harbor — collecting Finance — collecting 2 sources: security"

        let masked = DiagnosticRedactor().redactText(text)

        XCTAssertFalse(masked.contains("Harbor"), masked)
        XCTAssertFalse(masked.contains("Finance"), masked)
        XCTAssertTrue(masked.hasSuffix("— collecting 2 sources: security"), masked)
    }

    /// The bundle's log pass matches `LogRedactor.redactedForSharing`: the log redactor
    /// first, then the bundle redactor.
    func testBuildBundleLogsGetBothRedactionPasses() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try (#"sent {"client_secret": "abcdefgh1234", "password": "hunter2x"} to "#
            + "https://acme.jamfcloud.com/api\n"
            + #"{"access_token": "longvalue"}"# + "\n")
            .write(to: workspace.sources.logsDir.appendingPathComponent("run.log"),
                   atomically: true, encoding: .utf8)
        let outputDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let zip = try DiagnosticBundleService.buildBundle(
            sources: workspace.sources, outputDir: outputDir,
            profileSlug: "both", options: .init(), now: Date())
        let extracted = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: extracted) }
        try unzip(zip, into: extracted)

        let log = try String(
            contentsOf: extracted.appendingPathComponent("logs/run.log"), encoding: .utf8)
        for leaked in ["abcdefgh1234", "hunter2x", "longvalue", "acme.jamfcloud.com"] {
            XCTAssertFalse(log.contains(leaked), "\(leaked) leaked: \(log)")
        }
        XCTAssertTrue(log.contains("REDACTED_CLIENT_SECRET"))
        XCTAssertTrue(log.contains("https://host-"), "got: \(log)")
        // A second pass has nothing left to change.
        XCTAssertEqual(DiagnosticRedactor().redactText(LogRedactor.redact(log)), log)
    }

    /// A workspaces folder that cannot be listed may leave a linked workspace's names in the
    /// bundle, and its manifest says so.
    func testAnUnlistableWorkspacesFolderIsNotedInTheManifest() throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let fm = FileManager.default
        let root = try makeTempDir()
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? fm.removeItem(at: root)
        }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let workspace = try makeWorkspace()
        defer { try? fm.removeItem(at: workspace.root) }
        var sources = workspace.sources
        sources.cliProfile = "Fabrikam"
        let outputDir = try makeTempDir()
        defer { try? fm.removeItem(at: outputDir) }

        let zip = try DiagnosticBundleService.buildBundle(
            sources: sources, outputDir: outputDir,
            profileSlug: "unlisted", options: .init(), now: Date())
        let extracted = try makeTempDir()
        defer { try? fm.removeItem(at: extracted) }
        try unzip(zip, into: extracted)

        let data = try Data(contentsOf: extracted.appendingPathComponent("manifest.json"))
        let manifest = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        let notes = try XCTUnwrap(manifest["notes"] as? [String], "no notes in the manifest")
        XCTAssertTrue(notes.joined().contains("may not be hidden"), "\(notes)")
    }

    /// With the connections list unreadable, the IDs it would hide are not known, and the
    /// manifest of a bundle made as Settings and the command line make it says so, in the one
    /// note any unread file of names gives.
    func testAnUnreadableConnectionsListIsNotedInTheManifest() throws {
        let fm = FileManager.default
        let root = try makeTempDir()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        let store = ConnectionStore()
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? fm.removeItem(at: root)
        }
        XCTAssertTrue(store.url.path.hasPrefix(root.path), "never this Mac's own list")
        let workspace = root.appendingPathComponent("unread", isDirectory: true)
        for folder in [store.url.deletingLastPathComponent(), workspace] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("jamf_cli:\n  profile: unread\n".utf8)
            .write(to: workspace.appendingPathComponent("config.yaml"))
        // Damaged; there and not readable at all (a folder at its name, which root cannot read
        // either); and a list of none.
        let cases: [(text: String?, wanted: Int)] = [("{ not json", 1), (nil, 1), ("[]", 0)]
        for (text, wanted) in cases {
            try? fm.removeItem(at: store.url)
            if let text { try Data(text.utf8).write(to: store.url) } else {
                try fm.createDirectory(at: store.url, withIntermediateDirectories: false)
            }
            let zip = try DiagnosticBundleService.generate(profile: "unread")
            let extracted = try makeTempDir()
            defer { for url in [zip, extracted] { try? fm.removeItem(at: url) } }
            try unzip(zip, into: extracted)
            let data = try Data(contentsOf: extracted.appendingPathComponent("manifest.json"))
            let manifest = try XCTUnwrap(
                JSONSerialization.jsonObject(with: data) as? [String: Any])
            let notes = (manifest["notes"] as? [String]) ?? []
            XCTAssertEqual(notes.count, wanted, "\(text ?? "a folder"): \(notes)")
            XCTAssertEqual(
                notes.filter { $0.contains("may not be hidden") }.count, wanted, "\(notes)")
        }
    }

    /// The logins `makeUndecodableLoginsWorkspace` names: connected, MDM slot and legacy.
    private static let undecodableLogins = [
        "Zenithapi", "Quasarshield", "Nimbusrisk", "Cobaltowner", "Vermilionschool", "Oldhollow",
    ]

    /// A workspaces root (the test root until the caller unsets it) holding `Fabrikam`, whose
    /// config.yaml is YAML the full decode rejects and names `undecodableLogins`.
    private func makeUndecodableLoginsWorkspace() throws -> (root: URL, folder: URL) {
        let fm = FileManager.default
        let root = try makeTempDir()
        let folder = root.appendingPathComponent("Fabrikam", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = folder.appendingPathComponent("config.yaml")
        try """
            profiles:
              jamf_pro: Cobaltowner
              jamf_school: Vermilionschool
              platform: Zenithapi
              protect: Quasarshield
              security_cloud: Nimbusrisk
            jamf_cli:
              profile: Oldhollow
            notify: "not a mapping"
            """.write(to: config, atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        // The cases fail for the right reason: the full decode throws, so the environment read
        // holds no logins, while the reader the pin uses finds the connected three.
        XCTAssertThrowsError(try ConfigLoader.load(from: config))
        let environment = EnvironmentProfiles.read(workspace: "Fabrikam")
        XCTAssertNotNil(environment.unreadable)
        XCTAssertEqual(environment.connectedProfiles, [])
        let pin = try XCTUnwrap(SharedConfigPin.current(workspace: folder, profile: nil))
        XCTAssertEqual(
            [pin.platformProfile, pin.protectProfile, pin.securityCloudProfile],
            ["Zenithapi", "Quasarshield", "Nimbusrisk"])
        return (root, folder)
    }

    /// A bundle made to debug a config the full decode rejects still masks the `profiles:` logins.
    func testBuildBundleMasksTheLoginsOfAConfigTheFullDecodeRejects() throws {
        let fm = FileManager.default
        let (root, _) = try makeUndecodableLoginsWorkspace()
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? fm.removeItem(at: root) }
        let line = "[info] collecting \(Self.undecodableLogins.joined(separator: ", ")) "
            + "for Fabrikam\n"
        let logName = "refresh.20261220-101500.log"
        let workspace = try makeWorkspace()
        defer { try? fm.removeItem(at: workspace.root) }
        try line.write(
            to: workspace.sources.logsDir.appendingPathComponent(logName),
            atomically: true, encoding: .utf8)
        var sources = workspace.sources
        sources.cliProfile = "Fabrikam"
        let outputDir = try makeTempDir()
        defer { try? fm.removeItem(at: outputDir) }
        let zip = try DiagnosticBundleService.buildBundle(
            sources: sources, outputDir: outputDir,
            profileSlug: "logins", options: .init(), now: Date())
        let extracted = try makeTempDir()
        defer { try? fm.removeItem(at: extracted) }
        try unzip(zip, into: extracted)

        let log = try String(
            contentsOf: extracted.appendingPathComponent("logs/\(logName)"), encoding: .utf8)
        let shared = LogRedactor.redactedForSharing(
            line, profile: "Fabrikam", scopeIDs: { _ in [] }, serverHosts: { _ in [] },
            localWorkspaces: { [] })
        for login in Self.undecodableLogins {
            XCTAssertFalse(log.contains(login), "\(login) in the bundle's log: \(log)")
            XCTAssertFalse(shared.contains(login), "\(login) in the shared copy: \(shared)")
        }
        XCTAssertTrue(log.contains("[info] collecting"), "the rest of the line stays: \(log)")
        XCTAssertTrue(shared.hasPrefix("[info] collecting "), "the shared line stays: \(shared)")
    }

    /// A caller outside the bundle asks for the seed list by workspace and seeds its own redactor.
    func testWorkspaceNameSeedsCarryTheLoginsWithNoBundleState() throws {
        let (root, _) = try makeUndecodableLoginsWorkspace()
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let seeds = LogRedactor.workspaceNameSeeds(
            profiles: ["Fabrikam"], localWorkspaces: { ["Elsewhere"] })
        for name in ["Fabrikam", "Elsewhere"] + Self.undecodableLogins {
            XCTAssertTrue(seeds.contains(name), "\(name) missing from \(seeds)")
        }
        XCTAssertEqual(
            LogRedactor.workspaceNameSeeds(profiles: [], localWorkspaces: { ["Elsewhere"] }), [])
        let redactor = DiagnosticRedactor()
        redactor.seedWorkspaceNames(seeds)
        let line = redactor.redactText("[error] Quasarshield: HTTP 401")
        XCTAssertFalse(line.contains("Quasarshield"), line)
        XCTAssertTrue(line.hasPrefix("[error] ") && line.hasSuffix(": HTTP 401"), line)
    }

    /// The scope IDs jamf-cli echoes for a login are hidden for that workspace too.
    func testScopeIDsIncludeTheLoginsOfAConfigTheFullDecodeRejects() throws {
        let (root, _) = try makeUndecodableLoginsWorkspace()
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let jamfCLI = root.appendingPathComponent("jamf-cli.yaml")
        try """
            profiles:
                Zenithapi:
                    url: https://zenith.example.invalid
                    auth-method: platform
                    environment-id: "\(Self.environmentID)"
            """.write(to: jamfCLI, atomically: true, encoding: .utf8)
        let ids = DiagnosticBundleService.scopeIDs(
            profile: "Fabrikam", configURL: jamfCLI,
            connections: ConnectionStore(url: root.appendingPathComponent("connections.json")))
        XCTAssertEqual(ids, [Self.environmentID])
    }

    // MARK: - Change log

    /// Change log section 8: the bundle reads no Application Support path, so a log for the
    /// same workspace leaves no file, path or line in it.
    func testBundleWithAChangeLogPresentHoldsNoLogPathOrLine() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let support = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: support) }
        let marker = "udid:LOGMARKER-4F2A"
        var edits = ChangeLogEdits()
        edits.add["2026-05-30"] = [
            .change(ChangeLine(d: "2026-05-30", s: .jamfProComputer, k: marker,
                               f: .os, a: "26.5", b: "26.6")),
            .seen(SeenLine(d: "2026-05-30", s: .jamfProComputer, k: marker)),
        ]
        let store = ChangeLogStore(
            dataDir: workspace.sources.dataDir, workspace: workspace.sources.workspaceName,
            root: support)
        XCTAssertEqual(try store.apply(edits), ["2026-05"])
        let months = support.appendingPathComponent("change-log", isDirectory: true)
        let logFiles = try fileSet(under: months)
        XCTAssertEqual(logFiles.filter { $0.hasSuffix("2026-05.jsonl") }.count, 1)
        let logText = try logFiles.map {
            try String(contentsOf: months.appendingPathComponent($0), encoding: .utf8)
        }.joined()
        XCTAssertTrue(logText.contains(marker), "the log holds the marker the bundle must lack")

        let outputDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outputDir) }
        let zip = try DiagnosticBundleService.buildBundle(
            sources: workspace.sources, outputDir: outputDir,
            profileSlug: "changelog", options: .init(), now: Date())
        let extracted = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: extracted) }
        try unzip(zip, into: extracted)

        let files = try fileSet(under: extracted)
        XCTAssertTrue(files.contains("logs/run.log"), "the bundle was built from the workspace")
        for name in files {
            XCTAssertFalse(name.contains("change-log") || name.hasSuffix(".jsonl")
                || name.hasSuffix("mark.json"), "log file in the bundle: \(name)")
            let text = try String(
                contentsOf: extracted.appendingPathComponent(name), encoding: .utf8)
            XCTAssertFalse(text.contains(marker), "log line in \(name)")
            XCTAssertFalse(text.contains("change-log"), "log path in \(name)")
        }
    }

    // MARK: - Bundle structure

    func testStageFilesProducesRedactedTree() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }

        let entries = try DiagnosticBundleService.stageFiles(
            sources: workspace.sources, into: staging,
            redactor: DiagnosticRedactor(), options: .init(), now: Date())

        let log = try String(contentsOf: staging.appendingPathComponent("logs/run.log"), encoding: .utf8)
        XCTAssertFalse(log.contains("leakvalue123"))
        XCTAssertTrue(log.contains("REDACTED_CLIENT_SECRET"))
        XCTAssertFalse(log.contains("acme.jamfcloud.com"))

        let summary = try Data(contentsOf:
            staging.appendingPathComponent("summaries/summary_2026-05-30.json"))
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: summary) as? [String: Any])
        XCTAssertEqual(obj["client_secret"] as? String, "REDACTED_CLIENT_SECRET")
        XCTAssertEqual(obj["totalDevices"] as? Int, 42)

        let config = try String(
            contentsOf: staging.appendingPathComponent("config.yaml"), encoding: .utf8)
        XCTAssertFalse(config.contains("topsecret123"))

        let tree = try String(
            contentsOf: staging.appendingPathComponent("workspace_tree.txt"), encoding: .utf8)
        XCTAssertEqual(tree.split(separator: "\n").first, "\(workspace.root.lastPathComponent)/")
        XCTAssertFalse(tree.contains(workspace.root.path), "tree must not leak the absolute path")

        XCTAssertTrue(FileManager.default.fileExists(
            atPath: staging.appendingPathComponent("versions.json").path))
        let paths = Set(entries.map { $0.path })
        XCTAssertTrue(paths.contains("logs/run.log"))
        XCTAssertTrue(paths.contains("summaries/summary_2026-05-30.json"))
        XCTAssertTrue(paths.contains("config.yaml"))
        XCTAssertTrue(paths.contains("workspace_tree.txt"))
        XCTAssertTrue(paths.contains("versions.json"))
    }

    /// The per-Mac `legacy-cleanup.log` is staged through `LogRedactor.redactedForSharing`.
    func testStageFilesIncludesTheRedactedLegacyCleanupLog() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }
        let log = workspace.root.appendingPathComponent("legacy-cleanup.log")
        try ("2026-12-02T00:00:00Z retired com.example.reports.Acme-School.cli-collect\n"
            + "2026-12-02T00:00:01Z client_secret: leakvalue123456 at acme.jamfcloud.com\n")
            .write(to: log, atomically: true, encoding: .utf8)
        var sources = workspace.sources
        sources.legacyCleanupLog = log
        sources.cliProfile = "Acme-School"

        let entries = try DiagnosticBundleService.stageFiles(
            sources: sources, into: staging,
            redactor: DiagnosticRedactor(), options: .init(), now: Date())

        let staged = try String(
            contentsOf: staging.appendingPathComponent("legacy-cleanup.log"), encoding: .utf8)
        for leaked in ["leakvalue123456", "acme.jamfcloud.com", "Acme-School"] {
            XCTAssertFalse(staged.contains(leaked), "\(leaked) leaked: \(staged)")
        }
        XCTAssertTrue(staged.contains("REDACTED_CLIENT_SECRET"), staged)
        XCTAssertTrue(staged.contains("retired com.example.reports.workspace-"), staged)
        let entry = try XCTUnwrap(entries.first { $0.path == "legacy-cleanup.log" })
        XCTAssertEqual(entry.redacted, true)
    }

    /// The cut of an oversize log lands inside a key, so a redacted bundle starts the tail at
    /// its first whole line.
    func testLegacyCleanupLogDropsTheLineTheTailCutStartedInside() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }
        let log = workspace.root.appendingPathComponent("legacy-cleanup.log")
        let limit = 5 * 1024 * 1024
        let cutLine = "en=SECRETVALUE1234\n"
        let rest = String(repeating: "y", count: limit - cutLine.utf8.count - 1) + "\n"
        try ("first line\ntok" + cutLine + rest).write(to: log, atomically: true, encoding: .utf8)
        var sources = workspace.sources
        sources.legacyCleanupLog = log

        _ = try DiagnosticBundleService.stageFiles(
            sources: sources, into: staging,
            redactor: DiagnosticRedactor(), options: .init(), now: Date())

        let staged = try String(
            contentsOf: staging.appendingPathComponent("legacy-cleanup.log"), encoding: .utf8)
        XCTAssertFalse(staged.contains("SECRETVALUE1234"), String(staged.prefix(80)))
        XCTAssertTrue(
            staged.hasPrefix("[truncated — showing tail]\nyyyy"), String(staged.prefix(40)))
    }

    /// A cut tail with no whole line must not read as an empty log.
    func testARunLogWithNoWholeLineInItsTailSaysItWasCut() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }
        try Data(String(repeating: "y", count: 5 * 1024 * 1024 + 64).utf8)
            .write(to: workspace.sources.logsDir.appendingPathComponent("long.log"))

        _ = try DiagnosticBundleService.stageFiles(
            sources: workspace.sources, into: staging,
            redactor: DiagnosticRedactor(), options: .init(), now: Date())

        let staged = try String(
            contentsOf: staging.appendingPathComponent("logs/long.log"), encoding: .utf8)
        XCTAssertEqual(staged, "[truncated — showing tail]\n")
    }

    /// The log is per Mac: every profile jamf-cli lists is seeded, with its server.
    func testLegacyCleanupLogHidesAnotherProfileAndItsOnPremHost() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }
        let log = workspace.root.appendingPathComponent("legacy-cleanup.log")
        try ("2026-12-02T00:00:00Z retired com.example.reports.Beta-Campus.cli-collect\n"
            + "2026-12-02T00:00:01Z bootout failed for jss.beta.example.org:8443\n")
            .write(to: log, atomically: true, encoding: .utf8)
        var sources = workspace.sources
        sources.legacyCleanupLog = log
        sources.cliProfile = "Acme-School"
        sources.macProfiles = ["Beta-Campus": .init(
            scopeIDs: [], serverHosts: ["jss.beta.example.org:8443", "jss.beta.example.org"])]

        _ = try DiagnosticBundleService.stageFiles(
            sources: sources, into: staging,
            redactor: DiagnosticRedactor(), options: .init(), now: Date())

        let staged = try String(
            contentsOf: staging.appendingPathComponent("legacy-cleanup.log"), encoding: .utf8)
        for leaked in ["Beta-Campus", "jss.beta.example.org"] {
            XCTAssertFalse(staged.contains(leaked), "\(leaked) leaked: \(staged)")
        }
    }

    /// A label names the workspace of a profile since removed from jamf-cli, or one under 4
    /// characters, which no seed covers: the label's profile part is replaced outright.
    func testLegacyCleanupLogHidesTheProfilePartOfEveryLegacyLabel() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }
        let log = workspace.root.appendingPathComponent("legacy-cleanup.log")
        let prefix = LaunchAgentWriter.labelPrefix
        try ("2026-12-02T00:00:00Z retired the pre-2.8 plist \(prefix).Gone-Campus.daily-report\n"
            + "2026-12-02T00:00:01Z kept the pre-2.8 launchd log folder \(prefix).Zed.backup\n"
            + "2026-12-02T00:00:02Z kept \(prefix).multi.freshness and \(prefix).tick\n")
            .write(to: log, atomically: true, encoding: .utf8)
        var sources = workspace.sources
        sources.legacyCleanupLog = log

        _ = try DiagnosticBundleService.stageFiles(
            sources: sources, into: staging,
            redactor: DiagnosticRedactor(), options: .init(), now: Date())

        let staged = try String(
            contentsOf: staging.appendingPathComponent("legacy-cleanup.log"), encoding: .utf8)
        for leaked in ["Gone-Campus", ".Zed."] {
            XCTAssertFalse(staged.contains(leaked), "\(leaked) leaked: \(staged)")
        }
        for kept in ["daily-report", ".backup", "\(prefix).multi.freshness", "\(prefix).tick"] {
            XCTAssertTrue(staged.contains(kept), "\(kept) lost: \(staged)")
        }
    }

    func testStageFilesLeavesOutAMissingLegacyCleanupLog() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }
        var sources = workspace.sources
        sources.legacyCleanupLog = workspace.root.appendingPathComponent("legacy-cleanup.log")

        let entries = try DiagnosticBundleService.stageFiles(
            sources: sources, into: staging,
            redactor: DiagnosticRedactor(), options: .init(), now: Date())

        XCTAssertFalse(entries.contains { $0.path == "legacy-cleanup.log" })
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: staging.appendingPathComponent("legacy-cleanup.log").path))
    }

    func testStageDoctorJSONRedactsHostButKeepsStructureAndFingerprints() throws {
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }
        let doctorJSON = """
        {"version":"1.18.0","configPresent":true,
         "profile":{"name":"prod","url":"https://secret-host.example.com:8443",
           "authMethod":"oauth2",
           "credentials":[{"field":"client-id","resolved":true,"fingerprint":"98f2••••"}]},
         "connectivity":{"url":"https://secret-host.example.com:8443","statusCode":401,
           "latencyMs":222}}
        """
        let entries = DiagnosticBundleService.stageDoctorJSON(
            Data(doctorJSON.utf8), into: staging, redactor: DiagnosticRedactor())

        XCTAssertEqual(entries.first?.path, "doctor.json")
        let text = try String(
            contentsOf: staging.appendingPathComponent("doctor.json"), encoding: .utf8)
        XCTAssertFalse(text.contains("secret-host.example.com"),
            "server hostname must be redacted from the doctor capture")
        // Structure + non-PII signal survive: status code, auth method, and the
        // already-truncated credential fingerprint are kept for diagnosis.
        let obj = try XCTUnwrap(
            try JSONSerialization.jsonObject(
                with: Data(text.utf8)) as? [String: Any])
        let connectivity = try XCTUnwrap(obj["connectivity"] as? [String: Any])
        XCTAssertEqual(connectivity["statusCode"] as? Int, 401)
        let profile = try XCTUnwrap(obj["profile"] as? [String: Any])
        XCTAssertEqual(profile["authMethod"] as? String, "oauth2")
        let creds = try XCTUnwrap(profile["credentials"] as? [[String: Any]])
        XCTAssertEqual(creds.first?["fingerprint"] as? String, "98f2••••")
    }

    func testStageDoctorJSONSkipsMalformedOutput() throws {
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }
        let entries = DiagnosticBundleService.stageDoctorJSON(
            Data("not json".utf8), into: staging, redactor: DiagnosticRedactor())
        XCTAssertEqual(entries.first?.skipped, true)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: staging.appendingPathComponent("doctor.json").path))
    }

    func testCollectDoctorReturnsNoEntryWhenProfileEmpty() {
        let staging = (try? makeTempDir()) ?? URL(fileURLWithPath: NSTemporaryDirectory())
        defer { try? FileManager.default.removeItem(at: staging) }
        // Empty profile disables the live probe — deterministic and CI-safe.
        let entries = DiagnosticBundleService.collectDoctor(
            cliProfile: "", into: staging, redactor: nil)
        XCTAssertTrue(entries.isEmpty)
    }

    /// A stand-in for jamf-cli, not named `jamf-cli` (the codesign gate keys on that name).
    /// It writes more to stderr than a pipe holds before it writes stdout, which wedged the
    /// old read-stdout-first spawn until its watchdog fired.
    private func makeNoisyStub(stdout: String) throws -> (dir: URL, binary: URL) {
        let dir = try makeTempDir()
        let binary = dir.appendingPathComponent("stub-cli")
        try """
            #!/bin/sh
            /usr/bin/head -c 300000 /dev/zero 1>&2
            /bin/echo '\(stdout)'
            """.write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return (dir, binary)
    }

    func testCollectDoctorDrainsStderrWhileReadingStdout() throws {
        let stub = try makeNoisyStub(stdout: #"{"server": "acme.jamfcloud.com"}"#)
        defer { try? FileManager.default.removeItem(at: stub.dir) }
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }

        let started = Date()
        let entries = DiagnosticBundleService.collectDoctor(
            cliProfile: "Acme", into: staging, redactor: DiagnosticRedactor(),
            binary: stub.binary)

        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "probe wedged on stderr")
        XCTAssertEqual(entries.count, 1)
        let doctor = try String(
            contentsOf: staging.appendingPathComponent("doctor.json"), encoding: .utf8)
        XCTAssertFalse(doctor.contains("acme.jamfcloud.com"))
    }

    func testJamfCLIVersionDrainsStderrWhileReadingStdout() throws {
        let stub = try makeNoisyStub(stdout: "jamf-cli version 1.33.0")
        defer { try? FileManager.default.removeItem(at: stub.dir) }
        let started = Date()
        let version = DiagnosticBundleService.jamfCLIVersion(binary: stub.binary)
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "probe wedged on stderr")
        XCTAssertEqual(version, "jamf-cli version 1.33.0")
    }

    func testJamfCLIVersionWithoutABinaryReadsNotInstalled() {
        XCTAssertEqual(DiagnosticBundleService.jamfCLIVersion(binary: nil), "not installed")
    }

    func testLogLookbackExcludesOldFiles() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let oldLog = workspace.sources.logsDir.appendingPathComponent("old.log")
        try "stale".write(to: oldLog, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-40 * 86_400)], ofItemAtPath: oldLog.path)
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }

        let entries = try DiagnosticBundleService.stageFiles(
            sources: workspace.sources, into: staging,
            redactor: nil, options: .init(), now: Date())
        let paths = Set(entries.map { $0.path })
        XCTAssertTrue(paths.contains("logs/run.log"))
        XCTAssertFalse(paths.contains("logs/old.log"))
    }

    func testBuildBundleWritesZipWithManifestMirroringEntries() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let outputDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let zip = try DiagnosticBundleService.buildBundle(
            sources: workspace.sources, outputDir: outputDir,
            profileSlug: "test", options: .init(), now: Date())
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))
        XCTAssertTrue(zip.lastPathComponent.hasPrefix("jamf-reports-diagnostic-test-"))

        let extracted = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: extracted) }
        try unzip(zip, into: extracted)
        let names = try fileSet(under: extracted)
        XCTAssertTrue(names.contains("manifest.json"))

        let manifestData = try Data(contentsOf: extracted.appendingPathComponent("manifest.json"))
        let manifest = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: manifestData) as? [String: Any])
        let files = try XCTUnwrap(manifest["files"] as? [[String: Any]])
        let manifestPaths = Set(files.compactMap { $0["path"] as? String })
        XCTAssertEqual(manifestPaths, names.subtracting(["manifest.json"]))

        let policy = try XCTUnwrap(manifest["redaction_policy"] as? [String: Any])
        XCTAssertEqual(policy["enabled"] as? Bool, true)
    }

    func testBuildBundleOutputDirIs0o700AndZipIs0o600() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let outputDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        let zip = try DiagnosticBundleService.buildBundle(
            sources: workspace.sources, outputDir: outputDir,
            profileSlug: "perms", options: .init(), now: Date())

        let fm = FileManager.default

        // Output directory must be 0o700 (owner-only rwx).
        let dirAttrs = try fm.attributesOfItem(atPath: outputDir.path)
        let dirMode = (dirAttrs[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(dirMode & 0o777, 0o700,
            "outputDir expected 0o700, got \(String(dirMode, radix: 8))")

        // Zip file must be 0o600 (owner-only rw).
        let zipAttrs = try fm.attributesOfItem(atPath: zip.path)
        let zipMode = (zipAttrs[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(zipMode & 0o777, 0o600,
            "zip expected 0o600, got \(String(zipMode, radix: 8))")
    }

    func testGenerateRejectsInvalidProfile() {
        XCTAssertThrowsError(try DiagnosticBundleService.generate(profile: "Bad Name! "))
    }

    func testSymlinkedInputsAreSkipped() throws {
        let fm = FileManager.default
        let workspace = try makeWorkspace()
        defer { try? fm.removeItem(at: workspace.root) }
        // External file holding a secret under a key the redactor does NOT know,
        // so if it leaked through a symlink it would be visible verbatim.
        let external = try makeTempDir()
        defer { try? fm.removeItem(at: external) }
        let secretFile = external.appendingPathComponent("leak.txt")
        try "weird_key: SUPERSECRETVALUE".write(to: secretFile, atomically: true, encoding: .utf8)

        try fm.removeItem(at: workspace.sources.configURL)
        try fm.createSymbolicLink(at: workspace.sources.configURL, withDestinationURL: secretFile)
        try fm.createSymbolicLink(
            at: workspace.sources.summariesDir.appendingPathComponent("summary_2026-06-01.json"),
            withDestinationURL: secretFile)
        try fm.createSymbolicLink(
            at: workspace.sources.logsDir.appendingPathComponent("linked.log"),
            withDestinationURL: secretFile)

        let staging = try makeTempDir()
        defer { try? fm.removeItem(at: staging) }
        let entries = try DiagnosticBundleService.stageFiles(
            sources: workspace.sources, into: staging,
            redactor: DiagnosticRedactor(), options: .init(), now: Date())

        XCTAssertFalse(fm.fileExists(atPath: staging.appendingPathComponent("config.yaml").path))
        XCTAssertFalse(fm.fileExists(atPath: staging.appendingPathComponent("logs/linked.log").path))
        for name in try fileSet(under: staging) {
            let content =
                (try? String(contentsOf: staging.appendingPathComponent(name), encoding: .utf8)) ?? ""
            XCTAssertFalse(content.contains("SUPERSECRETVALUE"), "leaked via \(name)")
        }
        XCTAssertTrue(entries.contains { $0.path == "config.yaml" && $0.skipped == true })
    }

    func testNoRedactOptionMarksManifestDisabledAndPreservesRawContent() throws {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        let outputDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: outputDir) }

        var options = DiagnosticBundleOptions()
        options.redact = false
        let zip = try DiagnosticBundleService.buildBundle(
            sources: workspace.sources, outputDir: outputDir,
            profileSlug: "test", options: options, now: Date())

        let extracted = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: extracted) }
        try unzip(zip, into: extracted)
        let log = try String(
            contentsOf: extracted.appendingPathComponent("logs/run.log"), encoding: .utf8)
        XCTAssertTrue(log.contains("leakvalue123"), "no-redact must preserve raw content")

        let manifest = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(contentsOf: extracted.appendingPathComponent("manifest.json")))
            as? [String: Any])
        let policy = try XCTUnwrap(manifest["redaction_policy"] as? [String: Any])
        XCTAssertEqual(policy["enabled"] as? Bool, false)
    }

    // MARK: - Free text in the staged config

    private func stagedConfig(
        _ yaml: String, redactor: DiagnosticRedactor = DiagnosticRedactor()
    ) throws -> String {
        let workspace = try makeWorkspace()
        defer { try? FileManager.default.removeItem(at: workspace.root) }
        try yaml.write(to: workspace.sources.configURL, atomically: true, encoding: .utf8)
        let staging = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: staging) }
        _ = try DiagnosticBundleService.stageFiles(
            sources: workspace.sources, into: staging,
            redactor: redactor, options: .init(), now: Date())
        return try String(
            contentsOf: staging.appendingPathComponent("config.yaml"), encoding: .utf8)
    }

    /// `signed_off_by`, `description`, `id` and `linked_finding` are typed by an admin: a
    /// person's name, a justification and two labels, which no pattern can find. Dates and
    /// numbers stay as written.
    func testStagedConfigReplacesTheFreeTextOfAnException() throws {
        let config = try stagedConfig("""
        jamf_cli:
          profile: harbor
        exceptions:
          - id: EX-1
            description: Kiosk app cannot run on Tahoe until the vendor ships 3.2
            linked_finding: acme-kiosk-waiver
            signed_off_by: Jane Q. Admin
            signed_off_date: 2026-03-01
            expires_date: 2026-12-31
            control_id: AC-2
        thresholds:
          stale_device_days: 30

        """)

        XCTAssertFalse(config.contains("Jane Q. Admin"), config)
        XCTAssertFalse(config.contains("Kiosk app"), config)
        XCTAssertFalse(config.contains("EX-1"), config)
        XCTAssertFalse(config.contains("acme-kiosk-waiver"), config)
        XCTAssertFalse(config.contains("harbor"), config)
        for kept in ["signed_off_date: 2026-03-01", "expires_date: 2026-12-31",
                     "thresholds:", "  stale_device_days: 30"] {
            XCTAssertTrue(config.contains(kept), "\(kept) missing from: \(config)")
        }
    }

    /// Numbers and dates too, which stay as written in other settings.
    func testStagedConfigReplacesTheFieldsOfAnExceptionInEachCopyOfTheSection() throws {
        let entry = """
              - id: 7101
                description: 2026-04-02
                linked_finding: 7103
                signed_off_by: 7104
                control_id: AC-2

            """
        let after = "thresholds:\n  stale_device_days: 30\n"
        let other = entry.replacingOccurrences(of: "71", with: "82")
            .replacingOccurrences(of: "2026-04-02", with: "2026-05-03")
        let values = ["7101", "2026-04-02", "7103", "7104", "8201", "2026-05-03", "8203", "8204"]
        let led = entry.replacingOccurrences(of: "  - id", with: "\t- id")
        var files = ["exceptions:\n\(led)\(after)"]
        for lead in ["\u{A0}", "\u{3000}", "\t", "\t\t"] {
            let file = "\(lead)exceptions:\n\(entry)\(after)"
            files += [file, "\(file)exceptions:\n\(other)"]
        }
        for typed in files {
            let config = try stagedConfig(typed)
            for value in values {
                XCTAssertFalse(config.contains(value), "\(value) of\n\(typed)in\n\(config)")
            }
            XCTAssertTrue(config.contains("stale_device_days: 30"), config)
        }
    }

    func testStagedConfigOfTypedExceptions() throws {
        let config = try stagedConfig("""
        exceptions:
          - id: 7101
            description: 2026-04-02
            linked_finding: yes
            signed_off_by: Jane Q. Admin
            signed_off_date: 2026-03-01
            control_id: 12
          - id: EX-2
            description: true
            signed_off_by: ""
        thresholds:
          stale_device_days: 30
        """)
        XCTAssertEqual(config, """
        exceptions:
          - id: "<string 12 chars>"
            description: "<string 12 chars>"
            linked_finding: "<string 12 chars>"
            signed_off_by: "<string 13 chars>"
            signed_off_date: 2026-03-01
            control_id: 12
          - id: "<string 12 chars>"
            description: "<string 12 chars>"
            signed_off_by: ""

        thresholds:
          stale_device_days: 30

        """)
    }

    func testStagedConfigEndsTheExceptionsWhereTheReaderDoes() throws {
        let config = try stagedConfig("""
        exceptions:
          - id: 7101
            description: One
        \u{A0}thresholds:
          stale_device_days: 30
        output:
          keep_latest_runs: 7
        """)
        XCTAssertFalse(config.contains("7101"), config)
        XCTAssertTrue(config.contains("stale_device_days: 30"), config)
        XCTAssertTrue(config.contains("keep_latest_runs: 7"), config)
    }

    func testTheSamePersonGetsTheSamePlaceholderAcrossEntries() throws {
        let config = try stagedConfig("""
        exceptions:
          - id: EX-1
            description: One
            signed_off_by: Jane Q. Admin
            signed_off_date: 2026-03-01
          - id: EX-2
            description: Two
            signed_off_by: Jane Q. Admin
            signed_off_date: 2026-03-02
        """)

        let placeholders = config.split(separator: "\n")
            .filter { $0.contains("signed_off_by:") }.map(String.init)
        XCTAssertEqual(placeholders.count, 2)
        XCTAssertEqual(Set(placeholders.map { $0.trimmingCharacters(in: .whitespaces) }).count, 1,
                       "one signer is one placeholder: \(placeholders)")
        XCTAssertFalse(config.contains("Jane"), config)
    }

    /// A flow mapping and a block scalar are forms an admin can type; neither may carry the
    /// text through, and the lines under a `|` are not part of what the app reads.
    func testFlowAndBlockScalarFormsDoNotCarryTheTextThrough() throws {
        let config = try stagedConfig("""
        exceptions:
          - {id: EX-1, description: "Printer driver pinned", signed_off_by: "Sam Roe"}
          - id: EX-2
            description: |
              Waiver for the lab Macs,
              approved by Pat Doe
            signed_off_by: 'Pat Doe'
            signed_off_date: 2026-03-02
        """)

        for leaked in ["Printer driver", "Sam Roe", "lab Macs", "Pat Doe"] {
            XCTAssertFalse(config.contains(leaked), "\(leaked) leaked into: \(config)")
        }
        XCTAssertFalse(config.contains("EX-1") || config.contains("EX-2"), config)
    }

    /// Only the last copy of a repeated key is the one the app reads, but the file still holds
    /// the earlier copy, and it is as free of redaction as the first was.
    func testEveryCopyOfARepeatedExceptionsKeyIsRedacted() throws {
        let config = try stagedConfig("""
        exceptions:
          - id: EX-OLD
            description: Old waiver for the Lab 4 iMacs
            signed_off_by: Pat Doe
        jamf_cli:
          profile: harbor
        exceptions:
          - id: EX-NEW
            description: Current waiver
            signed_off_by: Sam Roe
        thresholds:
          stale_device_days: 30
        """)

        for leaked in ["EX-OLD", "Lab 4", "Pat Doe", "EX-NEW", "Current waiver", "Sam Roe"] {
            XCTAssertFalse(config.contains(leaked), "\(leaked) leaked into: \(config)")
        }
        XCTAssertEqual(config.components(separatedBy: "exceptions:").count - 1, 2, config)
        for kept in ["thresholds:", "  stale_device_days: 30"] {
            XCTAssertTrue(config.contains(kept), "\(kept) missing from: \(config)")
        }
    }

    /// The copies are re-emitted in one pass, so a copy that grows or shrinks leaves the lines
    /// around it, and the copies after it, where they were.
    func testCopiesOfDifferentSizeLeaveTheLinesBetweenThemInPlace() throws {
        let yaml = """
        exceptions:
          - id: EX-A
            description: First waiver
            signed_off_by: Pat Doe
          - id: EX-B
            description: Second waiver in the same copy
            signed_off_by: Pat Doe
        first_between:
          one: 1
        exceptions:
          - id: EX-C
        second_between:
          two: 2
        exceptions:
          - id: EX-D
            description: Third waiver
        tail:
          three: 3
        """
        let out = try DiagnosticBundleService.redactingExceptionText(
            in: yaml, with: DiagnosticRedactor())

        let lines = out.components(separatedBy: "\n")
        let between = ["first_between:", "  one: 1", "second_between:", "  two: 2", "tail:",
                       "  three: 3"]
        XCTAssertEqual(lines.filter { between.contains($0) }, between, out)
        XCTAssertEqual(lines.filter { $0 == "exceptions:" }.count, 3, out)
        for leaked in ["EX-A", "EX-B", "EX-C", "EX-D", "Pat Doe", "waiver"] {
            XCTAssertFalse(out.contains(leaked), "\(leaked) leaked into: \(out)")
        }
        // Each copy keeps its place: a copy, then the key that followed it.
        let order = lines.enumerated().filter {
            $0.element == "exceptions:" || between.contains($0.element)
        }.map(\.element)
        XCTAssertEqual(order, ["exceptions:", "first_between:", "  one: 1", "exceptions:",
                               "second_between:", "  two: 2", "exceptions:", "tail:", "  three: 3"])
    }

    /// A comment is free text too, wherever it sits; a `#` inside a value is not a comment.
    func testStagedConfigHasNoComments() throws {
        let config = try stagedConfig("""
        # Harbor tenant, owner Jane Q. Admin
        jamf_cli:
          profile: harbor   # prod for the Harbor team
          # data_dir: /Users/jane/secret
        html:
          title: "Fleet report #1"
        branding:
          accent: '#2D5EA2'
        exceptions:
          # approved by Pat Doe
          - id: EX-1
            description: Waiver   # ticket INC-4411
            signed_off_by: Sam Roe
            control_id: AC-2
        thresholds:
          stale_device_days: 30  # Org policy
        """)

        for leaked in ["Harbor tenant", "Jane", "prod for", "secret", "Pat Doe", "INC-4411",
                       "Org policy"] {
            XCTAssertFalse(config.contains(leaked), "\(leaked) leaked into: \(config)")
        }
        XCTAssertFalse(config.contains(" # ") || config.contains("\n#"), config)
        // "Fleet report #1" is 15 characters: a cut at the `#` would stage a shorter length.
        for kept in ["jamf_cli:", "html:", "title: \"<string 15 chars>\"", "branding:",
                     "  stale_device_days: 30"] {
            XCTAssertTrue(config.contains(kept), "\(kept) missing from: \(config)")
        }
    }

    func testAConfigWithNoExceptionsKeepsItsShape() throws {
        let config = try stagedConfig("client_secret: topsecret123\nfoo: bar\nlimit: 5\n\n\n")
        XCTAssertFalse(config.contains("topsecret123"), config)
        XCTAssertTrue(config.contains("foo: \"<string 3 chars>\""), config)
        XCTAssertTrue(config.contains("limit: 5"), config)
    }

    /// Keep usernames is for logs; config.yaml text is reduced whatever the option says.
    func testKeepUsernamesDoesNotKeepConfigText() throws {
        let redactor = DiagnosticRedactor(redactUsernames: false)
        let config = try stagedConfig("""
        exceptions:
          - id: EX-1
            description: Kiosk app
            signed_off_by: Jane Q. Admin
        """, redactor: redactor)

        XCTAssertFalse(config.contains("Jane Q. Admin"), config)
        XCTAssertFalse(config.contains("Kiosk app"), config)
    }

    /// Sheet, EA, agent, profile and folder names are free text no pattern finds; the values a
    /// support reader needs (booleans, numbers, the fixed vocabularies) stay readable.
    func testStagedConfigReducesFreeTextAndKeepsVocabulary() throws {
        let config = try stagedConfig("""
        output:
          allow_absolute_paths: yes
        jamf_cli:
          profile: AcmeHarborProd
          data_dir: /Users/jane/acme-data
          use_cached_data: true
          collect_skip: [sofa, dashboard]
        sheets:
          only: ["Lab Macs Inventory"]
        custom_eas:
          - name: Acme Kiosk Mode
            column: Acme Kiosk Mode
            type: boolean
            true_value: Enabled
        security_agents:
          - name: Falcon Sensor Acme
            column: Falcon Sensor Acme Status
            connected_value: Running
        notify:
          enabled: true
          provider: teams
          detail: minimal
        retention:
          mode: archive
          snapshot_keep_days: 365
        ai:
          tier: on_device
        security_policy:
          controls:
            filevault: fail
            sip: not counted
          filevault_off_hardware_encrypted: warning
          score_factors:
            - factor: os_current
              weight: 15
        thresholds:
          stale_basis: [check_in, contact]
          stale_device_days: 30
        alerts:
          rules:
            - metric: filevault_pct
              when: below
              threshold: 90.5
        display:
          percent_decimals: 1
        """)

        for leaked in ["AcmeHarborProd", "jane", "acme-data", "Lab Macs", "Acme Kiosk",
                       "Falcon", "Running", "Enabled"] {
            XCTAssertFalse(config.contains(leaked), "\(leaked) leaked into: \(config)")
        }
        for kept in ["allow_absolute_paths: yes", "use_cached_data: true", "- sofa", "- dashboard", "type: boolean",
                     "enabled: true", "provider: teams", "detail: minimal", "mode: archive",
                     "snapshot_keep_days: 365", "tier: on_device", "filevault: fail",
                     "sip: not counted", "filevault_off_hardware_encrypted: warning",
                     "factor: os_current", "weight: 15", "- check_in", "- contact",
                     "stale_device_days: 30", "metric: filevault_pct", "when: below",
                     "threshold: 90.5", "percent_decimals: 1",
                     "profile: \"<string 14 chars>\"", "name: \"<string 15 chars>\""] {
            XCTAssertTrue(config.contains(kept), "\(kept) missing from: \(config)")
        }
    }

    /// A free-text value under a vocabulary key is still reduced.
    func testFreeTextUnderAVocabularyKeyIsReduced() throws {
        let config = try stagedConfig("""
        notify:
          provider: "Ask Jane Q. Admin about this one, she set it up last spring"
        """)
        XCTAssertFalse(config.contains("Jane"), config)
        XCTAssertTrue(config.contains("provider: \"<string "), config)
    }

    // MARK: - Fixtures

    private func makeTempDir() throws -> URL {
        // Use only the first 8 chars of the UUID. The redactor's serial-number
        // heuristic matches 10-12 char consonant/digit runs, and a full UUID's
        // final segment (12 hex chars) matches it whenever it contains no A/E
        // (~20% of runs) — the workspace root name then gets redacted inside
        // workspace_tree.txt and the tree assertions fail flakily. An 8-char
        // suffix can never match the {10,12} quantifier.
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("diagbundle-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private struct Workspace {
        let root: URL
        let sources: DiagnosticBundleService.Sources
    }

    /// Build a minimal workspace tree with a log, a summary, a config, and a
    /// (empty) data dir, returning resolved `Sources`.
    private func makeWorkspace() throws -> Workspace {
        let fm = FileManager.default
        let root = try makeTempDir()
        let logs = root.appendingPathComponent("automation/logs", isDirectory: true)
        let summaries = root.appendingPathComponent(
            "snapshots/computers/summaries", isDirectory: true)
        let data = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for dir in [logs, summaries, data] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try "event client_secret: leakvalue123456 at acme.jamfcloud.com"
            .write(to: logs.appendingPathComponent("run.log"), atomically: true, encoding: .utf8)
        try #"{"client_secret": "x12345678", "totalDevices": 42}"#
            .write(to: summaries.appendingPathComponent("summary_2026-05-30.json"),
                   atomically: true, encoding: .utf8)
        try "client_secret: topsecret123\nfoo: bar\n"
            .write(to: root.appendingPathComponent("config.yaml"),
                   atomically: true, encoding: .utf8)
        let sources = DiagnosticBundleService.Sources(
            workspaceName: root.lastPathComponent, workspaceRoot: root,
            logsDir: logs, summariesDir: summaries,
            configURL: root.appendingPathComponent("config.yaml"), dataDir: data)
        return Workspace(root: root, sources: sources)
    }

    private func unzip(_ zip: URL, into dir: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zip.path, dir.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "unzip failed")
    }

    private func fileSet(under root: URL) throws -> Set<String> {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var names: Set<String> = []
        let base = root.standardizedFileURL.path
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { continue }
            let path = url.standardizedFileURL.path
            if path.hasPrefix(base + "/") { names.insert(String(path.dropFirst(base.count + 1))) }
        }
        return names
    }

    // MARK: - notify.url webhook in the shareable config

    /// The bundle stages config.yaml for sharing and the docs promise "secrets
    /// always removed", but the redactor keyed on `webhook_url` while this app
    /// stores the webhook at `notify.url`. Host masking alone is not enough:
    /// for Slack and Teams the credential travels in the URL path.
    func testNotifyURLWebhookIsRedactedInConfigText() {
        let r = DiagnosticRedactor()
        let secret = "T0ABCDEF/B0GHIJKL/9xQ2fTnotarealtoken"
        let yaml = """
        notify:
          enabled: true
          provider: slack
          url: "https://hooks.slack.com/services/\(secret)"
        """
        let out = r.redactText(yaml)
        XCTAssertFalse(out.contains(secret), "the webhook path is the credential")
        XCTAssertFalse(out.contains("hooks.slack.com"))
    }

    func testNotifyURLTeamsWebhookIsRedactedInConfigText() {
        let r = DiagnosticRedactor()
        let secret = "0123456789abcdef0123456789abcdef"
        let yaml = "  url: https://contoso.webhook.office.com/webhookb2/\(secret)/IncomingWebhook/x"
        let out = r.redactText(yaml)
        XCTAssertFalse(out.contains(secret))
    }

    // MARK: - Teams Workflows and Power Automate webhooks

    func testWorkflowWebhookURLsAreRedactedWhateverTheContext() {
        let r = DiagnosticRedactor()
        let urls = [
            "https://prod-12.westus.logic.azure.com:443/workflows/0a1b/triggers/manual/paths/"
                + "invoke?api-version=2016-06-01&sig=Zm9vYmFyU0lH",
            "https://prod-03.usgovvirginia.logic.azure.us/workflows/9f8e/triggers/manual/paths/"
                + "invoke?api-version=2016-06-01&sig=Zm9vYmFyU0lH",
            "https://env0123.4.environment.api.powerplatform.com/powerautomate/automations/"
                + "direct/workflows/abc123/triggers/manual/paths/invoke?api-version=1&sig=Zm9v",
            "https://env0123.4.environment.api.powerplatform.us/powerautomate/automations/"
                + "direct/workflows/abc123/triggers/manual/paths/invoke?api-version=1&sig=Zm9v",
        ]
        for url in urls {
            XCTAssertEqual(
                r.redactText("POST to \(url) returned 202"),
                "POST to REDACTED_WEBHOOK_URL returned 202", url)
        }
    }

    func testSignatureQueryValueIsRedactedOnAnyHost() {
        let out = DiagnosticRedactor().redactText("GET /invoke?api-version=1&sig=Zm9vYmFyU0lH&x=1")
        XCTAssertFalse(out.contains("Zm9vYmFyU0lH"))
        XCTAssertTrue(out.contains("sig=REDACTED_SIG&x=1"))
    }

    func testWorkspaceTreeListsACSVFolderAsACountOnly() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("jrc-tree-\(UUID().uuidString)")
        // The second as one that could not be put back under its name is kept.
        for name in ["x_csv", "y_csv.recovered-1798158919"] {
            let csv = dir.appendingPathComponent("Generated Reports/\(name)")
            try fm.createDirectory(at: csv, withIntermediateDirectories: true)
            fm.createFile(
                atPath: csv.appendingPathComponent("Secret EA.csv").path, contents: Data())
        }
        defer { try? fm.removeItem(at: dir) }
        let tree = DiagnosticBundleService.buildWorkspaceTree(root: dir, name: "ws", maxDepth: 3)
        XCTAssertTrue(tree.contains("x_csv/"), tree)
        XCTAssertTrue(tree.contains("y_csv.recovered-1798158919/"), tree)
        XCTAssertEqual(tree.components(separatedBy: "1 files").count, 3, tree)
        XCTAssertFalse(tree.contains("Secret EA"), tree)
    }
}
