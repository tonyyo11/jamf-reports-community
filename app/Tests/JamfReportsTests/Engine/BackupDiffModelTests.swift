import XCTest
@testable import JamfReports

final class BackupDiffModelTests: XCTestCase {

    private func payload(_ entries: [(String, String, String, String, String)]) -> Data {
        let objects = entries.map { entry in
            [
                "change": entry.0, "field": entry.1, "name": entry.2,
                "old_value": entry.3, "new_value": entry.4,
                "resource": "patch-titles",
            ]
        }
        return try! JSONSerialization.data(withJSONObject: objects)
    }

    // MARK: - Copy

    /// Copy hides workspace names only in a raw payload that is not JSON, so only that one can
    /// be short of a name when the workspaces folder cannot be read.
    func testOnlyARawPayloadThatIsNotJSONCanBeShortOfAName() throws {
        // A file where the workspaces folder should be: it cannot be listed.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-diff-copy-\(UUID().uuidString)")
        try Data().write(to: root)
        let keys = ["JRC_TEST_WORKSPACES_ROOT", "XDG_CONFIG_HOME"]
        let saved = keys.map { ($0, ProcessInfo.processInfo.environment[$0]) }
        for key in keys { setenv(key, root.path, 1) }
        defer {
            for (key, value) in saved {
                if let value { setenv(key, value, 1) } else { unsetenv(key) }
            }
            try? FileManager.default.removeItem(at: root)
        }
        func listed(summary: Bool, raw: String) -> Bool {
            BackupDiffModel.copyText(
                summary: summary, groups: [], raw: raw, profile: "lab").listed
        }

        XCTAssertTrue(listed(summary: true, raw: "not json"), "the summary hides no name")
        XCTAssertTrue(listed(summary: false, raw: "[]"), "nor does a JSON payload")
        XCTAssertFalse(listed(summary: false, raw: "not json"))
    }

    // MARK: - Leaf diffing

    func testReportsOnlyTheChangedLeaf() {
        let old = #"{"a":1,"b":2,"c":{"d":"x"}}"#
        let new = #"{"a":1,"b":2,"c":{"d":"y"}}"#
        let result = BackupDiffModel.leafChanges(old: old, new: new)
        XCTAssertFalse(result.opaque)
        XCTAssertEqual(result.changes.count, 1)
        XCTAssertEqual(result.changes.first?.path, "c.d")
        XCTAssertEqual(result.changes.first?.old, "x")
        XCTAssertEqual(result.changes.first?.new, "y")
    }

    func testIdenticalValuesProduceNoChanges() {
        let json = #"{"a":1,"b":[1,2,3]}"#
        XCTAssertTrue(BackupDiffModel.leafChanges(old: json, new: json).changes.isEmpty)
    }

    /// The regression that shaped the design: Jamf version lists are
    /// newest-first, so a new release PREPENDS an element. An index-wise diff
    /// reported one added version as hundreds of modified ones.
    func testPrependedArrayElementIsOneAdditionNotAWholeShift() {
        let old = #"{"versions":[{"software_version":"2.0"},{"software_version":"1.0"}]}"#
        let new = #"""
        {"versions":[{"software_version":"3.0"},{"software_version":"2.0"},{"software_version":"1.0"}]}
        """#
        let result = BackupDiffModel.leafChanges(old: old, new: new)
        XCTAssertEqual(result.changes.count, 1, "a prepend must not renumber the tail")
        XCTAssertEqual(result.changes.first?.path, "versions added")
        XCTAssertEqual(result.changes.first?.new, "1: 3.0")
    }

    func testRemovedArrayElementIsReported() {
        let old = #"{"versions":["a","b"]}"#
        let new = #"{"versions":["a"]}"#
        let result = BackupDiffModel.leafChanges(old: old, new: new)
        XCTAssertEqual(result.changes.first?.path, "versions removed")
        XCTAssertEqual(result.changes.first?.old, "1: b")
    }

    func testReorderingAnArrayIsNotAChange() {
        let old = #"{"v":["a","b","c"]}"#
        let new = #"{"v":["c","a","b"]}"#
        XCTAssertTrue(BackupDiffModel.leafChanges(old: old, new: new).changes.isEmpty)
    }

    func testAddedAndRemovedKeysAreDistinguished() {
        let result = BackupDiffModel.leafChanges(old: #"{"a":1}"#, new: #"{"b":2}"#)
        let paths = Set(result.changes.map(\.path))
        XCTAssertTrue(paths.contains("a removed"))
        XCTAssertTrue(paths.contains("b added"))
    }

    /// A short scalar swap (the real case: a package hash algorithm changing)
    /// is perfectly legible as before/after and must NOT be labelled opaque —
    /// that note said "not structured JSON" over a line already showing exactly
    /// what changed.
    func testShortScalarReplacementIsReportedButNotOpaque() {
        let result = BackupDiffModel.leafChanges(old: "SHA3_512", new: "SHA_512")
        XCTAssertFalse(result.opaque)
        XCTAssertEqual(result.changes.count, 1)
        XCTAssertEqual(result.changes.first?.old, "SHA3_512")
        XCTAssertEqual(result.changes.first?.new, "SHA_512")
    }

    func testLongNonJSONValueIsOpaque() {
        let long = String(repeating: "x", count: BackupDiffModel.opaqueValueLength + 1)
        let result = BackupDiffModel.leafChanges(old: "short", new: long)
        XCTAssertTrue(result.opaque, "an unreadable blob still earns the note")
    }

    /// An added or removed object has no before/after. Diffing produced a row
    /// that stated nothing at all; the object's name is the information.
    func testAddedObjectReportsNoChangesAndIsNotOpaque() {
        let result = BackupDiffModel.leafChanges(old: nil, new: nil, change: "added")
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertFalse(result.opaque)
    }

    func testRemovedObjectSkipsTheLeafDiff() {
        let result = BackupDiffModel.leafChanges(
            old: #"{"a":1}"#, new: nil, change: "removed"
        )
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertFalse(result.opaque)
    }

    func testIdenticalNonJSONValuesReportNothing() {
        let result = BackupDiffModel.leafChanges(old: "same", new: "same")
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertFalse(result.opaque)
    }

    func testBooleansRenderAsTrueFalseNotOneZero() {
        let result = BackupDiffModel.leafChanges(old: #"{"f":true}"#, new: #"{"f":false}"#)
        XCTAssertEqual(result.changes.first?.old, "true")
        XCTAssertEqual(result.changes.first?.new, "false")
    }

    func testChangesAreCappedAndFlaggedTruncated() {
        var oldDict: [String: Int] = [:]
        var newDict: [String: Int] = [:]
        for index in 0..<(BackupDiffModel.maxChangesPerItem + 10) {
            oldDict["k\(index)"] = 0
            newDict["k\(index)"] = 1
        }
        let old = String(
            data: try! JSONSerialization.data(withJSONObject: oldDict), encoding: .utf8
        )!
        let new = String(
            data: try! JSONSerialization.data(withJSONObject: newDict), encoding: .utf8
        )!
        let result = BackupDiffModel.leafChanges(old: old, new: new)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.changes.count, BackupDiffModel.maxChangesPerItem)
    }

    // MARK: - Parsing and grouping

    func testParseReturnsNilForNonArrayPayload() {
        XCTAssertNil(BackupDiffModel.parse(Data(#"{"error":"nope"}"#.utf8)))
        XCTAssertNil(BackupDiffModel.parse(Data("Loading source: ./x".utf8)))
    }

    func testParseAcceptsEmptyArray() {
        XCTAssertEqual(BackupDiffModel.parse(Data("[]".utf8))?.count, 0)
    }

    func testObjectsWithIdenticalChangesCollapseIntoOneGroup() throws {
        let old = #"{"versions":["1.0"]}"#
        let new = #"{"versions":["2.0","1.0"]}"#
        let data = payload([
            ("modified", "versions", "Excel", old, new),
            ("modified", "versions", "Outlook", old, new),
            ("modified", "versions", "OneNote", old, new),
        ])
        let items = try XCTUnwrap(BackupDiffModel.parse(data))
        let groups = BackupDiffModel.group(items)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.names, ["Excel", "OneNote", "Outlook"])
    }

    /// Supersedes the pre-tier-2 expectation that a differing value earned its
    /// own card. Same resource, same verb, same field — one card, two lines.
    func testSharedAndUniqueValuesOnOneFieldMergeIntoOneCard() throws {
        let shared = (#"{"versions":["1.0"]}"#, #"{"versions":["2.0","1.0"]}"#)
        let unique = (#"{"versions":["9.0"]}"#, #"{"versions":["9.1","9.0"]}"#)
        let data = payload([
            ("modified", "versions", "Solo", unique.0, unique.1),
            ("modified", "versions", "Excel", shared.0, shared.1),
            ("modified", "versions", "Outlook", shared.0, shared.1),
        ])
        let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups.first?.names, ["Excel", "Outlook", "Solo"])
        XCTAssertEqual(groups.first?.variants.count, 2)
    }

    /// Different verbs never merge, so "140 modified" and "32 added" stay the
    /// two distinct statements they are.
    func testDifferentChangeVerbsStayInSeparateGroups() throws {
        let data = payload([
            ("modified", "hash", "A", #"{"h":"SHA3_512"}"#, #"{"h":"SHA_512"}"#),
            ("added", "hash", "B", "", ""),
        ])
        let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(Set(groups.map(\.change)), ["modified", "added"])
    }

    /// Six patch titles that each gained a DIFFERENT version share a field but
    /// not a value. Tier 1 leaves six cards; tier 2 merges them into one card
    /// with six lines.
    func testSameFieldDifferentValuesMergeIntoOneGroupWithVariants() throws {
        let entries = (1...6).map { index in
            ("modified", "versions", "Title \(index)",
             #"{"versions":["1.0"]}"#, #"{"versions":["2.\#(index)","1.0"]}"#)
        }
        let items = try XCTUnwrap(BackupDiffModel.parse(payload(entries)))
        let groups = BackupDiffModel.group(items)
        XCTAssertEqual(groups.count, 1, "one card, not six")
        XCTAssertEqual(groups.first?.names.count, 6)
        XCTAssertEqual(groups.first?.variants.count, 6, "one line per distinct value")
        XCTAssertTrue(groups.first?.changes.isEmpty == true, "no single shared change")
        XCTAssertEqual(groups.first?.fields, ["versions added"])
    }

    /// A group whose members genuinely share a value must keep reading as
    /// "N objects, one change" — tier 2 must not dissolve it into variants.
    func testSharedValueGroupIsNotConvertedToVariants() throws {
        let old = #"{"versions":["1.0"]}"#
        let new = #"{"versions":["2.0","1.0"]}"#
        let items = try XCTUnwrap(BackupDiffModel.parse(payload([
            ("modified", "versions", "Excel", old, new),
            ("modified", "versions", "Outlook", old, new),
        ])))
        let groups = BackupDiffModel.group(items)
        XCTAssertEqual(groups.count, 1)
        XCTAssertTrue(groups.first?.variants.isEmpty == true)
        XCTAssertEqual(groups.first?.changes.count, 1)
    }

    func testDifferentFieldsStayInSeparateGroups() throws {
        let items = try XCTUnwrap(BackupDiffModel.parse(payload([
            ("modified", "a", "One", #"{"x":1}"#, #"{"x":2}"#),
            ("modified", "b", "Two", #"{"y":1}"#, #"{"y":2}"#),
        ])))
        XCTAssertEqual(BackupDiffModel.group(items).count, 2)
    }

    func testHeadlineCountsObjectsAndResources() throws {
        let data = payload([
            ("modified", "versions", "A", #"{"v":1}"#, #"{"v":2}"#),
            ("modified", "versions", "B", #"{"v":1}"#, #"{"v":3}"#),
        ])
        let items = try XCTUnwrap(BackupDiffModel.parse(data))
        XCTAssertEqual(BackupDiffModel.headline(items), "2 objects changed across 1 resource")
        XCTAssertEqual(BackupDiffModel.headline([]), "No differences")
    }

    // MARK: - Secret redaction

    /// A backup credential rotating is real signal — the row must survive —
    /// but the actual values must never render, in the sheet or the Copy text.
    func testSensitiveLeafValueIsRedactedWhileSiblingSurvives() {
        let old = #"{"password_sha256":"a","name":"safe"}"#
        let new = #"{"password_sha256":"b","name":"safe-still"}"#
        let result = BackupDiffModel.leafChanges(old: old, new: new)
        let redacted = result.changes.first { $0.path == "password_sha256" }
        XCTAssertEqual(redacted?.old, "<redacted>")
        XCTAssertEqual(redacted?.new, "<redacted>")
        let sibling = result.changes.first { $0.path == "name" }
        XCTAssertEqual(sibling?.old, "safe")
        XCTAssertEqual(sibling?.new, "safe-still")
    }

    func testInstitutionalRecoveryKeyIsRedacted() {
        let result = BackupDiffModel.leafChanges(
            old: #"{"institutional_recovery_key":"AAA"}"#,
            new: #"{"institutional_recovery_key":"BBB"}"#
        )
        XCTAssertEqual(result.changes.first?.old, "<redacted>")
        XCTAssertEqual(result.changes.first?.new, "<redacted>")
    }

    /// The suffix catch-all reaches compound key names, case-insensitively,
    /// with `-`/`_` treated the same.
    func testSuffixedSecretKeyIsRedactedCaseInsensitively() {
        let result = BackupDiffModel.leafChanges(
            old: #"{"WiFi-Password":"a"}"#, new: #"{"WiFi-Password":"z"}"#
        )
        XCTAssertEqual(result.changes.first?.old, "<redacted>")
        XCTAssertEqual(result.changes.first?.new, "<redacted>")
    }

    /// The suffix rule reaches nested leaves too — only the last path
    /// component decides sensitivity.
    func testNestedSensitiveKeyIsRedacted() {
        let result = BackupDiffModel.leafChanges(
            old: #"{"wifi":{"psk":"open"}}"#, new: #"{"wifi":{"psk":"closed"}}"#
        )
        let change = result.changes.first { $0.path == "wifi.psk" }
        XCTAssertEqual(change?.old, "<redacted>")
        XCTAssertEqual(change?.new, "<redacted>")
    }

    func testRedactionSurvivesTheCopyPlainTextPath() throws {
        let data = payload([
            ("modified", "auth", "Config",
             #"{"password_sha256":"a"}"#, #"{"password_sha256":"b"}"#),
        ])
        let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
        let text = BackupDiffModel.plainText(groups)
        XCTAssertTrue(text.contains("password_sha256: <redacted> → <redacted>"))
        XCTAssertFalse(
            text.contains(": a →"), "the raw secret value must never appear in Copy text"
        )
    }

    /// A key gaining a secret value is the interesting case (the credential
    /// is now live) — it must redact exactly like a modified leaf.
    func testAddedSensitiveKeyIsRedacted() {
        let result = BackupDiffModel.leafChanges(
            old: #"{"name":"x"}"#, new: #"{"name":"x","password_sha256":"z"}"#
        )
        let added = result.changes.first { $0.path == "password_sha256 added" }
        XCTAssertEqual(added?.new, "<redacted>")
    }

    func testRemovedSensitiveKeyIsRedacted() {
        let result = BackupDiffModel.leafChanges(
            old: #"{"name":"x","password_sha256":"z"}"#, new: #"{"name":"x"}"#
        )
        let removed = result.changes.first { $0.path == "password_sha256 removed" }
        XCTAssertEqual(removed?.old, "<redacted>")
    }

    /// Array elements are opaque blobs to `summarize`/`label` — a dict with no
    /// name/version/id falls back to a raw JSON snippet, which would leak a
    /// secret carried inside an array element wholesale.
    func testSensitiveArrayElementsAreRedactedNotSummarized() {
        let old = #"{"psk":[{"ssid":"Guest"}]}"#
        let new = #"{"psk":[{"ssid":"Guest"},{"ssid":"Staff","value":"hunter2"}]}"#
        let result = BackupDiffModel.leafChanges(old: old, new: new)
        let change = result.changes.first { $0.path == "psk added" }
        XCTAssertEqual(change?.new, "<redacted>")
        XCTAssertFalse((change?.new ?? "").contains("hunter2"))
        XCTAssertFalse((change?.new ?? "").contains("Staff"))
    }

    /// Compound "_key" forms other than the two exact exclusions still redact.
    func testCompoundKeySuffixIsStillRedacted() {
        let result = BackupDiffModel.leafChanges(
            old: #"{"encryption_key":"a"}"#, new: #"{"encryption_key":"b"}"#
        )
        XCTAssertEqual(result.changes.first?.old, "<redacted>")
    }

    /// `product_key` is a real `update-status --scan-failures` field, not a
    /// secret — a bare "key" suffix must not sweep it up.
    func testProductKeyFieldIsNotTreatedAsSensitive() {
        let result = BackupDiffModel.leafChanges(
            old: #"{"product_key":"ABC-123"}"#, new: #"{"product_key":"XYZ-999"}"#
        )
        XCTAssertEqual(result.changes.first?.old, "ABC-123")
        XCTAssertEqual(result.changes.first?.new, "XYZ-999")
    }

    /// A bare "key" leaf is too ambiguous on its own to redact.
    func testBareKeyFieldIsNotTreatedAsSensitive() {
        let result = BackupDiffModel.leafChanges(old: #"{"key":"A"}"#, new: #"{"key":"B"}"#)
        XCTAssertEqual(result.changes.first?.old, "A")
        XCTAssertEqual(result.changes.first?.new, "B")
    }

    func testPlainTextRenderingIncludesPathsAndObjectNames() throws {
        let data = payload([
            ("modified", "general", "Excel", #"{"v":"1"}"#, #"{"v":"2"}"#),
        ])
        let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
        let text = BackupDiffModel.plainText(groups)
        XCTAssertTrue(text.contains("patch-titles"))
        XCTAssertTrue(text.contains("v: 1 → 2"))
        XCTAssertTrue(text.contains("Excel"))
    }
}

// MARK: - Field labels for variant rows

extension BackupDiffModelTests {

    /// "333; 667" could not be told apart without knowing which field each value was for.
    func testVariantPairsAreLabelledOnlyWhenTheCardTouchedSeveralFields() {
        let licenses = BackupDiffModel.Change(path: "used_vpp_licenses", old: "660", new: "667")
        let replaced = BackupDiffModel.Change(path: "", old: "a", new: "b")

        XCTAssertNil(BackupDiffModel.fieldLabel(for: licenses, among: ["used_vpp_licenses"]))
        XCTAssertEqual(
            BackupDiffModel.fieldLabel(
                for: licenses, among: ["remaining_vpp_licenses", "used_vpp_licenses"]),
            "used_vpp_licenses")
        XCTAssertEqual(BackupDiffModel.fieldLabel(for: replaced, among: ["x", "y"]), "(value)")
    }

    /// Both sides survive grouping, so the view can show before → after for a variant.
    func testVariantChangesKeepBothSides() throws {
        let rows = [
            ("modified", "version", "App A", #"{"version":"5.3"}"#, #"{"version":"5.4"}"#),
            ("modified", "version", "App B", #"{"version":"12.3"}"#, #"{"version":"12.4"}"#),
        ].map { entry in
            [
                "change": entry.0, "field": entry.1, "name": entry.2,
                "old_value": entry.3, "new_value": entry.4, "resource": "mac-apps",
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: rows)
        let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))

        let variants = try XCTUnwrap(groups.first?.variants)
        XCTAssertEqual(variants.count, 2)
        XCTAssertEqual(
            Set(variants.flatMap(\.changes).map { "\($0.old ?? "-")>\($0.new ?? "-")" }),
            ["5.3>5.4", "12.3>12.4"])
    }
}

// MARK: - Raw text redaction

extension BackupDiffModelTests {

    private func entries(_ text: String) throws -> [[String: Any]] {
        let data = try XCTUnwrap(text.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
    }

    /// jamf-cli puts the changed object in `old_value`/`new_value` as a JSON string.
    func testRawRedactionMasksCredentialKeysInsideEmbeddedJSON() throws {
        let raw = try String(data: JSONSerialization.data(withJSONObject: [[
            "change": "modified", "field": "settings", "name": "Account", "resource": "accounts",
            "old_value": #"{"password_sha256":"aaaa1111","user":"admin","x":{"api_key":"k1"}}"#,
            "new_value": #"{"password_sha256":"bbbb2222","user":"admin","x":{"api_key":"k2"}}"#,
        ]]), encoding: .utf8) ?? ""
        let out = BackupDiffModel.redactedRawText(raw, profile: nil)
        for secret in ["aaaa1111", "bbbb2222", "k1", "k2"] {
            XCTAssertFalse(out.contains(secret), "\(secret) leaked\n\(out)")
        }
        let entry = try XCTUnwrap(entries(out).first)
        XCTAssertEqual(entry["name"] as? String, "Account")
        let embedded = try XCTUnwrap(entry["new_value"] as? String)
        XCTAssertTrue(embedded.contains(#""password_sha256":"<redacted>""#), embedded)
        XCTAssertTrue(embedded.contains(#""user":"admin""#), embedded)
    }

    func testRawRedactionMasksKeysAtAnyDepthAndInsideArrays() throws {
        let raw = #"""
        [{"resource":"r","items":[{"institutional_recovery_key":"IRK-123","keep":"yes"},
            [{"wifi_password":"hunter2"}]],"token":{"nested":"t0k"}}]
        """#
        let out = BackupDiffModel.redactedRawText(raw, profile: nil)
        for secret in ["IRK-123", "hunter2", "t0k"] {
            XCTAssertFalse(out.contains(secret), "\(secret) leaked\n\(out)")
        }
        XCTAssertTrue(out.contains("\"keep\" : \"yes\""), out)
        XCTAssertEqual(out.components(separatedBy: "<redacted>").count - 1, 3, out)
    }

    func testRawRedactionMasksTheValuesOfACredentialShapedField() throws {
        let raw = #"""
        [{"field":"client_secret","name":"SSO","old_value":"s3cret-a","new_value":"s3cret-b"}]
        """#
        let out = BackupDiffModel.redactedRawText(raw, profile: nil)
        XCTAssertFalse(out.contains("s3cret"), out)
        XCTAssertTrue(out.contains("SSO"), out)
    }

    func testRawRedactionKeepsAnOrdinaryPayloadsStringsAsTheyWere() throws {
        let raw = #"""
        [{"field":"version","name":"App","old_value":"{\"version\":\"5.3\"}",
          "product_key":"PK-1","key":"plain"}]
        """#
        let out = BackupDiffModel.redactedRawText(raw, profile: nil)
        XCTAssertEqual(out, raw, "nothing to mask: the text comes back byte for byte")
        let entry = try XCTUnwrap(entries(out).first)
        XCTAssertEqual(entry["old_value"] as? String, #"{"version":"5.3"}"#)
        XCTAssertEqual(entry["product_key"] as? String, "PK-1")
        XCTAssertEqual(entry["key"] as? String, "plain")
    }

    func testRawRedactionMasksCredentialKeysInTextThatIsNotJSON() throws {
        // A profile payload (plist) and a key: value setting inside a JSON diff value.
        let plist = "<dict><key>Password</key><string>wifi-s3cret</string>"
            + "<key>SSID_STR</key><string>Office</string></dict>"
        let raw = #"[{"field":"payload","old_value":"x","new_value":"\#(plist)"}]"#
        let out = BackupDiffModel.redactedRawText(raw, profile: nil)
        XCTAssertFalse(out.contains("wifi-s3cret"), out)
        XCTAssertTrue(out.contains("Office"), out)

        let text = "smtp:\n  host: mail.example.test\n  password: hunter2-long\napi_token = tok-abc"
        let masked = BackupDiffModel.redactedRawText(text, profile: nil)
        XCTAssertFalse(masked.contains("hunter2-long"), masked)
        XCTAssertFalse(masked.contains("tok-abc"), masked)
        XCTAssertTrue(masked.contains("smtp:"), masked)
    }

    func testRawRedactionFallsBackToTextRedactionForNonJSON() {
        let out = BackupDiffModel.redactedRawText(
            "jamf-cli failed: Authorization: Bearer abcdef1234567890abcdef1234567890",
            profile: nil)
        XCTAssertFalse(out.contains("abcdef1234567890"), out)
        XCTAssertTrue(out.hasPrefix("jamf-cli failed"), out)
        XCTAssertEqual(BackupDiffModel.redactedRawText("", profile: nil), "")
    }

    func testRawRedactionFallbackDropsTheProfilesScopeIDs() {
        let id = "3f2b8c1e-5d4a-4e7b-9c10-a1b2c3d4e5f6"
        var asked: [String] = []
        let out = BackupDiffModel.redactedRawText(
            "[ENVIRONMENT_NOT_FOUND] Environment '\(id)' not found.", profile: "harbor",
            scopeIDs: { asked.append($0); return [id] })
        XCTAssertEqual(asked, ["harbor"])
        XCTAssertFalse(out.contains("3f2b8c1e"), out)
        XCTAssertTrue(out.contains("not found."), out)
    }
}
