import XCTest
@testable import JamfReports

/// A marker with no `key` means the scope is unknown (a School run that could not read
/// config.yaml writes one, so does a run that could scope no population). It is never evidence
/// that unmanaged devices were left out, so wording that says so needs `confirmsExclusion`.
/// Comparisons do not change: such a day is a basis of its own and still ends a comparable run.
final class UnknownScopeMarkerTests: XCTestCase {

    private static let kept = RecordedFleetScope(
        macsKey: RecordedFleetScope.unmanagedOut, macsBase: "security", macsLeftOut: 3)
    private static let unknown = RecordedFleetScope(key: nil)

    private static let unknownOnly =
        "scope unknown: 1 of 2 workspaces could not say whether unmanaged devices were left out"

    private func day(_ scope: RecordedFleetScope?, devices: Int = 10) -> DailySummary {
        DailySummary(
            date: "2026-12-02", totalDevices: devices, fileVaultPct: 50, compliancePct: nil,
            staleCount: nil, osCurrentPct: 50, crowdstrikePct: nil, patchPct: 50,
            source: "jamf-cli", sipPct: 50, firewallPct: 50, gatekeeperPct: 50,
            securityScore: 50, fleetScope: scope)
    }

    // MARK: The accessor

    func testOnlyAMarkerWithAKeyConfirmsExclusion() throws {
        XCTAssertTrue(Self.kept.confirmsExclusion)
        XCTAssertFalse(Self.unknown.confirmsExclusion)
        func decoded(_ json: String) throws -> RecordedFleetScope {
            try JSONDecoder().decode(RecordedFleetScope.self, from: Data(json.utf8))
        }
        XCTAssertTrue(try decoded(#"{"key":"unmanaged-out"}"#).confirmsExclusion)
        // A population's key confirms it too: a `key` that does not read drops to nil while the
        // population keys survive.
        for json in [#"{"key":"","macsKey":"unmanaged-out"}"#, #"{"mobileKey":"unmanaged-out"}"#] {
            XCTAssertTrue(try decoded(json).confirmsExclusion, json)
        }
        // No key, an empty one and an over-long one all read nil: unknown, never excluded.
        for json in ["{}", #"{"key":""}"#, #"{"key":"\#(String(repeating: "k", count: 65))"}"#,
                     #"{"macsLeftOut":4}"#, "7"] {
            XCTAssertFalse(try decoded(json).confirmsExclusion, json)
        }
    }

    // MARK: The rollup note

    /// The finding: a School workspace that could not read config.yaml kept every device, and the
    /// rollup said it left unmanaged devices out.
    func testAnUnknownMarkerBesideAWholeFleetDayIsNotCalledExclusion() {
        let note = FleetRollup.mixedScopeNote([day(Self.unknown), day(nil)])
        XCTAssertEqual(note, Self.unknownOnly)
        XCTAssertFalse(note?.contains("leave unmanaged devices out") ?? true)
    }

    func testAConfirmedExclusionBesideAWholeFleetDayKeepsItsWarning() {
        XCTAssertEqual(
            FleetRollup.mixedScopeNote([day(Self.kept), day(nil), day(nil)]),
            "mixed basis: 1 of 3 workspaces leave unmanaged devices out")
    }

    func testAnUnknownDayBesideAConfirmedOneIsCountedApart() {
        XCTAssertEqual(
            FleetRollup.mixedScopeNote([day(Self.kept), day(Self.unknown)]),
            "mixed basis: 1 of 2 workspaces leave unmanaged devices out, 1 could not say")
        XCTAssertEqual(
            FleetRollup.mixedScopeNote([day(Self.kept), day(Self.unknown), day(nil)]),
            "mixed basis: 1 of 3 workspaces leave unmanaged devices out, 1 could not say")
    }

    /// Nothing is mixed when every workspace says the same thing, or there is one.
    func testWorkspacesThatAllSayTheSameThingAreNotMixed() {
        XCTAssertNil(FleetRollup.mixedScopeNote([day(Self.unknown), day(Self.unknown)]))
        XCTAssertNil(FleetRollup.mixedScopeNote([day(Self.kept), day(Self.kept)]))
        XCTAssertNil(FleetRollup.mixedScopeNote([day(nil), day(nil)]))
        for scope in [Self.unknown, Self.kept, nil] {
            XCTAssertNil(FleetRollup.mixedScopeNote([day(scope)]))
        }
        XCTAssertNil(FleetRollup.mixedScopeNote([]))
    }

    /// A workspace that scoped only its mobile devices leaves unmanaged devices out, which the
    /// note says of it; the Macs' own comparability is carried by the scope comparison.
    func testAWorkspaceThatScopedOnlyItsMobileDevicesStillLeavesDevicesOut() {
        let mobileOnly = RecordedFleetScope(mobileKey: RecordedFleetScope.unmanagedOut)
        XCTAssertEqual(
            FleetRollup.mixedScopeNote([day(mobileOnly), day(nil)]),
            "mixed basis: 1 of 2 workspaces leave unmanaged devices out")
    }

    /// The note is the one the fleet CSV and the Fleet Summary sheet carry.
    func testTheNoteReachesTheFleetCSVAndTheFleetSummarySheet() throws {
        let rollup = FleetRollup.compute(
            groupName: "g", current: [day(Self.unknown), day(nil)], previous: [])
        XCTAssertTrue(
            FleetReportEmitter.csv(for: rollup).contains("Note: \(Self.unknownOnly)"))
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g",
            summariesByProfile: [("a", [day(Self.unknown)]), ("b", [day(nil)])],
            lookbackDays: 1, timestamp: "t"))
        XCTAssertEqual(model.mixedScope, Self.unknownOnly)
        let sheet = try XCTUnwrap(
            FleetWorkbookEmitter.workbook(for: model).sheet(named: "Fleet Summary"))
        let notes = sheet.cells.compactMap { cell -> String? in
            if case .string(let text) = cell.value, text.hasPrefix("Note:") { return text }
            return nil
        }
        XCTAssertEqual(notes, ["Note: \(Self.unknownOnly)"])
    }

    /// The note with a comma in it is quoted in the CSV, and is one cell of the sheet.
    func testTheCountedApartNoteReachesTheFleetCSVAndTheFleetSummarySheet() throws {
        let note = "mixed basis: 1 of 2 workspaces leave unmanaged devices out, 1 could not say"
        let days = [day(Self.kept), day(Self.unknown)]
        let rollup = FleetRollup.compute(groupName: "g", current: days, previous: [])
        XCTAssertTrue(
            FleetReportEmitter.csv(for: rollup).split(separator: "\n")
                .contains("\"Note: \(note)\""))
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: [("a", [days[0]]), ("b", [days[1]])],
            lookbackDays: 1, timestamp: "t"))
        let sheet = try XCTUnwrap(
            FleetWorkbookEmitter.workbook(for: model).sheet(named: "Fleet Summary"))
        let cells = sheet.cells.compactMap { cell -> String? in
            if case .string(let text) = cell.value { return text }
            return nil
        }
        XCTAssertTrue(cells.contains("Note: \(note)"), "\(cells)")
    }

    // MARK: Comparisons stay as they were

    func testAnUnknownDayStillEndsAComparableRun() {
        for reach in [ScopeReach.macs, .mobile, .security] {
            XCTAssertFalse(
                DailySummary.scopeComparable(reach, day(Self.unknown), day(nil)), "\(reach)")
        }
        XCTAssertEqual(day(Self.unknown).scopeBasis(.macs), DailySummary.uncountedScope)
    }
}
