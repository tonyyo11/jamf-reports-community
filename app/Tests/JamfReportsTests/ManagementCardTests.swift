import Foundation
import XCTest
@testable import JamfReports

final class ManagementCardTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_794_000_000)
    private let rule = StaleRule(days: 30)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    private func mac(
        _ id: String, managed: String = "Managed", _ configure: (inout ManagementFacts) -> Void
    ) -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: id, source: "test")
        record.name = "mac-\(id)"
        record.managedState = managed
        record.daysSinceContact = 1
        var facts = ManagementFacts(item: [:])
        configure(&facts)
        record.management = facts
        return record
    }

    private func health(_ records: [DeviceInventoryRecord]) -> ManagementHealth {
        ManagementHealth(records: records, rule: rule, now: now)
    }

    private func row(_ card: ManagementCard?, _ id: String) -> ManagementCard.Row? {
        guard let card else { return nil }
        return (card.gaps + card.warnings + card.counts + card.settings).first { $0.id == id }
    }

    // MARK: - Counts and denominators

    func testManagedCountExcludesUnmanagedMacs() {
        let list = [mac("a") { $0.supervised = true }, mac("b", managed: "Unmanaged") { _ in }]
        XCTAssertEqual(health(list).managedCount, 1)
    }

    func testRowNamesCountAndDenominator() {
        let list = [
            mac("a") { $0.userApprovedMDM = false }, mac("b") { $0.userApprovedMDM = true },
            mac("c") { $0.supervised = true },
        ]
        let card = ManagementCard.build(health: health(list), tokens: .empty)
        let approved = row(card, "finding.notUserApproved")
        XCTAssertEqual(approved?.value, "1 of 2 Macs")
        XCTAssertEqual(approved?.tone, .gap)
        XCTAssertEqual(approved?.opens, DeviceQuery(
            platforms: [.macOS], predicates: [.reason(.management(.notUserApproved))],
            shown: ShownFigure(count: 1, figure: .other)))
        XCTAssertEqual(card?.gaps.map(\.id), ["finding.notUserApproved"])
    }

    func testGapWithNoMacsIsNeutralAndNotAButton() {
        let list = [mac("a") { $0.userApprovedMDM = true }]
        let approved = row(ManagementCard.build(health: health(list), tokens: .empty),
                           "finding.notUserApproved")
        XCTAssertEqual(approved?.value, "0 of 1 Macs")
        XCTAssertEqual(approved?.tone, .neutral)
        XCTAssertNil(approved?.opens)
    }

    func testToggleReportsNotReportedAsManagedLessEvaluated() {
        let list = [
            mac("a") { $0.recoveryLockEnabled = true }, mac("b") { $0.recoveryLockEnabled = false },
            mac("c") { $0.supervised = true }, mac("d") { $0.supervised = true },
        ]
        let card = ManagementCard.build(health: health(list), tokens: .empty)
        XCTAssertEqual(row(card, "toggle.recoveryLock")?.value, "Macs: on 1 · off 1 · not reported 2")
        XCTAssertEqual(row(card, "toggle.recoveryLock")?.tone, .neutral)
    }

    func testBinaryRowNamesTheNewestVersionAndBreakdownsKeepJamfsValues() {
        let list = [
            mac("a") { $0.binaryVersion = BinaryVersion("11.33.1") },
            mac("b") { $0.binaryVersion = BinaryVersion("11.32.0") },
            mac("c") { $0.attestationStatus = "DEVICE_PROPERTIES_MISMATCH" },
            mac("d") { $0.attestationStatus = "SUCCESS" },
        ]
        let card = ManagementCard.build(health: health(list), tokens: .empty)
        XCTAssertEqual(row(card, "finding.binaryBehind")?.title,
                       "Jamf binary behind the newest binary in this fleet (11.33)")
        XCTAssertEqual(row(card, "finding.binaryBehind")?.tone, .neutral)
        XCTAssertEqual(row(card, "finding.attestationProblem")?.breakdown,
                       "Device properties mismatch 1")
    }

    func testBinaryRowNamesTheServerVersionWhenThereIsOne() {
        let list = [
            mac("a") { $0.binaryVersion = BinaryVersion("11.33.1") },
            mac("b") { $0.binaryVersion = BinaryVersion("11.33.0") },
        ]
        let health = ManagementHealth(records: list, rule: StaleRule(days: 30), now: Date(),
                                      serverVersion: BinaryVersion("11.34.0"))
        let card = ManagementCard.build(health: health, tokens: .empty)
        XCTAssertEqual(row(card, "finding.binaryBehind")?.title,
                       "Jamf binary behind the server version (11.34)")
        XCTAssertEqual(row(card, "finding.binaryBehind")?.value, "2 of 2 Macs")
        XCTAssertEqual(row(card, "finding.binaryBehind")?.tone, .neutral)
    }

    func testBreakdownLineShowsAtMostFiveValuesAndSaysHowManyThereAre() {
        let list = (1...8).map { index in
            mac("m\(index)") { $0.attestationStatus = "FAIL_\(index)" }
        }
        let card = ManagementCard.build(health: health(list), tokens: .empty)
        let line = row(card, "finding.attestationProblem")?.breakdown ?? ""
        XCTAssertEqual(line.components(separatedBy: " · ").count, 6, line)
        XCTAssertTrue(line.hasSuffix("5 of 8 values"), line)
    }

    // MARK: - Hidden when empty

    func testNoFactsAndNoTokenSnapshotIsNoCard() {
        XCTAssertNil(ManagementCard.build(health: nil, tokens: .empty))
        XCTAssertNil(ManagementCard.build(health: health([mac("a") { _ in }]), tokens: .empty))
    }

    // MARK: - Token wording

    private func token(_ date: String?) -> EnrollmentToken {
        var row: [String: Any] = ["name": "Macs"]
        if let date { row["tokenExpirationDate"] = date }
        return EnrollmentToken(row: row, warningDays: 90, now: now, calendar: calendar)
    }

    private var today: String {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func day(_ offset: Int) -> String {
        let date = calendar.date(byAdding: .day, value: offset, to: now) ?? now
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func testTokenRowsWordExpiredExpiringAndNotReportedApart() {
        let expired = ManagementCard.tokenRow(token(day(-3)), position: 0)
        XCTAssertEqual(expired.value, "expired 3 days ago")
        XCTAssertEqual(expired.tone, .gap)
        let expiring = ManagementCard.tokenRow(token(day(12)), position: 1)
        XCTAssertEqual(expiring.value, "expires in 12 days")
        XCTAssertEqual(expiring.tone, .warning)
        let fine = ManagementCard.tokenRow(token(day(200)), position: 2)
        XCTAssertEqual(fine.tone, .neutral)
        let none = ManagementCard.tokenRow(token(nil), position: 3)
        XCTAssertEqual(none.value, "not reported")
        XCTAssertEqual(none.tone, .neutral)
        XCTAssertEqual(ManagementCard.tokenWording(days: 0), "expires today")
        XCTAssertEqual(ManagementCard.tokenWording(days: 1), "expires in 1 day")
        XCTAssertEqual(ManagementCard.tokenWording(days: -1), "expired 1 day ago")
    }

    func testTokenNotesNotCollectedAndCouldNotBeReadAreDifferentWords() {
        let withFacts = health([mac("a") { $0.supervised = true }])
        let notCollected = ManagementCard.build(health: withFacts, tokens: .empty)
        let unreadable = ManagementCard.build(health: withFacts, tokens: .unreadable)
        XCTAssertEqual(notCollected?.tokenNote,
                       "Automated Device Enrollment token: not collected")
        XCTAssertEqual(unreadable?.tokenNote,
                       "Automated Device Enrollment token: could not be read")
        // Unreadable is worth a card on its own; "not collected" alone is not.
        XCTAssertNotNil(ManagementCard.build(health: nil, tokens: .unreadable))
    }

    func testTokenRowsShowWithoutAComputersSnapshot() {
        let snapshot = EnrollmentTokenSnapshot(
            tokens: [token(day(5))], isDetected: true, readFailed: false)
        let card = ManagementCard.build(health: nil, tokens: snapshot)
        XCTAssertEqual(card?.tokens.count, 1)
        XCTAssertNil(card?.tokenNote)
    }

    // MARK: - Computers filter and detail

    func testManagementFilterHoldsGapsAndWarningsNotNeutralFindings() {
        let list = [
            mac("gap") { $0.userApprovedMDM = false },
            mac("neutral") { $0.supervised = false },
            mac("clean") { $0.userApprovedMDM = true },
        ]
        let result = health(list)
        let rows = DevicesView.buildRows(
            devices: list, query: "", osFilter: nil, filter: .management,
            sortOrder: [], policy: .default, staleRule: rule, contactGapDays: 14, now: Date(),
            needsManagementAttention: { result.needsAttention($0) },
            searchableText: { $0.searchableText },
            risk: { device in
                RiskScoringService.risk(
                    for: device, agentCheck: nil, policy: .default, staleRule: self.rule, now: Date())
            })
        XCTAssertEqual(rows.map(\.device.name), ["mac-gap"])
    }

    func testDetailRowsOmitUnreportedFieldsAndKeepJamfValues() {
        var facts = ManagementFacts(item: [:])
        XCTAssertTrue(ManagementDetail.rows(facts, now: now, calendar: calendar).isEmpty)
        facts.supervised = false
        facts.attestationStatus = "DEVICE_PROPERTIES_MISMATCH"
        facts.mdmProfileExpiration = now.addingTimeInterval(10 * 86_400)
        let rows = Dictionary(
            uniqueKeysWithValues: ManagementDetail.rows(facts, now: now, calendar: calendar))
        XCTAssertEqual(rows["Supervised"], "No")
        XCTAssertEqual(rows["Attestation"], "Device properties mismatch")
        XCTAssertTrue(rows["MDM profile"]?.hasSuffix("expires in 10 days") ?? false)
        XCTAssertNil(rows["MDM capable"])
        XCTAssertEqual(rows.count, 3)
    }

    func testEnrollmentTypeReadsInJamfProWording() {
        let expected = [
            "none": "None", "supervised": "Supervised", "device": "Device",
            "user": "User", "unknown": "Unknown", " Supervised ": "Supervised",
            "SOMETHING_NEW": "Something new",
        ]
        for (raw, shown) in expected {
            XCTAssertEqual(ManagementDetail.enrollmentTypeValue(raw), shown, raw)
        }
        var facts = ManagementFacts(item: [:])
        facts.appleEnrollmentType = "supervised"
        let rows = Dictionary(
            uniqueKeysWithValues: ManagementDetail.rows(facts, now: now, calendar: calendar))
        XCTAssertEqual(rows["Enrollment type"], "Supervised")

        let list = [
            mac("a") { $0.appleEnrollmentType = "supervised" },
            mac("b") { $0.appleEnrollmentType = "supervised" },
            mac("c") { $0.appleEnrollmentType = "device" },
        ]
        let card = ManagementCard.build(health: health(list), tokens: .empty)
        XCTAssertEqual(row(card, "values.appleEnrollmentType")?.breakdown,
                       "Supervised 2 · Device 1")
    }

    func testRemediationFollowsTheGaps() {
        var facts = ManagementFacts(item: [:])
        XCTAssertTrue(ManagementDetail.remediation(facts, warningDays: 90, now: now).isEmpty)
        facts.mdmProfileExpiration = now.addingTimeInterval(-86_400)
        facts.userApprovedMDM = false
        facts.mdmCapable = false
        let lines = ManagementDetail.remediation(facts, warningDays: 90, now: now)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("Re-enroll"))
        XCTAssertTrue(lines[1].contains("System Settings"))
        facts.mdmProfileExpiration = now.addingTimeInterval(86_400)
        XCTAssertTrue(ManagementDetail.remediation(facts, warningDays: 90, now: now)[0]
            .contains("renews"))
    }

    // MARK: - Unreadable inventory

    func testAnUnreadableComputersSnapshotShowsANoteNeverNothing() {
        var snapshot = DeviceInventorySnapshot.empty
        XCTAssertFalse(ManagementCard.unreadableInventory(snapshot))
        snapshot.warnings = ["Could not parse computers_2026.json"]
        XCTAssertTrue(ManagementCard.unreadableInventory(snapshot))
        let card = ManagementCard.build(
            health: nil, tokens: .empty, inventoryUnreadable: true)
        XCTAssertEqual(card?.inventoryNote, "Computers snapshot: could not be read")
        XCTAssertTrue(card?.gaps.isEmpty ?? false)
        XCTAssertNil(ManagementCard.build(health: nil, tokens: .empty))
    }

    func testLoadSaysCouldNotBeReadForUnreadableInventoryAndAnUnresolvableDataFolder() {
        var snapshot = DeviceInventorySnapshot.empty
        snapshot.warnings = ["Could not read computers.json"]
        let card = ManagementCard.load(
            profile: "", inventory: snapshot, warningDays: 90)
        XCTAssertEqual(card?.inventoryNote, "Computers snapshot: could not be read")
        XCTAssertEqual(card?.tokenNote,
                       "Automated Device Enrollment token: could not be read")
    }

    func testBatteryCapacityThatCannotBeANumberIsNotReported() {
        for bad in [1e30, -1e30, Double.infinity, Double.nan] {
            var facts = ManagementFacts(item: [:])
            facts.batteryCapacityPercent = bad
            XCTAssertTrue(ManagementDetail.rows(facts, now: now).isEmpty, "\(bad)")
        }
        var facts = ManagementFacts(item: [:])
        facts.batteryCapacityPercent = 87.4
        XCTAssertEqual(ManagementDetail.rows(facts, now: now).first?.1, "87%")
    }

    // MARK: - Enrollment safety net

    /// A Computers inventory that could not be read reaches the safety net as unread, never
    /// as an empty fleet.
    func testAnUnreadableInventoryLeavesTheSafetyNetNotJudged() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-card-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let stamp = formatter.string(from: now.addingTimeInterval(-60))
        func save(_ kind: String, _ text: String) throws {
            let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try text.write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"),
                           atomically: true, encoding: .utf8)
        }
        try save(ReportEngine.adeDevicesKind,
                 #"{"instances":1,"rows":[{"serialNumber":"AAA1","model":"MacBook Air"}]}"#)
        try save(ReportEngine.prestageScopeKind, #"{"serialsByPrestageId":{}}"#)
        try save("computers", "not json")
        try SiteScopeRecord(scope: .notApplicable, collectedAt: now, profile: "p")
            .save(stateDir: dataDir.appendingPathComponent("state", isDirectory: true))
        let unread = DeviceInventorySnapshot(
            devices: [], patchTitles: [], sourceFiles: [], warnings: ["could not read"],
            generatedAt: "", generatedDate: nil, isDemo: false)
        let card = try XCTUnwrap(ManagementCard.load(
            dataDir: dataDir, inventory: unread, warningDays: 90, hasJamfPro: true, now: now))
        let net = try XCTUnwrap(card.safetyNet)
        XCTAssertEqual(net.section, .notJudged("Not judged: inventory could not be read"))
        XCTAssertNil(net.neverEnrolled)
    }

    func testTheSafetyNetAloneKeepsTheCardAndNotCollectedAddsNothing() {
        let net = EnrollmentSafetyNet(section: .notJudged("Not judged: reason"))
        XCTAssertEqual(ManagementCard.build(health: nil, tokens: .empty, safetyNet: net)?
            .safetyNet, net)
        XCTAssertNil(ManagementCard.build(health: nil, tokens: .empty, safetyNet: nil))
        XCTAssertEqual(net.sectionNote, "Not judged: reason")
        XCTAssertEqual(EnrollmentSafetyNet(section: .noInstances).sectionNote,
                       "No Automated Device Enrollment instances on this server")
    }

    func testTheFactsAreWordedAsMacsAndDevices() {
        var net = EnrollmentSafetyNet(section: .judged)
        net.neverEnrolled = 1
        net.notOnADEList = 3
        net.notMacs = 0
        XCTAssertEqual(net.factLines, [
            "Assigned, never enrolled: 1 Mac", "Enrolled, not on this server's ADE list: 3 Macs",
        ])
    }
}

final class ManagementDisplayValueTests: XCTestCase {
    func testScreamingSnakeValuesReadAsSentences() {
        XCTAssertEqual(ManagementDetail.displayValue("ALLOW_BOOTING_FROM_EXTERNAL_MEDIA"),
                       "Allow booting from external media")
        XCTAssertEqual(ManagementDetail.displayValue("PENDING"), "Pending")
        XCTAssertEqual(ManagementDetail.displayValue("Device Enrollment"), "Device Enrollment")
        XCTAssertEqual(ManagementDetail.displayValue(" 85% "), "85%")
        XCTAssertEqual(ManagementDetail.displayValue("DISABLED"), "Disabled")
        XCTAssertEqual(ManagementDetail.displayValue("C02XK1ABJG5H"), "C02XK1ABJG5H", "a serial")
        XCTAssertEqual(ManagementDetail.displayValue("MDM"), "MDM", "a short acronym")
        XCTAssertEqual(ManagementDetail.statusValue("DISABLED"), "Disabled")
        XCTAssertEqual(ManagementDetail.statusValue("NOT_COLLECTED"), "Not collected")
        XCTAssertEqual(ManagementDetail.statusValue("JSMITH"), "JSMITH", "a name in capitals")
        XCTAssertEqual(ManagementDetail.statusValue("FINANCE"), "FINANCE")
        XCTAssertEqual(ManagementDetail.statusValue("NOT_APPLICABLE"), "Not applicable")
        XCTAssertEqual(ManagementDetail.statusValue("ENCRYPTING_PAUSED"), "Encrypting paused")
        XCTAssertEqual(ManagementDetail.statusValue("FIELD_OPS"), "FIELD_OPS", "a name with _")
    }

    /// `statusWords` follows what `SecurityControlPolicy.reading` knows: each word its vocabulary
    /// names, as Jamf sends it (upper case, `_` for a space), is rewritten, never left raw.
    func testEveryWordTheSecurityReadingKnowsIsAStatusWord() {
        let vocabulary = [
            "not collected", "not available", "not applicable", "not supported", "unknown",
            "pending", "some partitions", "no partitions", "disabled", "unencrypted", "inactive",
            "decrypting", "decrypted", "missing", "encrypting paused", "disconnected",
            "unconnected", "enabled", "encrypted", "escrowed", "installed", "active", "running",
            "connected",
        ]
        for word in vocabulary {
            let token = word.uppercased().replacingOccurrences(of: " ", with: "_")
            XCTAssertNotEqual(ManagementDetail.statusValue(token), token,
                              "\(token) is read by SecurityControlPolicy but shown raw")
        }
    }

    /// Values as jamf-cli and Jamf send them: `pro audit` WARNING/INFO, `policy-status` warning,
    /// Protect High/Informational and its disconnect codes, a report's `device_type`.
    func testJamfValuesSentAsCodesReadAsWords() {
        XCTAssertEqual(ManagementDetail.severityValue("WARNING"), "Warning")
        XCTAssertEqual(ManagementDetail.severityValue("INFO"), "Info")
        XCTAssertEqual(ManagementDetail.severityValue("warning"), "Warning")
        XCTAssertEqual(ManagementDetail.severityValue("High"), "High")
        XCTAssertEqual(ManagementDetail.severityValue("Informational"), "Informational")
        XCTAssertEqual(ManagementDetail.severityValue("NEW_LEVEL"), "New level")
        XCTAssertEqual(ManagementDetail.disconnectReasonValue("MQTT_KEEP_ALIVE_TIMEOUT"),
                       "Keep-alive timed out")
        XCTAssertEqual(ManagementDetail.disconnectReasonValue("CONNECTION_LOST"), "Connection lost")
        XCTAssertEqual(ManagementDetail.disconnectReasonValue("SERVER_INITIATED_DISCONNECT"),
                       "Server initiated disconnect")
        XCTAssertEqual(ManagementDetail.policyCheckValue("no_scope"), "No scope")
        XCTAssertEqual(ManagementDetail.policyCheckValue("future_check"), "future_check")
        XCTAssertEqual(ManagementDetail.deviceTypeValue("Mobile"), "Mobile")
        XCTAssertEqual(ManagementDetail.securityValue("false"), "Off")
        XCTAssertEqual(ManagementDetail.securityValue("APP_STORE_AND_IDENTIFIED_DEVELOPERS"),
                       "App store and identified developers")
    }

    func testTimestampTextKeepsWhatItCannotParse() {
        XCTAssertEqual(DevicesView.timestampText("2026-11-15T03:20:06.123Z"), "2026-11-15T03:20:06Z")
        XCTAssertEqual(DevicesView.timestampText("never"), "never")
        XCTAssertEqual(DevicesView.timestampText(""), "")
    }
}
