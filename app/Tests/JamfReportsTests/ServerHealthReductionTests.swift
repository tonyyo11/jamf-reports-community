import XCTest
@testable import JamfReports

final class ServerHealthReductionTests: XCTestCase {

    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: TestFixtures.dir("server-health/\(name)"))
    }

    private func reduced(_ kind: String, _ data: Data) throws -> [String: Any]? {
        guard let out = ServerHealthReduction.reduce(kind: kind, payload: data) else { return nil }
        return try JSONSerialization.jsonObject(with: out) as? [String: Any]
    }

    /// The ISO parser accepts text after a date: such a value is not saved at all.
    func testAnExpiryWithTextAfterTheDateIsNotSaved() throws {
        XCTAssertNil(CredentialExpiry.savedText("2027-03-01T08:00:00Z note=secret"))
        XCTAssertEqual(CredentialExpiry.savedText("2027-03-01"), "2027-03-01")
        XCTAssertEqual(CredentialExpiry.savedText("2027-03-01T08:00:00.250Z"),
                       "2027-03-01T08:00:00.250Z")
        XCTAssertNil(CredentialExpiry.savedText("soon"))
        for (kind, json) in [
            (ServerHealth.caKind, #"{"notAfter":"2027-03-01T08:00:00Z note=secret"}"#),
            (ServerHealth.ssoKind,
             #"{"keystoreDetails":{"expiration":"2027-03-01T08:00:00Z note=secret"}}"#),
        ] {
            let data = try XCTUnwrap(ServerHealthReduction.reduce(kind: kind, payload: Data(json.utf8)))
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret"), kind)
        }
    }

    func testTheCAKeepsOnlyNotAfter() throws {
        let kept = try XCTUnwrap(
            try reduced("certificate-authority", fixture("certificate-authority-active.json")))
        XCTAssertEqual(Array(kept.keys), ["notAfter"])
        XCTAssertEqual(kept["notAfter"] as? Int, 1_893_456_000)
    }

    func testAnExtraKeyAndAPersonKeyAreDropped() throws {
        let payload = Data(#"{"notAfter":1893456000,"owner":"Jane Doe","email":"a@b.c"}"#.utf8)
        let kept = try XCTUnwrap(try reduced("certificate-authority", payload))
        XCTAssertEqual(Array(kept.keys), ["notAfter"])
    }

    func testAListOfOneIsReadAndAnythingElseIsNotSaved() throws {
        let list = Data(#"[{"notAfter":1893456000}]"#.utf8)
        XCTAssertEqual(try reduced("certificate-authority", list)?["notAfter"] as? Int,
                       1_893_456_000)
        for bad in ["\"text\"", "3", "null", "[]"] {
            XCTAssertNil(ServerHealthReduction.reduce(
                kind: "certificate-authority", payload: Data(bad.utf8)), bad)
        }
        XCTAssertNil(ServerHealthReduction.reduce(kind: "computers", payload: list))
    }

    func testAMissingOrNonNumericExpirySavesAnEmptyObject() throws {
        for payload in [#"{"serialNumber":"1"}"#, #"{"notAfter":"soon"}"#, #"{"notAfter":true}"#] {
            let kept = try XCTUnwrap(try reduced("certificate-authority", Data(payload.utf8)))
            XCTAssertTrue(kept.isEmpty, payload)
        }
    }

    func testTheCAReadsAnEnvelopeRowAndKeepsATextExpiry() throws {
        let envelope = Data(#"{"results":[{"notAfter":1893456000}]}"#.utf8)
        XCTAssertEqual(try reduced("certificate-authority", envelope)?["notAfter"] as? Int,
                       1_893_456_000)
        let text = Data(#"{"notAfter":"2030-01-01T00:00:00Z"}"#.utf8)
        XCTAssertEqual(try reduced("certificate-authority", text)?["notAfter"] as? String,
                       "2030-01-01T00:00:00Z")
    }

    // MARK: - SSO signing certificate

    private func ssoPayload(expiration: String) -> Data {
        Data(#"{"keystore":{"key":"k"},"keystoreDetails":{"expiration":\#(expiration)}}"#.utf8)
    }

    func testTheSSOCertificateKeepsAnEpochOrAnISOExpiry() throws {
        XCTAssertEqual(try reduced("sso-certificate", ssoPayload(expiration: "1893456000"))?["expiration"]
            as? Int, 1_893_456_000)
        XCTAssertEqual(
            try reduced("sso-certificate", ssoPayload(expiration: #""2030-01-01T00:00:00Z""#))?["expiration"]
                as? String, "2030-01-01T00:00:00Z")
    }

    func testAnSSOCertificateWithNoUsableExpirySavesAnEmptyObject() throws {
        for value in ["null", "true", #""soon""#, #""""#, "[]"] {
            let kept = try XCTUnwrap(try reduced("sso-certificate", ssoPayload(expiration: value)))
            XCTAssertTrue(kept.isEmpty, value)
        }
        let absent = Data(#"{"keystoreDetails":{}}"#.utf8)
        XCTAssertEqual(try reduced("sso-certificate", absent)?.count, 0)
    }

    func testAnSSOPayloadWithoutKeystoreDetailsIsTheWrongShape() {
        for bad in [#"{"keystore":{}}"#, #"{"keystoreDetails":"x"}"#, "[]", "null", "3"] {
            XCTAssertNil(ServerHealthReduction.reduce(
                kind: "sso-certificate", payload: Data(bad.utf8)), bad)
        }
    }

    func testTheSSOFixtureSavesNoKeyNameSerialOrIssuer() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("sso-certificate-get.json")) as? [String: Any])
        var details = try XCTUnwrap(object["keystoreDetails"] as? [String: Any])
        details["expiration"] = 1_893_456_000
        object["keystoreDetails"] = details
        let out = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: "sso-certificate", payload: JSONSerialization.data(withJSONObject: object)))
        let text = String(decoding: out, as: UTF8.self)
        XCTAssertEqual(text, #"{"expiration":1893456000}"#)
        for dropped in ["synthetic", "keystore", "issuer", "subject", "serial"] {
            XCTAssertFalse(text.contains(dropped), dropped)
        }
    }

    func testLAPSFallsBackToTheRowsOfABareListOrNull() throws {
        XCTAssertEqual(try reduced("laps-pending-rotations", Data("[{},{}]".utf8))?["totalCount"]
            as? Int, 2)
        XCTAssertEqual(try reduced("laps-pending-rotations", Data("null".utf8))?["totalCount"]
            as? Int, 0)
        XCTAssertEqual(try reduced("laps-pending-rotations", Data("[]".utf8))?["totalCount"]
            as? Int, 0)
        XCTAssertNil(ServerHealthReduction.reduce(
            kind: "laps-pending-rotations", payload: Data("-3".utf8)))
        XCTAssertNil(ServerHealthReduction.reduce(
            kind: "laps-pending-rotations", payload: Data(#"{"totalCount":-3}"#.utf8)))
        XCTAssertNil(ServerHealthReduction.reduce(
            kind: "laps-pending-rotations", payload: Data(#"{"totalCount":2.7}"#.utf8)))
    }

    func testNotificationsKeepOnlyTheTypeOfEachRow() throws {
        let out = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: "jamf-pro-notifications",
            payload: fixture("jamf-pro-notifications-list.json")))
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [[String: Any]])
        XCTAssertEqual(rows.count, 7)
        XCTAssertTrue(rows.allSatisfy { $0.count == 1 }, "only the type is kept")
        XCTAssertEqual(rows.compactMap { $0["type"] as? String }, [
            "BUILT_IN_CA_EXPIRING", "CAN_ENABLE_PASSWORD_RESET_CLOUD_ENVIRONMENT",
            "DEP_INSTANCE_EXPIRED", "EXCEEDED_LICENSE_COUNT", "PATCH_EXTENTION_ATTRIBUTE",
            "PUSH_CERT_EXPIRED", "VPP_ACCOUNT_EXPIRED",
        ])
        let text = String(decoding: out, as: UTF8.self)
        XCTAssertFalse(text.contains("Example"), "params and id are not saved")
    }

    func testNotificationsSaveAnEmptyListAndRefuseAnyOtherShape() throws {
        for empty in ["[]", "null", #"{"results":[]}"#] {
            let out = try XCTUnwrap(ServerHealthReduction.reduce(
                kind: "jamf-pro-notifications", payload: Data(empty.utf8)), empty)
            XCTAssertEqual(String(decoding: out, as: UTF8.self), "[]", empty)
        }
        let odd = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: "jamf-pro-notifications", payload: Data(#"[{"type":5},{}]"#.utf8)))
        XCTAssertEqual(String(decoding: odd, as: UTF8.self), "[{},{}]")
        // An entry that is not a record is not read as an empty one.
        for bad in ["\"text\"", "3", #"{"other":1}"#, #"[{"type":"A"},"x"]"#] {
            XCTAssertNil(ServerHealthReduction.reduce(
                kind: "jamf-pro-notifications", payload: Data(bad.utf8)), bad)
        }
    }

    func testTheNotificationsFixtureKeepsTheCapturedShape() throws {
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("jamf-pro-notifications-list.json")) as? [[String: Any]])
        XCTAssertTrue(rows.allSatisfy { Set($0.keys) == ["id", "type", "params"] })
        // As captured: `params` is `{}`, `{id, name}` or the patch EA trio, and an `id` in it
        // can be a number.
        let params = rows.compactMap { $0["params"] as? [String: Any] }
        XCTAssertEqual(params.count, rows.count)
        XCTAssertEqual(Set(params.map { $0.keys.sorted() }), [
            [], ["id", "name"], ["extensionAttributeName", "id", "softwareTitleName"],
        ])
        XCTAssertTrue(params.contains { $0["id"] is Int })
    }

    func testListRowsReadsEveryShapeTheEnrollmentReductionDoes() {
        XCTAssertEqual(ReportEngine.listRows(of: NSNull())?.count, 0)
        XCTAssertEqual(ReportEngine.listRows(of: [1, 2] as [Any])?.count, 2)
        XCTAssertEqual(ReportEngine.listRows(of: ["results": [1]] as [String: Any])?.count, 1)
        XCTAssertNil(ReportEngine.listRows(of: ["other": 1] as [String: Any]))
    }

    func testEveryServerHealthKindInTheMatrixHasAFixture() throws {
        for kind in ReportEngine.serverStateKinds {
            XCTAssertTrue(ReportEngine.serverHealthKinds.contains(kind), kind)
        }
        let matrixKinds = Set(ReportEngine.collectCommandMatrix(profile: "p", staleDays: 30)
            .map(\.kind)).intersection(ReportEngine.serverHealthKinds)
        XCTAssertEqual(matrixKinds, ReportEngine.serverHealthKinds, "a kind has no matrix row")
        let names = try FileManager.default.contentsOfDirectory(
            atPath: TestFixtures.dir("server-health").path)
        for kind in matrixKinds {
            XCTAssertTrue(names.contains { $0.hasPrefix(kind + "-") && $0.hasSuffix(".json") },
                          "\(kind) has no fixture under Fixtures/server-health")
        }
    }

    func testTheCAFixtureKeepsTheCapturedShape() throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("certificate-authority-active.json")) as? [String: Any])
        XCTAssertEqual(Set(object.keys), [
            "subjectX500Principal", "issuerX500Principal", "serialNumber", "version", "notAfter",
            "notBefore", "signature", "keyUsage", "keyUsageExtended", "sha1Fingerprint",
            "sha256Fingerprint",
        ])
        XCTAssertEqual(String(describing: object["notAfter"] ?? "").count, 10, "epoch seconds")
        XCTAssertEqual((object["keyUsage"] as? [String])?.count, 4)
        XCTAssertEqual((object["keyUsageExtended"] as? [String])?.count, 1)
        let signature = try XCTUnwrap(object["signature"] as? [String: Any])
        XCTAssertEqual(Set(signature.keys), ["algorithm", "algorithmOid", "value"])
    }

    // MARK: - Admin hygiene (opt-in): counts only

    private let now = ISO8601DateFormatter().date(from: "2026-11-25T12:00:00Z")!

    private func counts(_ kind: String, _ payload: Data) throws -> [String: Int] {
        let out = try XCTUnwrap(ServerHealthReduction.reduce(kind: kind, payload: payload, now: now))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [String: Int])
    }

    func testAccountCountsFollowTheFixture() throws {
        XCTAssertEqual(try counts("admin-accounts", fixture("admin-accounts-list.json")), [
            "total": 3, "fullAccessLocal": 1, "fullAccessFederated": 1, "withFailedLogins": 1,
            "passwordOlderThanYear": 1, "passwordAgeUnknown": 0, "failedLoginsUnknown": 0,
        ])
    }

    func testAMissingFailedLoginCountIsUnknownNotZero() throws {
        let rows = try counts("admin-accounts", Data("""
            [{"accountType":"FEDERATED","accountStatus":"Enabled"},
             {"failedLoginAttempts":"3"}, {"failedLoginAttempts":2}, {"failedLoginAttempts":0}]
            """.utf8))
        XCTAssertEqual(rows["failedLoginsUnknown"], 2)
        XCTAssertEqual(rows["withFailedLogins"], 1)
    }

    private func account(
        access: String = "FullAccess", privilege: String = "ADMINISTRATOR",
        type: String = "DEFAULT", status: String = "Enabled", failed: Int = 0,
        changed: String? = "2026-11-01T00:00:00"
    ) -> String {
        let date = changed.map { #","lastPasswordChange":"\#($0)""# } ?? ""
        return #"{"accessLevel":"\#(access)","privilegeLevel":"\#(privilege)","accountType":"\#(type)","#
            + #""accountStatus":"\#(status)","failedLoginAttempts":\#(failed)\#(date)}"#
    }

    private func accountCounts(_ rows: String...) throws -> [String: Int] {
        try counts("admin-accounts", Data("[\(rows.joined(separator: ","))]".utf8))
    }

    func testFullAccessNeedsEveryPartAndAnEnabledAccount() throws {
        let rows = try accountCounts(
            account(), account(access: "SiteAccess"), account(privilege: "AUDITOR"),
            account(status: "Disabled"), account(type: "FEDERATED"),
            account(type: "FEDERATED", status: "Disabled"), account(type: "LDAP"))
        XCTAssertEqual(rows["fullAccessLocal"], 1)
        XCTAssertEqual(rows["fullAccessFederated"], 1)
        XCTAssertEqual(rows["total"], 7)
    }

    func testFailedLoginsCountAnyAccountWithAPositiveNumber() throws {
        let rows = try accountCounts(
            account(failed: 1), account(failed: 0), account(status: "Disabled", failed: 9),
            account(type: "FEDERATED", failed: 2))
        XCTAssertEqual(rows["withFailedLogins"], 3)
    }

    /// The date has no zone and is read as UTC, so every Mac counts the same accounts.
    func testPasswordAgeIsMeasuredInUTCAtTheYearBoundary() throws {
        let justInside = try accountCounts(account(changed: "2025-11-25T12:00:01"))
        XCTAssertEqual(justInside["passwordOlderThanYear"], 0)
        let justOutside = try accountCounts(account(changed: "2025-11-25T11:59:59"))
        XCTAssertEqual(justOutside["passwordOlderThanYear"], 1)
        let exactly = try accountCounts(account(changed: "2025-11-25T12:00:00"))
        XCTAssertEqual(exactly["passwordOlderThanYear"], 0, "over a year means more than 365 days")
    }

    func testAMissingOrUnparsablePasswordDateIsUnknownNotOld() throws {
        let rows = try accountCounts(
            account(changed: nil), account(changed: "last week"),
            account(changed: "2025-01-01T00:00:00Z"), account(changed: "2026-11-01T00:00:00"))
        XCTAssertEqual(rows["passwordAgeUnknown"], 3)
        XCTAssertEqual(rows["passwordOlderThanYear"], 0)
    }

    func testOnlyEnabledLocalAccountsAreJudgedForPasswordAge() throws {
        let rows = try accountCounts(
            account(type: "FEDERATED", changed: "2020-01-01T00:00:00"),
            account(status: "Disabled", changed: nil),
            account(type: "DEFAULT", status: "Disabled", changed: "2020-01-01T00:00:00"))
        XCTAssertEqual(rows["passwordOlderThanYear"], 0)
        XCTAssertEqual(rows["passwordAgeUnknown"], 0)
    }

    func testAnEmptyAccountListIsARealZeroAndAnotherShapeIsNotSaved() throws {
        XCTAssertEqual(try counts("admin-accounts", Data("[]".utf8))["total"], 0)
        XCTAssertEqual(try counts("admin-accounts", Data("null".utf8))["total"], 0)
        XCTAssertNil(ServerHealthReduction.reduce(
            kind: "admin-accounts", payload: Data(#""text""#.utf8), now: now))
    }

    /// A count over a list with an entry that is not a record would be shown as measured
    /// though the list was not read whole; such a list gives no count.
    func testAListWithAnEntryThatIsNotARecordIsNoAccountOrAPIClientCount() throws {
        XCTAssertEqual(try counts("admin-accounts", Data(#"[{"accountType":"DEFAULT"},{}]"#.utf8))["total"], 2)
        XCTAssertEqual(try counts("api-integrations", Data(#"[{"enabled":true},{}]"#.utf8))["total"], 2)
        for kind in ["admin-accounts", "api-integrations"] {
            for payload in ["[1,2]", #"[{"accountType":"DEFAULT"},5,"x"]"#, "[{},null]"] {
                XCTAssertNil(ServerHealthReduction.reduce(
                    kind: kind, payload: Data(payload.utf8), now: now), "\(kind) \(payload)")
            }
        }
    }

    func testAPIClientCounts() throws {
        XCTAssertEqual(try counts("api-integrations", fixture("api-integrations-list.json")), [
            "total": 3, "disabled": 1, "enabledWithTokenOverOneDay": 1,
            "tokenLifetimeUnknown": 0, "enabledUnknown": 0,
        ])
        func client(enabled: String, seconds: Int) -> String {
            #"{"enabled":\#(enabled),"accessTokenLifetimeSeconds":\#(seconds)}"#
        }
        let rows = try counts("api-integrations", Data("""
            [\(client(enabled: "true", seconds: 86_400)), \(client(enabled: "true", seconds: 86_401)),
             \(client(enabled: "false", seconds: 999_999)), {"enabled":"yes","accessTokenLifetimeSeconds":9}]
            """.utf8))
        XCTAssertEqual(rows, ["total": 4, "disabled": 1, "enabledWithTokenOverOneDay": 1,
                              "tokenLifetimeUnknown": 0, "enabledUnknown": 1],
                       "a day exactly is not over a day; a non-boolean flag is counted unknown")
        let unknown = try counts("api-integrations", Data("""
            [{"enabled":true}, {"enabled":true,"accessTokenLifetimeSeconds":"x"},
             {"enabled":true,"accessTokenLifetimeSeconds":60}, {"accessTokenLifetimeSeconds":9}]
            """.utf8))
        XCTAssertEqual(unknown["tokenLifetimeUnknown"], 2)
        XCTAssertEqual(unknown["enabledUnknown"], 1)
        XCTAssertEqual(unknown["enabledWithTokenOverOneDay"], 0)
    }

    func testLAPSKeepsOnlyTheCount() throws {
        XCTAssertEqual(
            try counts("laps-pending-rotations",
                       fixture("laps-pending-rotations-list.json")), ["totalCount": 1])
        XCTAssertEqual(try counts("laps-pending-rotations",
                                  Data(#"{"totalCount":2,"results":[{},{}]}"#.utf8)),
                       ["totalCount": 2])
        XCTAssertEqual(try counts("laps-pending-rotations",
                                  Data(#"{"results":[{},{},{}]}"#.utf8)), ["totalCount": 3])
        for payload in [#"{"results":[{},{},{},"x"]}"#, #"{"results":[1,2,3]}"#] {
            XCTAssertNil(ServerHealthReduction.reduce(
                kind: "laps-pending-rotations", payload: Data(payload.utf8), now: now), payload)
        }
        // A bare list or null counts its rows, so `[]` is a measured zero (see the fallback test).
        for bad in ["\"x\"", #"{"totalCount":"2"}"#, #"{"totalCount":-1}"#, "{}"] {
            XCTAssertNil(ServerHealthReduction.reduce(
                kind: "laps-pending-rotations", payload: Data(bad.utf8), now: now), bad)
        }
    }

    /// Whatever `keep_account_names` says, no person or credential reaches the saved document.
    func testNoNameEmailClientIDOrDisplayNameIsSaved() throws {
        let saved = try ["admin-accounts-list.json", "api-integrations-list.json",
                         "laps-pending-rotations-list.json"].map { name -> String in
            let kind = name.replacingOccurrences(of: "-list.json", with: "")
            let out = try XCTUnwrap(ServerHealthReduction.reduce(
                kind: kind, payload: fixture(name), now: now))
            return String(decoding: out, as: UTF8.self)
        }.joined()
        for leaked in ["example.admin", "Example", "example.com", "555-0100", "00000000-0000",
                       "CN=", "username", "realname", "email", "clientId", "displayName",
                       "examplelapsadmin", "lapsUser", "guid", "createdDate"] {
            XCTAssertFalse(saved.contains(leaked), leaked)
        }
    }

    func testTheOptInFixturesKeepTheCapturedShape() throws {
        let account = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("admin-accounts-list.json")) as? [[String: Any]])
        XCTAssertEqual(Set(account[0].keys), [
            "id", "username", "realname", "email", "phone", "distinguishedName", "siteId",
            "accessLevel", "privilegeLevel", "failedLoginAttempts", "accountStatus",
            "accountType", "ropfMigrationScope", "ldapServerId", "lastPasswordChange",
            "changePasswordOnNextLogin",
        ])
        let client = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("api-integrations-list.json")) as? [[String: Any]])
        XCTAssertEqual(Set(client[0].keys), [
            "authorizationScopes", "displayName", "enabled", "accessTokenLifetimeSeconds", "id",
            "appType", "clientId",
        ])
        let laps = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("laps-pending-rotations-list.json")) as? [String: Any])
        XCTAssertEqual(Set(laps.keys), ["totalCount", "results"])
        let row = try XCTUnwrap((laps["results"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(row.keys), ["lapsUser", "createdDate"])
        XCTAssertEqual(Set(((row["lapsUser"] as? [String: Any]) ?? [:]).keys),
                       ["clientManagementId", "guid", "username", "userSource"])
    }

    func testAMalformedAccountsPayloadIsNotSavedAndRecordsAFailure() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let store = StateFileStore(directory: dataDir.appendingPathComponent("state"))
        final class Lines: @unchecked Sendable {
            let lock = NSLock()
            var texts: [String] = []
            func add(_ line: CLIBridge.LogLine) { lock.lock(); texts.append(line.text); lock.unlock() }
        }
        let lines = Lines()
        let kind = ServerHealth.accountsKind
        let result = try ReportEngine.saveCollectedPayload(
            kind: kind, data: Data(#"{"oops":true}"#.utf8),
            outcome: ReportEngine.CollectOutcome(kind: kind, exitCode: 0),
            isPartialFailure: false, dataDir: dataDir, recordManifest: false,
            stateStore: store, collectStart: Date(), onLine: lines.add)
        XCTAssertFalse(result.saved)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent(kind).path))
        XCTAssertNotNil(store.failures(report: kind), "a failure is recorded")
        XCTAssertTrue(lines.texts.contains { $0.contains("unexpected payload shape") })
    }

    /// The refusal as collect lands it: the list is not saved, the failure is recorded, and its
    /// cause is the permanent "output this app cannot read", so the background item does not
    /// retry the same day against the same output.
    private func assertRefused(
        kind: String, payload: String, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let store = StateFileStore(directory: dataDir.appendingPathComponent("state"))
        let result = try ReportEngine.saveCollectedPayload(
            kind: kind, data: Data(payload.utf8),
            outcome: ReportEngine.CollectOutcome(kind: kind, exitCode: 0),
            isPartialFailure: false, dataDir: dataDir, recordManifest: false,
            stateStore: store, collectStart: Date(), onLine: { _ in })
        XCTAssertFalse(result.saved, kind, file: file, line: line)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: dataDir.appendingPathComponent(kind).path), kind, file: file, line: line)
        XCTAssertNotNil(
            store.failures(report: kind), "\(kind): a failure is recorded", file: file, line: line)
        XCTAssertEqual(
            store.cause(for: kind)?.kind, .unexpectedOutput, "\(kind): the cause", file: file,
            line: line)
    }

    /// The same refusal through the collect landing for every reduction that reads a list of
    /// records (`ReportEngine.recordRows`): a list with an entry that is not a record is not
    /// saved, and the failure is recorded with its cause.
    func testAListWithAnEntryThatIsNotARecordIsNotSavedAndRecordsAFailure() throws {
        let list = #"[{"id":"a"},"x"]"#
        for kind in [ServerHealth.accountsKind, ServerHealth.adeSyncsKind,
                     ReportEngine.patchTitleConfigurationsKind, ServerHealth.apiClientsKind,
                     ServerHealth.lapsKind, ReportEngine.restrictedSoftwareKind,
                     ServerHealth.notificationsKind, ServerHealth.vppKind,
                     ReportEngine.computerStorageKind, "patch-policies"] {
            try assertRefused(kind: kind, payload: list)
        }
        try assertRefused(
            kind: "log-flushing", payload: #"{"hourOfDay":3,"retentionPolicies":[{},"x"]}"#)
        try assertRefused(
            kind: ReportEngine.adeDevicesKind,
            payload: #"{"instances":1,"results":[{"serialNumber":"s"},"x"]}"#)
    }

    /// Rows that name no instance were not read, so an empty list is not saved as measured.
    func testSyncRowsThatNameNoInstanceAreNotSavedAsAnEmptyList() throws {
        try assertRefused(kind: ServerHealth.adeSyncsKind, payload: #"[{"syncState":"ok"}]"#)
    }

    /// A shape refusal of a payload that is not a list the app reshapes records the same cause.
    func testAnAnswerThatIsNotAListRecordsTheUnexpectedOutputCause() throws {
        try assertRefused(kind: ServerHealth.accountsKind, payload: #"{"oops":true}"#)
    }

    /// What reaches the disk for restricted software is the count, not the records' names.
    func testRestrictedSoftwareSavesOnlyTheCountOnDisk() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shr-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let kind = ReportEngine.restrictedSoftwareKind
        let result = try ReportEngine.saveCollectedPayload(
            kind: kind, data: fixture("restricted-software-list.json"),
            outcome: ReportEngine.CollectOutcome(kind: kind, exitCode: 0),
            isPartialFailure: false, dataDir: dataDir, recordManifest: false,
            stateStore: StateFileStore(directory: dataDir.appendingPathComponent("state")),
            collectStart: Date(), onLine: { _ in })
        XCTAssertTrue(result.saved)
        let file = try XCTUnwrap(FileManager.newestJSONFile(
            in: dataDir.appendingPathComponent(kind, isDirectory: true)))
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("Example"), "no record name reaches the disk")
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved["total"] as? Int, 2)
    }

    // MARK: - Management settings

    private func settingsReduced(_ kind: String, history: Any?) throws -> [String: Any] {
        let merged: [String: Any] = [
            "get": try JSONSerialization.jsonObject(with: fixture("\(kind)-get.json")),
            "history": history ?? NSNull(), "historyError": NSNull(),
        ]
        let data = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: kind, payload: JSONSerialization.data(withJSONObject: merged)))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("example-"), kind)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testEachSettingsReductionKeepsExactlyItsAllowList() throws {
        for kind in ["sso-settings", "client-check-in", "re-enrollment"] {
            let history = try JSONSerialization.jsonObject(
                with: fixture("\(kind)-history.json"))
            let kept = try settingsReduced(kind, history: history)
            let fields = try XCTUnwrap(ServerHealthReduction.settingsFields[kind])
            XCTAssertEqual(Set(kept.keys),
                           Set(fields.keys).union(["historyRead", "lastChanged"]), kind)
            XCTAssertEqual(kept["historyRead"] as? Bool, true, kind)
        }
        let logs = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: "log-flushing", payload: fixture("log-flushing-list.json")))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: logs) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["hourOfDay", "retentionPolicies"])
        let policy = try XCTUnwrap((object["retentionPolicies"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(policy.keys),
                       ["displayName", "retentionPeriod", "retentionPeriodUnit"])
        let none = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: "log-flushing", payload: Data(#"{"retentionPolicies":null,"hourOfDay":2}"#.utf8)))
        let empty = try XCTUnwrap(JSONSerialization.jsonObject(with: none) as? [String: Any])
        XCTAssertEqual((empty["retentionPolicies"] as? [Any])?.count, 0, "null is no policies")
        XCTAssertNil(ServerHealthReduction.reduce(
            kind: "log-flushing", payload: Data(#"{"hourOfDay":2}"#.utf8)), "not the shape")
    }

    func testAWrongTypeIsLeftOutAndNoSSOSubObjectIsSaved() throws {
        var get = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("sso-settings-get.json")) as? [String: Any])
        get["ssoBypassAllowed"] = "yes"
        get["configurationType"] = 3
        let merged: [String: Any] = ["get": get, "history": NSNull(), "historyError": NSNull()]
        let data = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: "sso-settings", payload: JSONSerialization.data(withJSONObject: merged)))
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(kept["ssoBypassAllowed"])
        XCTAssertNil(kept["configurationType"])
        let text = String(decoding: data, as: UTF8.self)
        for absent in ["samlSettings", "oidcSettings", "enrollmentSsoConfig",
                       "groupEnrollmentAccessName", "failoverUrl"] {
            XCTAssertFalse(text.contains(absent), absent)
        }
        XCTAssertEqual(kept["historyRead"] as? Bool, true, "an empty history is read")
    }

    func testAHistoryRowWithNoReadableDateIsNotRead() throws {
        let kept = try settingsReduced("client-check-in", history: [["date": "soon"]])
        XCTAssertEqual(kept["historyRead"] as? Bool, false)
        XCTAssertNil(kept["lastChanged"])
    }

    func testTheFailoverAnswerIsNeverRead() {
        XCTAssertFalse(ReportEngine.collectCommandMatrix(profile: "p", staleDays: 30)
            .contains { $0.args.contains("failover") })
        XCTAssertNil(ServerHealthReduction.reduce(
            kind: "sso-settings-failover",
            payload: (try? fixture("sso-settings-failover-never-read.json")) ?? Data()))
    }


    // MARK: - Patch title configurations

    func testTheTitleReductionKeepsOnlyItsKeys() throws {
        for name in ["patch-title-configurations-list.json",
                     "patch-title-configurations-with-package.json"] {
            let data = try XCTUnwrap(ServerHealthReduction.reduce(
                kind: ReportEngine.patchTitleConfigurationsKind, payload: fixture(name)), name)
            let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            for row in rows {
                XCTAssertEqual(Set(row.keys),
                               ["id", "softwareTitleName", "patchSourceEnabled", "packages"], name)
                for package in row["packages"] as? [[String: Any]] ?? [] {
                    XCTAssertEqual(Set(package.keys), ["version"], name)
                }
            }
            let text = String(decoding: data, as: UTF8.self)
            for absent in ["displayName", "categoryId", "siteId", "softwareTitlePublisher",
                           "patchSourceName", "packageId", "extensionAttributes"] {
                XCTAssertFalse(text.contains(absent), "\(name): \(absent)")
            }
        }
        let package = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: ReportEngine.patchTitleConfigurationsKind,
            payload: fixture("patch-title-configurations-with-package.json")))
        XCTAssertTrue(String(decoding: package, as: UTF8.self).contains(#""version":"1.2.3""#))
        XCTAssertEqual(ServerHealthReduction.reduce(
            kind: ReportEngine.patchTitleConfigurationsKind, payload: Data("null".utf8)),
            Data("[]".utf8))
        let odd = try JSONSerialization.data(withJSONObject: [[
            "id": 1, "softwareTitleName": 2, "patchSourceEnabled": "yes",
            "packages": [["version": "1.0"], ["version": 3]],
        ] as [String: Any]])
        let oddData = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: ReportEngine.patchTitleConfigurationsKind, payload: odd))
        let kept = try XCTUnwrap(
            JSONSerialization.jsonObject(with: oddData) as? [[String: Any]])
        XCTAssertEqual(kept.first?.isEmpty, true,
                       "wrong types are left out, and one unreadable package drops the list")
    }

    // MARK: - Enrollment safety net

    func testTheADEListKeepsSixStringsPerRow() throws {
        let answer = try XCTUnwrap(JSONSerialization.jsonObject(
            with: fixture("ade-devices-list.json")) as? [String: Any])
        let merged = try JSONSerialization.data(
            withJSONObject: ["instances": 1, "results": answer["results"] ?? []])
        let out = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: ReportEngine.adeDevicesKind, payload: merged))
        let text = String(decoding: out, as: UTF8.self)
        for absent in ["syncState", "assetTag", "description", "color", "deviceAssignedDate",
                       "profileAssignTime", "\"id\"", "EXAMPLE GRAY", "10001"] {
            XCTAssertFalse(text.contains(absent), absent)
        }
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: out) as? [String: Any])
        XCTAssertEqual(object["instances"] as? Int, 1)
        let rows = try XCTUnwrap(object["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1]["profilePushTime"] as? String, "2027-03-15T10:00:00-05:00")
        XCTAssertNil(rows[0]["profilePushTime"], "null is left out, not coerced")
        XCTAssertEqual(Set(rows[0].keys), ["serialNumber", "model", "profileStatus",
                                          "prestageId", "deviceEnrollmentProgramInstanceId"])
    }

    func testAnADEValueOfAnotherTypeIsLeftOut() throws {
        let merged = Data(#"{"instances":1,"results":[{"serialNumber":7,"model":"Mac"}]}"#.utf8)
        let object = try XCTUnwrap(try reduced(ReportEngine.adeDevicesKind, merged))
        XCTAssertEqual(object["rows"] as? [[String: String]], [["model": "Mac"]])
        XCTAssertNil(ServerHealthReduction.reduce(
            kind: ReportEngine.adeDevicesKind, payload: Data(#"{"results":[]}"#.utf8)))
    }

    func testThePrestageScopeKeepsOnlyStringPairs() throws {
        let list = try XCTUnwrap(try reduced(
            ReportEngine.prestageScopeKind, fixture("computer-prestage-scope-list.json")))
        XCTAssertEqual((list["serialsByPrestageId"] as? [String: String])?.count, 2)
        let empty = try XCTUnwrap(try reduced(
            ReportEngine.prestageScopeKind, fixture("computer-prestage-scope-empty.json")))
        XCTAssertEqual((empty["serialsByPrestageId"] as? [String: String])?.count, 0)
        let mixed = try XCTUnwrap(try reduced(ReportEngine.prestageScopeKind, Data(
            #"{"serialsByPrestageId":{"A":"1","B":2},"other":"x"}"#.utf8)))
        XCTAssertEqual(mixed["serialsByPrestageId"] as? [String: String], ["A": "1", "B": "2"],
                       "every serial key is kept; only the keys are read")
        let odd = try XCTUnwrap(try reduced(ReportEngine.prestageScopeKind, Data(
            #"{"serialsByPrestageId":{"C":null,"D":{"x":1}}}"#.utf8)))
        XCTAssertEqual(odd["serialsByPrestageId"] as? [String: String], ["C": "", "D": ""])
        XCTAssertNil(mixed["other"])
        XCTAssertNil(ServerHealthReduction.reduce(
            kind: ReportEngine.prestageScopeKind, payload: Data("[]".utf8)))
    }

    // MARK: - Restricted software: the record count only

    private func restrictedTotal(_ json: String) throws -> Int? {
        let kept = try reduced(ReportEngine.restrictedSoftwareKind, Data(json.utf8))
        return kept?["total"] as? Int
    }

    func testTheRestrictedSoftwareFixtureSavesItsCountAlone() throws {
        let kept = try XCTUnwrap(try reduced(
            ReportEngine.restrictedSoftwareKind, fixture("restricted-software-list.json")))
        XCTAssertEqual(Array(kept.keys), ["total"])
        XCTAssertEqual(kept["total"] as? Int, 2)
    }

    func testAnEmptyRestrictedSoftwareAnswerIsAMeasuredZero() throws {
        XCTAssertEqual(try restrictedTotal("[]"), 0)
        XCTAssertEqual(try restrictedTotal("null"), 0)
        XCTAssertEqual(try restrictedTotal(#"{"results":[]}"#), 0)
    }

    func testRestrictedSoftwareCountsRecordRowsWhateverTheirKeys() throws {
        XCTAssertEqual(try restrictedTotal(#"{"results":[{"id":1}]}"#), 1)
        let out = try XCTUnwrap(ServerHealthReduction.reduce(
            kind: ReportEngine.restrictedSoftwareKind,
            payload: Data(#"[{"id":1,"name":"Secret App","process_name":"x"},{},{"a":2}]"#.utf8)))
        XCTAssertEqual(String(decoding: out, as: UTF8.self), #"{"total":3}"#)
    }

    /// An entry that is not a record makes the list a shape this reader has not seen, whether
    /// it holds no record at all or one among the others.
    func testARestrictedSoftwareListWithAnEntryThatIsNotARecordIsNotACount() throws {
        for payload in [#"["odd"]"#, "[1,2]", "[null]", #"{"results":["x",2]}"#,
                        #"[{"id":1},"odd"]"#, "[{},3,null]"] {
            XCTAssertNil(try restrictedTotal(payload), payload)
        }
    }

    /// The two readers that save rows, not a count, refuse the same lists: a list of strings
    /// must not save `[]`, which the screens show as a measured empty list.
    func testADESyncsAndPatchTitlesRefuseAListWithAnEntryThatIsNotARecord() {
        let row = #"{"instanceId":"1","syncState":"COMPLETED","timestamp":"2026-12-01T00:00:00Z"}"#
        let title = #"{"id":"a","softwareTitleName":"T","patchSourceEnabled":true}"#
        for kind in [ServerHealth.adeSyncsKind, ReportEngine.patchTitleConfigurationsKind] {
            for payload in [#"["x"]"#, "[1,2]", "[null]", #"[\#(row),"x"]"#, #"[\#(title),3]"#] {
                XCTAssertNil(ServerHealthReduction.reduce(
                    kind: kind, payload: Data(payload.utf8), now: now), "\(kind) \(payload)")
            }
            XCTAssertNotNil(ServerHealthReduction.reduce(
                kind: kind, payload: Data("[]".utf8), now: now), kind)
            XCTAssertNotNil(ServerHealthReduction.reduce(
                kind: kind, payload: Data("null".utf8), now: now), kind)
        }
    }

    func testAnAnswerThatIsNotAListSavesNothingForRestrictedSoftware() throws {
        XCTAssertNil(try restrictedTotal(#"{"id":1}"#))
        XCTAssertNil(try restrictedTotal("3"))
    }
}
