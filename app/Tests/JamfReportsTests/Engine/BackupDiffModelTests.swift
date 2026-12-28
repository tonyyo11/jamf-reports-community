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

    /// Text that starts as JSON and does not parse, inside a value and as the whole payload.
    func testRawRedactionNeverPassesOnACredentialInJSONThatDoesNotParse() throws {
        let broken = [
            #"{"password":"hunter2 x","n":1e999}"#, #"{"token":"hunter2 x","n":"#,
            #"{"a":"\ud800","wifi_psk":"hunter2 x"}"#, #"[{"secret":{"a":"b","c":"hunter2 x"}"#,
            #"{password: 'hunter2 x'"#, #"{"field":"client_secret","new_value":"hunter2 x""#,
            #"{"inner":"{\"api_key\":\"hunter2 x\"}""#, #"{"pass\u0077ord":"hunter2 x""#,
            #"{"n":1,","Wi-Fi Password":"hunter2 x""#,
            #"[{"v":"<key>Password</key>\n\t<string>hunter2 x</string>""#,
            #"{"s":"x\nAuthorization: Basic hunter2","n":"#,
        ]
        for text in broken {
            let raw = try String(decoding: JSONSerialization.data(withJSONObject: [[
                "name": "Account", "new_value": text,
            ]]), as: UTF8.self)
            let out = BackupDiffModel.redactedRawText(raw, profile: nil)
            XCTAssertFalse(out.contains("hunter2"), "\(text)\n\(out)")
            XCTAssertTrue(out.contains("Account"), out)
            let whole = BackupDiffModel.redactedRawText(text, profile: nil)
            XCTAssertFalse(whole.contains("hunter2"), "\(text)\n\(whole)")
        }
        // A name's rule takes nothing from the next one's, whichever of them is the short name.
        for text in [
            #"{"password":null,"a":"<key>jamfpass</key><string>","password":"</string>hunter2"}"#,
            #"{"password":null,"a":"<key>jamfpass</key><string>hunter2","password":"x</string>"}"#,
        ] {
            let whole = BackupDiffModel.redactedRawText(text, profile: nil)
            XCTAssertTrue(whole.contains("jamfpass"), whole)
            XCTAssertFalse(whole.contains("hunter2"), whole)
        }
        // The parse keeps one of two equal keys, whichever it is.
        for pair in [#""token":"hunter2","token":null"#, #""token":null,"token":"hunter2""#] {
            for text in ["{\(pair)}", #"[{"name":"A","x":{\#(pair)}}]"#] {
                let out = BackupDiffModel.redactedRawText(text, profile: nil)
                XCTAssertFalse(out.contains("hunter2"), "\(text)\n\(out)")
            }
        }
    }

    /// Text that holds a key and no JSON of its own: masked from the value on, whichever key
    /// comes first on the line.
    func testRawRedactionMasksAKeyAnywhereInALineOfText() throws {
        for text in [
            #"payload {"token":"hunter2 x","b":1}"#, #"payload {"user":"a","password":"hunter2 x"}"#,
            #"payload config = {'user': 'a', 'password': 'hunter2 x'}"#,
            #"payload="{\"user\":\"a\",\"client_secret\":\"hunter2 x\"}""#,
            "payload {\"password\":\n  \"hunter2 x\"}",
            "payload {\n \"token\": {\n  \"value\": \"hunter2 x\"\n }",
            "payload: a\npassword: null, psk: hunter2 x", "payload: a\npassword: null-hunter2 x",
        ] {
            let raw = try String(decoding: JSONSerialization.data(withJSONObject: [["v": text]]),
                                 as: UTF8.self)
            let out = BackupDiffModel.redactedRawText(raw, profile: nil)
            XCTAssertFalse(out.contains("hunter2"), "\(text)\n\(out)")
            XCTAssertTrue(out.contains("payload"), out)
        }
    }

    /// A long run with no break in it, and a line of many keys, are read once: these took
    /// minutes when each character or key started a search of its own.
    func testRawRedactionReadsALongLineOnce() {
        for (start, unit, count) in [
            (#"{\"data\":\""#, "0123456789abcdef", 1 << 14), ("x ", #"\"token\":\"b\","#, 40_000),
            (#"{\"a\":\""#, #"\\"#, 24_000), ("", " ", 60_000),
            // Half of what it was: 400,000 took 11.1 s before the names with a word behind them
            // were read, and 14.4 s with them; 200,000 took 5.6 s and takes 7.8 s.
            ("x ", "//a:b@", 200_000),
            ("", #"-----BEGIN PRIVATE KEY-----\n"#, 20_000), (#"echo \""#, "-H", 60_000),
            (#"echo \""#, "--header", 30_000), ("a", " ", 40_000),
            ("-----BEGIN PRIVATE KEY-----", " ", 400_000),
            ("-----BEGIN PRIVATE KEY-----", #"\\n"#, 200_000),
            ("-----BEGIN PRIVATE KEY-----", #"\\"#, 200_000),
            ("", "-----BEGIN PRIVATE KEY-----          ", 20_000),
        ] {
            assertReadOnce(start, unit, count: count, within: .seconds(10)) {
                _ = BackupDiffModel.redactedRawText(#"[{"v":"\#($0)"}]"#, profile: nil)
            }
        }
        assertReadOnce("a", "_", count: 60_000, within: .seconds(10)) {
            _ = BackupDiffModel.redactedRawText(#"[{"v":"\#($0)1=x"}]"#, profile: nil)
        }
    }

    // MARK: - The Summary, which Copy takes unless Raw is shown

    /// The default copy goes through the rules of the raw one, for values of every form.
    func testTheSummaryAndItsCopyHideWhatTheRawCopyHides() throws {
        func plist(_ value: String) -> String { "<key>Password</key><string>\(value)</string>" }
        let cases: [(field: String, old: String, new: String)] = [
            ("client_secret", "hunter2-a", "hunter2-b"),
            ("payload", plist("hunter2-a"), plist("hunter2-b")),
            ("s", #"{"password":"hunter2-a","#, #"{"password":"hunter2-b","#),
            ("s", #"{"a":[]}"#, #"{"a":[{"password":"hunter2-b"}]}"#),
            ("s", #"{"x":"\#(plist("hunter2-a"))"}"#, #"{"x":"\#(plist("hunter2-b"))"}"#),
            ("s", #"{"token":{"v":"hunter2-a"}}"#, #"{"token":{"v":"hunter2-b"}}"#),
            ("s", #"{"p":{"key":"wifi_password","value":"hunter2-a"}}"#,
             #"{"p":{"key":"wifi_password","value":"hunter2-b"}}"#),
            ("s", #"{"p":{"name":"api_key","values":["hunter2-a"]}}"#,
             #"{"p":{"name":"api_key","values":["hunter2-b"]}}"#),
            ("s", #"{"p":[]}"#, #"{"p":[{"key":"password","value":"hunter2-b"}]}"#),
            ("s", #"{"personalRecoveryKey":"hunter2-a"}"#, #"{"personalRecoveryKey":"hunter2-b"}"#),
            ("s", #"{"passphrase":"hunter2-a"}"#, #"{"passphrase":"hunter2-b"}"#),
            ("s", #"{"sharedKey":"hunter2-a"}"#, #"{"sharedKey":"hunter2-b"}"#),
            ("s", #"{"x_password_sha256":"hunter2-a"}"#, #"{"x_password_sha256":"hunter2-b"}"#),
            ("s", #"{"API Key":"hunter2-a"}"#, #"{"API Key":"hunter2-b"}"#),
            ("s", #"{"p":{"Type":"password","Value":"hunter2-a"}}"#,
             #"{"p":{"Type":"password","Value":"hunter2-b"}}"#),
            ("x", "<password>hunter2-a</password>", "<password>hunter2-b</password>"),
            ("x", "# password: hunter2-a", "# password: hunter2-b"),
        ]
        for (field, old, new) in cases {
            let data = payload([("modified", field, "Object", old, new)])
            let items = try XCTUnwrap(BackupDiffModel.parse(data))
            XCTAssertEqual(items.first?.changes.isEmpty, false, "still a change: \(new)")
            let groups = BackupDiffModel.group(items)
            for summary in [true, false] {
                let copied = BackupDiffModel.copyText(
                    summary: summary, groups: groups, raw: String(decoding: data, as: UTF8.self),
                    profile: nil).text
                XCTAssertFalse(copied.contains("hunter2"), "summary \(summary)\n\(copied)")
                XCTAssertTrue(copied.contains("<redacted>"), copied)
                XCTAssertTrue(copied.contains("Object"), copied)
            }
        }
    }

    /// Whatever development hid by a key's plain spelling stays hidden, and a name that is
    /// ordinary for a yes or no, or for a group of settings, is not for anything else.
    func testAnOrdinaryNameHidesAValueThatIsNot() throws {
        let names = [
            "PassWord", "userPassWord", "open_firmware_efi_password", "is_private_key",
            "has_api_key", "rotateRecoveryLockPassword",
        ]
        for name in names {
            let object = #"{"\#(name)":"hunter2-%"}"#
            for (field, value) in [("s", object), (name, "hunter2-%")] {
                let data = payload([(
                    "modified", field, "Object", value.replacingOccurrences(of: "%", with: "a"),
                    value.replacingOccurrences(of: "%", with: "b"))])
                let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
                for summary in [true, false] {
                    let copied = BackupDiffModel.copyText(
                        summary: summary, groups: groups,
                        raw: String(decoding: data, as: UTF8.self), profile: nil).text
                    XCTAssertFalse(copied.contains("hunter2"), "\(field) \(name)\n\(copied)")
                    XCTAssertTrue(copied.contains("<redacted>"), copied)
                }
            }
        }
        for line in names.map({ "\($0) = hunter2" }) + [
            #""is_private_key": "hunter2""#, #"password: null, "hunter2""#,
            #"password: null, "note": "psk=hunter2""#,
            "\"password\": \"a\", \"token\": {\n \"value\": \"hunter2\"\n}",
            "password: null\u{2028}hunter2", "password: null }\u{85}hunter2",
            "password: null\u{B}hunter2", "\"password\":\n\"password\" = \"a\u{2028}hunter2\"",
        ] {
            let raw = try String(decoding: JSONSerialization.data(
                withJSONObject: [["v": "payload\n" + line]]), as: UTF8.self)
            let out = BackupDiffModel.redactedRawText(raw, profile: nil)
            XCTAssertFalse(out.contains("hunter2"), "\(line)\n\(out)")
            XCTAssertTrue(out.contains("payload"), out)
        }
        let twice = #"{"p":"x","p":"<key>Password</key><string>hunter2</string>"}"#
        XCTAssertFalse(BackupDiffModel.redactedRawText(twice, profile: nil).contains("hunter2"))
        for json in [#"{"hasRecoveryKey":false,"os":15}"#, #"{"has_api_key": "No", "os":15}"#,
                     #"{"has_api_key":" no ","os":15}"#,
                     #"{"open_firmware_efi_password":{"of_mode":"command"},"os":15}"#] {
            let raw = try String(decoding: JSONSerialization.data(
                withJSONObject: [["old_value": json]]), as: UTF8.self)
            XCTAssertEqual(BackupDiffModel.redactedRawText(raw, profile: nil), raw)
            XCTAssertEqual(BackupDiffModel.redactedRawText(json, profile: nil), json)
        }
        for line in ["has_api_key: true", #""rotateRecoveryLockPassword": false,"#] {
            let raw = try String(decoding: JSONSerialization.data(
                withJSONObject: [["v": "payload\n" + line]]), as: UTF8.self)
            XCTAssertEqual(BackupDiffModel.redactedRawText(raw, profile: nil), raw)
        }
    }

    /// Spellings the raw copy hid before its rules were rewritten, in each form a changed value
    /// takes. A later rewrite must keep every one hidden, in the Summary too: take a name out only
    /// when it is shown on purpose.
    func testEverySpellingHiddenSoFarStaysHidden() throws {
        let names = [
            "password", "PassWord", "passWord", "userPassWord", "wifi_password", "SECRET",
            "client-secret", "client_secret", "is_secret", "token", "authToken", "access_token",
            "hasToken", "network_psk", "pat", "API_KEY", "api_key", "apikey", "encryption_key",
            "private_key", "is_private_key", "has_api_key", "password_sha256", "authorization",
            "rotate_recovery_lock_password", "rotateRecoveryLockPassword",
            "open_firmware_efi_password", "openFirmwareEfiPassword",
        ]
        let quoted = #""hunter2-%""#
        let forms: [(field: String, value: String)] = [
            ("s", #"{"NAME":VALUE}"#), ("s", #"{"a":{"b":[{"NAME":VALUE}]}}"#),
            ("s", "payload\nNAME: VALUE"), ("s", "payload\nNAME = VALUE"),
            ("s", "payload\n  - NAME : VALUE"), ("s", "payload\n\"NAME\": VALUE,\n\"z\": 1"),
            ("s", "<key>NAME</key><string>hunter2-%</string>"), ("NAME", "hunter2-%"),
            // A word for yes or no, or nothing, that more follows.
            ("s", "payload\nNAME: true, VALUE"), ("s", "payload\nNAME: null, VALUE"),
            ("s", "payload\n\"NAME\": \"no\" VALUE"), ("s", #"{"NAME":"no, hunter2-%"}"#),
            ("s", "payload\nNAME: yes" + String(repeating: " ", count: 60) + "VALUE"),
            ("s", "<key>NAME</key><string>no, hunter2-%</string>"), ("NAME", "no, hunter2-%"),
            ("s", "payload\nNAME: {\"a\":1}" + String(repeating: " ", count: 60) + "VALUE"),
            ("s", #"{"NAME":["hunter2-%"]}"#), ("s", #"{"NAME":471100%}"#),
        ]
        for name in names {
            for form in forms {
                let value = form.value.replacingOccurrences(of: "NAME", with: name)
                    .replacingOccurrences(of: "VALUE", with: quoted)
                let data = payload([(
                    "modified", form.field == "NAME" ? name : form.field, "Object",
                    value.replacingOccurrences(of: "%", with: "1"),
                    value.replacingOccurrences(of: "%", with: "2"))])
                let items = try XCTUnwrap(BackupDiffModel.parse(data))
                XCTAssertEqual(items.first?.changes.isEmpty, false, "\(name) in \(form.value)")
                let groups = BackupDiffModel.group(items)
                for summary in [true, false] {
                    let copied = BackupDiffModel.copyText(
                        summary: summary, groups: groups,
                        raw: String(decoding: data, as: UTF8.self), profile: nil).text
                    XCTAssertFalse(
                        copied.contains("hunter2") || copied.contains("4711"),
                        "\(name) in \(form.value)\n\(copied)")
                    XCTAssertTrue(copied.contains("Object"), copied)
                }
            }
        }
    }

    /// Each form below is hidden in both views, and the lines around it and ordinary commands are
    /// not. A later rewrite must keep each of the first list hidden.
    func testAScriptsPasswordsAreHiddenAndItsOtherLinesAreNot() throws {
        let hidden = [
            "export API_PASSWORD=@", "local apiPassword=\"@\"", "readonly API_TOKEN='@'",
            "declare -r password=@", "typeset -x DB_SECRET=@", "env API_PASSWORD=@ /bin/x",
            "curl -u 'admin:@' https://x.example.com", "curl -su admin:@ https://x",
            "curl --user \"api:@\" https://x", "curl -H \"Authorization: Basic @\" https://x",
            "curl -H 'X-Auth-Token: @' https://x", "curl --header \"X-API-Key: @\"",
            "Authorization: Bearer @", "apiPass=\"@\"", "adminPwd=@", "jamfpass=@", "JAMF_PW='@'",
            "pass=@", "if true; then password=\"@\"; fi", "user=a password=@ next",
            "$1 && dbpass=@", "tool --password @ --x", "tool --password=@",
            "tool --client-secret '@'", "https://x.example.com/?token=@&y=1",
            "tool --password \\\n  @", "tool --password=\\\n@",
            "sysadminctl -addUser a -password @",
            "tool -adminPassword @", "dscl . -passwd /Users/a @", "openssl enc -pass pass:@",
            "open https://admin:@@x.example.com/", "mount_smbfs //admin:@@srv.example.com/share /m",
            "private_key=\"-----BEGIN PRIVATE KEY-----\n@\n@\n-----END PRIVATE KEY-----\"",
            "pw=@", "PW='@'", "API_PASSWORD1=@", "password2=@", "password+=\"@\"",
            "os.environ[\"API_PASSWORD\"] = \"@\"", "config['password']='@'",
            "if x: password = \"@\"", "x=${API_PASSWORD:-@}", "apiPass=\"${4:-@}\"",
            "curl -u \"jamf admin:@\" https://x", "curl -u svc+api:@ https://x",
            "curl -uadmin:@ https://x", "adminPwd=\"$PWD @\"", "adminPwd=$(pwd)@", "password_2=@",
            "password-3: @", "smb://admin:hun\u{1}@@srv/x", "openssl rsa -passin pass:@",
            "curl --oauth2-bearer @ https://x", "<password>@\\</password>",
            "h=\"Authorization: Bearer @\"", "tool --password \\\r\n  @",
            "tool --password \\\n  \\\n  @", "curl --proxy-user admin:@ https://x",
            "curl --user=admin:@ https://x", "openssl rsa -passout pass:@",
            "curl --header=\"X-API-Key: @\" https://x", "tool --password -1@",
            "curl -sH \"X-Auth-Token: @\" https://x", "x -H \\\"X-API-Key: @\\\" y",
            "curl --proxy-header 'X-Auth-Token: @' https://x",
            "x=${API_PASSWORD:=@}", "x=${API_PASSWORD-@}",
            "k=\"-----BEGIN PRIVATE KEY-----\\\nMIIEowIBAAKCAQEAhunter2hunter2",
            "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEAhunter2hunter2",
        ]
        let shown = [
            "date -u +%H:%M:%S", "date -u \"+%Y-%m-%dT%H:%M:%SZ\"", "PWD=/tmp/x", "OLDPWD=/tmp/x",
            "bypass=1", "gatekeeperBypass=on", "pass=3", "id -u admin", "sudo -u root /bin/ls",
            "tool -u https://x.example.com:8443/a", "compass=north", "passwordLength=12",
            "tool --password-file /tmp/x", "MIN_PASS_LENGTH=8", "firstPass=true",
            "for u in a:b; do",
            "date -u '+%F %H:%M'", "LastPass=installed", "KeePass=2.53", "startPwd=$(pwd)",
            "MYPWD=\"$PWD\"", "startPwd=${PWD}",
            "startPwd=$OLDPWD", "overpass=north", "surpass=x", "multipass=x",
            "rsync -u srv:/share/x /y", "docker run -u 501:20 image",
            "tool --no-password admin", "hash=sha256", "http://x.example.com:8080/a",
            "//srv.example.com/share", "key=abc", "--token-count 5", "x=${HOME:-/tmp}",
            "if grep -q -- \"-----BEGIN PRIVATE KEY-----\" \"$f\"; then",
            "if [[ \"$password\" == \"\" ]]; then", "[ \"$password\" = '' ] && exit",
        ]
        for (lines, isHidden) in [(hidden, true), (shown, false)] {
            for line in lines {
                func script(_ secret: String, _ end: String) -> String {
                    // "@@" is a secret and the sign after it, U+0001 the sign alone.
                    let filled = line.replacingOccurrences(of: "@@", with: "\(secret)\u{1}")
                        .replacingOccurrences(of: "@", with: secret)
                        .replacingOccurrences(of: "\u{1}", with: "@")
                    return "#!/bin/zsh\n\(filled)\n\(end)"
                }
                let data = payload([(
                    "modified", "script_contents", "Object", script("hunter2-a", "exit 0"),
                    script("hunter2-b", "exit 1"))])
                let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
                for summary in [true, false] {
                    let copied = BackupDiffModel.copyText(
                        summary: summary, groups: groups,
                        raw: String(decoding: data, as: UTF8.self), profile: nil).text
                    XCTAssertFalse(copied.contains("hunter2"), "\(line)\n\(copied)")
                    XCTAssertEqual(copied.contains("<redacted>"), isHidden, "\(line)\n\(copied)")
                    XCTAssertTrue(copied.contains("exit 1"), "the rest of it: \(line)\n\(copied)")
                }
            }
        }
    }

    /// The rules for names see the text as it came: looking for private keys takes no name and no
    /// value away from them.
    func testAPrivateKeyMarkTakesNothingFromTheOtherRules() throws {
        let begin = "-----BEGIN PRIVATE KEY-----"
        let end = "-----END PRIVATE KEY-----"
        let line = String(repeating: "MIIEowIBAAKCAQEA", count: 4)
        for text in [
            "-----BEGIN RSA PRIVATE KEY-----\nDistributionPointPassword: hunter2",
            "echo \(begin)\nDistributionPointPassword=\"hunter2\"",
            "\(begin)\nDistributionPointPassword = hunter2-a",
            "<password>hunter2 \(begin)\(line)\(end)</password>",
            "<password>\(begin)\(line)\(end) hunter2</password>",
            "<password>\(begin)\n\(line)\nhunter2</password>",
            "<key>Password</key><string>hunter2 \(begin)\n\(line)\n\(end)</string>",
            "\(begin)\n\"password\":\n\(end) hunter2",
            // A short name takes nothing from the plain ones, and they nothing from it.
            "<jamfpass>\"token\":</jamfpass> hunter2",
            "<jamfpass>hunter2 \"token\":x</jamfpass>",
            "\"secret\": \"jamfpass\":\nexport token=\\\nhunter2",
            "<jamfpass>${API_PASSWORD:-\"secret\": ,</string>hunter2:",
            // The key's own lines, where another rule has taken its BEGIN line.
            "private_key=\"\(begin)\nhunter2-hunter2\nhunter2==\n\(end)\"",
            "private_key=\"\(begin)\nMIIEowIBAAKCAQEAhunter2\nhunter2==\"",
            "private_key=\(begin)\nProc-Type: 4,ENCRYPTED\n\nMIIEowIBAAKCAQEAhunter2",
            "PRIVATE_KEY=\"\(begin)\n\(line)\nMIIEowIBAAKCAQEAhunter2\(end)\"",
            // Cut off with empty lines in it, and written as a list.
            "echo \(begin)\n\n\(line)\n\nMIIEowIBAAKCAQEAhunter2",
            "K=(\n\"\(begin)\"\n\"\(line)\"\n\"MIIEowIBAAKCAQEAhunter2\"\n)",
            // Cut off, with the body from the BEGIN line on.
            "echo \(begin)\(line)\n\(line)\nMIIEowIBAAKCAQEAhunter2",
            "echo \(begin) \(line)hunter2\nMIIEowIBAAKCAQEAhunter2",
            // What stands behind a key's lines, and a header behind other text.
            "x=${API_PASSWORD:-\(begin)\n\(line) hunter2", "x-H  X-Auth-Token: hunter2",
            // Cut off on the BEGIN line, and one key right behind another.
            "echo \(begin)\(line)hunter2", "echo \"\(begin)\\n\(line)hunter2\\n",
            "echo \(begin)\(line)hunter2\(begin)'\(end)",
            // A last line of which a rule for names took the end, and other line ends.
            "private_key=\"\(begin)\n\(line)\nhunter2+hunter2/Token==\"",
            "echo \"\(begin)\r\n\(line)\r\nMIIEowIBAAKChunter2/apiKey==\" > key",
        ] {
            let script = "#!/bin/zsh\n\(text)\nfi\nexit "
            for copied in try copies(script + "0", script + "1") {
                XCTAssertFalse(copied.contains("hunter2"), "\(text)\n\(copied)")
                XCTAssertTrue(copied.contains("exit 1"), "the rest of it: \(text)\n\(copied)")
                XCTAssertTrue(copied.contains("fi"), "the rest of it: \(text)\n\(copied)")
            }
        }
    }

    /// What looks like a name inside a hidden value takes nothing that stands after its tag or its
    /// address, and an option that ends in a small h is no header.
    func testAHiddenPartHidesNothingAfterItsEnd() throws {
        for text in [
            "<password>hunter2 token=y</password><name>Office</name>",
            "<password>hunter2Token==</password><name>Office</name>",
            "<key>ClientSecret</key><string>{\"token\": {\"a\":\"hunter2\"}}</string>\n"
                + "<name>Office</name>",
            "curl \"https://api:${JAMF_TOKEN:-hunter2}@jamf.example.com/a\" -o Office",
            "curl https://api:hunter2Pw==@host/a -o Office", "grep -oh 'Token: [^ ]*' Office",
        ] {
            for copied in try copies("", text) {
                XCTAssertFalse(copied.contains("hunter2"), copied)
                XCTAssertTrue(copied.contains("Office"), copied)
            }
        }
    }

    /// Nor does it take a value from the names outside: a list that opened before the tag, and a
    /// name behind one that opened inside it.
    func testAHiddenTagTakesNothingFromTheNamesOutsideIt() throws {
        for text in [
            "password: x, \"adminPwd\": [ \"<pw>a\nb</pw>\",\n\"hunter2\" ]",
            "<password>x \"pw\": [</password>\npassword: \"adminPwd\": {\nhunter2",
        ] {
            for copied in try copies("", text) {
                XCTAssertFalse(copied.contains("hunter2"), copied)
            }
        }
    }

    /// An answer that is not JSON goes through the rules for logs afterwards. They find a value on
    /// the line after its name, and what is hidden on the first line takes no name from them. Nor
    /// does a mark stand where one of them counts on the word another has written.
    func testTextThatIsNotJSONKeepsHiddenWhatTheRulesForLogsHide() {
        for text in [
            "mysql --password x; echo password:\nhunter2", "curl -u a:b # password:\nhunter2",
            "Authorization: Basic\nhunter2hunter2hunter2", "x --password =\nhunter2",
            "Authorization: api_key\n=hunter2hunter2",
            "mysql --password x; echo token:\nhunter2hunter2",
            "mysql --password x --notify\nhttps://h.example.com/hunter2",
            "mysql --password x\nBearer abcdefghijklmnopqrst hunter2hunter2hunter2",
            "Bearer hunter2Pw=abcdefghijklmnopqrst",
            // One part hidden for these rules takes a name from the next of them.
            "x --password =client_id</pw>access_token \n=--notify client_secret{hunter2hunter2",
            // Behind a tag that ends in the name: the value is what stands there.
            "<pw>password: </pw>hunter2hunter2", "<pw>--notify=</pw></string>hunter2hunter2",
            // A value may begin with the sign a tag begins with.
            "<pw>password: </pw><hunter2hunter2", "<pw>password: </pw>x<hunter2hunter2",
            "🔑 mysql --password x; echo password:\nhunter2",
            "curl -u a:b password:\ntoken:\npassword:\ntoken:\npassword:\nhunter2hunter2",
        ] {
            let copied = BackupDiffModel.redactedRawText("Error\n\(text)\nend", profile: nil)
            XCTAssertFalse(copied.contains("hunter2"), copied)
            XCTAssertTrue(copied.hasPrefix("Error\n") && copied.hasSuffix("\nend"), copied)
        }
        // What a tag or an address closes takes nothing that stands behind it.
        for text in [
            "<password>hunter2 token=x</password><name>Office</name>",
            "<password>api_key: hunter2hunter2</password><name>Office</name>",
            "<password>x password:</password><name>Office</name>",
            "<password>x password:</password><name/><!--Office--></b>",
            "<password>x password:</password><_x>Office</_x>",
            "<pw>password: </pw><hunter2hunter2 Office",
            "curl https://api:token=hunter2hunter2@host/a -o Office",
        ] {
            let copied = BackupDiffModel.redactedRawText("Error\n\(text)\nend", profile: nil)
            XCTAssertFalse(copied.contains("hunter2"), copied)
            XCTAssertTrue(copied.contains("Office"), copied)
        }
        XCTAssertEqual(
            BackupDiffModel.redactedRawText(
                "🔑 mysql --password x; echo token:\nhunter2hunter2 is wrong\nend", profile: nil),
            "🔑 mysql --password <redacted>\n<redacted> is wrong\nend", "and no more")
    }

    /// However long a name is, its last word says that a password follows.
    func testALongNameIsReadToItsEnd() throws {
        for count in [99, 100, 101, 201, 1000] {
            let name = String(repeating: "a", count: count)
            for line in [
                "export \(name)_password=hunter2", "tool --\(name)-password hunter2",
                "curl -H \"\(name)-token: hunter2\"",
            ] {
                for copied in try copies("", line) {
                    XCTAssertFalse(copied.contains("hunter2"), "\(count): \(line.suffix(30))")
                }
            }
        }
    }

    /// A script that only names the mark holds no key: the lines after it stay readable.
    func testAScriptThatLooksForAPrivateKeyStaysReadable() throws {
        let script = """
            if grep -q -- "-----BEGIN PRIVATE KEY-----" "$f"; then
            /usr/local/bin/jamfAAD
            /usr/bin/security find-certificate -a
            fi
            # looks for -----BEGIN PRIVATE KEY----- in the file
            configurationProfileName
            grep -q "-----BEGIN PRIVATE KEY-----" "$f"
            /Applications/Utilities/ToolsForAdministrators/bin/startTheTool
            exit\u{20}
            """
        for copied in try copies(script + "0", script + "1") {
            XCTAssertFalse(copied.contains("<redacted>"), copied)
        }
        let key = String(repeating: "MIIEowIBAAKCAQEA", count: 4)
        let after = "echo -----BEGIN PRIVATE KEY-----\n\(key)==\nconfigurationProfileName\nexit "
        for copied in try copies(after + "0", after + "1") {
            XCTAssertFalse(copied.contains(key))
            XCTAssertTrue(copied.contains("configurationProfileName"), "padding ends a key")
        }
    }

    /// A long run does not change what is hidden after it.
    func testALongRunDoesNotEndTheMaskingOfWhatFollows() throws {
        for (unit, line) in [
            (",", "password: hunter2"), ("a", "if x; then export PASSWORD=hunter2"),
            ("a", "curl -H \"X-Auth-Token: hunter2\""), ("a", "x=${DB_TOKEN:-hunter2}"),
        ] {
            let long = String(repeating: unit, count: 300_000)
            let run = "a: null\(long)\nx -H a=null\(long) ${\(long)"
            for copied in try copies("", "\(run)\n\(line)") {
                XCTAssertFalse(copied.contains("hunter2"), line)
            }
        }
    }

    /// A key is found by its lines, however many there are.
    func testAPrivateKeyOfAnyLengthIsHidden() throws {
        let body = String(repeating: "hunter2A", count: 1 << 17)
        for text in [
            "-----BEGIN PRIVATE KEY-----\(body)-----END PRIVATE KEY-----",
            "-----BEGIN PRIVATE KEY-----\n\(body)",
        ] {
            for copied in try copies("", text) { XCTAssertFalse(copied.contains("hunter2")) }
        }
    }

    /// A key that is cut off is found on the line of its BEGIN, whatever number of blanks and
    /// written-out line ends stands before it, with the lines and headers that follow.
    func testACutOffPrivateKeyIsFoundBehindAnyGap() throws {
        let begin = "-----BEGIN PRIVATE KEY-----"
        let body = "MIIEowIBAAKCAQEAhunter2MIIEowIBAAKCAQEAx"
        XCTAssertEqual(body.count, 40)
        let gaps = [
            "", "    ", "     ", String(repeating: " ", count: 60), "\t\t\t\t\t\t",
            #"\n\n\n\n\n"#, #"\r\n\r\n\r\n"#, #"\t"#, #"\\n"#, " \t\\n \\\\r\\n  ",
        ]
        for gap in gaps {
            for text in [
                "\(begin)\(gap)\(body)", "\(begin)\(gap)/\(body)",
                "\(begin)\(gap)\(body)\nQIDAQABhunter2AoI",
                "\(begin)\(gap)\(body)\nProc-Type: 4,ENCRYPTED\nDEK-Info: AES\n\n\(body)",
            ] {
                for copied in try copies("", "\(text)\nexit 1") {
                    XCTAssertFalse(copied.contains("hunter2"), "\(text)\n\(copied)")
                    XCTAssertTrue(copied.contains("exit 1"), "\(text)\n\(copied)")
                }
            }
            // One letter less is a word, not a key, also where the text ends behind it.
            for end in ["\nexit 1", ""] {
                for copied in try copies("", "echo \(begin)\(gap)\(body.dropLast())\(end)") {
                    XCTAssertTrue(copied.contains("hunter2"), "\(gap)\n\(copied)")
                }
            }
            for copied in try copies("", "echo \(begin)\(gap)\(body)") {
                XCTAssertFalse(copied.contains("hunter2"), "\(gap)\n\(copied)")
            }
        }
        for (gap, count) in [(" ", 2_000_000), (#"\n"#, 1_000_000)] {
            let long = String(repeating: gap, count: count)
            for copied in try copies("", "\(begin)\(long)\(body)\nexit 1") {
                XCTAssertFalse(copied.contains("hunter2"), "\(count) times \(gap)")
            }
        }
    }

    /// What only looks like a key behind the mark, or like its header, stays readable.
    func testWhatIsNoKeyBehindTheMarkStaysReadable() throws {
        let begin = "-----BEGIN PRIVATE KEY-----"
        let body = String(repeating: "MIIEowIBAAKCAQEA", count: 4)
        for text in [
            "grep -q -- \"\(begin)\" \"$f\" || echo \"no key was found in this file, Office\"",
            #"\#(begin)\d/usr/local/bin/startTheToolForAdministratorsNowOffice"#,
            "\(begin)\n\(body)\necho Note: done\n/Applications/Utilities/startTheToolOffice",
        ] {
            for copied in try copies("", "\(text)\nexit 1") {
                XCTAssertTrue(copied.contains("Office"), "\(text)\n\(copied)")
            }
        }
    }

    /// The name that a second key is the value of is no line of a cut-off key before it: what
    /// stands behind the second one goes by that name.
    func testTheNameOfASecondKeyIsNoLineOfTheFirst() throws {
        let begin = "-----BEGIN PRIVATE KEY-----"
        let body = String(repeating: "MIIEowIBAAKCAQEA", count: 4)
        for gap in ["", "      "] {
            for name in [
                "password=\"", "clientCertificatePassword='", "jamfProServicePassword = ",
                "jamfProServicePassword: \"",
            ] {
                let text = "\(begin)\(gap)\(body)\n\(name)\(begin)\n\(body) hunter2\nexit 1"
                for copied in try copies("", text) {
                    XCTAssertFalse(copied.contains("hunter2"), "\(text)\n\(copied)")
                    XCTAssertTrue(copied.contains("exit 1"), "\(text)\n\(copied)")
                }
            }
        }
        // A line that ends like such a name is still the key's: one with no next key behind it,
        // one further up, one with nothing between the two, and one as long as a key's.
        // So is one that ends like another name.
        let line = "MIIEowIBAAKCAQEAhunter2MIIEowIBAAKaPw"
        for text in [
            "\(begin)\n\(body)\n\(line)=", "\(begin)\n\(body)\n\(line)=\n\(begin)\n\(body)",
            "\(begin)\n\(body)\n\(line)\(begin)\n\(body)",
            "\(begin)\n\(body)\nMIIEow\(line)=\(begin)\n\(body)",
            "\(begin)\n\(body)\nQIDAQABhunter2=\(begin)\n\(body)",
        ] {
            for copied in try copies("", text) {
                XCTAssertFalse(copied.contains("hunter2"), "\(text)\n\(copied)")
            }
        }
    }

    /// What Copy takes, from the Summary and from Raw, for one changed text.
    private func copies(_ old: String, _ new: String) throws -> [String] {
        let data = payload([("modified", "s", "Object", old, new)])
        let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
        return [true, false].map {
            let copied = BackupDiffModel.copyText(
                summary: $0, groups: groups, raw: String(decoding: data, as: UTF8.self),
                profile: nil).text
            XCTAssertTrue(copied.contains("Object"), "a copy that lost the diff hides everything")
            return copied
        }
    }

    /// One part of the masking each, where no other part hides the same value.
    func testEachPartOfTheMaskingHoldsOnItsOwn() throws {
        let far = String(repeating: "x", count: 80)
        for (old, new) in [
            // Only the new side says what the value is.
            (#"{"p":{"name":"motd","value":"plain"}}"#,
             #"{"p":{"name":"wifi_password","value":"hunter2"}}"#),
            (#"{"p":{"name":"wifi_password","value":"hunter2"}}"#,
             #"{"p":{"name":"motd","value":"plain"}}"#),
            // The sign that ends the password stands past the part of an added item that is shown.
            (#"{"p":[]}"#, #"{"p":[{"u":"https://admin:hunter2\#(far)@x.example.com"}]}"#),
            (#"{"admin_passwd":"hunter2"}"#, #"{"admin_passwd":"plain"}"#),
            (#"{"p":{"setting":"wifi_password","value":"hunter2"}}"#,
             #"{"p":{"setting":"wifi_password","value":"plain"}}"#),
        ] {
            for copy in try copies(old, new) {
                XCTAssertFalse(copy.contains("hunter2"), "\(new)\n\(copy)")
            }
        }
        // A shell test is no JSON: its lines are masked one by one, and the rest stays.
        let test = "[[ -f /tmp/x ]] || exit 1\npassword=hunter2\necho "
        for copy in try copies(test + "one", test + "two") {
            XCTAssertFalse(copy.contains("hunter2"), copy)
            XCTAssertTrue(copy.contains("echo two"), copy)
        }
    }

    /// A secret that did not change is no change.
    func testAHiddenValueThatStayedTheSameIsNotListed() {
        let changes = BackupDiffModel.leafChanges(
            old: #"{"password":"hunter2","n":1}"#, new: #"{"password":"hunter2","n":2}"#).changes
        XCTAssertEqual(changes.map(\.path), ["n"])
    }

    /// The same key in two secret objects is two changes, each named by its field.
    func testHiddenObjectsKeepTheirFields() throws {
        let data = payload([
            ("modified", "client_secret", "A", #"{"value":"a","n":1}"#, #"{"value":"b","n":1}"#),
            ("modified", "bind_password", "A", #"{"value":"a"}"#, #"{"value":"b","at":"c"}"#),
            ("modified", "general", "A", #"{"value":"a"}"#, #"{"value":"b"}"#),
            ("modified", "psk", "A", #"{"psk":"a"}"#, #"{"psk":"b","psk2":"c"}"#),
        ])
        let items = try XCTUnwrap(BackupDiffModel.parse(data))
        XCTAssertEqual(
            items.map { $0.changes.map(\.path) },
            [["client_secret.value"], ["bind_password.at added", "bind_password.value"], ["value"],
             ["psk", "psk.psk2 added"]], "a path that is the field says it once")
        XCTAssertEqual(items[2].changes.first?.old, "a", "an ordinary object is shown as before")
        XCTAssertFalse(
            items.prefix(2).flatMap(\.changes).contains { ($0.old ?? $0.new) != "<redacted>" })
    }

    /// Values that read as JSON on their own, and lists, are named by their field as well.
    func testHiddenNumbersAndListsKeepTheirFields() throws {
        let data = payload([
            ("modified", "client_secret", "A", "1234", "5678"),
            ("modified", "bind_password", "B", "1111", "2222"),
            ("modified", "psk", "C", "[]", "[1]"),
            ("modified", "api_key", "D", "[]", "[2]"),
        ])
        let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
        XCTAssertEqual(groups.count, 4)
        let text = BackupDiffModel.plainText(groups)
        XCTAssertTrue(text.contains("client_secret: <redacted> → <redacted>"), text)
        XCTAssertTrue(text.contains("bind_password: <redacted> → <redacted>"), text)
        XCTAssertTrue(text.contains("psk added: — → <redacted>"), text)
        XCTAssertTrue(text.contains("api_key added: — → <redacted>"), text)
    }

    /// The raw copy masks an object's name by the same rules.
    func testTheSummaryMasksASettingWrittenAsAName() throws {
        let data = payload([("modified", "s", "Password: hunter2", #"{"a":1}"#, #"{"a":2}"#)])
        let text = BackupDiffModel.plainText(
            BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data))))
        XCTAssertFalse(text.contains("hunter2"), text)
        XCTAssertTrue(text.contains("Password: <redacted>"), text)
    }

    /// Two hidden values of different fields stay two changes, each named; a change inside the
    /// hidden part is one, and does not read as "nothing changed".
    func testHiddenChangesKeepTheirFields() throws {
        let data = payload([
            ("modified", "client_secret", "A", "hunter2-a", "hunter2-b"),
            ("modified", "bind_password", "B", "hunter2-c", "hunter2-d"),
            ("modified", "script", "C", "x \"token\": {\none", "x \"token\": {\ntwo"),
        ])
        let groups = BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data)))
        XCTAssertEqual(groups.count, 3)
        let text = BackupDiffModel.plainText(groups)
        for field in ["client_secret", "bind_password", "script"] {
            XCTAssertTrue(text.contains("\(field): <redacted> → <redacted>"), text)
        }
    }

    /// Names in the committed fixtures, the documented jamf-cli shapes and Jamf Pro objects that
    /// hold a word of a credential and are none: an admin reads these in a diff.
    func testOrdinarySettingsWithACredentialsWordInTheirNameAreShown() {
        for name in [
            "tokenExpirationDate", "tokenExpiration", "tokenExpirationDisabled",
            "accessTokenLifetimeSeconds", "bootstrapTokenAllowed", "bootstrapTokenEscrowedStatus",
            "passwordMinLength", "passwordMaxAge", "passwordHistoryDepth", "lastPasswordChange",
            "passwordRequireAlphanumeric", "recoveryLockPasswordType", "keyUsage", "key_type",
            "keystoreFileName", "productKey", "groupRdnKey", "passcodePresent", "secretExists",
            "force_password_change",
        ] {
            let change = BackupDiffModel.leafChanges(
                old: #"{"\#(name)":"one"}"#, new: #"{"\#(name)":"two"}"#).changes.first
            XCTAssertEqual(change?.old, "one", name)
            XCTAssertEqual(change?.new, "two", name)
        }
        for name in ["rotateRecoveryLockPassword", "hasRecoveryKey", "has_api_key"] {
            for (old, new) in [("false", "true"), (#""No""#, #""Yes""#)] {
                let change = BackupDiffModel.leafChanges(
                    old: #"{"\#(name)":\#(old)}"#, new: #"{"\#(name)":\#(new)}"#).changes.first
                XCTAssertEqual(change?.new, new.replacingOccurrences(of: "\"", with: ""), name)
            }
        }
        let firmware = BackupDiffModel.leafChanges(
            old: #"{"open_firmware_efi_password":{"of_mode":"none","of_password":"a"}}"#,
            new: #"{"open_firmware_efi_password":{"of_mode":"command","of_password":"b"}}"#
        ).changes
        XCTAssertEqual(firmware.map(\.new), ["command", "<redacted>"])
    }

    /// A title that ends in "Token" names no value, and an ordinary pair is shown.
    func testTheSummaryShowsOrdinaryValues() throws {
        let data = payload([(
            "modified", "s", "Rotate API token",
            #"{"p":{"name":"Bootstrap Token","value":"No"},"key":"a","hasRecoveryKey":false}"#,
            #"{"p":{"name":"Bootstrap Token","value":"Yes"},"key":"b","hasRecoveryKey":true}"#)])
        let text = BackupDiffModel.plainText(
            BackupDiffModel.group(try XCTUnwrap(BackupDiffModel.parse(data))))
        XCTAssertTrue(text.contains("p.value: No → Yes"), text)
        XCTAssertTrue(text.contains("key: a → b"), text)
        XCTAssertTrue(text.contains("hasRecoveryKey: false → true"), text)
        XCTAssertFalse(text.contains("<redacted>"), text)
    }

    /// Where the line runs: a quoted name before a colon is how a setting is written, so what
    /// follows is hidden, in a sentence too. The word unquoted in a title is shown, below: an
    /// admin must be able to read which object changed.
    func testAQuotedNameBeforeAColonIsASettingInASentenceToo() throws {
        for text in [#"Enter "Password": hunter2"#, #"{"note":"Enter \"Password\": hunter2"}"#] {
            let raw = try String(decoding: JSONSerialization.data(
                withJSONObject: [["name": "Object", "new_value": text]]), as: UTF8.self)
            let out = BackupDiffModel.redactedRawText(raw, profile: nil)
            XCTAssertFalse(out.contains("hunter2"), out)
            XCTAssertTrue(out.contains("Password"), out)
            XCTAssertTrue(out.contains("Object"), out)
        }
    }

    /// A name in brackets and broken JSON with no credential in it read as they did.
    func testRawRedactionKeepsOrdinaryTextThatOnlyStartsAsJSON() {
        for text in ["[IT] Reset password", "[IT] Token: phase 2", "[2025] Token: phase 2",
                     "[Security] Reset password: lab Macs", #"[IT] "Password" policy"#,
                     "{draft} Token rollout", #"{'version': '5.3', "#, #"[Lab] C:\users"#,
                     #"{\rtf1 \u8217 a}"#, "<key>Password</key><string></string><key>A</key>",
                     #"{"password":null,"user":"a"} x"#, #"Enter your "Password":"#,
                     "a script with {\"token\": null\n}",
                     "{\n  \"a\": 1,\n  \"password\": null\n}"] {
            let raw = String(decoding: (try? JSONSerialization.data(
                withJSONObject: [["name": text], ["name": "SECOND"]])) ?? Data(), as: UTF8.self)
            XCTAssertEqual(BackupDiffModel.redactedRawText(raw, profile: nil), raw)
        }
        let none = "[{\n  \"name\" : \"A\",\n  \"password\" : null\n}]"
        XCTAssertEqual(BackupDiffModel.redactedRawText(none, profile: nil), none)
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
