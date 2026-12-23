import XCTest
@testable import JamfReports

/// The `management` object of a Jamf Pro day's summary: four `{met, of}` shares counted by the
/// calculator the Health Audit card reads, kept whole per day, compared only within one
/// definition on Trends and by the alert keys. Every Mac is invented. `SUCCESS`,
/// `PENDING` and `MDA_UNSUPPORTED_DUE_TO_HARDWARE` are the attestation words the 2.12 notes name.
@MainActor
final class ManagementSummaryTests: XCTestCase {
    /// Fixed: the fixture profile of Mac-31 expires in 2028, so a clock past that would move a share.
    private let now = Date(timeIntervalSince1970: 1_797_681_600)  // 2026-12-19 12:00 UTC
    private typealias Share = MobileSummary.Share

    private func iso(daysAhead: Int) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(Double(daysAhead) * 86_400))
    }

    /// A `computers` row built the way `ManagementHealthTests` builds one: `fields` go into
    /// `general`, `attestation` into `security`.
    private func record(
        _ id: String, managed: Bool = true, fields: String = "", attestation: String? = nil
    ) -> DeviceInventoryRecord {
        let security = attestation.map { #", "attestationStatus": "\#($0)""# } ?? ""
        let row = ManagementFixture.row("""
        {"id": "\(id)", "general": {"name": "mac-\(id)", "managed": \(managed),
          "lastCheckIn": "\(iso(daysAhead: -1))", "reportDate": "\(iso(daysAhead: -1))",
          "remoteManagement": {"managed": \(managed)}\(fields)},
         "operatingSystem": {"version": "26.0"}, "security": {"x": 1\(security)},
         "hardware": {"x": 1}}
        """)
        return DeviceInventoryService.recordFromComputer(row, source: "test", now: now)
    }

    private func health(_ records: [DeviceInventoryRecord]) -> ManagementHealth {
        ManagementHealth(records: records, rule: StaleRule(days: 30), warningDays: 90, now: now,
                         sections: .empty, diskLevels: .defaults)
    }

    private func profile(_ days: Int) -> String {
        #", "mdmProfileExpiration": "\#(iso(daysAhead: days))""#
    }

    private func day(
        _ date: String, management: ManagementSummary? = nil, scoped: Bool = false
    ) -> DailySummary {
        let summary = DailySummary(
            date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli",
            fleetScope: scoped
                ? RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut, mobileKey: nil) : nil)
        guard let management else { return summary }
        return summary.withEnvironment(
            products: nil, protect: nil,
            management: ManagementSummaryFigures(management: management))
    }

    private func figures(
        basis: String? = ManagementSummary.definition, profile: Share? = nil,
        approved: Share? = nil, automated: Share? = nil, attested: Share? = nil
    ) -> ManagementSummary {
        ManagementSummary(
            basis: basis, mdmProfileNotExpired: profile, userApprovedMdm: approved,
            automatedEnrollment: automated, attested: attested)
    }

    // MARK: - The four shares

    /// Counted by hand over six managed Macs and one unmanaged Mac:
    ///   a  profile expired,  approved no,  ADE yes, attestation SUCCESS
    ///   b  profile ahead,    approved yes, ADE no,  attestation PENDING
    ///   c  profile ahead,    approved yes, ADE yes, attestation MDA_UNSUPPORTED_DUE_TO_HARDWARE
    ///   e  reports none of the four
    ///   f  profile ahead,    approved null, ADE yes, attestation SUCCESS
    ///   u  unmanaged, every field wrong: counted nowhere
    /// Profile: 4 known, 1 expired is 3 of 4. Approved: a, b, c reported, 2 of 3. ADE: a, b, c, f
    /// reported, 3 of 4. Attested: a, b, f can attest (c cannot), 2 of 3.
    func testTheFourSharesAreCountedOverTheMacsThatReportedEachField() throws {
        let list = [
            record("a", fields: profile(-3)
                + #", "userApprovedMdm": false, "enrolledViaAutomatedDeviceEnrollment": true"#,
                   attestation: "SUCCESS"),
            record("b", fields: profile(200)
                + #", "userApprovedMdm": true, "enrolledViaAutomatedDeviceEnrollment": false"#,
                   attestation: "PENDING"),
            record("c", fields: profile(200)
                + #", "userApprovedMdm": true, "enrolledViaAutomatedDeviceEnrollment": true"#,
                   attestation: "MDA_UNSUPPORTED_DUE_TO_HARDWARE"),
            record("e"),
            record("f", fields: profile(200)
                + #", "userApprovedMdm": null, "enrolledViaAutomatedDeviceEnrollment": true"#,
                   attestation: "SUCCESS"),
            record("u", managed: false, fields: profile(-3)
                + #", "userApprovedMdm": false, "enrolledViaAutomatedDeviceEnrollment": false"#,
                   attestation: "FAILED"),
        ]
        let summary = try XCTUnwrap(ManagementSummary(health: health(list)))
        XCTAssertEqual(summary.basis, ManagementSummary.definition)
        XCTAssertEqual(summary.mdmProfileNotExpired, Share(met: 3, of: 4))
        XCTAssertEqual(summary.userApprovedMdm, Share(met: 2, of: 3))
        XCTAssertEqual(summary.automatedEnrollment, Share(met: 3, of: 4))
        XCTAssertEqual(summary.attested, Share(met: 2, of: 3))
        XCTAssertTrue(summary.shares.allSatisfy(ManagementSummary.isPlausible))
    }

    func testAShareNoMacReportedIsAbsentAndNoShareAtAllIsNoObject() throws {
        let onlyApproval = [record("a", fields: #", "userApprovedMdm": true"#)]
        let summary = try XCTUnwrap(ManagementSummary(health: health(onlyApproval)))
        XCTAssertEqual(summary.userApprovedMdm, Share(met: 1, of: 1))
        XCTAssertNil(summary.mdmProfileNotExpired, "no expiry reported is absent, never 0 of 0")
        XCTAssertNil(summary.automatedEnrollment)
        XCTAssertNil(summary.attested)
        // Hardware that cannot attest leaves the denominator, so a fleet of it has no share.
        let unsupported = [record("a", attestation: "MDA_UNSUPPORTED_DUE_TO_HARDWARE")]
        XCTAssertNil(ManagementSummary(health: health(unsupported)))
        XCTAssertNil(ManagementSummary(health: health([record("b")])))
        XCTAssertNil(Share(met: 0, of: 0).pctOneDecimal, "a share over nothing has no percentage")
    }

    // MARK: - The card's path and the summary's path

    /// `computers-v4.json` (three Macs) and `computers-macos27.json` (one), as collected.
    private func fixtureRows() throws -> [[String: Any]] {
        try ["computers-v4/computers-v4.json", "computers-macos27/computers-macos27.json"]
            .flatMap { name -> [[String: Any]] in
                let data = try Data(contentsOf: TestFixtures.dir("jamf-cli-data/\(name)"))
                return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
            }
    }

    /// Over the four fixture Macs, by hand: the profile is known on two (Mac-22's expired in
    /// 2025, Mac-31's runs to 2028), so 1 of 2; user-approved is true on 21, 22 and 31 and false on
    /// 23, 3 of 4; automated enrollment is true on 21 and 22 and false on 23 and 31, 2 of 4; only
    /// Mac-31 reports an attestation status, PENDING, so 0 of 1.
    func testTheCardsRecordsAndTheRawRowsGiveTheSameFourShares() throws {
        let rows = try fixtureRows()
        let raw = try XCTUnwrap(ManagementReport.health(
            computers: rows, compliance: [], complianceDate: nil, rule: StaleRule(days: 30),
            warningDays: 90, now: now, sections: .empty, diskLevels: .defaults, onLine: nil))
        // The in-app card reads the merged records of the Devices load; the workbook, the HTML
        // report and the summary writer read the raw rows through `ManagementReport.health`,
        // which merges them the same way. Two rows with one Jamf ID are one Mac in both
        // (`ManagementReadersMergedTests`).
        let merged = DeviceInventoryService.records(
            computerRows: rows, complianceRows: [], snapshotDate: now).records
        let fromCard = ManagementSummary(health: health(merged))
        let fromRows = ManagementSummary(health: raw)
        XCTAssertEqual(fromRows, fromCard)
        let summary = try XCTUnwrap(fromRows)
        XCTAssertEqual(summary.mdmProfileNotExpired, Share(met: 1, of: 2))
        XCTAssertEqual(summary.userApprovedMdm, Share(met: 3, of: 4))
        XCTAssertEqual(summary.automatedEnrollment, Share(met: 2, of: 4))
        XCTAssertEqual(summary.attested, Share(met: 0, of: 1))
    }

    /// The unmanaged-Macs setting leaves out Macs this object never counted, so a fleet with one
    /// more unmanaged Mac gives the same object with the setting on or off (565 parity).
    func testAnUnmanagedMacChangesNoShare() throws {
        let rows = try fixtureRows()
        let unmanaged = ManagementFixture.row("""
        {"id": "9", "general": {"name": "mac-9", "managed": false,
          "lastCheckIn": "\(iso(daysAhead: -1))", "reportDate": "\(iso(daysAhead: -1))",
          "mdmProfileExpiration": "\(iso(daysAhead: -5))", "userApprovedMdm": false,
          "enrolledViaAutomatedDeviceEnrollment": false,
          "remoteManagement": {"managed": false}},
         "operatingSystem": {"version": "26.0"}, "security": {"attestationStatus": "FAILED"}}
        """)
        func shares(_ list: [[String: Any]]) throws -> ManagementSummary {
            try XCTUnwrap(ManagementReport.health(
                computers: list, compliance: [], complianceDate: nil, rule: StaleRule(days: 30),
                warningDays: 90, now: now, sections: .empty, diskLevels: .defaults, onLine: nil)
                .flatMap(ManagementSummary.init(health:)))
        }
        XCTAssertEqual(try shares(rows + [unmanaged]), try shares(rows))
    }

    /// The writer's own read: the newest `computers` snapshot becomes the day's object, and a
    /// snapshot past `max_cache_age_hours` that did not land this run stamps none.
    func testTheSummaryWriterReadsTheSnapshotAndTheAgeRuleApplies() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-mgmt-summary-\(UUID().uuidString)", isDirectory: true)
        let folder = dir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let rows = try fixtureRows()
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: folder.appendingPathComponent("computers_20261219T090000.json"))
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour) = (2026, 12, 19, 12)
        let noon = try XCTUnwrap(Calendar.current.date(from: parts))
        func figures(landed: Set<String>, maxAge: Int, at date: Date) -> ManagementSummaryFigures? {
            ReportEngine.managementSummaryFigures(
                dataDir: dir, thresholds: ThresholdsConfig(), landed: landed,
                maxCacheAgeHours: maxAge, now: date, onLine: nil)
        }
        let fresh = figures(landed: [], maxAge: 168, at: noon)
        XCTAssertEqual(fresh?.management?.userApprovedMdm, Share(met: 3, of: 4))
        XCTAssertEqual(fresh?.management?.basis, ManagementSummary.definition)
        let later = noon.addingTimeInterval(30 * 86_400)
        XCTAssertNil(figures(landed: [], maxAge: 168, at: later), "an old snapshot stamps no day")
        XCTAssertEqual(figures(landed: ["computers"], maxAge: 168, at: later)?.management?.userApprovedMdm,
                       Share(met: 3, of: 4), "one that landed this run is current whatever its age")
    }

    /// A `computers` snapshot saved as `computers-list` that landed this run is as current as one
    /// saved as `computers`, whatever its age.
    func testTheAgeExemptionHoldsForTheSpellingThatLanded() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-mgmt-spelling-\(UUID().uuidString)", isDirectory: true)
        let folder = dir.appendingPathComponent("computers-list", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try JSONSerialization.data(withJSONObject: try fixtureRows())
            .write(to: folder.appendingPathComponent("computers-list_20261219T090000.json"))
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour) = (2026, 12, 19, 12)
        let noon = try XCTUnwrap(Calendar.current.date(from: parts))
        let later = noon.addingTimeInterval(30 * 86_400)
        func figures(landed: Set<String>) -> ManagementSummaryFigures? {
            ReportEngine.managementSummaryFigures(
                dataDir: dir, thresholds: ThresholdsConfig(), landed: landed,
                maxCacheAgeHours: 168, now: later, onLine: nil)
        }
        XCTAssertNil(figures(landed: []), "an old snapshot stamps no day")
        XCTAssertEqual(figures(landed: ["computers-list"])?.management?.userApprovedMdm,
                       Share(met: 3, of: 4))
    }

    // MARK: - Reading and writing the day

    func testTheObjectRoundTripsAndABadBasisReadsAsAbsent() throws {
        let measured = day("2026-12-18", management: figures(
            profile: Share(met: 3, of: 4), attested: Share(met: 0, of: 1)))
        let decoded = try SummaryJSONParser.decode(JSONEncoder().encode(measured))
        XCTAssertEqual(decoded.management?.mdmProfileNotExpired, Share(met: 3, of: 4))
        XCTAssertEqual(decoded.management?.attested, Share(met: 0, of: 1), "a measured zero stays 0")
        XCTAssertNil(decoded.management?.userApprovedMdm)
        XCTAssertEqual(decoded.management?.basis, ManagementSummary.definition)
        XCTAssertNil(try SummaryJSONParser.decode(JSONEncoder().encode(day("2026-12-18"))).management)

        func read(basis: String) throws -> ManagementSummary? {
            let json = #"{"date":"2026-12-18","totalDevices":3,"source":"jamf-cli","management":"#
                + #"{"basis":"\#(basis)","userApprovedMdm":{"met":1,"of":2}}}"#
            return try SummaryJSONParser.decode(Data(json.utf8)).management
        }
        XCTAssertNil(try read(basis: String(repeating: "x", count: 65))?.basis)
        XCTAssertNil(try read(basis: "")?.basis)
        XCTAssertEqual(try read(basis: String(repeating: "x", count: 64))?.basis?.count, 64)
        // A peer-written value that is not an object costs the figures, never the day.
        let broken = #"{"date":"2026-12-18","totalDevices":3,"source":"jamf-cli","management":7}"#
        XCTAssertNil(try SummaryJSONParser.decode(Data(broken.utf8)).management)
    }

    /// A figure that cannot be true costs its own line, never the day it sits in (as the scope
    /// marker's counts do): the day's other figures and the other three shares stay.
    func testABadShareIsReadAsAbsentAndTheDayStays() throws {
        let limit = SummaryJSONParser.maxSummaryNumber
        func read(_ bad: String) throws -> DailySummary {
            let json = #"{"date":"2026-12-18","totalDevices":3,"source":"jamf-cli","management":"#
                + #"{"basis":"1","mdmProfileNotExpired":{"met":1,"of":2},"# + bad + "}}"
            return try SummaryJSONParser.decode(Data(json.utf8))
        }
        for bad in [
            #""userApprovedMdm":{"met":3,"of":2}"#,
            #""userApprovedMdm":{"met":-1,"of":2}"#,
            #""userApprovedMdm":{"met":1,"of":-2}"#,
            #""userApprovedMdm":{"met":1,"of":\#(limit + 1)}"#,
            #""userApprovedMdm":"most""#,
            #""userApprovedMdm":{"met":"1","of":2}"#,
        ] {
            let summary = try read(bad)
            XCTAssertEqual(summary.totalDevices, 3, "the day stays: \(bad)")
            XCTAssertNil(summary.management?.userApprovedMdm, bad)
            XCTAssertEqual(summary.management?.mdmProfileNotExpired, Share(met: 1, of: 2), bad)
            XCTAssertEqual(summary.management?.basis, "1", bad)
        }
        let top = try read(#""attested":{"met":\#(limit),"of":\#(limit)}"#)
        XCTAssertEqual(top.management?.attested, Share(met: limit, of: limit), "the bound is kept")
        let wrongBasis = #"{"date":"2026-12-18","totalDevices":3,"source":"jamf-cli","management":"#
            + #"{"basis":7,"userApprovedMdm":{"met":1,"of":2}}}"#
        let summary = try SummaryJSONParser.decode(Data(wrongBasis.utf8))
        XCTAssertNil(summary.management?.basis)
        XCTAssertEqual(summary.management?.userApprovedMdm, Share(met: 1, of: 2))
    }

    /// A Jamf Pro workspace offers the four lines (never as an Overview score card); a School
    /// workspace, a Protect-only one, a Security Cloud-only one and a School demo workspace do
    /// not.
    func testOnlyAJamfProWorkspaceWithMacsOffersTheFourLines() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-mgmt-gate-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("acme", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let config = workspace.appendingPathComponent("config.yaml")
        try Data("jamf_cli:\n  profile: acme\n".utf8).write(to: config)
        let store = WorkspaceStore(demoMode: false)
        store.profile = "acme"
        store.refreshEnvironmentProducts()
        let lines = TrendSeries.Metric.managementMetrics
        XCTAssertTrue(lines.allSatisfy { store.availableMetrics.contains($0) }, "Jamf Pro")
        XCTAssertTrue(lines.allSatisfy { !store.isOffered($0) }, "never a score card")
        XCTAssertTrue(Set(store.scoreCardExtraMetrics).isDisjoint(with: lines))
        try Data("school_cli:\n  enabled: true\n".utf8).write(to: config)
        store.refreshEnvironmentProducts()
        XCTAssertTrue(Set(store.availableMetrics).isDisjoint(with: lines), "School")
        try Data("profiles:\n  protect: acme\n".utf8).write(to: config)
        store.refreshEnvironmentProducts()
        XCTAssertTrue(Set(store.availableMetrics).isDisjoint(with: lines), "Protect only")
        try Data("profiles:\n  security_cloud: acme\n".utf8).write(to: config)
        store.refreshEnvironmentProducts()
        XCTAssertTrue(Set(store.availableMetrics).isDisjoint(with: lines), "Security Cloud only")
        let demo = WorkspaceStore(demoMode: true)
        XCTAssertTrue(lines.allSatisfy { demo.availableMetrics.contains($0) }, "the Jamf Pro demo")
        demo.setProfile("meridianedu")
        XCTAssertTrue(Set(demo.availableMetrics).isDisjoint(with: lines), "the School demo")
    }

    func testALaterRunReplacesTheObjectWholeAndAnUnmeasuredRunKeepsIt() {
        let morning = day("2026-12-18", management: figures(
            profile: Share(met: 3, of: 4), approved: Share(met: 2, of: 3)))
        // The afternoon judged only approval: the morning's profile share is another run's
        // population, so it is not carried into it.
        let afternoon = morning.withEnvironment(
            products: nil, protect: nil, management: ManagementSummaryFigures(
                management: figures(approved: Share(met: 3, of: 3))))
        XCTAssertEqual(afternoon.management?.userApprovedMdm, Share(met: 3, of: 3))
        XCTAssertNil(afternoon.management?.mdmProfileNotExpired)
        // A run that measured none leaves the day's object alone.
        let unmeasured = morning.withEnvironment(
            products: nil, protect: nil, management: ManagementSummaryFigures())
        XCTAssertEqual(unmeasured.management, morning.management)
        // A rebuild with no object takes the earlier day's.
        let rebuilt = day("2026-12-18").filling(from: morning)
        XCTAssertEqual(rebuilt.management, morning.management)
        XCTAssertEqual(morning.filling(from: day("2026-12-17")).management, morning.management)
    }

    // MARK: - Trends

    func testTheSeriesReadTheSharesAndAreOfferedOnlyWhereADayCarriesThem() throws {
        let metrics = TrendSeries.Metric.managementMetrics
        XCTAssertEqual(metrics, [.mdmProfileNotExpired, .userApprovedMdm, .automatedEnrollment,
                                 .attested])
        for metric in metrics {
            XCTAssertTrue(metric.isManagement)
            XCTAssertFalse(TrendSeries.Metric.allCases.contains(metric), "never a score card")
            XCTAssertEqual(TrendSeries.Metric(rawValue: metric.rawValue), metric)
            XCTAssertEqual(metric.group, .macs)
            XCTAssertEqual(metric.unit, "%")
            XCTAssertFalse(metric.isDeviceCount)
        }
        let measured = day("2026-12-18", management: figures(
            profile: Share(met: 3, of: 4), attested: Share(met: 1, of: 3)))
        XCTAssertEqual(TrendStore.environmentValue(.mdmProfileNotExpired, in: measured), 75)
        XCTAssertEqual(try XCTUnwrap(TrendStore.environmentValue(.attested, in: measured)),
                       33.3, accuracy: 0.001)
        XCTAssertNil(TrendStore.environmentValue(.userApprovedMdm, in: measured))
        XCTAssertNil(TrendStore.environmentValue(.attested, in: day("2026-12-18")))

        let store = TrendStore(summaries: [day("2026-12-17"), measured])
        XCTAssertTrue(store.offers(.mdmProfileNotExpired))
        XCTAssertFalse(store.offers(.userApprovedMdm), "no day judged it")
        XCTAssertEqual(store.points(metric: .mdmProfileNotExpired).map(\.value), [75],
                       "the day before has no point, not 0")
        XCTAssertFalse(TrendStore(summaries: [day("2026-12-17")]).offers(.attested))
    }

    func testAChangeOfDefinitionBreaksTheLineAndOnlyTheNewestRunIsCompared() {
        let summaries = [
            day("2026-12-16", management: figures(basis: "0", approved: Share(met: 1, of: 4))),
            day("2026-12-17", management: figures(basis: "0", approved: Share(met: 2, of: 4))),
            day("2026-12-18", management: figures(approved: Share(met: 3, of: 4))),
            day("2026-12-19", management: figures(approved: Share(met: 4, of: 4))),
        ]
        XCTAssertEqual(
            TrendStore.comparableValues(of: .userApprovedMdm, in: summaries), [75, 100])
        XCTAssertEqual(
            TrendStore.definitionChangeDates(of: .userApprovedMdm, in: summaries).count, 1)
        // A day with no basis is its own definition, not the current one.
        let unmarked = [
            day("2026-12-17", management: figures(basis: nil, approved: Share(met: 2, of: 4))),
            day("2026-12-18", management: figures(approved: Share(met: 3, of: 4))),
        ]
        XCTAssertEqual(TrendStore.comparableValues(of: .userApprovedMdm, in: unmarked), [75])
    }

    /// "4" leaves out a never-checked-in Mac the computers list calls managed and the compliance
    /// list calls unmanaged, which "3" counted. A day stored under "3" (with or without the
    /// compliance marker) is not drawn on one line with a day counted now, and a drop rule does
    /// not compare across it.
    func testADayStoredUnderDefinitionThreeIsNotDrawnWithADayCountedNow() {
        let rule = AlertRule(metric: "user_approved_mdm_pct", when: "drops_more_than", threshold: 5)
        for stored in ["3", "3+compliance"] {
            let old = day("2026-12-17", management: figures(
                basis: stored, approved: Share(met: 4, of: 4)))
            let now = day("2026-12-18", management: figures(
                basis: ManagementSummary.basis(withCompliance: stored.hasSuffix("+compliance")),
                approved: Share(met: 2, of: 4)))
            XCTAssertNotEqual(old.management?.basis, now.management?.basis, stored)
            XCTAssertEqual(
                TrendStore.comparableValues(of: .userApprovedMdm, in: [old, now]), [50], stored)
            XCTAssertEqual(
                TrendStore.definitionChangeDates(of: .userApprovedMdm, in: [old, now]).count, 1,
                stored)
            XCTAssertTrue(MetricAlertEvaluator.evaluate(
                rules: [rule], current: now, prior: old).isEmpty, stored)
        }
    }

    /// The shares counted one record per Mac (`ManagementReport.merged`) replaced a count of raw
    /// rows that also wrote definition "1". A day an earlier build stored under "1" is another
    /// definition from a day counted now, so Trends breaks the line there and a drop rule does
    /// not compare across it; "1" is the one marker such a build ever wrote.
    func testADayCountedOverRawRowsIsAnotherDefinitionFromTheMergedCount() {
        let rowCounted = day("2026-12-17", management: figures(
            basis: "1", approved: Share(met: 4, of: 4)))
        let merged = day("2026-12-18", management: figures(approved: Share(met: 2, of: 4)))
        XCTAssertNotEqual(merged.management?.basis, "1")
        XCTAssertEqual(
            TrendStore.comparableValues(of: .userApprovedMdm, in: [rowCounted, merged]), [50])
        XCTAssertEqual(
            TrendStore.definitionChangeDates(of: .userApprovedMdm, in: [rowCounted, merged]).count,
            1)
        let rule = AlertRule(metric: "user_approved_mdm_pct", when: "drops_more_than", threshold: 5)
        XCTAssertTrue(MetricAlertEvaluator.evaluate(
            rules: [rule], current: merged, prior: rowCounted).isEmpty,
            "a share counted over raw rows is not the same figure")
    }

    /// The shares count managed Macs and nothing in them moves with the unmanaged-Macs setting
    /// (`ScopeReach.none`), so a day counted under either setting is one definition.
    func testTheScopeSettingDoesNotSplitTheLine() {
        let summaries = [
            day("2026-12-17", management: figures(approved: Share(met: 2, of: 4))),
            day("2026-12-18", management: figures(approved: Share(met: 3, of: 4)), scoped: true),
            day("2026-12-19", management: figures(approved: Share(met: 4, of: 4)), scoped: true),
        ]
        XCTAssertEqual(
            TrendStore.comparableValues(of: .userApprovedMdm, in: summaries), [50, 75, 100])
        XCTAssertTrue(
            TrendStore.definitionChangeDates(of: .userApprovedMdm, in: summaries).isEmpty)
        for metric in TrendSeries.Metric.managementMetrics {
            XCTAssertEqual(metric.scopeReach, ScopeReach.none, metric.rawValue)
        }
    }

    // MARK: - Alerts

    func testTheFourKeysReadTheirShareAndNeverFireWhenAbsent() throws {
        let measured = day("2026-12-18", management: figures(
            profile: Share(met: 3, of: 4), approved: Share(met: 2, of: 3),
            automated: Share(met: 1, of: 8), attested: Share(met: 0, of: 2)))
        let keys: [(String, AlertMetric, Double)] = [
            ("mdm_profile_not_expired_pct", .mdmProfileNotExpiredPct, 75),
            ("user_approved_mdm_pct", .userApprovedMdmPct, 66.7),
            ("automated_enrollment_pct", .automatedEnrollmentPct, 12.5),
            ("attested_pct", .attestedPct, 0),
        ]
        for (raw, metric, expected) in keys {
            XCTAssertEqual(AlertMetric(rawValue: raw), metric)
            XCTAssertEqual(metric.rawValue, raw)
            XCTAssertTrue(metric.isPercentage)
            XCTAssertEqual(try XCTUnwrap(metric.value(in: measured)), expected, accuracy: 0.001, raw)
            XCTAssertNil(metric.value(in: day("2026-12-18")), "\(raw): absent is not 0")
            let rule = AlertRule(metric: raw, when: "below", threshold: 80)
            XCTAssertEqual(
                MetricAlertEvaluator.evaluate(rules: [rule], current: measured, prior: nil).count, 1,
                raw)
            XCTAssertTrue(MetricAlertEvaluator.evaluate(
                rules: [rule], current: day("2026-12-18"), prior: nil).isEmpty, raw)
        }
    }

    /// A day whose compliance snapshot was missing, past the cache limit or unreadable counts the
    /// Macs from `computers` alone, which is not the measurement a day it completed made: Trends
    /// breaks the line there and a drop rule does not compare across the change.
    func testADayCountedWithoutTheComplianceSnapshotIsAnotherMeasurement() {
        let completed = ManagementSummary.basis(withCompliance: true)
        XCTAssertNotEqual(completed, ManagementSummary.basis(withCompliance: false))
        let prior = day("2026-12-17", management: figures(
            basis: completed, approved: Share(met: 4, of: 4)))
        let computersOnly = day("2026-12-18", management: figures(
            approved: Share(met: 2, of: 4)))
        XCTAssertEqual(
            TrendStore.comparableValues(of: .userApprovedMdm, in: [prior, computersOnly]), [50])
        let rule = AlertRule(metric: "user_approved_mdm_pct", when: "drops_more_than", threshold: 5)
        XCTAssertTrue(MetricAlertEvaluator.evaluate(
            rules: [rule], current: computersOnly, prior: prior).isEmpty)
        let completedToday = day("2026-12-18", management: figures(
            basis: completed, approved: Share(met: 2, of: 4)))
        XCTAssertEqual(MetricAlertEvaluator.evaluate(
            rules: [rule], current: completedToday, prior: prior).count, 1,
            "two days counted the same way still compare")
    }

    func testADropIsSkippedAcrossADefinitionAndAcrossNothingElse() {
        let rule = AlertRule(metric: "user_approved_mdm_pct", when: "drops_more_than", threshold: 5)
        let prior = day("2026-12-17", management: figures(approved: Share(met: 4, of: 4)))
        let sameBasis = day("2026-12-18", management: figures(approved: Share(met: 2, of: 4)))
        XCTAssertEqual(
            MetricAlertEvaluator.evaluate(rules: [rule], current: sameBasis, prior: prior).count, 1)
        let newBasis = day("2026-12-18", management: figures(
            basis: "0", approved: Share(met: 2, of: 4)))
        XCTAssertTrue(
            MetricAlertEvaluator.evaluate(rules: [rule], current: newBasis, prior: prior).isEmpty,
            "a share counted under another definition is not the same figure")
        // The unmanaged-Macs setting moves none of the four, so a day under it still compares.
        let scoped = day("2026-12-18", management: figures(approved: Share(met: 2, of: 4)),
                         scoped: true)
        XCTAssertEqual(
            MetricAlertEvaluator.evaluate(rules: [rule], current: scoped, prior: prior).count, 1)
    }

    // MARK: - The demo and the card

    /// The demo's newest point is the number the Health Audit card shows for the same fleet.
    func testTheDemoSeriesEndOnTheCardAndOnlyAJamfProWorkspaceHasThem() throws {
        let card = try XCTUnwrap(ManagementSummary(health: DemoData.managementHealth))
        let series = DemoData.trends(for: DemoData.org.profile)
        let expected: [TrendSeries.Metric: Share?] = [
            .mdmProfileNotExpired: card.mdmProfileNotExpired, .userApprovedMdm: card.userApprovedMdm,
            .automatedEnrollment: card.automatedEnrollment, .attested: card.attested,
        ]
        for metric in TrendSeries.Metric.managementMetrics {
            let last = try XCTUnwrap(series[metric]?.last, metric.rawValue)
            let share = try XCTUnwrap(expected[metric] ?? nil, metric.rawValue)
            XCTAssertEqual(last, try XCTUnwrap(share.pctOneDecimal), accuracy: 0.001, metric.rawValue)
        }
        let school = DemoData.trends(for: "meridianedu")
        for metric in TrendSeries.Metric.managementMetrics { XCTAssertNil(school[metric]) }
    }
}
