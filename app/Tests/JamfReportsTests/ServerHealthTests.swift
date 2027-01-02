import XCTest
@testable import JamfReports

final class ServerHealthTests: XCTestCase {

    private var dir: URL!
    private let kind = "certificate-authority"
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent(kind), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        try super.tearDownWithError()
    }

    private var store: StateFileStore { StateFileStore(directory: dir.appendingPathComponent("state")) }

    private func snapshot(_ json: String) throws {
        try json.write(
            to: dir.appendingPathComponent("\(kind)/\(kind)_20260921T120000.json"),
            atomically: true, encoding: .utf8)
    }

    private func fact(warning: Int = 90) -> ServerHealth.FactState? {
        ServerHealth.load(dataDir: dir, warningDays: warning, now: now).credentials.first?.fact
    }

    private func fail(_ cause: FailureCause.Kind, names: [String] = [], exit: Int32) {
        store.record(.failed(exitCode: exit), report: kind, at: now,
                     cause: FailureCause(kind: cause, names: names, hint: nil, exitCode: exit))
    }

    func testALinkAtTheNewestStampIsUnreadableNotNotCollected() throws {
        let outside = dir.appendingPathComponent("outside.json")
        try Data(#"{"notAfter":1900000000}"#.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("\(kind)/\(kind)_20260921T120000.json"),
            withDestinationURL: outside)
        guard case .unreadable? = fact() else {
            return XCTFail("a planted link must not read as not collected: \(String(describing: fact()))")
        }
    }

    private func ssoRow(_ json: String) throws -> ServerHealth.CredentialRow? {
        let folder = dir.appendingPathComponent("sso-certificate")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try json.write(to: folder.appendingPathComponent("sso-certificate_20260921T120000.json"),
                       atomically: true, encoding: .utf8)
        return ServerHealth.load(dataDir: dir, warningDays: 90, now: now).credentials
            .first { $0.key == "sso" }
    }

    func testTheSSOCertificateRowReadsItsExpiryBesideTheCA() throws {
        // 40 days after `now`, inside the 90-day warning window.
        let row = try XCTUnwrap(ssoRow(#"{"expiration":\#(1_790_000_000 + 40 * 86_400)}"#))
        XCTAssertEqual(row.label, "SSO signing certificate")
        guard case .value(.credential(let credential), nil) = row.fact else {
            return XCTFail("\(row.fact)")
        }
        XCTAssertEqual(credential.state, .expiring)
        XCTAssertEqual(credential.daysLeft, 40)
        XCTAssertEqual(ServerHealth.load(dataDir: dir, warningDays: 90, now: now).credentials
            .map(\.key), ["ca", "sso"])
    }

    func testAnEmptySSOCertificateSaysNoneIsUploadedNotExpired() throws {
        let row = try XCTUnwrap(ssoRow("{}"))
        XCTAssertEqual(ServerHealth.text(for: row.fact), "No certificate uploaded")
        guard case .value(.credential(let credential), _) = row.fact else {
            return XCTFail("\(row.fact)")
        }
        XCTAssertEqual(credential.state, .notReported)
        XCTAssertNotEqual(credential.state, .expired)
        // The workbook row says the same as the card, not "Not reported".
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dir, workbook: workbook)
            .writeServerAdminHealth()
        let csv = try XCTUnwrap(workbook.sheet(named: "Server and Admin Health")?
            .csvText(percentFormat: .standard))
        let line = try XCTUnwrap(csv.split(separator: "\n").first { $0.contains("SSO") })
        XCTAssertTrue(line.contains("No certificate uploaded"), String(line))
    }

    func testNeverAttemptedIsNotCollectedAndTheCardHasNothingToSay() {
        let health = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        XCTAssertEqual(fact(), .notCollected)
        XCTAssertFalse(health.hasAttempt)
    }

    func testAFarFutureStampIsNotTheSnapshotsDate() throws {
        try #"{"notAfter":1900000000}"#.write(
            to: dir.appendingPathComponent("\(kind)/\(kind)_29990101T000000.json"),
            atomically: true, encoding: .utf8)
        let health = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        XCTAssertNil(health.credentials.first?.asOf, "a 2999 stamp dates nothing")
        XCTAssertEqual(health.credentials.first?.fact, .unreadable,
                       "no trusted date is never read as a current value")
    }

    func testAStampAheadOfNowIsCappedAtNow() throws {
        try #"{"notAfter":1900000000}"#.write(
            to: dir.appendingPathComponent("\(kind)/\(kind)_20260921T180000.json"),
            atomically: true, encoding: .utf8)
        let early = DateComponents(calendar: .current, year: 2026, month: 9, day: 21, hour: 12)
            .date!
        let asOf = ServerHealth.load(dataDir: dir, warningDays: 90, now: early)
            .credentials.first?.asOf
        XCTAssertEqual(asOf, early)
    }

    func testALandedCredentialIsAValue() throws {
        try snapshot(#"{"notAfter":\#(Int(now.timeIntervalSince1970) + 40 * 86_400)}"#)
        guard case .value(.credential(let credential), let stale)? = fact() else {
            return XCTFail("expected a value")
        }
        XCTAssertEqual(credential.state, .expiring)
        XCTAssertEqual(credential.daysLeft, 40)
        XCTAssertNil(stale)
        let asOf = ServerHealth.load(dataDir: dir, warningDays: 90, now: now).credentials[0].asOf
        XCTAssertNotNil(asOf, "the snapshot's own stamp")
    }

    func testAnEmptyObjectIsExpiryNotReportedNotAnExpiringCredential() throws {
        try snapshot("{}")
        let health = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        guard case .value(.credential(let credential), _)? = health.credentials.first?.fact else {
            return XCTFail("expected a value")
        }
        XCTAssertEqual(credential.state, .notReported)
        XCTAssertTrue(health.expiringCredentials.isEmpty)
        XCTAssertEqual(ServerHealth.text(for: health.credentials[0].fact), "Expiry not reported")
    }

    func testARefusalWithNoSnapshotIsNotPermittedWithJamfCLIsNames() {
        fail(.missingPermission, names: ["Read SSO Settings"], exit: 5)
        XCTAssertEqual(fact(), .notPermitted(["Read SSO Settings"]))
        XCTAssertEqual(ServerHealth.text(for: .notPermitted(["Read SSO Settings"])),
                       "Not permitted: Read SSO Settings")
    }

    func testARefusalNamingNothingSaysOnlyThat() {
        fail(.missingPermission, exit: 5)
        XCTAssertEqual(fact(), .notPermitted([]))
        XCTAssertEqual(ServerHealth.text(for: .notPermitted([])), "Not permitted for this login")
    }

    func testNotConfiguredWinsEvenOverAnOlderSnapshot() throws {
        try snapshot(#"{"notAfter":1893456000}"#)
        fail(.notConfiguredOnServer, exit: 4)
        XCTAssertEqual(fact(), .notConfigured)
    }

    func testAFailureWithNoSnapshotIsFailedWithItsCause() {
        fail(.other, exit: 1)
        XCTAssertEqual(fact(), .failed("exit 1"))
    }

    func testAFailureAfterALandingKeepsTheValueMarkedStale() throws {
        try snapshot(#"{"notAfter":1893456000}"#)
        store.record(.landed, report: kind, at: now.addingTimeInterval(-3_600))
        fail(.other, exit: 1)
        guard case .value(_, let stale)? = fact() else { return XCTFail("expected a value") }
        XCTAssertNotNil(stale)
    }

    func testTheStaleDateIsTheSnapshotsOwnStampNotTheStateFilesLastRun() throws {
        try snapshot(#"{"notAfter":1893456000}"#)
        store.record(.landed, report: kind, at: now.addingTimeInterval(-10 * 86_400))
        fail(.other, exit: 1)
        guard case .value(_, let stale?)? = fact() else { return XCTFail("expected stale") }
        XCTAssertEqual(ServerHealth.day(stale), "2026-09-21")
    }

    /// Just after and just before midnight: one of the two is another day in UTC on any Mac
    /// whose zone is not UTC.
    func testADayIsTheDayOnThisMac() throws {
        for (hour, minute) in [(0, 30), (12, 0), (23, 30)] {
            let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(
                year: 2026, month: 12, day: 29, hour: hour, minute: minute)))
            XCTAssertEqual(ServerHealth.day(date), "2026-12-29", "\(hour):\(minute)")
        }
    }

    func testASnapshotOlderThanTheCacheAgeReadsAsOfItsDay() throws {
        try snapshot(#"{"notAfter":1893456000}"#)
        let later = now.addingTimeInterval(5 * 86_400)
        func stale(_ hours: Int?) -> Date? {
            guard case .value(_, let stale)? = ServerHealth.load(
                dataDir: dir, warningDays: 90, now: later, maxAgeHours: hours)
                .credentials.first?.fact else { return nil }
            return stale
        }
        XCTAssertNotNil(stale(48))
        XCTAssertNil(stale(24 * 30))
        XCTAssertNil(stale(nil), "no limit given reads as current")
        XCTAssertNil(stale(0), "0 is the keep-forever setting, as everywhere else")
        XCTAssertNil(stale(-1), "so is any limit below 0")
        let health = ServerHealth.load(dataDir: dir, warningDays: 90, now: later, maxAgeHours: 48)
        XCTAssertTrue(ServerHealth.text(for: health.credentials[0].fact).contains("as of 2026-09-21"))
        XCTAssertTrue(health.expiringCredentials.isEmpty, "not a current warning in the report")
    }

    func testPrivilegeNamesFromACauseFileAreFilteredAndCapped() {
        let names = (1...8).map { "Read\u{202E} \($0)" }
        fail(.missingPermission, names: names, exit: 5)
        guard case .notPermitted(let shown)? = fact() else { return XCTFail("expected refusal") }
        XCTAssertEqual(shown.count, names.count, "the state keeps them all; the text caps")
        XCTAssertFalse(shown.joined().contains("\u{202E}"))
        let text = ServerHealth.text(for: .notPermitted(shown))
        XCTAssertFalse(text.contains("Read 6"))
        XCTAssertTrue(text.hasSuffix("(5 of 8 shown)"), text)
        XCTAssertFalse(ServerHealth.text(for: .notPermitted(Array(shown.prefix(5))))
            .contains("shown"))
    }

    func testATypeNamedLikeTheUnknownLabelIsNotMergedWithAMissingType() {
        let figure = ServerHealth.Notifications(types: [nil, "Unknown type", "Unknown type"])
        XCTAssertEqual(figure.types.count, 2)
        XCTAssertEqual(figure.types.map(\.count), [2, 1])
    }

    func testUnreportedCountsShowOnlyWhenAboveZero() {
        let clean = ServerHealth.Fact.accounts(.init(
            total: 3, fullAccessLocal: 1, fullAccessFederated: 0, withFailedLogins: 0,
            passwordOlderThanYear: 0, passwordAgeUnknown: 0))
        XCTAssertFalse(ServerHealth.figuresText(clean).contains("not reported"))
        let gaps = ServerHealth.Fact.accounts(.init(
            total: 3, fullAccessLocal: 1, fullAccessFederated: 0, withFailedLogins: 0,
            passwordOlderThanYear: 0, passwordAgeUnknown: 0, failedLoginsUnknown: 2))
        XCTAssertTrue(ServerHealth.figuresText(gaps).hasSuffix("Failed logins not reported: 2"))
        let clients = ServerHealth.Fact.apiClients(.init(
            total: 4, disabled: 1, enabledWithTokenOverOneDay: 1, tokenLifetimeUnknown: 1,
            enabledUnknown: 2))
        let text = ServerHealth.figuresText(clients)
        XCTAssertTrue(text.contains("Token lifetime not reported: 1"), text)
        XCTAssertTrue(text.contains("Enabled state not reported: 2"), text)
        XCTAssertFalse(ServerHealth.figuresText(.apiClients(.init(
            total: 1, disabled: 0, enabledWithTokenOverOneDay: 0))).contains("not reported"))
    }

    func testAnUnreadableSnapshotIsUnreadable() throws {
        try snapshot("not json")
        XCTAssertEqual(fact(), .unreadable)
    }

    func testTheCredentialWordsNameDaysAndExpiry() {
        func credential(_ offsetDays: Int) -> CredentialExpiry {
            CredentialExpiry(
                key: "ca", label: "x", raw: Int(now.timeIntervalSince1970) + offsetDays * 86_400,
                warningDays: 90, now: now)
        }
        XCTAssertTrue(ServerHealth.credentialText(credential(40)).hasPrefix("Expires in 40 days ("))
        XCTAssertTrue(ServerHealth.credentialText(credential(-3)).hasPrefix("Expired 3 days ago ("))
    }

    func testTheDemoCredentialExpiresFortyDaysAfterTheReferenceDate() {
        guard case .value(.credential(let credential), _) = DemoData.serverHealth.credentials[0].fact
        else { return XCTFail("expected a value") }
        XCTAssertEqual(credential.daysLeft, 40)
        XCTAssertEqual(credential.state, .expiring)
    }

    func testTheDemoNotificationsAndAdminRowsFollowTheSharedFacts() {
        let health = DemoData.serverHealth
        // One notification per demo credential inside its warning window: the CA (40 days) and
        // the first ADE token (38 days); the second token (210 days) raises none.
        let expiring = DemoData.enrollmentTokens.tokens.filter {
            ($0.daysLeft ?? .max) <= ManagementHealth.defaultWarningDays
        }
        XCTAssertEqual(expiring.count, 1)
        XCTAssertEqual(health.notifications, .value(.notifications(.init(types: [
            "BUILT_IN_CA_EXPIRING", "DEP_INSTANCE_WILL_EXPIRE"])), stale: nil))
        XCTAssertEqual(health.notificationFigure?.value.total, 2)
        // Every 75th of the 524 fleet Macs: indexes 0, 75, ..., 450.
        XCTAssertEqual(DemoData.fleetMacs.count, 524)
        XCTAssertEqual(health.adminHygiene.map(\.kind),
                       [ServerHealth.lapsKind, ServerHealth.accountsKind])
        XCTAssertEqual(health.adminHygiene.first?.fact, .value(.lapsPending(7), stale: nil))
        XCTAssertEqual(health.lapsPendingFigure, 7)
        XCTAssertEqual(health.adminHygiene.last?.fact, .notPermitted(["Read Accounts"]))
        XCTAssertEqual(ServerHealth.text(for: health.adminHygiene[1].fact),
                       "Not permitted: Read Accounts")
    }

    func testTheHtmlSentenceNamesTheCredentialAndDays() {
        let soon = CredentialExpiry(
            key: "ca", label: "x", raw: Int(now.timeIntervalSince1970) + 40 * 86_400,
            warningDays: 90, now: now)
        XCTAssertEqual(HtmlReport.credentialSentence(soon),
                       "The Jamf Pro built-in CA expires in 40 days.")
        let past = CredentialExpiry(
            key: "ca", label: "x", raw: Int(now.timeIntervalSince1970) - 3 * 86_400,
            warningDays: 90, now: now)
        XCTAssertEqual(HtmlReport.credentialSentence(past),
                       "The Jamf Pro built-in CA expired 3 days ago.")
    }

    func testTheDoctorRowListsOnlyRefusalsAndNeverInventsAPrivilege() {
        let named = FailureCause(kind: .missingPermission, names: ["Read X"], hint: nil, exitCode: 5)
        let bare = FailureCause(kind: .missingPermission, names: [], hint: nil, exitCode: 5)
        let notSet = FailureCause(kind: .notConfiguredOnServer, names: [], hint: nil, exitCode: 4)
        XCTAssertTrue(ConfigDoctorService.serverHealthRows(refused: [kind: notSet]).isEmpty)
        let row = ConfigDoctorService.serverHealthRows(refused: [kind: named]).first
        XCTAssertEqual(row?.id, "server_health.not_permitted")
        XCTAssertTrue(row?.detail.contains("Read X") == true)
        let none = ConfigDoctorService.serverHealthRows(refused: [kind: bare]).first
        XCTAssertTrue(none?.detail.contains("cannot read") == true)
        XCTAssertEqual(none?.title, "Some server sources are not permitted")
        let settings = ConfigDoctorService.serverHealthRows(
            refused: ["sso-settings": bare],
            catalogPrivileges: { $0 == "sso-settings" ? ["Read SSO Settings"] : [] }).first
        XCTAssertEqual(settings?.detail, "SSO settings needs Read SSO Settings")
    }

    func testALinkedKindFolderIsUnreadableNotNotCollected() throws {
        let real = dir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: dir.appendingPathComponent(kind))
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent(kind), withDestinationURL: real)
        guard case .unreadable? = fact() else {
            return XCTFail("a linked kind folder: \(String(describing: fact()))")
        }
    }

    func testAPlantedLinkDoesNotHideARecordedRefusal() throws {
        let outside = dir.appendingPathComponent("outside.json")
        try Data(#"{"notAfter":1900000000}"#.utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("\(kind)/\(kind)_20260921T120000.json"),
            withDestinationURL: outside)
        fail(.missingPermission, names: ["Read X"], exit: 5)
        XCTAssertEqual(fact(), .notPermitted(["Read X"]))
        fail(.notConfiguredOnServer, exit: 4)
        XCTAssertEqual(fact(), .notConfigured)
    }

    func testAPrivilegeListPastTheStoredBoundSaysItsTrueTotal() {
        let names = (1...60).map { "Read \($0)" }
        XCTAssertTrue(ServerHealth.privilegeText(names).hasSuffix("(5 of 60 shown)"),
                      ServerHealth.privilegeText(names))
    }

    func testAJamfSchoolWorkspaceGetsNoDoctorRowAndNoTab() throws {
        // State a Jamf Pro workspace turns into a row: only the product guard keeps School clear.
        let root = dir.appendingPathComponent("root", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("schoolws"), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let stateStore = StateFileStore(directory: try WorkspacePaths.stateDir(for: "schoolws"))
        stateStore.record(.failed(exitCode: 5), report: kind, at: now, cause: FailureCause(
            kind: .missingPermission, names: ["Read X"], hint: nil, exitCode: 5))
        let proConfig = try ConfigLoader.loadFromString("jamf_cli:\n  profile: schoolws\n")
        XCTAssertFalse(ConfigDoctorService.serverHealthRows(profile: "schoolws", config: proConfig)
            .isEmpty, "the seeded refusal makes a Jamf Pro workspace a row")
        let config = try ConfigLoader.loadFromString("school_cli:\n  enabled: true\n")
        XCTAssertEqual(ProfileProductType.detect(from: config, profile: "schoolws").type,
                       .jamfSchool)
        XCTAssertTrue(ConfigDoctorService.serverHealthRows(profile: "schoolws", config: config)
            .isEmpty)
        XCTAssertFalse(SchoolDashboard.sheetNames.contains(SheetID.serverAdminHealth.rawValue))
    }

    // MARK: - Notifications

    private func notifications(_ json: String) throws -> ServerHealth {
        let notices = dir.appendingPathComponent("jamf-pro-notifications", isDirectory: true)
        try FileManager.default.createDirectory(at: notices, withIntermediateDirectories: true)
        try json.write(
            to: notices.appendingPathComponent("jamf-pro-notifications_20260921T120000.json"),
            atomically: true, encoding: .utf8)
        return ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
    }

    func testZeroNotificationsReadNoneVisibleToThisLogin() throws {
        let health = try notifications("[]")
        XCTAssertEqual(health.notificationFigure?.value.total, 0)
        XCTAssertEqual(ServerHealth.text(for: health.notifications), "None visible to this login")
        XCTAssertTrue(health.hasAttempt)
    }

    func testTypesAreCountedSortedAndCappedAtFiveWithNOfM() throws {
        let types = ["B", "B", "A", "C", "C", "C", "D", "E", "F", "G"]
            .map { #"{"type":"\#($0)"}"# }.joined(separator: ",")
        let health = try notifications("[\(types)]")
        let figure = try XCTUnwrap(health.notificationFigure?.value)
        XCTAssertEqual(figure.total, 10)
        XCTAssertEqual(figure.shown.map(\.name), ["C", "B", "A", "D", "E"])
        XCTAssertEqual(figure.types.count, 7)
        XCTAssertEqual(ServerHealth.text(for: health.notifications),
                       "10 (C: 3, B: 2, A: 1, D: 1, E: 1) · 5 of 7 types")
    }

    func testATypeIsShownAsJamfNamesItAndAMissingOneIsUnknown() throws {
        let health = try notifications(#"[{"type":"PATCH_EXTENTION_ATTRIBUTE"},{}]"#)
        XCTAssertEqual(health.notificationFigure?.value.types.map(\.name),
                       ["PATCH_EXTENTION_ATTRIBUTE", "Unknown type"])
        XCTAssertTrue(health.expiringCredentials.isEmpty, "never folded into the credentials")
    }

    func testANotificationsRefusalIsNotPermittedAndABadSnapshotIsUnreadable() throws {
        store.record(.failed(exitCode: 5), report: "jamf-pro-notifications", at: now,
                     cause: FailureCause(kind: .missingPermission, names: [], hint: nil,
                                         exitCode: 5))
        XCTAssertEqual(ServerHealth.load(dataDir: dir, warningDays: 90, now: now).notifications,
                       .notPermitted([]))
        XCTAssertEqual(try notifications(#"{"other":1}"#).notifications, .unreadable)
    }

    /// A list with an entry that is not a record was not read whole: the three screen lists read
    /// through `recordRows` as the writers do, so a stray entry never drops out of a count.
    func testAListWithAnEntryThatIsNotARecordIsUnreadableNotCountedShort() throws {
        XCTAssertEqual(try notifications(#"[{"type":"A"},"stray"]"#).notifications, .unreadable)
        try hygiene(ServerHealth.vppKind, #"[{"id":"1","locationName":"A"},7]"#)
        try hygiene(ServerHealth.adeSyncsKind, #"[{"instanceId":"1","syncState":"OK"},null]"#)
        let health = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        XCTAssertEqual(health.volumePurchasing, .unreadable)
        XCTAssertEqual(health.adeSyncs, .unreadable)
    }

    func testListsOfRecordsAndAnEmptyListStayRead() throws {
        try hygiene(ServerHealth.vppKind, #"[{"id":"1","locationName":"A"}]"#)
        try hygiene(ServerHealth.adeSyncsKind, "[]")
        let health = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        guard case .value(.licences(let figures), _) = health.volumePurchasing else {
            return XCTFail("one location is a read list: \(health.volumePurchasing)")
        }
        XCTAssertEqual(figures.count, 1)
        guard case .value(.adeSyncs(let syncs), _) = health.adeSyncs else {
            return XCTFail("an empty list is read, not unreadable: \(health.adeSyncs)")
        }
        XCTAssertTrue(syncs.isEmpty)
    }

    // MARK: - Admin hygiene (opt-in)

    private func hygiene(_ kind: String, _ json: String) throws {
        let folder = dir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try json.write(to: folder.appendingPathComponent("\(kind)_20260921T120000.json"),
                       atomically: true, encoding: .utf8)
    }

    func testAnAccountsSnapshotWithoutItsUnknownTalliesIsNotRead() throws {
        try hygiene("admin-accounts", #"{"total":4,"fullAccessLocal":1,"fullAccessFederated":0,"#
            + #""withFailedLogins":2,"passwordOlderThanYear":1,"passwordAgeUnknown":0}"#)
        let health = ServerHealth.load(
            dataDir: dir, warningDays: 90, now: now, optIn: ["admin-accounts"])
        if case .value = health.adminHygiene.first?.fact { XCTFail("a missing tally read as 0") }
    }

    func testAnOptedInSourceReadsItsCountsAndAnotherIsHidden() throws {
        try hygiene("laps-pending-rotations", #"{"totalCount":3}"#)
        try hygiene("admin-accounts", #"{"total":4,"fullAccessLocal":1,"fullAccessFederated":0,"#
            + #""withFailedLogins":2,"passwordOlderThanYear":1,"passwordAgeUnknown":0,"failedLoginsUnknown":0}"#)
        let none = ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
        XCTAssertTrue(none.adminHygiene.isEmpty, "opted out: the snapshot on disk is not shown")
        XCTAssertFalse(none.hasAttempt)
        let health = ServerHealth.load(
            dataDir: dir, warningDays: 90, now: now,
            optIn: ["laps-pending-rotations", "admin-accounts", "api-integrations"])
        XCTAssertEqual(health.adminHygiene.map(\.kind),
                       ["laps-pending-rotations", "admin-accounts", "api-integrations"])
        XCTAssertEqual(health.lapsPendingFigure, 3)
        XCTAssertTrue(health.hasAttempt)
        guard case .value(.accounts(let accounts), _) = health.adminHygiene[1].fact else {
            return XCTFail("expected accounts")
        }
        XCTAssertEqual(accounts.withFailedLogins, 2)
        XCTAssertEqual(health.adminHygiene[2].fact, .notCollected, "listed, never attempted")
        XCTAssertEqual(ServerHealth.text(for: health.adminHygiene[0].fact), "3")
        XCTAssertEqual(
            ServerHealth.text(for: health.adminHygiene[1].fact),
            "Total: 4 · Full access, local: 1 · Full access, federated: 0 · With failed logins: 2"
                + " · Password over a year old: 1 · Password age unknown: 0")
    }

    func testAHygieneCountThatIsNegativeFractionalOrHugeIsUnreadable() throws {
        for bad in ["-3", "2.7", "1e30"] {
            try hygiene("laps-pending-rotations", "{\"totalCount\":\(bad)}")
            let health = ServerHealth.load(
                dataDir: dir, warningDays: 90, now: now, optIn: ["laps-pending-rotations"])
            XCTAssertEqual(health.adminHygiene.first?.fact, .unreadable, bad)
            XCTAssertNil(health.lapsPendingFigure, bad)
        }
    }

    func testARefusalOfAnOptedOutKindRaisesNoDoctorRow() {
        let laps = ServerHealth.lapsKind
        let cause = FailureCause(kind: .missingPermission, names: ["X"], hint: nil, exitCode: 5)
        let refused = [laps: cause, kind: cause]
        let off = ConfigDoctorService.standingRefusals(refused, optedIn: [])
        XCTAssertEqual(Set(off.keys), [kind], "refused while on, then switched off")
        XCTAssertEqual(
            Set(ConfigDoctorService.standingRefusals(refused, optedIn: [laps]).keys), [laps, kind])
        XCTAssertTrue(ConfigDoctorService.serverHealthRows(refused: [:]).isEmpty)
    }

    func testAStaleNotificationFigureIsNotAnHtmlWarningAndTheTabSaysAsOf() throws {
        let stale = Date(timeIntervalSince1970: 1_780_000_000)
        func inputs(_ stale: Date?, _ report: HtmlReport) -> HtmlReport.Inputs {
            var inputs = report.loadInputs(for: [])
            inputs.serverHealth = ServerHealth(
                credentials: [],
                notifications: .value(.notifications(.init(types: ["A", "A"])), stale: stale))
            return inputs
        }
        let report = HtmlReport(config: ReportConfig(), dataDir: dir)
        XCTAssertFalse(report.attentionItems(inputs(stale, report), shown: [])
            .contains { $0.text.contains("notification") })
        XCTAssertTrue(report.attentionItems(inputs(nil, report), shown: [])
            .contains { $0.text.contains("notification") })

        let folder = dir.appendingPathComponent("jamf-pro-notifications", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #"[{"type":"A"}]"#.write(
            to: folder.appendingPathComponent("jamf-pro-notifications_20260921T120000.json"),
            atomically: true, encoding: .utf8)
        store.record(.landed, report: "jamf-pro-notifications", at: now)
        store.record(.failed(exitCode: 1), report: "jamf-pro-notifications", at: now)
        let workbook = Workbook()
        try CoreDashboard(config: ReportConfig(), dataDir: dir, workbook: workbook)
            .writeServerAdminHealth()
        let csv = try XCTUnwrap(workbook.sheet(named: "Server and Admin Health")?
            .csvText(percentFormat: .standard))
        XCTAssertTrue(csv.contains("no longer measured"), csv)
    }

    func testAZeroLAPSCountSaysNonePendingAndAnUnreadableSnapshotSaysSo() throws {
        try hygiene("laps-pending-rotations", #"{"totalCount":0}"#)
        try hygiene("api-integrations", #"{"total":"many"}"#)
        let health = ServerHealth.load(
            dataDir: dir, warningDays: 90, now: now,
            optIn: ["laps-pending-rotations", "api-integrations"])
        XCTAssertEqual(ServerHealth.text(for: health.adminHygiene[0].fact), "None pending")
        XCTAssertEqual(health.adminHygiene[1].fact, .unreadable)
    }

    func testARefusedOptInSourceIsAdviceNotAFailure() throws {
        store.record(.failed(exitCode: 5), report: "laps-pending-rotations", at: now,
                     cause: FailureCause(kind: .missingPermission,
                                         names: ["View Local Admin Password"], hint: nil, exitCode: 5))
        let health = ServerHealth.load(
            dataDir: dir, warningDays: 90, now: now, optIn: ["laps-pending-rotations"])
        XCTAssertEqual(health.adminHygiene[0].fact, .notPermitted(["View Local Admin Password"]))
    }
}
