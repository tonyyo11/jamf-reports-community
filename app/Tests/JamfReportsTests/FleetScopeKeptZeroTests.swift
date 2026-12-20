import Foundation
import XCTest
@testable import JamfReports

/// A kept count of zero is measured, not absent (unmanaged-exclusion design, Decision 6). Every
/// Mac or mobile device of the fleet-scope fixture is made unmanaged, so the switch leaves none
/// of that kind and each surface still has to say so: it never falls back to an older or
/// whole-fleet number and never says there is no data.
@MainActor
final class FleetScopeKeptZeroTests: XCTestCase {

    private nonisolated(unsafe) var fixture: FleetScopeWorkspace!
    private let profile = "fleetscopekeptzero"

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try FleetScopeWorkspace(profile: profile, test: self)
    }

    /// The summary the engine writes with the switch off, one day before the run under test: an
    /// older summary that holds every Mac.
    private func writeOlderWholeFleetSummary() throws {
        let earlier = FleetScopeWorkspace.day.addingTimeInterval(-86_400)
        try fixture.install(day: earlier)
        try fixture.writeSummary(config: "", day: earlier)
    }

    // MARK: 20: the HTML header's Mac count

    func testTheHeaderCountsAMeasuredZeroNotAnOlderSummarysTotal() throws {
        try writeOlderWholeFleetSummary()
        try fixture.install(allMacsOut: true)
        let (report, scoped) = try fixture.inputs()
        XCTAssertEqual(scoped.scopeRun?.keptMacs, 0, "set up: every Mac is left out")
        XCTAssertEqual(scoped.summaries.last?.totalDevices, 30, "set up: an older summary holds 30")
        let macs = report.headerFacts(scoped, profile: "scope").first { $0.label == "Macs" }
        XCTAssertEqual(macs?.value, "0", "this run measured no kept Mac")
    }

    func testTheHeaderStillFallsBackToTheSummaryWhenThisRunHasNoMacCount() throws {
        try writeOlderWholeFleetSummary()
        for kind in ["computers", "device-compliance", "security", "overview"] {
            try FileManager.default.removeItem(at: fixture.dataDir.appendingPathComponent(kind))
        }
        let (report, scoped) = try fixture.inputs()
        XCTAssertNil(scoped.scopeRun?.keptMacs)
        let macs = report.headerFacts(scoped, profile: "scope").first { $0.label == "Macs" }
        XCTAssertEqual(macs?.value, "30", "no count this run: the stored total is all there is")
    }

    // MARK: 22: the mobile section

    func testAMobileSectionWithEveryDeviceLeftOutSaysSoNotThatTheSnapshotListsNone() throws {
        try fixture.install(allMobileOut: true)
        let (report, scoped) = try fixture.inputs()
        XCTAssertEqual(scoped.mobile?.totalDevices, 0, "set up: none kept")
        XCTAssertEqual(scoped.mobileLeftOut, 10)
        let block = report.buildMobileFleet(scoped.mobile, leftOut: scoped.mobileLeftOut)
        let reason = try XCTUnwrap(block.omission)
        XCTAssertFalse(reason.contains("lists no devices"), reason)
        XCTAssertTrue(reason.contains("10") && reason.contains("left out"), reason)
        let headline = report.groupSummary(.mobile, shown: [.mobileFleet], inputs: scoped)
        XCTAssertTrue(headline.contains("10") && headline.contains("left out"), headline)
    }

    func testAnEmptyMobileSnapshotStillSaysItListsNoDevices() throws {
        try fixture.install()
        try fixture.write("mobile-devices-list", rows: [])
        let (report, scoped) = try fixture.inputs()
        XCTAssertNil(scoped.mobileLeftOut, "set up: no device was left out")
        let reason = try XCTUnwrap(
            report.buildMobileFleet(scoped.mobile, leftOut: scoped.mobileLeftOut).omission)
        XCTAssertTrue(reason.contains("lists no devices"), reason)
        XCTAssertEqual(report.groupSummary(.mobile, shown: [.mobileFleet], inputs: scoped), "")
    }

    /// The glance names why it has no tile; a day that left every Mac out has Macs.
    func testTheGlanceSaysEveryMacWasLeftOutNotThatTheFleetHasNone() throws {
        func omission(_ scope: RecordedFleetScope?) throws -> String {
            let summary = DailySummary(
                date: "2026-12-17", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                fleetScope: scope)
            var inputs = HtmlReport.Inputs()
            inputs.summaries = [summary]
            return try XCTUnwrap(try fixture.report().buildAtAGlance(inputs).omission)
        }
        let allOut = RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut, macsLeftOut: 12)
        XCTAssertTrue(try omission(allOut).contains("unmanaged and left out"))
        XCTAssertTrue(try omission(nil).contains("the fleet has no Macs"))
    }

    // MARK: 36: the coverage line

    private func device(_ key: String, _ platform: DevicePlatform, managed: Bool?) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: platform == .macOS ? .jamfProComputer : .jamfProMobile,
            platform: platform, name: key, sourceID: key, collected: FleetScopeWorkspace.day)
        device.readings[.managed] = FleetDevice.onOff(managed)
        device.layers[.securityCloud] = .record
        return device
    }

    private func coverage(_ devices: [FleetDevice]) -> SecurityCoverage.Result {
        SecurityCoverage.compute(
            devices: devices, counted: [.securityCloud], inventory: .jamfPro, protect: nil,
            securityCloud: nil, withheld: [:], dates: .init(), layerHistory: [],
            scope: FleetScopeWorkspace.on)
    }

    func testACoverageLineWithEveryDeviceLeftOutKeepsItsLeftOutFigure() throws {
        let devices = [
            device("m1", .macOS, managed: false), device("m2", .macOS, managed: false),
            device("i1", .iOS, managed: false),
        ]
        let result = coverage(devices)
        let macs = try XCTUnwrap(result.macs, "every Mac is left out: the line says so")
        XCTAssertEqual(macs.devices.count, 0)
        XCTAssertEqual(macs.leftOut?.count, 2)
        let mobile = try XCTUnwrap(result.mobile)
        XCTAssertEqual(mobile.devices.count, 0)
        XCTAssertEqual(mobile.leftOut?.count, 1)
    }

    func testACoverageLineWithNoKeptDeviceHasNoLayerFiguresAndSaysSo() throws {
        let devices = [device("m1", .macOS, managed: false), device("i1", .iOS, managed: false)]
        for line in [try XCTUnwrap(coverage(devices).macs), try XCTUnwrap(coverage(devices).mobile)] {
            XCTAssertTrue(line.layers.isEmpty, "nothing to count a layer over")
            XCTAssertNil(line.everyLayer)
            XCTAssertNil(line.missing)
            XCTAssertNil(line.notCombined, "no reason to word over zero devices")
            let lead = SecurityCoverageText.leadText(line)
            XCTAssertTrue(lead.contains("unmanaged and left out"), lead)
        }
    }

    func testACoverageLineWithNoDeviceAtAllIsStillNothing() {
        let result = coverage([])
        XCTAssertNil(result.macs)
        XCTAssertNil(result.mobile)
    }

    // MARK: 37: a recount of zero kept Macs

    func testZeroKeptMacsCarryNoWholeFleetControlCountsOnTheSecurityPostureScreen() throws {
        try fixture.install(allMacsOut: true)
        let posture = SecurityPostureService.load(profile: profile, scope: FleetScopeWorkspace.on)
        XCTAssertEqual(posture.totalDevices, 0, "set up: the rows recounted zero kept Macs")
        XCTAssertEqual(posture.scopeNote?.macsLeftOut, 30)
        XCTAssertNil(posture.fileVaultEncrypted, "no kept Mac reported it")
        XCTAssertNil(posture.sipEnabled)
        XCTAssertNil(posture.firewallEnabled)
        XCTAssertNil(posture.gatekeeperEnabled)
    }

    /// The seam every reader of the summary counts goes through: the Security Posture screen, the
    /// HTML report's shares and the workbook's Security tabs.
    func testCountsBuiltOverZeroMacsReportNoOnCountAndFallBackOnlyWhenThereAreNone() {
        let none = SecurityFleetCounts.build(
            totalDevices: 0, onCounts: [.fileVault: 0, .sip: 0], devices: [], hardware: [:],
            policy: .default)
        XCTAssertNil(none.onCount(.fileVault, reported: 25), "no kept Mac reported it")
        XCTAssertNil(none.summaryPct(.fileVault, reported: 83.3, reportedOn: 25))
        XCTAssertEqual(none.onCount(.gatekeeper, reported: 7), 7, "no count for it: the report's own")
        XCTAssertEqual(SecurityFleetCounts.empty.onCount(.fileVault, reported: 25), 25)
    }

    /// With no kept Mac the screen's empty state must not ask for a collect the workspace has.
    func testThePostureEmptyStateSaysEveryMacIsLeftOutNotThatThereIsNoSnapshot() throws {
        try fixture.install(allMacsOut: true)
        let posture = SecurityPostureService.load(profile: profile, scope: FleetScopeWorkspace.on)
        XCTAssertEqual(posture.totalDevices, 0, "set up: no Mac is kept")
        let line = try XCTUnwrap(SecurityPostureService.allMacsLeftOutLine(posture.scopeNote))
        XCTAssertTrue(line.contains("unmanaged and left out"), line)
        let whole = SecurityPostureService.load(profile: profile, scope: .whole)
        XCTAssertNil(SecurityPostureService.allMacsLeftOutLine(whole.scopeNote))
    }

    /// P0 and P1 are a product's own counts over every Mac, so they stand with no kept Mac; the
    /// empty state cannot hide them behind a line about the Macs it counted.
    func testThePostureEmptyStateKeepsTheWholeFleetActionItems() throws {
        try fixture.install(allMacsOut: true)
        let posture = SecurityPostureService.load(profile: profile, scope: FleetScopeWorkspace.on)
        XCTAssertEqual(posture.totalDevices, 0, "set up: no Mac is kept")
        XCTAssertNotNil(posture.wholeFleetCounts, "set up: the rows recounted the shares")
        XCTAssertTrue(SecurityPostureView.showsActionItemsWithNoKeptMac(posture))
        XCTAssertEqual(
            posture.scopeNote?.wholeFleetFigures, ["Action Items"],
            "the note names the one whole-fleet card the empty state draws")
        let items = SecurityPostureView.actionItems(posture)
        let off = SecurityPostureService.load(profile: profile, scope: .whole)
        let whole = SecurityPostureView.actionItems(off)
        XCTAssertNotNil(whole.p0, "set up: the whole fleet has P0 gaps to show")
        XCTAssertEqual(items.p0, whole.p0)
        XCTAssertEqual(items.p1, whole.p1)
        // No Mac was left out, or no snapshot at all: the empty state stands alone.
        XCTAssertFalse(SecurityPostureView.showsActionItemsWithNoKeptMac(off))
        XCTAssertFalse(SecurityPostureView.showsActionItemsWithNoKeptMac(.empty))
    }

    func testTheWholeFleetCountsStillReadWhenTheSwitchIsOff() throws {
        try fixture.install(allMacsOut: true)
        let posture = SecurityPostureService.load(profile: profile, scope: .whole)
        XCTAssertEqual(posture.totalDevices, 30)
        XCTAssertNotNil(posture.fileVaultEncrypted)
    }

    // MARK: 39: the stale service with no collection date

    private func record(_ id: String, managedState: String) -> DeviceInventoryRecord {
        var record = DeviceInventoryRecord.empty(id: id, source: "test")
        record.name = id
        record.managedState = managedState
        record.daysSinceContact = 5
        return record
    }

    func testNoCollectionDateStillReportsTheMacsTheScopeLeftOut() {
        let records = (1...3).map { record("u\($0)", managedState: "Unmanaged") }
        let snapshot = StaleDeviceService.snapshot(
            from: records, dataCollectedDate: nil, scope: FleetScopeWorkspace.on)
        XCTAssertEqual(snapshot.totalDevices, 0)
        XCTAssertEqual(snapshot.macsLeftOut, 3)
        XCTAssertEqual(snapshot.scopeNote?.macsLeftOut, 3)
    }

    func testNoCollectionDateAndNoRecordsIsStillAnEmptyResultWithTheSwitchOff() {
        let snapshot = StaleDeviceService.snapshot(from: [], dataCollectedDate: nil, scope: .whole)
        XCTAssertEqual(snapshot.totalDevices, 0)
        XCTAssertEqual(snapshot.macsLeftOut, 0)
        XCTAssertNil(snapshot.scopeNote)
        XCTAssertNil(snapshot.dataCollectedDate)
    }

    func testNoCollectionDateAndNoRecordsDrawsNoZeroNoteWithTheSwitchOn() {
        let snapshot = StaleDeviceService.snapshot(
            from: [], dataCollectedDate: nil, scope: FleetScopeWorkspace.on)
        XCTAssertNil(snapshot.scopeNote, "nothing was read: there is no \"0 left out\" to say")
    }

    // MARK: the HTML tiles that print the Mac count

    func testTheComputersTileAndTheDailyValuesCountAMeasuredZero() throws {
        try fixture.install(allMacsOut: true)
        _ = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        let (report, scoped) = try fixture.inputs()
        XCTAssertEqual(scoped.scopeRun?.keptMacs, 0, "set up: every Mac is left out")
        let tiles = report.buildSecurityControls(scoped).html
        XCTAssertTrue(
            tiles.contains("<div class=\"tile-value\">0</div>\n  <div class=\"tile-label\">Computers"),
            tiles)
        let timeline = report.buildTimelineSection().html
        XCTAssertTrue(timeline.contains("<td>0</td>"), timeline)
    }

    /// A control counted over zero Macs has no share. The HTML tiles read it through
    /// `SecurityFleetCounts.onCount`, so they show a dash where they used to show 0%, with the
    /// switch on (every Mac left out) and off (a fleet reporting no device).
    func testTheSecurityTilesShowADashForAControlCountedOverZeroMacs() throws {
        func assertDashes(_ tiles: String, _ context: String) {
            XCTAssertFalse(tiles.contains("0%"), "\(context): \(tiles)")
            for label in ["FileVault", "SIP", "Firewall", "Gatekeeper"] {
                XCTAssertTrue(
                    tiles.contains("<div class=\"tile-value\">\u{2014}</div>\n  <div class=\"tile-label\">\(label)"),
                    "\(context): \(label) tile: \(tiles)")
            }
        }
        try fixture.install(allMacsOut: true)
        _ = try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        let (report, scoped) = try fixture.inputs()
        XCTAssertEqual(scoped.scopeRun?.keptMacs, 0, "set up: every Mac is left out")
        assertDashes(report.buildSecurityControls(scoped).html, "every Mac left out")

        var off = HtmlReport.Inputs()
        off.totalDevices = 0
        off.security = [["section": "summary", "data": [
            "total_devices": 0, "filevault_encrypted": 0, "sip_enabled": 0,
            "firewall_enabled": 0, "gatekeeper_enabled": 0,
        ] as [String: Any]]]
        off.fleet = SecurityFleetCounts.build(
            totalDevices: 0,
            onCounts: [.fileVault: 0, .sip: 0, .firewall: 0, .gatekeeper: 0],
            devices: [], hardware: [:], policy: .default)
        assertDashes(try fixture.report("").buildSecurityControls(off).html, "switch off, no Macs")
    }

    // MARK: A3: whether the environment has Macs

    private func summary(macs: Int, mobile: Int?, scope: RecordedFleetScope?) -> DailySummary {
        DailySummary(
            date: "2026-12-17", totalDevices: macs, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            mobileDeviceCount: mobile, fleetScope: scope)
    }

    func testAFleetWhoseMacsAreAllLeftOutStillHasMacs() {
        let allOut = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 12)
        let today = summary(macs: 0, mobile: 30, scope: allOut)
        XCTAssertEqual(EnvironmentComposition(summary: today), .mixed, "Macs left out are Macs")
        XCTAssertEqual(
            EnvironmentComposition(summary: today, previous: today), .mixed,
            "Macs left out are Macs: the Overview must not say there are none")
        XCTAssertTrue(EnvironmentComposition(summary: today, previous: today).allowsMacs)
    }

    func testAFleetWhoseMobileDevicesAreAllLeftOutStillHasMobileDevices() {
        let out = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, mobileKey: RecordedFleetScope.unmanagedOut,
            macsLeftOut: 0, mobileLeftOut: 8)
        XCTAssertEqual(EnvironmentComposition(summary: summary(macs: 30, mobile: 0, scope: out)),
                       .mixed, "mobile devices left out are mobile devices")
        let none = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, mobileKey: RecordedFleetScope.unmanagedOut,
            macsLeftOut: 0, mobileLeftOut: 0)
        XCTAssertEqual(EnvironmentComposition(summary: summary(macs: 30, mobile: 0, scope: none)),
                       .macsOnly)
    }

    func testAFleetWithNoMacsAtAllIsStillMobileOnly() {
        let none = RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut, macsLeftOut: 0)
        let today = summary(macs: 0, mobile: 30, scope: none)
        XCTAssertEqual(EnvironmentComposition(summary: today, previous: today), .mobileOnly)
        let plain = summary(macs: 0, mobile: 30, scope: nil)
        XCTAssertEqual(EnvironmentComposition(summary: plain, previous: plain), .mobileOnly)
    }
}
