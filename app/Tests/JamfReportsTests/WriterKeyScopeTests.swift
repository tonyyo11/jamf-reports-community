import XCTest
@testable import JamfReports

/// A marker's population key counts only when it is the key the writer makes. A daily summary is
/// a file a peer or a hand edit can change, and its key text may be anything up to 64
/// characters: a test that the key exists reads `"macsKey": "x"` as a scoped day.
final class WriterKeyScopeTests: XCTestCase {
    private static let out = RecordedFleetScope.unmanagedOut
    private static let junk = "x"

    private func marker(_ json: String) throws -> RecordedFleetScope {
        try JSONDecoder().decode(RecordedFleetScope.self, from: Data(json.utf8))
    }

    private func day(_ scope: RecordedFleetScope?, devices: Int = 5) -> DailySummary {
        DailySummary(
            date: "2026-12-17", totalDevices: devices, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", fleetScope: scope)
    }

    func testOnlyTheWritersKeyScopesAPopulation() throws {
        let both = try marker(
            #"{"key":"unmanaged-out","macsKey":"unmanaged-out","mobileKey":"x"}"#)
        XCTAssertTrue(both.scopesMacs)
        XCTAssertFalse(both.scopesMobile, "a key that is there but is not the writer's")
        let neither = try marker(#"{"key":"unmanaged-out"}"#)
        XCTAssertFalse(neither.scopesMacs)
        XCTAssertFalse(neither.scopesMobile)
        XCTAssertFalse(try marker(#"{"macsKey":"x"}"#).scopesMacs)
    }

    /// The morning's Macs are counted only by the writer's key: a marker with another text is a
    /// day that did not count its Macs, which a run that could not scope them may replace.
    func testTheReplaceDecisionReadsTheWritersMacKey() {
        var fresh = day(RecordedFleetScope())
        fresh.collectionSources = ["computers": "live"]
        XCTAssertFalse(
            ReportEngine.freshSummaryIsBetter(
                existing: day(RecordedFleetScope(macsKey: Self.out)), fresh: fresh),
            "set up: a day that counted its Macs is never replaced by one that could not")
        XCTAssertTrue(
            ReportEngine.freshSummaryIsBetter(
                existing: day(RecordedFleetScope(macsKey: Self.junk)), fresh: fresh),
            "a key that is not the writer's counted nothing: there is nothing to protect")
    }

    /// A run measured the mobile devices only when its marker holds the writer's mobile key.
    func testTheReplaceDecisionReadsTheWritersMobileKey() {
        let existing = day(RecordedFleetScope(macsKey: Self.out))
        XCTAssertTrue(
            ReportEngine.freshSummaryIsBetter(
                existing: existing,
                fresh: day(RecordedFleetScope(macsKey: Self.out, mobileKey: Self.out))),
            "set up: the scope of the mobile devices changed and the run measured them")
        XCTAssertFalse(
            ReportEngine.freshSummaryIsBetter(
                existing: existing,
                fresh: day(RecordedFleetScope(macsKey: Self.out, mobileKey: Self.junk))),
            "another key measured no mobile device")
    }

    /// The day's change parts are taken under the configured scope only when the day counted its
    /// Macs under it.
    func testTheChangePartsFollowTheWritersMacKey() throws {
        let config = try ConfigLoader.loadFromString(FleetScopeWorkspace.configText)
        func scope(of marker: RecordedFleetScope) -> FleetScope? {
            var taken: FleetScope?
            var summary = day(marker)
            summary.attach(ScopedChanges { taken = $0; return nil }, under: config)
            return taken
        }
        XCTAssertEqual(scope(of: RecordedFleetScope(macsKey: Self.out))?.excludesUnmanaged, true)
        XCTAssertEqual(scope(of: RecordedFleetScope(macsKey: Self.junk))?.excludesUnmanaged, false)
    }

    /// The report's stale note claims the binary-missing Macs a scoped day holds only when the
    /// newest summary's marker is the writer's.
    func testTheStaleNoteReadsTheWritersMacKey() {
        var inputs = HtmlReport.Inputs()
        inputs.binaryMissingCount = 7
        inputs.summaries = [day(RecordedFleetScope(macsKey: Self.junk))]
        XCTAssertEqual(inputs.staleIncludedBinaryMissing, 7, "a whole-fleet day holds every one")
        inputs.summaries = [day(RecordedFleetScope(macsKey: Self.out))]
        XCTAssertEqual(inputs.staleIncludedBinaryMissing, 0, "a scoped day, and this run is not")
    }

    /// A day's note says no Mac was counted, or the mobile devices were not, unless the marker
    /// holds the writer's key for that population: another text counted neither.
    func testTheNoteReadsTheWritersKeysForAbsentAndUncounted() throws {
        func note(_ scope: RecordedFleetScope, hasMacs: Bool, hasMobile: Bool) throws
            -> FleetScopeNote
        {
            try XCTUnwrap(FleetScopeNote(
                recorded: scope, hasMacs: hasMacs, hasMobile: hasMobile))
        }
        let writer = RecordedFleetScope(macsKey: Self.out, mobileKey: Self.out)
        let junk = RecordedFleetScope(macsKey: Self.junk, mobileKey: Self.junk)
        XCTAssertFalse(try note(writer, hasMacs: false, hasMobile: true).macsAbsent)
        XCTAssertFalse(try note(writer, hasMacs: false, hasMobile: true).mobileUncounted)
        XCTAssertTrue(
            try note(junk, hasMacs: false, hasMobile: true).macsAbsent,
            "a Mac key that is not the writer's counted no Mac")
        XCTAssertTrue(
            try note(junk, hasMacs: false, hasMobile: true).mobileUncounted,
            "a mobile key that is not the writer's counted no mobile device")
    }
}

/// The matched shares count the inventory the day's own marker counted.
final class WriterKeyScopeFinalizeTests: XCTestCase {
    private nonisolated(unsafe) var fixture: FleetScopeWorkspace!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try FleetScopeWorkspace(profile: "writer-key-day", test: self)
    }

    private var yaml: String { "profiles:\n  jamf_pro: writer-key-day\n" }

    /// The first run writes a scoped day with a Protect share over the kept Mac alone; the
    /// marker is then made to hold a key that is not the writer's, and the next run counts the
    /// inventory whole, as that day did.
    func testADayWhoseMacKeyIsNotTheWritersCountsTheWholeInventory() throws {
        try fixture.install()
        try fixture.write("protect-computers", rows: [
            ["uuid": "00008101-FIXTURE0010", "hostname": "kept-mac"],
            ["uuid": "00008101-FIXTURE0001", "hostname": "left-out-mac"],
        ])
        let landed = LandedSources()
        try ReportEngine.$landedSources.withValue(landed) {
            try fixture.writeSummary(config: FleetScopeWorkspace.configText)
        }
        let keys = try XCTUnwrap(landed.scopeKeys)
        XCTAssertEqual(try finalize(keys: keys).protectMatched, .init(met: 1, of: 1), "set up")

        let file = summaryFile()
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var scope = try XCTUnwrap(json["fleetScope"] as? [String: Any])
        scope["macsKey"] = "x"
        json["fleetScope"] = scope
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        XCTAssertEqual(try finalize(keys: keys).protectMatched, .init(met: 2, of: 2))
    }

    private func summaryFile() -> URL {
        let stamp = SummaryJSONParser.dateFormatter.string(from: FleetScopeWorkspace.day)
        return fixture.workspace.appendingPathComponent("snapshots/summaries", isDirectory: true)
            .appendingPathComponent("summary_\(stamp).json")
    }

    private func finalize(keys: UnmanagedKeys?) throws -> DailySummary {
        let environment = EnvironmentProfiles.resolve(
            config: try ConfigLoader.loadFromString(yaml), workspace: fixture.profile)
        XCTAssertEqual(
            ReportEngine.finalizeEnvironmentSummary(
                summariesDir: summaryFile().deletingLastPathComponent(),
                dataDir: fixture.dataDir, environment: environment,
                workspace: try WorkspaceID(validating: fixture.profile),
                landed: [.jamfPro: ["computers"], .protect: ["protect-computers"]],
                day: FleetScopeWorkspace.day, scopeKeys: keys, onLine: { _ in }),
            .wrote)
        return try SummaryJSONParser.decode(Data(contentsOf: summaryFile()))
    }
}
