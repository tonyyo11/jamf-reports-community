import Foundation
import XCTest
@testable import JamfReports

/// What a surface says about the devices a scope left out (spec Design 7): a count, "could not
/// be counted" for a number that was never read (never 0), the sources it could not read and the
/// devices kept with no managed state, from one place.
@MainActor
final class FleetScopeNoteTests: XCTestCase {

    private func note(
        macs: Int? = 4, mobile: Int? = 2, macsUnknown: Int? = nil, mobileUnknown: Int? = nil,
        unreadable: Set<UnmanagedKeys.Source> = []
    ) -> FleetScopeNote {
        FleetScopeNote(
            macsLeftOut: macs, mobileLeftOut: mobile, macsUnknown: macsUnknown,
            mobileUnknown: mobileUnknown, unreadableSources: unreadable)
    }

    func testADayWithNoMarkerHasNoNote() {
        XCTAssertNil(FleetScopeNote(recorded: nil))
        let plain = DailySummary(
            date: "2026-12-01", totalDevices: 3, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
        XCTAssertNil(plain.scopeNote)
    }

    func testCountsAreSaidPerPopulation() {
        XCTAssertEqual(
            note().sentences,
            ["4 unmanaged Macs are left out of these figures.",
             "2 unmanaged mobile devices are left out of these figures."])
    }

    func testSingularsAreWholeSentences() {
        XCTAssertEqual(
            note(macs: 1, mobile: 1, macsUnknown: 1, mobileUnknown: 1).sentences,
            ["1 unmanaged Mac is left out of these figures.",
             "1 Mac reports no managed state and is counted.",
             "1 unmanaged mobile device is left out of these figures.",
             "1 mobile device reports no managed state and is counted."])
    }

    func testAMeasuredZeroIsSaidAsZero() {
        XCTAssertEqual(
            note(macs: 0, mobile: nil).sentences,
            ["0 unmanaged Macs are left out of these figures."])
    }

    func testACountNeverReadIsNeverZero() {
        let text = note(macs: nil, mobile: nil).text
        XCTAssertEqual(text, "Unmanaged Macs could not be counted this run.")
        XCTAssertFalse(text.contains("0"))
        var uncounted = note(macs: 3, mobile: nil)
        uncounted.mobileUncounted = true
        XCTAssertEqual(
            uncounted.sentences,
            ["3 unmanaged Macs are left out of these figures.",
             "Unmanaged mobile devices could not be counted this run."])
    }

    func testAnUnreadableSourceIsNamedBesideTheCount() {
        XCTAssertEqual(
            note(mobile: nil, unreadable: [.computers]).sentences.last,
            "Left-out Macs could not be fully counted: the computers inventory could not be read.")
        XCTAssertEqual(
            note(mobile: nil, unreadable: [.compliance]).sentences.last,
            "Left-out Macs could not be fully counted: the device compliance list could not be read.")
        XCTAssertEqual(note(mobile: nil, unreadable: [.computers, .compliance]).sentences.count, 3)
    }

    func testAWorkspaceWithoutMacsSaysNothingOfThem() {
        var mobileOnly = note(macs: nil, mobile: 2)
        mobileOnly.macsAbsent = true
        XCTAssertEqual(mobileOnly.sentences, ["2 unmanaged mobile devices are left out of these figures."])
    }

    func testAScreenOfWholeFleetFiguresSaysOnlyThat() {
        XCTAssertEqual(
            FleetScopeNote.wholeFleet(["Compliance", "Agents"]).sentences,
            ["These figures count every device, unmanaged ones included: Compliance and Agents."])
    }

    /// The eye is crossed out only where something was left out; a note that says only that every
    /// device is counted draws it open, and one that leaves devices out draws it crossed out.
    func testTheFootnoteIconFollowsWhatTheNoteSays() {
        XCTAssertEqual(ScopeFootnote.symbol([.wholeFleet(["Compliance"])]), "eye")
        XCTAssertEqual(ScopeFootnote.symbol([note(macs: 4, mobile: nil)]), "eye.slash")
        XCTAssertEqual(ScopeFootnote.symbol([.wholeFleet(["Compliance"]), note(macs: 4, mobile: nil)]),
                       "eye.slash")
        XCTAssertEqual(ScopeFootnote.symbol([FleetScopeNote(macsLeftOut: nil)]), "eye.slash",
                       "config.yaml could not be read")
    }

    /// A measured 0 left out is not a loss: the eye is open. A count above 0, one that could not
    /// be read and a flip since the run keep it crossed out.
    func testAMeasuredZeroLeftOutDrawsTheOpenEye() {
        XCTAssertEqual(ScopeFootnote.symbol([note(macs: 0, mobile: nil)]), "eye")
        XCTAssertEqual(ScopeFootnote.symbol([note(macs: 0, mobile: 0)]), "eye")
        XCTAssertEqual(ScopeFootnote.symbol([FleetScopeNote(mobileLeftOut: 0, macsAbsent: true)]),
                       "eye", "a mobile-only workspace")
        XCTAssertEqual(ScopeFootnote.symbol([note(macs: 0, mobile: 2)]), "eye.slash")
        XCTAssertEqual(ScopeFootnote.symbol([note(macs: 1, mobile: nil)]), "eye.slash")
        let mobileUncounted = FleetScopeNote(macsLeftOut: 0, mobileUncounted: true)
        XCTAssertEqual(ScopeFootnote.symbol([mobileUncounted]), "eye.slash",
                       "the mobile devices could not be counted")
        XCTAssertEqual(
            ScopeFootnote.symbol([FleetScopeNote(macsLeftOut: 0, unreadableSources: [.computers])]),
            "eye.slash", "the count may be short")
        var flipped = note(macs: 0, mobile: nil)
        flipped.switchedSinceRun = true
        XCTAssertEqual(ScopeFootnote.symbol([flipped]), "eye.slash")
        let none = note(macs: 0, mobile: nil), some = note(macs: 4, mobile: nil)
        XCTAssertEqual(ScopeFootnote.symbol([none, some]), "eye.slash",
                       "one note that left devices out crosses the line")
    }

    /// A day whose Macs are all left out has a kept count of 0 and still has Macs: the day's note
    /// says how many were left out, not that none could be counted.
    func testADayWithEveryMacLeftOutStillSaysHowManyWereLeftOut() throws {
        let json = #"{"date":"2026-12-01","totalDevices":0,"source":"jamf-cli","#
            + #""fleetScope":{"key":"unmanaged-out","macsKey":"unmanaged-out","macsLeftOut":6}}"#
        let summary = try JSONDecoder().decode(DailySummary.self, from: Data(json.utf8))
        XCTAssertEqual(
            try XCTUnwrap(summary.scopeNote).sentences,
            ["6 unmanaged Macs are left out of these figures."])
    }

    func testASurfaceNamesItsWholeFleetFiguresBesideTheCounts() throws {
        let marker = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, macsLeftOut: 5)
        let built = try XCTUnwrap(FleetScopeNote(
            recorded: marker, hasMacs: true, wholeFleet: ["Action Items"]))
        XCTAssertEqual(built.sentences.count, 2)
        XCTAssertEqual(
            built.sentences.last,
            "Figures that count every device, unmanaged ones included: Action Items.")
        // The shares count every device on a day whose rows could not recount them.
        var whole = marker
        whole.securityWholeFleet = true
        let withSecurity = try XCTUnwrap(FleetScopeNote(recorded: whole, hasMacs: true))
        XCTAssertEqual(withSecurity.wholeFleetFigures, ["Security Posture"])
        // A summary names the figures it holds, and only those.
        let json = #"{"date":"2026-12-01","totalDevices":3,"source":"jamf-cli","compliancePct":80,"#
            + #""fleetScope":{"key":"unmanaged-out","macsKey":"unmanaged-out","macsLeftOut":5}}"#
        let day = try SummaryJSONParser.decode(Data(json.utf8))
        XCTAssertEqual(day.scopeNote?.wholeFleetFigures, ["Compliance benchmark"])
    }

    func testAnUnreadableConfigSaysTheMacsCouldNotBeCounted() throws {
        XCTAssertNil(FleetScope.whole.unreadableNote)
        let missing = FleetScope.load(profile: "no-such-workspace-\(UUID().uuidString)")
        XCTAssertEqual(missing, .whole, "no workspace folder is not an unreadable file")
        var scope = FleetScope.whole
        scope.unreadable = true
        XCTAssertEqual(
            scope.unreadableNote?.sentences, ["Unmanaged Macs could not be counted this run."])
        // The tiers still count every Mac, and say why no count is given.
        let tiers = StaleDeviceService.snapshot(from: [], dataCollectedDate: Date(), scope: scope)
        XCTAssertNotNil(tiers.scopeNote)
    }

    func testTheOutreachTiersCarryTheLeftOutCountOnlyWithTheSwitchOn() {
        let on = StaleDeviceService.snapshot(
            from: [], dataCollectedDate: Date(), scope: FleetScope(excludesUnmanaged: true))
        XCTAssertNotNil(on.scopeNote)
        let off = StaleDeviceService.snapshot(from: [], dataCollectedDate: Date())
        XCTAssertNil(off.scopeNote)
    }

    func testTheMarkerBuildsTheNote() throws {
        let marker = RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, mobileKey: nil, macsLeftOut: 5,
            macsUnknown: 2, mobileUnknown: 1, unreadableSources: ["compliance"])
        let built = try XCTUnwrap(FleetScopeNote(recorded: marker, hasMobile: true))
        XCTAssertEqual(built.macsLeftOut, 5)
        XCTAssertNil(built.mobileLeftOut)
        XCTAssertTrue(built.mobileUncounted, "mobile devices exist and the day keyed none")
        XCTAssertEqual(built.unreadableSources, [.compliance])
        XCTAssertNil(built.mobileUnknown, "the writer records that count only beside a mobile key")
        let noMobile = try XCTUnwrap(FleetScopeNote(recorded: marker, hasMobile: false))
        XCTAssertFalse(noMobile.mobileUncounted)
    }

    /// The writer's own key beside a count that does not read (the decoder keeps only counts of 0
    /// and up) says the mobile devices were not counted, as a missing key does: the footnote's
    /// eye stays crossed out. A day with no mobile devices has none to count and stays open.
    func testAMobileKeyWithNoReadableCountIsUncountedNotNone() throws {
        let json = Data("""
            {"macsKey": "unmanaged-out", "mobileKey": "unmanaged-out",
             "macsLeftOut": 0, "mobileLeftOut": -3}
            """.utf8)
        let marker = try JSONDecoder().decode(RecordedFleetScope.self, from: json)
        XCTAssertNil(marker.mobileLeftOut, "the decoder drops a negative count")
        let withMobile = try XCTUnwrap(FleetScopeNote(recorded: marker, hasMobile: true))
        XCTAssertTrue(withMobile.mobileUncounted)
        XCTAssertFalse(withMobile.leftNothingOut)
        XCTAssertEqual(ScopeFootnote.symbol([withMobile]), "eye.slash")
        let noMobile = try XCTUnwrap(FleetScopeNote(recorded: marker, hasMobile: false))
        XCTAssertFalse(noMobile.mobileUncounted)
        XCTAssertEqual(ScopeFootnote.symbol([noMobile]), "eye")
    }

    func testTheLogLineIsEnglishWithTheCountsOrTheirAbsence() {
        XCTAssertEqual(note().logLine, "unmanaged devices left out: Macs 4, mobile 2")
        XCTAssertEqual(
            note(macs: nil, mobile: nil, macsUnknown: 2).logLine,
            "unmanaged devices left out: Macs could not be counted; kept with no managed state: Macs 2")
        XCTAssertEqual(
            note(mobile: nil, unreadable: [.computers]).logLine,
            "unmanaged devices left out: Macs 4; could not read: computers")
    }

    func testARunNamesTheMacsItsJoinCouldNotPlace() throws {
        let dir = TestFixtures.dir("fleet-scope")
        func rows(_ kind: String) throws -> [[String: Any]] {
            let data = try Data(contentsOf: dir.appendingPathComponent("\(kind)/\(kind).json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        }
        let on = FleetScope(excludesUnmanaged: true)
        // Macs 7 and 8 share a serial but each has its own Jamf ID, so a row carrying both
        // identifiers finds them: the fixture alone leaves none unplaced.
        let placed = SummaryScopeRun(
            pairedByHand: on,
            keys: on.unmanagedKeys(
                computers: try rows("computers"), compliance: try rows("device-compliance")),
            aggregate: 30, base: "security", overview: try rows("overview"))
        XCTAssertEqual(placed.macsUnmatched, 0)
        XCTAssertFalse(try XCTUnwrap(FleetScopeNote(run: placed)).text.contains("matched"))
        // Two records with no Jamf ID and one serial between them resolve to nothing.
        let twins: [[String: Any]] = [
            ["general": [String: Any](), "hardware": ["serialNumber": "TWIN"]],
            ["general": [String: Any](), "hardware": ["serialNumber": "TWIN"]],
        ]
        let keys = on.unmanagedKeys(
            computers: try rows("computers") + twins, compliance: try rows("device-compliance"))
        let run = SummaryScopeRun(
            pairedByHand: on, keys: keys, aggregate: 30, base: "security",
            overview: try rows("overview"))
        let note = try XCTUnwrap(FleetScopeNote(run: run))
        XCTAssertEqual(note.unmatched, 2)
        XCTAssertTrue(note.sentences.contains(
            "2 Macs could not be matched by serial or Jamf ID and are counted."))
        XCTAssertEqual(
            note.logLine,
            "unmanaged devices left out: Macs 4; kept with no managed state: Macs 2; "
                + "kept unmatched: Macs 2; of the Macs, no Jamf binary: 1")
        XCTAssertNil(FleetScopeNote(run: SummaryScopeRun(
            pairedByHand: .whole, keys: nil, aggregate: 30, base: "security", overview: nil)))
        var one = note
        one.unmatched = 1
        XCTAssertTrue(one.sentences.contains(
            "1 Mac could not be matched by serial or Jamf ID and is counted."))
        one.unmatched = 0
        XCTAssertFalse(one.text.contains("matched"))
    }

    private func day(marker: RecordedFleetScope?) -> DailySummary {
        DailySummary(
            date: "2026-12-01", totalDevices: 26, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            fleetScope: marker)
    }

    func testASummaryScreenSaysTheSwitchFlippedSinceItsRun() throws {
        let on = FleetScope(excludesUnmanaged: true)
        let marked = day(marker: RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, macsLeftOut: 4, macsUnknown: 0))
        let whole = day(marker: nil)
        // Agreeing, or not read yet: the day's own note, or none.
        XCTAssertEqual(FleetScopeNote.forSummary(whole, saved: .whole), [])
        XCTAssertEqual(FleetScopeNote.forSummary(whole, saved: nil), [])
        XCTAssertEqual(FleetScopeNote.forSummary(marked, saved: on), [try XCTUnwrap(marked.scopeNote)])
        XCTAssertEqual(FleetScopeNote.forSummary(marked, saved: nil), [try XCTUnwrap(marked.scopeNote)])
        // Turned on before the next run: only the change is said, nothing about Macs counted.
        XCTAssertEqual(
            try XCTUnwrap(FleetScopeNote.forSummary(whole, saved: on).first).sentences,
            ["Leave unmanaged devices out was turned on after this run, so its figures count every device until the next run."])
        // Turned off: the day's counts stay, and the change follows them.
        let off = try XCTUnwrap(FleetScopeNote.forSummary(marked, saved: .whole).first).sentences
        XCTAssertEqual(off.first, "4 unmanaged Macs are left out of these figures.")
        XCTAssertEqual(
            off.last,
            "Leave unmanaged devices out was turned off after this run, so its figures leave unmanaged devices out until the next run.")
        // An unreadable file compares nothing and says the Macs could not be counted.
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        XCTAssertEqual(
            FleetScopeNote.forSummary(whole, saved: unreadable).map(\.sentences),
            [["Unmanaged Macs could not be counted this run."]])
        XCTAssertEqual(FleetScopeNote.forSummary(nil, saved: on), [])
    }

    /// A day's archived note describes that day's figures; it must not stand in for the warning
    /// that the config the screen's live figures follow could not be read.
    func testAnArchivedNoteDoesNotHideAnUnreadableConfig() throws {
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        let marked = day(marker: RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, macsLeftOut: 4, macsUnknown: 0))
        let notes = FleetScopeNote.forSummary(marked, saved: unreadable)
        XCTAssertEqual(notes.map(\.sentences), [
            ["4 unmanaged Macs are left out of these figures."],
            ["Unmanaged Macs could not be counted this run."],
        ], "the day's note, then the warning, and no comparison with a setting nobody could read")
        XCTAssertEqual(
            ScopeFootnote.text(notes),
            "4 unmanaged Macs are left out of these figures. "
                + "Unmanaged Macs could not be counted this run.")
    }

    /// Trends draws one note over whichever metric is shown: it follows that metric's population.
    func testTheTrendsNoteFollowsThePopulationOfTheMetricShown() throws {
        let on = FleetScope(excludesUnmanaged: true)
        let marked = day(marker: RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, mobileKey: RecordedFleetScope.unmanagedOut,
            macsLeftOut: 4, mobileLeftOut: 2, macsUnknown: 0, mobileUnknown: 0))
        func text(_ metric: TrendSeries.Metric, _ summary: DailySummary?, _ saved: FleetScope?)
            -> [String] {
            FleetScopeNote.forMetric(metric, label: "Label", summary: summary, saved: saved)
                .flatMap(\.sentences)
        }
        XCTAssertEqual(text(.stale, marked, on), ["4 unmanaged Macs are left out of these figures."])
        XCTAssertEqual(
            text(.mobileManaged, marked, on), ["2 unmanaged mobile devices are left out of these figures."])
        // A product's own count is not recounted: no left-out claim, the whole-fleet caption.
        XCTAssertEqual(
            text(.securityCloudDevices, marked, on),
            ["These figures count every device, unmanaged ones included: Label."])
        // The switch off on both sides says nothing about any metric.
        XCTAssertEqual(text(.securityCloudDevices, day(marker: nil), .whole), [])
        XCTAssertEqual(text(.stale, day(marker: nil), .whole), [])
        // A security share the day could not recount is whole fleet; one it recounted is not.
        let wholeSecurity = day(marker: RecordedFleetScope(
            macsKey: RecordedFleetScope.unmanagedOut, securityWholeFleet: true,
            macsLeftOut: 4, macsUnknown: 0))
        XCTAssertEqual(
            text(.fileVault, wholeSecurity, on),
            ["These figures count every device, unmanaged ones included: Label."])
        XCTAssertEqual(text(.fileVault, marked, on), ["4 unmanaged Macs are left out of these figures."])
        // An unreadable config follows the population too.
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        XCTAssertEqual(
            text(.mobileManaged, day(marker: nil), unreadable),
            ["Unmanaged mobile devices could not be counted this run."])
        XCTAssertEqual(text(.securityCloudDevices, day(marker: nil), unreadable), [])
    }

    /// A figure that counts no device has no scope note, and the security score, which mixes both
    /// kinds of input, still names the ones that count every device.
    func testTheTrendsNoteIsForDeviceFiguresAndTheScoreNamesItsWholeFleetInputs() throws {
        let on = FleetScope(excludesUnmanaged: true)
        let json = #"{"date":"2026-12-01","totalDevices":3,"source":"jamf-cli","compliancePct":80,"#
            + #""fleetScope":{"key":"unmanaged-out","macsKey":"unmanaged-out","macsLeftOut":5,"#
            + #""macsUnknown":0}}"#
        let marked = try SummaryJSONParser.decode(Data(json.utf8))
        for metric in [TrendSeries.Metric.serverCredentialSoonestDays, .jamfProNotifications,
                       .protectOpenAlerts, .appInstallersAtLevel, .patchPoliciesAtLevel,
                       .adeSyncFailing, .mdmProfileNotExpired, .userApprovedMdm,
                       .automatedEnrollment, .attested] {
            XCTAssertEqual(
                FleetScopeNote.forMetric(metric, label: "L", summary: marked, saved: on), [],
                "\(metric)")
        }
        func text(_ metric: TrendSeries.Metric) -> [String] {
            FleetScopeNote.forMetric(metric, label: "L", summary: marked, saved: on)
                .flatMap(\.sentences)
        }
        XCTAssertEqual(text(.stale), ["5 unmanaged Macs are left out of these figures."])
        XCTAssertEqual(text(.securityScore), [
            "5 unmanaged Macs are left out of these figures.",
            "Figures that count every device, unmanaged ones included: Compliance benchmark.",
        ])
    }

    /// A day that could not count the Macs and a live config that could not be read both say so;
    /// the page says it once.
    func testAFootnoteSaysEachSentenceOnce() {
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        let uncounted = day(marker: RecordedFleetScope(macsKey: RecordedFleetScope.unmanagedOut))
        let notes = FleetScopeNote.forSummary(uncounted, saved: unreadable)
        XCTAssertEqual(
            notes.flatMap(\.sentences),
            ["Unmanaged Macs could not be counted this run.",
             "Unmanaged Macs could not be counted this run."])
        XCTAssertEqual(
            ScopeFootnote.text(notes), "Unmanaged Macs could not be counted this run.")
    }

    /// A marker with no key is a run that could not read config.yaml (a School run writes one):
    /// its scope is unknown, so it is never evidence that unmanaged devices were left out or that
    /// the setting changed since. The same holds for a population whose own key is missing.
    func testADayWhoseScopeWasUnknownSaysNeitherLeftOutNorTurnedOff() throws {
        let unknown = day(marker: RecordedFleetScope(key: nil))
        for saved in [FleetScope.whole, FleetScope(excludesUnmanaged: true)] {
            let notes = FleetScopeNote.forSummary(unknown, saved: saved)
            XCTAssertEqual(notes.map(\.switchedSinceRun), [nil], "nothing to compare the setting with")
            XCTAssertFalse(ScopeFootnote.text(notes).contains("turned o"), ScopeFootnote.text(notes))
        }
        let whole = FleetScopeNote.forMetric(
            .securityCloudDevices, label: "Security Cloud devices", summary: unknown, saved: .whole)
        XCTAssertEqual(whole, [], "a day that may have counted either way does not say the switch was on")
        let share = FleetScopeNote.forMetric(
            .fileVault, label: "FileVault", summary: unknown, saved: .whole)
        XCTAssertEqual(share.map(\.switchedSinceRun), [nil])

        let mobileDay = DailySummary(
            date: "2026-12-01", totalDevices: 26, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            mobileDeviceCount: 12,
            fleetScope: RecordedFleetScope(macsKey: "unmanaged-out", macsLeftOut: 4))
        XCTAssertEqual(
            FleetScopeNote.forSummary(mobileDay, saved: .whole, reach: .mobile).map(\.switchedSinceRun),
            [nil], "the mobile devices could not be scoped, so nothing about them was left out")
        XCTAssertEqual(
            FleetScopeNote.forSummary(mobileDay, saved: .whole, reach: .macs).map(\.switchedSinceRun),
            [false], "the Macs were scoped, so the change is still said")

        // The other way round: only the mobile devices were scoped.
        let macsDay = day(marker: RecordedFleetScope(mobileKey: "unmanaged-out", mobileLeftOut: 2))
        XCTAssertEqual(
            FleetScopeNote.forSummary(macsDay, saved: .whole, reach: .macs).map(\.switchedSinceRun),
            [nil], "the Macs could not be scoped")

        // A security share the day counted over every device left nothing out of it.
        let wholeShare = day(marker: RecordedFleetScope(
            macsKey: "unmanaged-out", securityWholeFleet: true, macsLeftOut: 3))
        XCTAssertEqual(
            FleetScopeNote.forSummary(wholeShare, saved: .whole, reach: .security)
                .map(\.switchedSinceRun), [nil])
        XCTAssertEqual(
            FleetScopeNote.forSummary(wholeShare, saved: FleetScope(excludesUnmanaged: true),
                                      reach: .security).map(\.switchedSinceRun),
            [true], "turned on since the run, which counted the whole fleet")

        // A figure that counts every device says so while the setting is on, whatever the day.
        let whenOn = FleetScopeNote.forMetric(
            .securityCloudDevices, label: "Security Cloud devices", summary: unknown,
            saved: FleetScope(excludesUnmanaged: true))
        XCTAssertEqual(whenOn.count, 1, "the setting is on now, so the whole-fleet note stands")

        // What a School run writes (no key at all) reads back as unknown, not as left out.
        let written = try JSONDecoder().decode(
            RecordedFleetScope.self, from: JSONEncoder().encode(RecordedFleetScope(key: nil)))
        XCTAssertEqual(
            FleetScopeNote.forSummary(day(marker: written), saved: .whole).map(\.switchedSinceRun),
            [nil])
    }

    func testTheTrendsSavedScopeIsReadAgainAfterARefresh() throws {
        let store = WorkspaceStore(demoMode: true)
        XCTAssertNotEqual(
            store.savedScopeLoadKey(reloads: 0), store.savedScopeLoadKey(reloads: 1))
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/TrendsView.swift"),
            encoding: .utf8)
        XCTAssertTrue(source.contains(".task(id: workspaceStore.savedScopeLoadKey("))
    }

    func testTheMarkerKeepsTheNewFieldsThroughACodingRoundTrip() throws {
        let marker = RecordedFleetScope(
            macsKey: "unmanaged-out", macsLeftOut: 1, mobileUnknown: 3,
            unreadableSources: ["compliance", "computers"])
        let back = try JSONDecoder().decode(
            RecordedFleetScope.self, from: JSONEncoder().encode(marker))
        XCTAssertEqual(back.mobileUnknown, 3)
        XCTAssertEqual(back.unreadableSources, ["computers", "compliance"])
    }

    func testAMarkerFromAnotherMacIsBounded() throws {
        let json = #"""
        {"key":"unmanaged-out","securityWholeFleet":false,"mobileUnknown":-4,
         "unreadableSources":["computers","<script>","computers"]}
        """#
        let marker = try JSONDecoder().decode(RecordedFleetScope.self, from: Data(json.utf8))
        XCTAssertNil(marker.mobileUnknown)
        XCTAssertEqual(marker.unreadableSources, ["computers"])
    }

    func testAMarkerWithoutTheNewFieldsEncodesAsBefore() throws {
        let data = try JSONEncoder().encode(RecordedFleetScope(macsKey: "unmanaged-out"))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("mobileUnknown"))
        XCTAssertFalse(text.contains("unreadableSources"))
    }
}
