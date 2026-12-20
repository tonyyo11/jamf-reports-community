import XCTest
@testable import JamfReports

/// A stored scope marker is peer-writable: a population key holding text the app never writes
/// is no evidence that unmanaged devices were left out. Every reader that asks whether a day
/// scoped its Macs or mobile devices goes through `scopesMacs` and `scopesMobile`, not the
/// key's presence (review checklist class 13's peer-writable half). One test per reader.
@MainActor
final class StoredMarkerKeyReadersTests: XCTestCase {
    private let writer = RecordedFleetScope.unmanagedOut
    private let strange = "banana"

    private func day(_ scope: RecordedFleetScope?, devices: Int = 10,
                     mobile: Int? = nil) -> DailySummary {
        DailySummary(
            date: "2026-12-02", totalDevices: devices, fileVaultPct: 50, compliancePct: nil,
            staleCount: nil, osCurrentPct: 50, crowdstrikePct: nil, patchPct: 50,
            source: "jamf-cli", sipPct: 50, firewallPct: 50, gatekeeperPct: 50,
            securityScore: 50, mobileDeviceCount: mobile, fleetScope: scope)
    }

    func testTheWholeFleetMacCountTrustsOnlyTheWritersMacKey() {
        let odd = day(RecordedFleetScope(key: nil, macsKey: strange, macsLeftOut: 3))
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: odd), 10)
        let written = day(RecordedFleetScope(macsKey: writer, macsLeftOut: 3))
        XCTAssertEqual(OverviewLiveDataLoader.wholeFleetMacs(of: written), 13)
    }

    func testAMeasuredEmptyMacDayNeedsTheWritersMacKey() {
        let odd = day(RecordedFleetScope(key: nil, macsKey: strange, macsLeftOut: 3), devices: 0)
        XCTAssertFalse(odd.macsMeasuredEmpty)
        let written = day(RecordedFleetScope(macsKey: writer, macsLeftOut: 3), devices: 0)
        XCTAssertTrue(written.macsMeasuredEmpty)
    }

    func testAMeasuredEmptyMobileDayNeedsTheWritersMobileKey() {
        let odd = day(RecordedFleetScope(key: nil, mobileKey: strange, mobileLeftOut: 3), mobile: 0)
        XCTAssertFalse(odd.mobileMeasuredEmpty)
        let written = day(RecordedFleetScope(mobileKey: writer, mobileLeftOut: 3), mobile: 0)
        XCTAssertTrue(written.mobileMeasuredEmpty)
    }

    func testAMarkerDescribesTheMacCountsOnlyUnderTheWritersMacKey() throws {
        let keys = try XCTUnwrap(UnmanagedKeys.make(computers: [], compliance: []))
        XCTAssertFalse(RecordedFleetScope(key: nil, macsKey: strange, macsLeftOut: 0)
            .describes(keys))
        XCTAssertTrue(RecordedFleetScope(macsKey: writer, macsLeftOut: 0).describes(keys))
    }

    func testAMarkerDescribesTheMobileCountsOnlyUnderTheWritersMobileKey() {
        let scope = FleetScope(excludesUnmanaged: true)
        XCTAssertFalse(RecordedFleetScope(key: nil, mobileKey: strange, mobileLeftOut: 0)
            .describesMobile([], under: scope))
        XCTAssertTrue(RecordedFleetScope(mobileKey: writer, mobileLeftOut: 0)
            .describesMobile([], under: scope))
    }

    func testTheNoteNamesALeftOutCountOnlyUnderTheWritersKey() {
        let odd = RecordedFleetScope(
            key: nil, macsKey: strange, mobileKey: strange, macsLeftOut: 3, mobileLeftOut: 2)
        let note = FleetScopeNote(recorded: odd, hasMacs: true, hasMobile: true)
        XCTAssertNil(note?.macsLeftOut)
        XCTAssertNil(note?.mobileLeftOut)
        let written = RecordedFleetScope(
            macsKey: writer, mobileKey: writer, macsLeftOut: 3, mobileLeftOut: 2)
        let kept = FleetScopeNote(recorded: written, hasMacs: true, hasMobile: true)
        XCTAssertEqual(kept?.macsLeftOut, 3)
        XCTAssertEqual(kept?.mobileLeftOut, 2)
    }

    /// The chart's caption never says devices were left out, or counted again, across a day
    /// whose key is text the app never writes: that day is unknown, as an uncounted one is.
    func testTheChangeCaptionSaysLeftOutOnlyForTheWritersKey() {
        let unknown = Localization.english {
            FleetScope.changeReason(from: "", to: RecordedFleetScope.uncountedKeyForTest)
        }
        for (from, to) in [("", strange), (strange, ""), (writer, strange), (strange, writer)] {
            let caption = Localization.english { FleetScope.changeReason(from: from, to: to) }
            XCTAssertEqual(caption, unknown, "\(from) → \(to)")
        }
        let left = Localization.english { FleetScope.changeReason(from: "", to: writer) }
        XCTAssertTrue(left.contains("are left out from this day"), left)
        let again = Localization.english { FleetScope.changeReason(from: writer, to: "") }
        XCTAssertTrue(again.contains("count again from this day"), again)
        let joined = Localization.english {
            FleetScope.changeReason(from: "", to: writer + "+" + strange)
        }
        XCTAssertEqual(joined, left, "a Mac key the writer made still says the Macs were left out")
    }
}

private extension RecordedFleetScope {
    static let uncountedKeyForTest = DailySummary.uncountedScope
}
