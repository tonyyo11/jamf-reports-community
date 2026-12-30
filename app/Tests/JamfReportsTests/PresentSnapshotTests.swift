import XCTest
@testable import JamfReports

/// What `PresentSnapshot.make` freezes for each kind of workspace, and that none of it names a
/// device, user, host, tenant or credential.
@MainActor
final class PresentSnapshotTests: XCTestCase {
    private static let secrets = [
        "SERIAL-ABC123", "macbook-of-alex", "alex@example.invalid", "ops-mac-07.example.invalid",
        "tenant.example.invalid", "token-private-id", "profile-private-name",
    ]

    private func provenance() -> Provenance {
        Provenance(
            runID: "r", generatedAt: Date(timeIntervalSince1970: 0),
            profile: "profile-private-name", jamfCLIVersion: "1.0",
            jamfTenantURL: "https://tenant.example.invalid",
            operatorUserHost: "alex@ops-mac-07.example.invalid")
    }

    private func summary(
        _ day: String, macs: Int = 100, mobile: Int? = nil, protect: Bool = false,
        changes: FleetChangeSummary? = nil, ages: StaleAgeCounts? = nil,
        countedUnder: StaleRule = StaleRule(days: 30), fleetScope: RecordedFleetScope? = nil
    ) -> DailySummary {
        DailySummary(
            date: day, totalDevices: macs, fileVaultPct: 90, compliancePct: 80,
            staleCount: ages?.count(atDays: countedUnder.days) ?? 3,
            osCurrentPct: 70, crowdstrikePct: nil, patchPct: 60, source: "jamf-cli",
            provenance: provenance(), mobileDeviceCount: mobile,
            collectedByHost: "ops-mac-07.example.invalid",
            mobile: mobile.map { MobileSummary(
                managed: $0, unmanaged: 0,
                platforms: ["iOS": MobileSummary(managed: $0, unmanaged: 0)]) },
            protectComputerCount: protect ? 50 : nil, protectOpenAlerts: protect ? 3 : nil,
            protectAlertCounts: protect ? ["low": 1, "high": 2] : nil,
            serverCredentialExpiries: ["ade:token-private-id": CredentialExpiryEntry(
                expires: "2027-01-01", asOf: day)],
            changes: changes,
            staleRule: ages.map { _ in RecordedStaleRule(countedUnder) }, staleAges: ages,
            fleetScope: fleetScope)
    }

    private func settings(
        products: EnvironmentProducts, demo: String? = nil,
        candidates: [TrendSeries.Metric] = TrendSeries.Metric.allCases
            + TrendSeries.Metric.mobileMetrics,
        selected: [TrendSeries.Metric] = [.fileVault, .patch, .mobileManaged]
    ) -> PresentSettings {
        PresentSettings(
            layout: .standard, products: products,
            selectedScoreCards: selected,
            scoreCardOffered: { metric, composition in
                metric.isOffered(under: .default, in: composition)
            },
            labels: MetricLabelInputs(
                benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30),
            story: .standard, staleRule: StaleRule(days: 30), percentFormat: .standard,
            aiSupported: true, alertLevels: [], openingRange: .w4, metricCandidates: candidates,
            demoProfile: demo, now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    private func make(
        _ summaries: [DailySummary], products: EnvironmentProducts,
        candidates: [TrendSeries.Metric] = TrendSeries.Metric.allCases
            + TrendSeries.Metric.mobileMetrics,
        school: SchoolFleetService.Snapshot? = nil,
        selected: [TrendSeries.Metric] = [.fileVault, .patch, .mobileManaged],
        scope: FleetScope? = nil
    ) -> PresentSnapshot {
        let presented = summaries.map { $0.forPresenting() }
        let load = PresentLoad(
            trendSnapshot: TrendStore.TrendSnapshot(
                summaries: presented, latestSnapshotDate: nil, hasEverFetchedLive: true,
                bandSeries: [:], baselineNames: []),
            inventoryRows: [InventorySummaryRow(osVersion: "15.4", count: 80)],
            inventoryDate: Date(timeIntervalSince1970: 1_700_000_000), sofaRows: [], school: school,
            scope: scope)
        // The controller's path: a new store, loaded at the opening range.
        let store = TrendStore()
        store.apply(
            load.trendSnapshot, profile: "any", range: .w4, generation: store.beginLoading())
        // The controller sets the load's scope on the settings before it makes the snapshot.
        var opened = settings(products: products, candidates: candidates, selected: selected)
        if let scope {
            opened.scope = scope
            opened.scopeIsSaved = true
        }
        return PresentSnapshot.make(load: load, store: store, settings: opened)
    }

    private func pro(_ composition: EnvironmentComposition) -> EnvironmentProducts {
        EnvironmentProducts(products: [.jamfPro], composition: composition)
    }

    private let days = ["2026-12-01", "2026-12-02", "2026-12-03"]

    private let changed = FleetChangeSummary(computers: ComputerChanges(
        currentStamp: "20261203T060000", baselineStamp: "20261202T060000", currentCount: 100,
        priorCount: 99, joined: 2, left: 1))

    /// A scope that was not read says nothing about the switch; only a read one is compared with
    /// the day's run.
    func testAScopeThatWasNotReadMakesNoTurnedOffNote() throws {
        let left = RecordedFleetScope(macsKey: "unmanaged-out", macsLeftOut: 4)
        let recorded = days.map { summary($0, fleetScope: left) }
        let notRead = make(recorded, products: pro(.macsOnly))
        XCTAssertEqual(notRead.scopeNotes.map(\.switchedSinceRun), [nil])

        let compared = make(recorded, products: pro(.macsOnly), scope: .whole)
        XCTAssertEqual(compared.scopeNotes.map(\.switchedSinceRun), [false])
    }

    // MARK: Kinds

    func testJamfProWithMacsGetsAllThreeStepsAndNoLinks() throws {
        let snap = make(
            days.map { summary($0, changes: $0 == "2026-12-03" ? changed : nil) },
            products: pro(.macsOnly))
        XCTAssertEqual(snap.kind, .jamfPro)
        XCTAssertEqual(snap.steps, [.stand, .changes, .overTime])
        XCTAssertEqual(snap.devices, DeviceCounts(computers: 100, mobile: nil))
        XCTAssertTrue(snap.standParts.contains(.devices))
        XCTAssertTrue(snap.standParts.contains(.adoption))
        let changes = try XCTUnwrap(snap.changes)
        XCTAssertTrue(changes.linksRemoved)
        let rows = changes.computerRows + changes.patchRows
            + (changes.benchmarkRow.map { [$0] } ?? [])
        for row in rows {
            XCTAssertNil(OverviewChangesCard.navigation(for: row), row.label)
        }
        XCTAssertEqual(snap.asOf, SummaryJSONParser.dateFormatter.date(from: "2026-12-03"))
    }

    /// The Active card on Present names the Macs the count leaves out, as the Overview's does:
    /// the builder reads them from the newest day.
    func testTheActiveCardNamesTheMacsItDoesNotCount() throws {
        let snap = make(
            days.map { summary($0, ages: .tenMacs) }, products: pro(.macsOnly),
            selected: [.activeDevices])
        let card = try XCTUnwrap(snap.scoreCards.first { $0.figure.metric == .activeDevices })
        XCTAssertTrue(
            card.figure.subText?.contains("3 Macs not counted: no usable date or no Jamf binary")
                == true, card.figure.subText ?? "no caption")
    }

    /// The Active and Stale cards word the rule the newest day was counted under, not the one
    /// the settings carry.
    func testTheStaleAndActiveCardsNameTheDaysTheDayWasCountedUnder() throws {
        let snap = make(
            days.map { summary($0, ages: .tenMacs, countedUnder: StaleRule(days: 14)) },
            products: pro(.macsOnly), selected: [.activeDevices, .stale])
        let active = try XCTUnwrap(snap.scoreCards.first { $0.figure.metric == .activeDevices })
        XCTAssertTrue(active.figure.subText?.contains("within 14d") == true,
                      active.figure.subText ?? "no caption")
        let stale = try XCTUnwrap(snap.scoreCards.first { $0.figure.metric == .stale })
        XCTAssertEqual(stale.figure.title, "Stale Computers (>14d)")
        // Ten Macs at 14 days: 0 and 5 days are active, 30, 31, 90, never and the flagged Mac
        // are stale, and three are not counted. The newest day's own counts, not the 30-day ones.
        XCTAssertEqual(active.figure.valueText, "2", "Macs with a date within 14d")
        XCTAssertEqual(stale.figure.valueText, "5")
        XCTAssertEqual(snap.labels.staleDays, 14, "the trend labels name the counted days too")
    }

    func testMobileOnlyDropsChangesAndGetsTheMobileRow() {
        let snap = make(
            days.map { summary($0, macs: 0, mobile: 20) }, products: pro(.mobileOnly),
            selected: [.mobileOSCurrent])
        XCTAssertEqual(snap.steps, [.stand, .overTime])
        XCTAssertEqual(snap.changesStep, .dropped("What changed needs Jamf Pro with Macs."))
        XCTAssertTrue(snap.standParts.contains(.mobileTiles))
        XCTAssertFalse(snap.standParts.contains(.adoption))
        XCTAssertEqual(
            snap.tiles.first { $0.figure.metric == .mobileManaged }?.caption, "iOS 20")
    }

    func testMixedHasMacsAndTheMobileRow() {
        let snap = make(
            days.map { summary($0, macs: 50, mobile: 10, changes: changed) }, products: pro(.mixed))
        XCTAssertTrue(snap.standParts.contains(.mobileTiles))
        XCTAssertEqual(snap.devices, DeviceCounts(computers: 50, mobile: 10))
        // A card the selection already shows is not repeated in the mobile row.
        XCTAssertFalse(snap.tiles.contains { $0.figure.metric == .mobileManaged })
        XCTAssertTrue(snap.scoreCards.contains { $0.figure.metric == .mobileManaged })
    }

    func testPresentTilesNeverDrawATrendLine() throws {
        let snap = make(days.map { summary($0) }, products: pro(.macsOnly))
        let tile = try XCTUnwrap(snap.tiles.first)
        // Nil, not the figure's series: a tile asked to draw would carry the array.
        XCTAssertNil(PresentTileGrid.statTile(tile).sparkValues)
        XCTAssertNotNil(
            StatTile(figure: tile.figure, caption: tile.caption, showsTrendLine: true).sparkValues)
    }

    func testProtectOnlyIsFiveCountTilesWithTheSeveritySplit() {
        let snap = make(
            days.map { summary($0, macs: 0, protect: true) },
            products: EnvironmentProducts(products: [.protect], composition: .unknown),
            candidates: TrendSeries.Metric.protectMetrics)
        XCTAssertEqual(snap.kind, .protectOnly)
        XCTAssertEqual(snap.tiles.map(\.figure.metric), PresentSnapshotBuilder.protectOnlyMetrics)
        XCTAssertEqual(snap.tiles.first { $0.figure.metric == .protectOpenAlerts }?.caption,
                       "High 2 · Low 1")
        XCTAssertEqual(
            snap.tiles.first { $0.figure.metric == .protectSignaturesBehind }?.figure.valueText,
            "--", "an unreported figure shows a dash")
        XCTAssertEqual(snap.notShown.map(\.wording), [.notWhilePresenting, .cannotShow])
        XCTAssertEqual(snap.changesStep, .dropped("What changed needs Jamf Pro with Macs."))
    }

    func testOtherProductsWithNoMetricSaysSo() {
        let snap = make(
            days.map { summary($0, macs: 0) },
            products: EnvironmentProducts(products: [.securityCloud], composition: .unknown),
            candidates: [])
        XCTAssertEqual(snap.kind, .otherProducts)
        XCTAssertTrue(snap.tiles.isEmpty)
        XCTAssertEqual(snap.notShown.first?.wording, .cannotShow)
        XCTAssertEqual(snap.overTimeStep, .dropped("No figure to chart yet."))
    }

    func testOneSummaryDropsStepsTwoAndThreeWithOneReason() {
        let snap = make([summary("2026-12-03")], products: pro(.macsOnly))
        XCTAssertEqual(snap.steps, [.stand])
        XCTAssertEqual(snap.changesStep, .dropped("Needs two collects."))
        XCTAssertEqual(snap.overTimeStep, .dropped("Needs two collects."))
    }

    func testSchoolKeepsCountsOnlyAndNamesWhatItLeavesOut() {
        let snap = make(
            days.map { summary($0) },
            products: EnvironmentProducts(products: [.jamfSchool], composition: .macsOnly),
            candidates: TrendSeries.Metric.schoolMetrics, school: DemoData.schoolSnapshot)
        XCTAssertEqual(snap.kind, .school)
        XCTAssertEqual(snap.school?.total, DemoData.schoolSnapshot.devices.count)
        XCTAssertEqual(snap.notShown.count, 4, "three School sections and step 2")
        XCTAssertEqual(snap.changesStep, .dropped("What changed needs Jamf Pro with Macs."))
    }

    /// Present's School tile counts as the Overview and the Devices list do: at the device
    /// file's date, not at the time Present opened.
    func testTheSchoolStaleTileWhilePresentingIsJudgedAtTheFilesDate() throws {
        let collected = Date(timeIntervalSince1970: 1_700_000_000)
        var school = DemoData.schoolSnapshot
        school.devicesDate = collected
        school.devices = [1.0, 90.0].enumerated().map { index, daysBefore in
            SchoolFleetService.Device(
                id: "\(index)", name: "iPad \(index)", serial: "S\(index)", model: "iPad",
                os: "iPadOS 18.1", isManaged: true, isSupervised: true,
                lastCheckin: collected.addingTimeInterval(-daysBefore * 86_400), inTrash: false)
        }
        let snap = make(
            days.map { summary($0) },
            products: EnvironmentProducts(products: [.jamfSchool], composition: .macsOnly),
            candidates: TrendSeries.Metric.schoolMetrics, school: school)

        XCTAssertEqual(snap.school?.stale, 1, "the device 90 days before the collect")
    }

    /// A School workspace whose device file was never read shows no count, never "Devices 0".
    func testSchoolWithNoDeviceFileShowsNoTilesAndSaysWhy() {
        var noDevices = DemoData.schoolSnapshot
        noDevices.devicesDate = nil
        for school in [SchoolFleetService.Snapshot.empty, noDevices] {
            let snap = make(
                days.map { summary($0) },
                products: EnvironmentProducts(products: [.jamfSchool], composition: .macsOnly),
                candidates: TrendSeries.Metric.schoolMetrics, school: school)
            XCTAssertNil(snap.school)
            XCTAssertEqual(snap.notShown.first?.name, "Devices")
            XCTAssertEqual(snap.notShown.first?.wording, .cannotShow)
            XCTAssertEqual(
                snap.notShown.first?.detail, "No Jamf School device list collected yet.")
        }
    }

    /// A device list that is there and does not read is not one never collected.
    func testSchoolWithAnUnreadDeviceListSaysItCouldNotBeRead() {
        var unread = SchoolFleetService.Snapshot.empty
        unread.unreadable = [SchoolFleetService.devicesKind]
        let snap = make(
            days.map { summary($0) },
            products: EnvironmentProducts(products: [.jamfSchool], composition: .macsOnly),
            candidates: TrendSeries.Metric.schoolMetrics, school: unread)
        XCTAssertEqual(snap.notShown.first?.detail, "The School device snapshot could not be read")
    }

    func testTheAdoptionChartIsDrawnOnceIntoTheSnapshot() throws {
        let snap = make(days.map { summary($0) }, products: pro(.macsOnly))
        XCTAssertNotNil(snap.adoption)
        let png = try XCTUnwrap(snap.adoptionImage)
        XCTAssertEqual(png.prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
    }

    /// Map keys another Mac could write: only the app's own words are drawn.
    func testCaptionsDrawOnlyTheAppsOwnKeys() {
        XCTAssertEqual(
            PresentSnapshotBuilder.alertCaption(
                ["Low": 1, "high": 2, "alex@example.invalid": 9]),
            "High 2 · Low 1")
        XCTAssertNil(PresentSnapshotBuilder.alertCaption(["SERIAL-ABC123": 4]))
        let platforms = MobileSummary(
            managed: 7, unmanaged: 0,
            platforms: ["iOS": MobileSummary(managed: 3, unmanaged: 0),
                        "macbook-of-alex": MobileSummary(managed: 4, unmanaged: 0)])
        XCTAssertEqual(PresentSnapshotBuilder.platformCaption(platforms), "iOS 3")
        var school = DemoData.schoolSnapshot
        school.devices.append(SchoolFleetService.Device(
            id: "x", name: "n", serial: "s", model: "m", os: "ops-mac-07 1.0", isManaged: true,
            isSupervised: true, lastCheckin: nil, inTrash: false))
        let values = SchoolTileValues.make(snapshot: school, staleDays: 30, now: Date())
        XCTAssertEqual(values.platformCounts.map(\.count).reduce(0, +), school.devices.count)
        XCTAssertNotNil(values.platformCounts.first { $0.platform == "Unknown" })
        XCTAssertFalse(values.platformCounts.contains { $0.platform.contains("ops-mac") })
    }

    func testSummariesOlderThanTheOpeningRangeStillDateTheSnapshot() {
        let snap = make(
            [summary("2026-01-05", macs: 40), summary("2026-03-02", macs: 42)],
            products: pro(.macsOnly))
        XCTAssertEqual(snap.asOf, SummaryJSONParser.dateFormatter.date(from: "2026-03-02"))
        XCTAssertNotEqual(snap.asOf, DemoData.referenceDate)
        XCTAssertEqual(snap.devices, DeviceCounts(computers: 42, mobile: nil))
        XCTAssertEqual(snap.summaryCount, 2)
    }

    /// Spec §8: no row of any snapshot opens anything, demo included.
    func testNoChangeRowOfAnySnapshotNavigates() {
        let snaps = [
            make(days.map { summary($0, changes: changed) }, products: pro(.macsOnly)),
            make(days.map { summary($0, macs: 50, mobile: 10, changes: changed) },
                 products: pro(.mixed)),
            PresentSnapshot.make(
                load: nil, store: TrendStore(),
                settings: settings(
                    products: DemoData.environmentProducts(for: "meridian-prod"),
                    demo: "meridian-prod")),
        ]
        for snap in snaps {
            let changes = snap.changes
            XCTAssertNotNil(changes)
            let rows = (changes?.computerRows ?? []) + (changes?.patchRows ?? [])
                + (changes?.agents ?? []) + [changes?.benchmarkRow].compactMap { $0 }
            for row in rows { XCTAssertNil(OverviewChangesCard.navigation(for: row), row.label) }
        }
    }

    // MARK: Demo

    func testDemoProAndSchoolBuildFromDemoData() {
        let proSnap = PresentSnapshot.make(
            load: nil, store: TrendStore(),
            settings: settings(
                products: DemoData.environmentProducts(for: "meridian-prod"),
                demo: "meridian-prod"))
        XCTAssertTrue(proSnap.isDemo)
        XCTAssertEqual(proSnap.asOf, DemoData.referenceDate)
        XCTAssertEqual(proSnap.devices?.computers, DemoData.totalDevices)
        XCTAssertEqual(proSnap.adoption?.bars.compactMap(\.major), [15, 14, 13, 12])
        XCTAssertTrue(proSnap.changes?.linksRemoved == true)
        XCTAssertEqual(proSnap.steps, [.stand, .changes, .overTime])
        let school = PresentSnapshot.make(
            load: nil, store: TrendStore(),
            settings: settings(
                products: DemoData.environmentProducts(for: DemoData.schoolWorkspace),
                demo: DemoData.schoolWorkspace,
                candidates: TrendSeries.Metric.schoolMetrics))
        XCTAssertEqual(school.kind, .school)
        XCTAssertNotNil(school.school)
    }

    // MARK: Left-out parts and privacy

    func testEveryLeftOutPartHasAWordingAndADetail() {
        let snaps = [
            make(days.map { summary($0, changes: changed) }, products: pro(.macsOnly)),
            make(days.map { summary($0, macs: 0, mobile: 5) }, products: pro(.mobileOnly)),
        ]
        for snap in snaps {
            XCTAssertFalse(snap.notShown.isEmpty)
            for left in snap.notShown {
                XCTAssertFalse(left.name.isEmpty)
                XCTAssertFalse(left.wording.text.isEmpty)
                XCTAssertFalse(left.detail.isEmpty, left.name)
            }
        }
    }

    func testTheSavedLayoutDecidesWhatIsNamedAsOff() {
        var layout = OverviewLayout.standard
        layout.setVisible(.mobileDevices, false)
        var settings = settings(products: pro(.mixed))
        settings.layout = layout
        let store = TrendStore(summaries: days.map { summary($0, mobile: 5).forPresenting() })
        let snap = PresentSnapshot.make(load: nil, store: store, settings: settings)
        XCTAssertEqual(
            snap.notShown.first { $0.name == OverviewSection.mobileDevices.title }?.wording,
            .layoutOff)
    }

    /// Every String the snapshot holds, walked by reflection (the private store aside, which
    /// holds the summaries checked next).
    private func strings(in value: Any, into out: inout [String]) {
        if let text = value as? String { out.append(text); return }
        for child in Mirror(reflecting: value).children { strings(in: child.value, into: &out) }
        if let dictionary = value as? [AnyHashable: Any] {
            for (key, entry) in dictionary {
                strings(in: key.base, into: &out)
                strings(in: entry, into: &out)
            }
        }
    }

    func testNoSerialDeviceNameUserHostTenantOrTokenReachesTheSnapshot() throws {
        let source = days.map {
            summary($0, mobile: 5, protect: true, changes: $0 == "2026-12-03" ? changed : nil)
        }
        let snap = make(
            source, products: pro(.mixed),
            school: DemoData.schoolSnapshot)
        var held: [String] = []
        for part in [
            snap.devices as Any, snap.scoreCards, snap.tiles, snap.standParts, snap.changes as Any,
            snap.adoption as Any, snap.school as Any, snap.trendMetrics, snap.labels,
            snap.notShown, snap.changesStep, snap.overTimeStep, snap.kind,
        ] { strings(in: part, into: &held) }
        let encoded = try JSONEncoder().encode(snap.store.filteredSummaries)
        held.append(String(decoding: encoded, as: UTF8.self))
        let joined = held.joined(separator: "\n")
        for secret in Self.secrets { XCTAssertFalse(joined.contains(secret), secret) }
        XCTAssertFalse(joined.contains("SERIAL"), "no serial")
        // School counts only: nothing that names a device.
        for device in DemoData.schoolSnapshot.devices.prefix(20) {
            XCTAssertFalse(joined.contains(device.serial), device.serial)
        }
    }

    func testACollectLandingLaterDoesNotChangeTheSnapshot() {
        let shared = TrendStore(summaries: days.map { summary($0) })
        let snap = make(days.map { summary($0) }, products: pro(.macsOnly))
        let before = (snap.asOf, snap.devices, snap.scoreCards.map(\.figure.valueText))
        shared.apply(
            TrendStore.TrendSnapshot(
                summaries: days.map { summary($0) } + [summary("2026-12-04", macs: 999)],
                latestSnapshotDate: nil, hasEverFetchedLive: true, bandSeries: [:],
                baselineNames: []),
            profile: "any", range: .all, generation: shared.beginLoading())
        XCTAssertEqual(shared.filteredSummaries.last?.totalDevices, 999)
        XCTAssertEqual(snap.asOf, before.0)
        XCTAssertEqual(snap.devices, before.1)
        XCTAssertEqual(snap.scoreCards.map(\.figure.valueText), before.2)
        XCTAssertEqual(snap.store.filteredSummaries.last?.totalDevices, 100)
    }

    // MARK: Mobile part of what changed

    func testWhatChangedShowsMacsOnlyOnAMixedFleet() throws {
        let snap = make(
            days.map { summary($0, mobile: 20, changes: $0 == "2026-12-03" ? changed : nil) },
            products: pro(.mixed))
        let changes = try XCTUnwrap(snap.changes)
        XCTAssertNil(changes.mobile)
        XCTAssertFalse(changes.computerRows.isEmpty)
    }

    func testWhatChangedIsDroppedWhenOnlyMobileFiguresCompare() {
        let snap = make(days.map { summary($0, mobile: 20) }, products: pro(.mixed))
        XCTAssertNil(snap.changes)
        XCTAssertEqual(snap.changesStep, .dropped(
            "No comparison yet: needs computers collected on two different days."))
    }
}
