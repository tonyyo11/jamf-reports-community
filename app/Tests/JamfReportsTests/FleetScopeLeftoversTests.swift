import XCTest
@testable import JamfReports

/// The leftovers of the unmanaged-exclusion work (#565): the binary-missing clause of the scope
/// note, School devices of no known platform, the webhook count and the match-share footnotes.
final class FleetScopeLeftoversTests: XCTestCase {
    private let on = FleetScope(excludesUnmanaged: true)
    private let day = Date(timeIntervalSince1970: 1_762_000_000)

    private func computer(
        id: String, serial: String, managed: Bool, checkIn: String?
    ) -> [String: Any] {
        var general: [String: Any] = ["remoteManagement": ["managed": managed]]
        if let checkIn { general["lastCheckIn"] = checkIn }
        return ["id": id, "general": general, "hardware": ["serialNumber": serial]]
    }

    // MARK: - Binary-missing clause

    func testTheKeysCountUnmanagedMacsThatNeverCheckedIn() throws {
        let keys = try XCTUnwrap(on.unmanagedKeys(computers: [
            computer(id: "1", serial: "A", managed: false, checkIn: nil),
            computer(id: "2", serial: "B", managed: false, checkIn: "2026-12-01T10:00:00Z"),
            computer(id: "3", serial: "C", managed: true, checkIn: nil),
        ], compliance: [["serial": "Z", "managed": false]]))
        XCTAssertEqual(keys.unmanagedCount, 3)
        XCTAssertEqual(keys.unmanagedNoBinaryCount, 1,
                       "only the unmanaged Mac with no check-in; a compliance-only Mac has no dates")
    }

    /// The Mac Outreach lists as binary missing (`BinaryMissingTests`): the row has no managed
    /// flag, device-compliance marks it unmanaged and it never checked in. It is left out of the
    /// figures and counted with the ones that stay under Outreach.
    func testAComplianceOnlyUnmanagedFlagIsCountedAsBinaryMissing() throws {
        let bare: [String: Any] = ["id": "9", "hardware": ["serialNumber": "S9"]]
        let keys = try XCTUnwrap(on.unmanagedKeys(
            computers: [bare], compliance: [["serial": "S9", "managed": false]]))
        XCTAssertEqual(keys.unmanagedCount, 1)
        XCTAssertEqual(keys.unmanagedNoBinaryCount, 1)
        XCTAssertLessThanOrEqual(keys.unmanagedNoBinaryCount, keys.unmanagedCount)
    }

    /// A Mac whose `computers` row has no check-in but whose compliance row reports a contact day
    /// has checked in: Outreach does not list it as binary missing (the merged record carries the
    /// compliance contact), so the note does not count it among the Macs that stay there.
    func testAComplianceContactDayKeepsAMacOffTheBinaryMissingCount() throws {
        let keys = try XCTUnwrap(on.unmanagedKeys(
            computers: [
                computer(id: "1", serial: "A", managed: false, checkIn: nil),
                computer(id: "2", serial: "B", managed: false, checkIn: nil),
                computer(id: "3", serial: "C", managed: false, checkIn: nil),
            ],
            compliance: [
                ["serial": "A", "managed": false, "days_since_contact": "2"],
                ["serial": "B", "managed": false, "last_contact": "yesterday"],
                ["serial": "C", "managed": false],
            ]))
        XCTAssertEqual(keys.unmanagedCount, 3)
        XCTAssertEqual(keys.unmanagedNoBinaryCount, 1, "only C has no check-in anywhere")
    }

    /// The merged record Outreach judges does not take a compliance row whose Jamf ID is another
    /// record's, so neither does the count; a row with no ID still joins by serial.
    func testAComplianceRowForAnotherJamfIDGivesNoContact() throws {
        let computers = [computer(id: "1", serial: "S", managed: false, checkIn: nil)]
        for (row, missing) in [(["id": "2"], 1), (["id": "1"], 0), ([:], 0)] {
            var compliance: [String: Any] = row
            compliance["serial"] = "S"
            compliance["managed"] = false
            compliance["days_since_contact"] = "2"
            let keys = try XCTUnwrap(
                on.unmanagedKeys(computers: computers, compliance: [compliance]))
            XCTAssertEqual(keys.unmanagedNoBinaryCount, missing, "\(row)")
            let outreach = DeviceInventoryService.records(
                computerRows: computers, complianceRows: [compliance], snapshotDate: day
            ).records.filter(\.isBinaryMissing)
            XCTAssertEqual(outreach.count, missing, "Outreach, \(row)")
        }
    }

    func testAComplianceFlagForAnotherJamfIDDoesNotMarkTheMacUnmanaged() throws {
        let bare: [String: Any] = ["id": "1", "hardware": ["serialNumber": "S"]]
        let keys = try XCTUnwrap(on.unmanagedKeys(
            computers: [bare], compliance: [["id": "2", "serial": "S", "managed": false]]))
        XCTAssertEqual(keys.unmanagedCount, 0)
        XCTAssertEqual(keys.unknownCount, 1)
    }

    func testTheNoteSaysHowManyLeftOutMacsHaveNoBinaryOnlyWhenSome() {
        var note = FleetScopeNote(macsLeftOut: 4, macsLeftOutNoBinary: 3)
        XCTAssertEqual(note.sentences[1], "3 of them have no Jamf binary and stay under Outreach.")
        note.macsLeftOutNoBinary = 1
        XCTAssertEqual(note.sentences[1], "1 of them has no Jamf binary and stays under Outreach.")
        for none in [nil, 0] {
            note.macsLeftOutNoBinary = none
            XCTAssertFalse(note.englishText.contains("Jamf binary"), "\(String(describing: none))")
        }
        XCTAssertFalse(
            FleetScopeNote(macsLeftOut: nil, macsLeftOutNoBinary: 2).englishText
                .contains("Jamf binary"), "an uncounted left-out has no 'of them'")
    }

    func testTheMarkerCarriesTheCountIntoTheNoteAndOmitsAZero() throws {
        let marker = RecordedFleetScope(macsKey: "unmanaged-out", macsLeftOut: 4, macsLeftOutNoBinary: 2)
        let decoded = try JSONDecoder().decode(
            RecordedFleetScope.self, from: JSONEncoder().encode(marker))
        XCTAssertEqual(decoded.macsLeftOutNoBinary, 2)
        XCTAssertEqual(FleetScopeNote(recorded: decoded)?.macsLeftOutNoBinary, 2)
        let none = try JSONEncoder().encode(RecordedFleetScope(macsKey: "unmanaged-out", macsLeftOut: 4))
        XCTAssertFalse(String(decoding: none, as: UTF8.self).contains("macsLeftOutNoBinary"))
    }

    // MARK: - School devices of no known platform

    func testSchoolNotesNameLeftOutDevicesOfNoKnownPlatform() {
        let snapshot = SchoolFleetService.devicesSnapshot(
            rows: SchoolScopeFleet.devices, date: SchoolScopeFleet.day)
        let scoped = snapshot.scoped(by: on)
        XCTAssertEqual(scoped.unplatformedLeftOut, 1)
        XCTAssertEqual(
            scoped.scopeNote.sentences.last,
            "1 unmanaged device of no known platform is left out of these figures.")
        let rowNote = SchoolFleetService.scopeNote(rows: SchoolScopeFleet.devices, scope: on)
        XCTAssertEqual(rowNote?.unplatformedLeftOut, 1)
        XCTAssertTrue(rowNote?.englishText.contains("of no known platform") == true)
    }

    func testNoUnplatformedSentenceWhenNoneAreLeftOutOrTheSwitchIsOff() {
        let rows = SchoolScopeFleet.devices.filter { ($0["os"] as? String) != "" }
        let note = SchoolFleetService.scopeNote(rows: rows, scope: on)
        XCTAssertFalse(note?.englishText.contains("no known platform") == true)
        let snapshot = SchoolFleetService.devicesSnapshot(
            rows: SchoolScopeFleet.devices, date: SchoolScopeFleet.day)
        XCTAssertNil(snapshot.scoped(by: .whole).unplatformedLeftOut)
    }

    // MARK: - Webhook suffix

    func testTheAlertSuffixSaysHowManyWereLeftOut() throws {
        func summary(_ marker: RecordedFleetScope) throws -> DailySummary {
            try DailySummary(
                date: "2026-12-17", totalDevices: 20, fileVaultPct: 90, compliancePct: 80,
                staleCount: 9, osCurrentPct: 70, crowdstrikePct: 60, patchPct: 50,
                source: "jamf-cli").recording(marker)
        }
        let rule = AlertRule(metric: "stale_count", when: "above", threshold: 1, lookbackDays: nil)
        let counted = RecordedFleetScope(macsKey: "unmanaged-out", macsLeftOut: 7)
        let hit = try XCTUnwrap(MetricAlertEvaluator.evaluate(
            rules: [rule], current: try summary(counted), prior: nil).first)
        XCTAssertTrue(hit.message.hasSuffix("(7 unmanaged left out)"), hit.message)
        let uncounted = RecordedFleetScope(macsKey: "unmanaged-out")
        let bare = try XCTUnwrap(MetricAlertEvaluator.evaluate(
            rules: [rule], current: try summary(uncounted), prior: nil).first)
        XCTAssertTrue(bare.message.hasSuffix("(unmanaged left out)"), bare.message)
    }

    // MARK: - Match-share footnotes

    private func device(
        _ key: String, platform: DevicePlatform = .macOS, managed: Bool? = true
    ) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: platform == .macOS ? .jamfProComputer : .jamfProMobile,
            platform: platform, name: key, sourceID: key, collected: day)
        if let managed { device.readings[.managed] = FleetDevice.onOff(managed) }
        return device
    }

    func testTheMatchNoteCountsTheUnmanagedDevicesLeftOutOfTheShare() throws {
        let devices = [
            device("a"), device("b", managed: false), device("c", managed: false),
            device("i", platform: .iPadOS, managed: false), device("j", platform: .iPadOS),
        ]
        let both = try XCTUnwrap(FleetScopeNote.matchShare(
            devices: devices, scope: on, macsOnly: false))
        XCTAssertEqual(both.macsLeftOut, 2)
        XCTAssertEqual(both.mobileLeftOut, 1)
        XCTAssertTrue(both.englishText.contains("2 unmanaged Macs are left out of these figures."))
        XCTAssertFalse(both.englishText.contains("count every device"),
                       "the share counts the kept devices, as the summary does")
        let macs = try XCTUnwrap(FleetScopeNote.matchShare(
            devices: devices, scope: on, macsOnly: true))
        XCTAssertNil(macs.mobileLeftOut, "Protect runs on Macs only")
        XCTAssertNil(FleetScopeNote.matchShare(
            devices: devices, scope: .whole, macsOnly: true))
    }

    func testTheMatchNoteLeavesAGroupUncountedWhenNoDeviceReportsAManagedState() throws {
        let devices = [
            device("a", managed: nil), device("b", managed: nil),
            device("i", platform: .iPadOS, managed: nil),
        ]
        let note = try XCTUnwrap(FleetScopeNote.matchShare(
            devices: devices, scope: on, macsOnly: false))
        XCTAssertNil(note.macsLeftOut, "uncounted, never 0")
        XCTAssertNil(note.mobileLeftOut)
        XCTAssertEqual(note.macsUnknown, 2)
        XCTAssertEqual(note.mobileUnknown, 1)
        XCTAssertTrue(note.englishText.contains("Unmanaged Macs could not be counted this run."))
        XCTAssertFalse(note.englishText.contains("0 unmanaged"))
    }

    /// Fleet's cards count the left-out devices as the match shares do: a group where no device
    /// reports a managed state is uncounted, never "0 unmanaged".
    func testTheFleetCardsLeaveAGroupUncountedWhenNoDeviceReportsAManagedState() throws {
        let none = [device("a", managed: nil), device("b", managed: nil)]
        let note = try XCTUnwrap(FleetCounts.leftOutNote(none, scope: on))
        XCTAssertNil(note.macsLeftOut)
        XCTAssertEqual(note.macsUnknown, 2)
        XCTAssertFalse(note.englishText.contains("0 unmanaged"))
        let counted = try XCTUnwrap(FleetCounts.leftOutNote(
            [device("a"), device("b", managed: false)], scope: on))
        XCTAssertEqual(counted.macsLeftOut, 1)
        XCTAssertNil(counted.mobileLeftOut, "no mobile device, nothing to say about them")
        XCTAssertNil(FleetCounts.leftOutNote(none, scope: .whole))
    }

    func testTheSecurityCloudPartCarriesTheNoteOnlyWithTheSwitchOn() {
        var kept = device("a")
        kept.layers[.securityCloud] = .record
        var out = device("b", managed: false)
        out.layers[.securityCloud] = .record
        func make(_ scope: FleetScope) -> SecurityCloudPartModel {
            SecurityCloudPartModel.make(
                read: .rows([SecurityRiskRow(
                    externalId: "a", riskCategory: "high", status: nil, connectorState: nil,
                    deploymentState: nil, osType: "macOS")]),
                correlation: nil, devices: [kept, out], withheldHours: nil, skipReason: nil,
                confirmed: true, collected: day, matchable: true, opensDeviceList: true,
                scope: scope)
        }
        XCTAssertNil(make(.whole).scopeNote)
        XCTAssertEqual(make(on).scopeNote?.macsLeftOut, 1)
        XCTAssertEqual(make(on).scopeNote?.wholeFleetFigures, ["Security Cloud match"])
    }
}
