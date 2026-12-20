import XCTest
@testable import JamfReports

/// A linked count and the list it opens: the list's count equals the figure shown, or the list
/// says why it differs. Each case asserts the exact count listed and the exact sentence.
@MainActor
final class CountLinkParityTests: XCTestCase {
    private let rule = StaleRule(days: 30)
    private let now = DemoData.referenceDate

    private var rules: DeviceRules {
        DeviceRules(staleRule: rule, contactGapDays: 7, securityPolicy: .default,
                    certWarningDays: 30, diskLevels: .defaults, securityAgent: nil)
    }

    private func demoStore() async -> FleetDeviceStore {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules, demoMode: true, products: .demo)
        return store
    }

    private func listed(_ query: DeviceQuery, in store: FleetDeviceStore) async -> Int {
        query.apply(to: store.devices, resolved: await store.resolve(query)).total
    }

    /// The sentence the list shows under its filter line for `query`.
    private func sentence(_ query: DeviceQuery, listed: Int, noBinary: Int = 0) -> String? {
        query.shown.flatMap { DeviceListText.difference($0, listed: listed, noBinary: noBinary) }
    }

    // MARK: - Stale Macs: the one figure counted from different data

    /// Two Macs out of contact; one has no Jamf binary. The summary counts both, the list one.
    private func staleFixture() throws -> [FleetDevice] {
        let source = FleetDeviceStore.Source(
            workspace: "t", demoMode: true, school: false, protect: false)
        var facts = FleetDeviceStore.Facts(source: source, stamps: [:])
        facts.macRecords = try staleRecords()
        facts.judgedAt[.jamfProComputer] = now
        return FleetDeviceStore.derive(facts, rules: rules)
    }

    private func staleRecords() throws -> [DeviceInventoryRecord] {
        let base = try XCTUnwrap(DemoData.deviceSnapshot.devices.first)
        let old = now.addingTimeInterval(-90 * 86_400)
        func mac(_ id: String, _ change: (inout DeviceInventoryRecord) -> Void) -> DeviceInventoryRecord {
            var record = base
            (record.id, record.jamfID, record.udid, record.serial) = (id, id, "UDID-\(id)", "SER\(id)")
            (record.carriesDates, record.checkInDate, record.inventoryDate) = (true, old, old)
            (record.contactDate, record.daysSinceContact) = (old, 90)
            change(&record)
            return record
        }
        return [
            mac("9101") { _ in },
            mac("9102") { r in
                (r.checkInDate, r.daysSinceContact, r.lastContact) = (nil, nil, "")
                (r.managedState, r.neverInventoried) = ("Unmanaged", true)
            },
        ]
    }

    func testStaleMacsDifferWhenAMacHasNoJamfBinary() throws {
        let products = EnvironmentProducts(products: [.jamfPro], composition: .macsOnly)
        let query = try XCTUnwrap(IssueFigure.staleMacs.query(shown: 2, in: products))
        let count = query.apply(to: try staleFixture(), resolved: .none).total
        XCTAssertEqual(count, 1)
        XCTAssertEqual(
            sentence(query, listed: count, noBinary: 1),
            "The Overview counts 2 from compliance data, including Macs with no Jamf binary. "
                + "This list shows 1 stale Mac from the device inventory. "
                + "1 more is out of contact with no Jamf binary and is listed under that reason.")
    }

    func testStaleMacsAgreeWhenEveryStaleMacHasABinary() throws {
        let products = EnvironmentProducts(products: [.jamfPro], composition: .macsOnly)
        let query = try XCTUnwrap(IssueFigure.staleMacs.query(shown: 1, in: products))
        let count = query.apply(to: try staleFixture(), resolved: .none).total
        XCTAssertEqual(count, 1)
        XCTAssertNil(sentence(query, listed: count))
    }

    // MARK: - Fleet's links

    private func lastSeenSummary() -> DailySummary {
        DailySummary(
            date: "2026-11-12", totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            lastSeenBuckets: LastSeenBuckets(
                computers: .init(underOneDay: 2, underSevenDays: 3, sevenDaysOrMore: 4, never: 1),
                mobile: .init(underOneDay: 5)))
    }

    /// Each last-seen row opens its band on its half's platforms, carrying the summary's count.
    func testFleetsLastSeenRowsOpenTheirBands() throws {
        let tiles = FleetDeviceMapTile.tiles(lastSeenSummary())
        XCTAssertEqual(tiles.count, 2)
        let bands: [DevicePredicate] = [
            .ageBand(overDays: Int.min, upToDays: 0), .ageBand(overDays: 0, upToDays: 6),
            .ageBand(overDays: 6, upToDays: nil, excludesNever: true), .neverSeen,
        ]
        XCTAssertEqual(tiles[0].rows.map(\.query), zip(bands, [2, 3, 4, 1]).map {
            DeviceQuery(platforms: [.macOS], predicates: [$0],
                        shown: ShownFigure(count: $1, figure: .fleet))
        })
        XCTAssertEqual(tiles[1].rows.map(\.query), [DeviceQuery(
            platforms: DevicePlatform.mobile, predicates: [bands[0]],
            shown: ShownFigure(count: 5, figure: .fleet))])
    }

    /// A Mac band's list leaves out Macs with no Jamf binary; the sentence says how many, and
    /// each such Mac sits in exactly one band.
    func testTheFleetSentenceCountsMacsWithNoBinary() throws {
        let records = try staleRecords()
        let bands: [DevicePredicate] = [
            .ageBand(overDays: Int.min, upToDays: 0), .ageBand(overDays: 0, upToDays: 6),
            .ageBand(overDays: 6, upToDays: nil, excludesNever: true), .neverSeen,
        ]
        let perBand = bands.map {
            FleetDeviceStore.noBinaryMacs(in: $0, records: records, rule: rule, now: now)
        }
        XCTAssertEqual(perBand, [0, 0, 0, 1], "no check-in date: the never band")
        let query = DeviceQuery(platforms: [.macOS], predicates: [bands[2]],
                                shown: ShownFigure(count: 2, figure: .fleet))
        XCTAssertEqual(DeviceListView.fleetBand(query), bands[2])
        var mobile = query
        mobile.platforms = DevicePlatform.mobile
        XCTAssertNil(DeviceListView.fleetBand(mobile), "only a Mac band has no-binary Macs")
        var overview = query
        overview.shown?.figure = .other
        XCTAssertNil(DeviceListView.fleetBand(overview))
        XCTAssertEqual(
            sentence(query, listed: 1, noBinary: 1),
            "Fleet shows 2, counted when data was collected. "
                + "This list shows 1 from the device inventory. "
                + "1 more has no Jamf binary and is listed under that reason.")
        XCTAssertEqual(
            sentence(query, listed: 1),
            "Fleet shows 2, counted when data was collected. "
                + "This list shows 1 from the device inventory.")
    }

    /// The store's band count is the static count over its own records, and it holds when asked
    /// again, as the list asks on every recount.
    func testTheStoreCountsNoBinaryMacsPerBand() async {
        let store = await demoStore()
        for band in [DevicePredicate.ageBand(overDays: 6, upToDays: nil, excludesNever: true),
                     .neverSeen, .ageBand(overDays: Int.min, upToDays: 0)] {
            let expected = FleetDeviceStore.noBinaryMacs(
                in: band, records: store.macRecords, rule: rule, now: now)
            XCTAssertEqual(store.noBinaryMacs(in: band), expected, "\(band)")
            XCTAssertEqual(store.noBinaryMacs(in: band), expected, "cached \(band)")
        }
        // shortcut: the demo has no Mac without a Jamf binary and the store loads no test facts,
        // so per-band keying is pinned on the static count; add a facts seam to test it here.
        store.clear()
        XCTAssertEqual(store.noBinaryMacs(in: .neverSeen), 0, "a cleared store counts nothing")
    }

    /// A platform card's Devices tile, View all and version rows carry the section's figure.
    func testPlatformCardLinksCarryTheSectionsFigure() throws {
        let platform = PlatformOverview.Platform(
            name: "macOS", devices: 12, versions: [], adoption: [], versionsSeen: 1,
            versionsPooled: 0, modelFamilies: nil, onCurrentRelease: nil, securityGaps: nil)
        let all = PlatformOverviewSection.allQuery(platform, figure: .fleet)
        XCTAssertEqual(all.platforms, [.macOS])
        XCTAssertEqual(all.shown, ShownFigure(count: 12, figure: .fleet))
        let version = try XCTUnwrap(PlatformOverviewSection.versionQuery(
            platform, .init(key: "macOS 26", count: 7, percent: 58), figure: .fleet))
        XCTAssertEqual(version.shown, ShownFigure(count: 7, figure: .fleet))
        XCTAssertEqual(version.predicates, [.field(.osMajor, "macOS 26")])
        XCTAssertEqual(PlatformOverviewSection.allQuery(platform, figure: .other).shown?.figure,
                       .other, "the School Overview keeps its own figure")
        XCTAssertNil(PlatformOverviewSection.versionQuery(
            platform, .init(key: PlatformOverview.otherKey, count: 2, percent: 1), figure: .fleet))
    }

    /// Per band, the summary's Mac count is the list's total plus the Macs with no Jamf binary
    /// the sentence names: one Mac in each band, and two with no binary (one dated 10 days by
    /// inventory, one with no date at all).
    func testEachMacBandsCountIsTheListPlusNoBinaryMacs() throws {
        let base = try XCTUnwrap(DemoData.deviceSnapshot.devices.first)
        let rule = StaleRule(days: 30, basis: [.checkIn, .inventory])
        func mac(_ id: String, days: Int?, binary: Bool = true) -> DeviceInventoryRecord {
            var record = base
            (record.id, record.jamfID, record.udid, record.serial) = (id, id, "UDID-\(id)", "S\(id)")
            let date = days.map { now.addingTimeInterval(-Double($0) * 86_400) }
            record.carriesDates = true
            (record.inventoryDate, record.contactDate) = (date, binary ? date : nil)
            (record.checkInDate, record.daysSinceContact) = binary ? (date, days) : (nil, nil)
            record.lastContact = binary && date != nil ? "x" : ""
            record.managedState = binary ? "Managed" : "Unmanaged"
            record.neverInventoried = !binary && date == nil
            return record
        }
        let records = [mac("1", days: 0), mac("2", days: 3), mac("3", days: 10),
                       mac("4", days: nil), mac("5", days: 10, binary: false),
                       mac("6", days: nil, binary: false)]
        XCTAssertEqual(records.filter(\.isBinaryMissing).map(\.id), ["5", "6"])
        let summary = try XCTUnwrap(SummaryDeviceMaps.computers(records, rule: rule, now: now)
            .lastSeen)
        let source = FleetDeviceStore.Source(
            workspace: "t", demoMode: true, school: false, protect: false)
        var facts = FleetDeviceStore.Facts(source: source, stamps: [:])
        facts.macRecords = records
        facts.judgedAt[.jamfProComputer] = now
        let devices = FleetDeviceStore.derive(facts, rules: DeviceRules(
            staleRule: rule, contactGapDays: 7, securityPolicy: .default, certWarningDays: 30,
            diskLevels: .defaults,
            securityAgent: nil))
        let rows = try XCTUnwrap(FleetDeviceMapTile.tiles(lastSeenSummaryWith(summary)).first)
            .rows
        XCTAssertEqual(rows.count, 4, "every band has a Mac")
        for row in rows {
            let band = try XCTUnwrap(DeviceListView.fleetBand(row.query))
            let listed = row.query.apply(to: devices, resolved: .none).total
            let noBinary = FleetDeviceStore.noBinaryMacs(
                in: band, records: records, rule: rule, now: now)
            XCTAssertEqual(row.count, listed + noBinary, row.label)
        }
    }

    private func lastSeenSummaryWith(_ computers: LastSeenBuckets.Counts) -> DailySummary {
        DailySummary(
            date: "2026-11-12", totalDevices: 6, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            lastSeenBuckets: LastSeenBuckets(computers: computers, mobile: nil))
    }

    /// Jailbroken opens the mobile devices with the reading on, only where it was collected.
    func testJailbrokenOpensOnlyWhereCollected() {
        XCTAssertNil(PlatformOverviewSection.jailbreakQuery(count: 2, figure: .fleet,
                                                            collected: false))
        XCTAssertEqual(
            PlatformOverviewSection.jailbreakQuery(count: 2, figure: .fleet, collected: true),
            DeviceQuery(platforms: DevicePlatform.mobile, predicates: [.reading(.jailbreak, .on)],
                        shown: ShownFigure(count: 2, figure: .fleet)))
    }

    // MARK: - The Overview's links on the demo fleet

    func testTheDevicesTileAndPlatformCardsOpenTheirPlatforms() async {
        let store = await demoStore()
        let all = await listed(DeviceQuery(), in: store)
        let macs = await listed(DeviceQuery(platforms: [.macOS]), in: store)
        let mobile = await listed(DeviceQuery(platforms: DevicePlatform.mobile), in: store)
        XCTAssertEqual(all, store.devices.count)
        XCTAssertEqual(macs + mobile, all, "every device is a Mac or a mobile device")
        XCTAssertEqual(macs, store.macRecords.count)
    }

    func testMobileFindingsCarryTheirCountAndListThoseDevices() async throws {
        let store = await demoStore()
        let summary = try XCTUnwrap(DemoData.mobileSummary)
        let jailbroken = try XCTUnwrap(summary.jailbroken)
        let query = MobileFinding.jailbreak.query(shown: jailbroken)
        XCTAssertEqual(query.platforms, DevicePlatform.mobile)
        XCTAssertEqual(query.predicates, [.reason(.jailbroken)])
        let count = await listed(query, in: store)
        XCTAssertEqual(count, jailbroken)
        XCTAssertNil(sentence(query, listed: count))
        XCTAssertEqual(MobileFinding.stale.query(shown: 3, isSchool: true).platforms, [],
                       "a School workspace holds only School devices")
    }

    func testIssueRowsAgreeWithTheirListOrSayWhy() async throws {
        let store = await demoStore()
        let summary = try XCTUnwrap(DemoData.mobileSummary)
        let jailbroken = try XCTUnwrap(summary.jailbroken)
        let query = try XCTUnwrap(IssueFigure.jailbroken.query(shown: jailbroken, in: .demo))
        let count = await listed(query, in: store)
        XCTAssertEqual(count, jailbroken)
        XCTAssertNil(sentence(query, listed: count))
        let off = DeviceQuery(shown: ShownFigure(count: count + 2, figure: .other))
        XCTAssertEqual(
            sentence(off, listed: count),
            "That count was \(count + 2) when data was collected. "
                + "This list shows \(count) from the device inventory.")
    }

    func testMobileCardLinesOpenTheDevicesBehindThem() throws {
        let summary = try XCTUnwrap(DemoData.mobileSummary)
        let tiles = summary.overviewTiles(format: .standard, formFactors: nil)
        let mobile = DevicePlatform.mobile
        XCTAssertEqual(tiles.map(\.query), [
            DeviceQuery(platforms: mobile),
            DeviceQuery(platforms: mobile, predicates: [.reason(.osBehind)]),
            DeviceQuery(platforms: mobile, predicates: [.reason(.passcode)]),
        ] + (tiles.count > 3 ? [nil] : []), "Needs attention opens the Health Audit")
    }

    func testPlatformLineLinkCarriesItsPlatform() {
        for figure in TrendSeries.MobileFigure.allCases {
            let all = OverviewView.relatedDestinations(for: figure.metric, shown: 3)
            let ipad = OverviewView.relatedDestinations(
                for: .mobilePlatform("iPadOS", figure), shown: 3)
            let other = OverviewView.relatedDestinations(
                for: .mobilePlatform("Other", figure), shown: 3)
            XCTAssertFalse(ipad.isEmpty)
            XCTAssertEqual(ipad.map(\.tab), all.map(\.tab))
            XCTAssertEqual(ipad.compactMap(\.query).map(\.platforms), [[.iPadOS]], "\(figure)")
            XCTAssertEqual(ipad.compactMap(\.query).map(\.predicates),
                           all.compactMap(\.query).map(\.predicates))
            XCTAssertEqual(ipad.compactMap(\.query).map(\.shown),
                           all.compactMap(\.query).map(\.shown))
            XCTAssertEqual(other, all, "Other keeps every mobile platform: \(figure)")
        }
    }

    func testAJamfProtectOnlyWorkspaceOffersNoDeviceList() {
        let protect = EnvironmentProducts(products: [.protect], composition: .unknown)
        XCTAssertFalse(WorkspaceStore.opensDeviceList(protect))
        // A drill-down keeps its other screens and drops every Devices link.
        let offered = OverviewView.relatedDestinations(
            .protectDisconnected, latest: 3, opensDeviceList: false, staleDays: 30,
            olderActive: false)
        XCTAssertEqual(offered.map(\.tab), [.protectDashboard])
        XCTAssertTrue(OverviewView.relatedDestinations(
            .protectDisconnected, latest: 3, opensDeviceList: true, staleDays: 30,
            olderActive: false)
            .contains { $0.tab == .devices })
        XCTAssertTrue(OverviewView.relatedDestinations(
            .fileVault, latest: 90, opensDeviceList: false, staleDays: 30,
            olderActive: false).isEmpty)
        XCTAssertTrue(WorkspaceStore.opensDeviceList(
            EnvironmentProducts(products: [.jamfPro, .protect], composition: .macsOnly)))
        XCTAssertTrue(WorkspaceStore.opensDeviceList(
            EnvironmentProducts(products: [.jamfSchool], composition: .unknown)))
    }

    func testSecurityCloudCardsOpenTheSecurityCloudPart() {
        for metric in TrendSeries.Metric.securityCloudMetrics {
            XCTAssertEqual(
                OverviewView.relatedDestinations(for: metric).map(\.tab), [.securityCloud],
                "\(metric)")
        }
    }

    func testVersionRowsOpenTheirMajor() async throws {
        let store = await demoStore()
        let overview = DemoData.platformOverview(for: "demo")
        let mac = try XCTUnwrap(overview.platforms.first(where: \.isMac))
        var linked = 0
        for version in mac.versions {
            guard let query = mac.query(for: version) else {
                XCTAssertTrue(version.key == PlatformOverview.otherKey || version.orOlder != nil)
                continue
            }
            XCTAssertEqual(query.platforms, [.macOS])
            XCTAssertEqual(query.predicates, [.field(.osMajor, version.key)])
            XCTAssertEqual(query.shown, ShownFigure(count: version.count, figure: .other))
            linked += 1
        }
        XCTAssertGreaterThan(linked, 0)
        // The demo store lists the whole fleet, so the list agrees with the summary's count.
        let fifteen = try XCTUnwrap(mac.versions.first { $0.key == "macOS 15" })
        let query = try XCTUnwrap(mac.query(for: fifteen))
        let count = await listed(query, in: store)
        XCTAssertEqual(count, fifteen.count)
        XCTAssertNil(sentence(query, listed: count))
        let onFifteen = store.devices.filter { $0.platform == .macOS && $0.osVersion?.hasPrefix("15") == true }
        XCTAssertEqual(onFifteen.count, fifteen.count, "the major matches every 15.x, not one version")
    }

    func testSchoolVersionRowsMatchSchoolDevices() async throws {
        let store = FleetDeviceStore()
        await store.load(workspace: "school-demo", rules: rules, demoMode: true,
                         products: EnvironmentProducts(products: [.jamfSchool], composition: .unknown))
        let map = try XCTUnwrap(DemoData.schoolSummary?.osMajorCounts)
        XCTAssertEqual(map.count, 5)
        for (key, count) in map {
            // A School card's row: its platform, its major, its count.
            let platform = PlatformOverview.Platform(
                name: String(key.split(separator: " ")[0]), devices: count,
                versions: [], adoption: [], versionsSeen: 1, versionsPooled: 0,
                modelFamilies: nil, onCurrentRelease: nil, securityGaps: nil)
            let query = try XCTUnwrap(platform.query(for: .init(key: key, count: count, percent: 100)))
            let listed = await listed(query, in: store)
            XCTAssertEqual(listed, count, key)
            XCTAssertNil(sentence(query, listed: listed), key)
        }
    }

    // MARK: - Other screens (3b)

    private func schoolStore() async -> FleetDeviceStore {
        let store = FleetDeviceStore()
        await store.load(workspace: "school-demo", rules: rules, demoMode: true,
                         products: EnvironmentProducts(products: [.jamfSchool], composition: .unknown))
        return store
    }

    func testSchoolTilesListTheirCount() async throws {
        let store = await schoolStore()
        let values = SchoolTileValues.make(
            snapshot: DemoData.schoolSnapshot, staleDays: rule.days, now: now)
        let managed = try XCTUnwrap(values.managed?.met)
        let supervised = try XCTUnwrap(values.supervised?.met)
        let stale = try XCTUnwrap(values.stale, "the demo devices carry check-in dates")
        let expected: [(SchoolDeviceFilter, [DevicePredicate], Int)] = [
            (.all, [], values.total), (.managed, [.reading(.managed, .on)], managed),
            (.supervised, [.reading(.supervised, .on)], supervised),
            (.stale, [.reason(.stale)], stale),
        ]
        for (filter, predicates, count) in expected {
            let query = values.query(filter)
            XCTAssertEqual(query.platforms, [], "a School workspace holds only School devices")
            XCTAssertEqual(query.predicates, predicates, "\(filter)")
            XCTAssertEqual(query.shown, ShownFigure(count: count, figure: .other), "\(filter)")
            let listed = await listed(query, in: store)
            XCTAssertEqual(listed, count, "\(filter)")
            XCTAssertNil(sentence(query, listed: listed), "\(filter)")
        }
    }

    func testSecurityPostureLinksNameTheirMacs() {
        XCTAssertEqual(SecurityControl.allCases.map(\.fact),
                       [.fileVault, .sip, .firewall, .gatekeeper])
        XCTAssertEqual(SecurityPostureView.securityGapQuery, DeviceQuery(
            platforms: [.macOS],
            predicates: [.anyOf([.fileVault, .sip, .firewall, .gatekeeper, .bootstrapToken]
                .map { .reading($0, .off) })],
            listsWholeFleet: true),
            "the same Macs an old Security link listed, from whole-fleet P0 and P1 counts")
        let row = ExploitedExposure.Version(version: "15.6", macs: 4, cves: [], fixedIn: nil)
        XCTAssertEqual(SecurityPostureView.exposureQuery(row), DeviceQuery(
            platforms: [.macOS], predicates: [.field(.osRelease, "15.6")],
            shown: ShownFigure(count: 4, figure: .other), listsWholeFleet: true),
            "the exposure rows are the `os_version` rows, a whole-fleet figure")
    }

    /// A Mac spelled "26.7.0" is on the merged "26.7" row, so the row's link lists it too.
    func testAnExposureRowListsMacsSpelledWithATrailingZero() throws {
        var devices = derived(try contactRecords())
        devices[0].osVersion = "26.7.0"
        devices[1].osVersion = "26.7"
        let row = ExploitedExposure.Version(version: "26.7", macs: 2, cves: [], fixedIn: nil)
        let listed = SecurityPostureView.exposureQuery(row).apply(to: devices, resolved: .none)
        XCTAssertEqual(listed.rows.count, 2, "26.7.0 and 26.7")
    }

    func testPatchFailuresAndProtectAgentsCarryTheirCount() {
        XCTAssertEqual(PatchView.failuresQuery(3), DeviceQuery(
            platforms: [.macOS], predicates: [.reading(.patchFailures, .some)],
            shown: ShownFigure(count: 3, figure: .other), listsWholeFleet: true))
        let finding = ProtectAgentHealth.Finding(
            share: MobileSummary.Share(met: 2, of: 9), baseline: nil, notEvaluated: nil)
        XCTAssertEqual(
            ProtectAgentsCard.query(finding, .agentDisconnected, opensDeviceList: true),
            DeviceQuery(platforms: [.macOS], predicates: [.reason(.agentDisconnected)],
                        shown: ShownFigure(count: 2, figure: .other), listsWholeFleet: true))
        XCTAssertNil(ProtectAgentsCard.query(finding, .agentDisconnected, opensDeviceList: false),
                     "a Jamf Protect-only workspace has no device list")
        let none = ProtectAgentHealth.Finding(
            share: MobileSummary.Share(met: 0, of: 9), baseline: nil, notEvaluated: nil)
        XCTAssertNil(ProtectAgentsCard.query(none, .agentDisconnected, opensDeviceList: true))
    }

    func testAContactGapFindingOpensEveryContactGap() {
        let finding = AuditFinding(name: "Checked in, no inventory", affected: 3,
                                   category: "Contact gap", recommendation: "", severity: "WARNING")
        XCTAssertEqual(auditActionQuery(for: finding, isSchool: false),
                       DeviceQuery(platforms: [.macOS], predicates: [.reason(.contactGap)],
                                   listsWholeFleet: true),
                       "counted over every Mac, so the list keeps unmanaged ones in")
        let other = AuditFinding(name: "Patch compliance gap", affected: 3, category: "Patch",
                                 recommendation: "", severity: "WARNING")
        XCTAssertNil(auditActionQuery(for: other, isSchool: false))
    }

    func testNoPrestageRowListsItsMacs() async throws {
        let net = DemoData.safetyNet
        let query = try XCTUnwrap(net.noPrestageQuery)
        XCTAssertEqual(query.predicates, [.noPrestage(net.stamps)])
        let listed = await listed(query, in: await demoStore())
        XCTAssertEqual(listed, net.noPrestageDevices.count)
        XCTAssertNil(sentence(query, listed: listed))
        XCTAssertNil(EnrollmentSafetyNet(section: .judged).noPrestageQuery, "no Macs, no link")
    }

    func testTheSecurityGapLinkListsTheMacsWithAGap() async {
        let listed = await listed(SecurityPostureView.securityGapQuery, in: await demoStore())
        var withAGap = 0
        for row in DemoData.controlGapsByOSMajor { withAGap += row.macsByGapCount.dropFirst().reduce(0, +) }
        XCTAssertEqual(listed, withAGap, "the Compliance Posture screen's count of Macs with a gap")
        XCTAssertEqual(listed, DemoData.fleetInventory.securityGapCount)
    }

    /// Each Posture control's gap is the Macs the Devices list shows with that control off, the
    /// Compliance Posture card's figure and the benchmark rule's failing count.
    func testEachControlsGapCountIsTheListedMacs() async throws {
        let store = await demoStore()
        let controls = DemoData.securityControls
        let card = Dictionary(uniqueKeysWithValues: DemoData.compliancePostureSnapshot.controlGaps
            .map { ($0.control, $0.failingDevices) })
        for control in SecurityControl.allCases {
            let query = DeviceQuery(platforms: [.macOS], predicates: [.reading(control.fact, .off)])
            let gap = controls.total - controls.onCount(control)
            let count = await listed(query, in: store)
            XCTAssertEqual(count, gap, "\(control)")
            let names: [SecurityControl: String] = [
                .fileVault: "FileVault", .sip: "SIP", .firewall: "Firewall", .gatekeeper: "Gatekeeper"]
            XCTAssertEqual(card[names[control] ?? ""], gap, "\(control) on the Compliance card")
        }
        let failing = DemoData.benchmarkFailures
        for rule in DemoData.benchmarkRules where rule.id.hasSuffix("_enable")
            || rule.id.hasSuffix("_enforce") {
            XCTAssertEqual(failing.filter { $0.contains(rule.id) }.count, rule.failing, rule.id)
        }
    }

    private func gapCount(of mac: FleetDevice) -> Int {
        let off = Reading<String>.value(FleetDevice.off)
        return SecurityControl.allCases.filter { mac.readings[$0.fact] == off }.count
    }

    /// Macs with one and two gaps on each macOS major are the Compliance Posture bands' counts,
    /// and each major's Macs are the Overview's version rows.
    func testTheDevicesListHoldsTheGapsAndVersionsTheCardsCount() async {
        let store = await demoStore()
        let macs = store.devices.filter { $0.platform == .macOS }
        for row in DemoData.controlGapsByOSMajor {
            let onMajor = macs.filter { $0.osVersion?.hasPrefix("\(row.osMajor).") == true }
            XCTAssertEqual(onMajor.count, row.macsByGapCount.reduce(0, +), "macOS \(row.osMajor)")
            for gaps in 1...2 {
                let withGaps = onMajor.filter { gapCount(of: $0) == gaps }
                XCTAssertEqual(withGaps.count, row.macsByGapCount[gaps], "\(row.osMajor): \(gaps)")
            }
        }
        for row in DemoData.osDistribution {
            let number = DemoData.osVersionNumber(row.version)
            XCTAssertEqual(macs.filter { $0.osVersion == number }.count, row.count, row.version)
        }
    }

    /// The Stale devices screen reads the whole fleet, as Offline Outreach and the Devices list do.
    func testTheStaleScreenReadsTheWholeFleet() {
        let snapshot = StaleDeviceService.snapshot(profile: "demo", demoMode: true)
        XCTAssertEqual(snapshot.totalDevices, DemoData.fleetMacs.count)
        let stale = snapshot.tierCounts.filter { $0.key != .recent }.values.reduce(0, +)
        XCTAssertEqual(stale, DemoData.fleetMacs.filter { $0.daysSinceContact > 30 }.count)
    }

    /// The summary counts the whole fleet and the demo list holds a sample, so each version
    /// row lists some of its Macs (its version text matches theirs) and says why it differs.
    func testExposedVersionsListMacsOnThatVersion() async throws {
        let store = await demoStore()
        let exposure = try XCTUnwrap(DemoData.securityPostureSnapshot.exposure)
        XCTAssertFalse(exposure.exposed.isEmpty)
        for row in exposure.exposed {
            let query = SecurityPostureView.exposureQuery(row)
            let listed = await listed(query, in: store)
            XCTAssertGreaterThan(listed, 0, row.version)
            XCTAssertEqual(listed == row.macs, sentence(query, listed: listed) == nil, row.version)
        }
    }

    func testASchoolMobileAuditFindingOpensEverySchoolDevice() {
        let finding = AuditFinding(name: "Stale", affected: 3, category: MobileFinding.category,
                                   recommendation: "", severity: "WARNING",
                                   mobileFilter: MobileFinding.stale.rawValue)
        XCTAssertEqual(auditActionQuery(for: finding, isSchool: true)?.platforms, [])
        XCTAssertEqual(auditActionQuery(for: finding, isSchool: false)?.platforms,
                       DevicePlatform.mobile)
    }

    /// Each count that opens no list says why, in the design's words.
    func testEveryUnlinkedCountSaysWhy() {
        let notYet = "This count cannot open a device list yet."
        let server = "A total from the server. No device rows are collected for it."
        let pairs = "Counts device-and-title pairs, not devices."
        let expected: [CountHelp: String] = [
            .complianceBand: notYet, .benchmarkDevices: notYet, .ddmBucket: notYet,
            .extensionAttributeValue: notYet, .updateErrors: notYet, .commandHealth: notYet,
            .duplicateSerials: notYet, .patchTitleFailures: notYet,
            .adeNotEnrolled: "These are purchased devices that have not enrolled, so they are not in the device list.",
            .mobileChange: "A difference between two days' totals. The devices behind it are not recorded.",
            .benchmarkRuleFailures: "Collected data holds each device's total, not which rules it failed.",
            .patchOnLatest: pairs, .patchFleetCompliance: pairs,
            .securityActionItems: "Counts failed checks. A Mac with two gaps counts twice.",
            .platformSecurityGaps: "Counts failed checks. A Mac with two gaps counts twice.",
            .jailbreakNotCollected: "The device list has no jailbreak reading for this workspace.",
            .enrollmentNotReported:
                "Devices that report no enrollment method. The device list cannot filter to them yet.",
            .serverAuditAffected: "The server returns a number, not devices.",
            .deploymentHealth: server, .blueprintRow: server, .groupMembers: server,
            .schoolInJamfSchool: server,
        ]
        XCTAssertEqual(Set(expected.keys), Set(CountHelp.allCases))
        for help in CountHelp.allCases { XCTAssertEqual(help.text, expected[help], "\(help)") }
    }

    /// The counts that get a reason only sometimes: the server's findings, the one device row
    /// or tile on a School card, and a Patch cell that holds a number.
    func testConditionalCountsSayWhyOnlyWhenTheyAreDeviceCounts() {
        let server = AuditFinding(name: "Unused policies", affected: 4, category: "Policies",
                                  recommendation: "", severity: "WARNING")
        let contactGap = AuditFinding(name: "Checked in, no inventory", affected: 3,
                                      category: "Contact gap", recommendation: "",
                                      severity: "WARNING")
        XCTAssertEqual(CountHelp.auditAffected(server), .serverAuditAffected)
        XCTAssertNil(CountHelp.auditAffected(contactGap), "the app's finding opens its Macs")
        XCTAssertEqual(SchoolDeviceHealth.Item.allCases.compactMap(CountHelp.schoolHealth),
                       [.adeNotEnrolled])
        XCTAssertEqual(CountHelp.inJamfSchool(resource: "Devices"), .schoolInJamfSchool)
        XCTAssertNil(CountHelp.inJamfSchool(resource: "Users"))
        XCTAssertEqual(CountHelp.patchFailures(0), .patchTitleFailures)
        XCTAssertNil(CountHelp.patchFailures(nil), "a dash for no failure scan is not a count")
    }

    // MARK: - 3d: the shared row

    /// Three Macs that checked in 1, 40 and 5 days ago, with UDIDs as a live inventory has.
    private func contactRecords() throws -> [DeviceInventoryRecord] {
        let base = try XCTUnwrap(DemoData.deviceSnapshot.devices.first)
        return [("1", 1), ("2", 40), ("3", 5)].map { id, days in
            var record = base
            let date = now.addingTimeInterval(-Double(days) * 86_400)
            (record.id, record.jamfID, record.udid, record.serial) = (id, id, "UDID-\(id)", "S\(id)")
            (record.carriesDates, record.checkInDate, record.inventoryDate) = (true, date, date)
            (record.contactDate, record.daysSinceContact, record.stale) = (date, days, days > 30)
            return record
        }
    }

    private func derived(
        _ records: [DeviceInventoryRecord], rule custom: StaleRule? = nil
    ) -> [FleetDevice] {
        let source = FleetDeviceStore.Source(
            workspace: "t", demoMode: true, school: false, protect: false)
        var facts = FleetDeviceStore.Facts(source: source, stamps: [:])
        facts.macRecords = records
        facts.judgedAt[.jamfProComputer] = now
        let inForce = custom.map {
            DeviceRules(staleRule: $0, contactGapDays: 7, securityPolicy: .default,
                        certWarningDays: 30, diskLevels: .defaults, securityAgent: nil)
        } ?? rules
        return FleetDeviceStore.derive(facts, rules: inForce)
    }

    /// "View all" on Recent Activity lists every Mac, the newest contact first.
    func testRecentActivityViewAllListsEveryMacNewestFirst() throws {
        let devices = derived(try contactRecords())
        let rows = OverviewView.recentActivityQuery.apply(to: devices, resolved: .none).rows
        XCTAssertEqual(rows.map(\.serial), ["S1", "S3", "S2"])
    }

    /// Outreach's lookup: a stored Mac is found, a missing one is not, and a repeated key keeps
    /// the first device.
    func testOutreachLookupFindsStoredMacsByKey() throws {
        let devices = derived(try contactRecords())
        var repeated = try XCTUnwrap(devices.last)
        repeated.name = "second"
        let listed = OutreachView.listedByKey(devices + [repeated])
        XCTAssertEqual(listed.count, devices.count)
        XCTAssertEqual(listed[repeated.key]?.name, devices.last?.name)
        XCTAssertNil(listed["udid:missing"])
    }

    /// Outreach finds each Mac's list row by key, so its records must keep the identity the
    /// store keys on (the demo store holds only the inventory Macs, so it cannot show this).
    func testOutreachRecordsKeepTheKeyTheStoreListsThemUnder() throws {
        let records = try contactRecords()
        let keys = Set(derived(records).map(\.key))
        let outreach = StaleDeviceService.snapshot(from: records, staleDays: rule.days)
            .devicesByTier.values.flatMap { $0 }
        XCTAssertFalse(outreach.isEmpty)
        for record in outreach {
            XCTAssertTrue(keys.contains(FleetDeviceConverters.key(mac: record)), record.name)
        }
    }

    // MARK: - Visual pass of beta 2893

    /// V1: the Active tile lists the Macs in contact within the stale days, not every Mac.
    func testActiveTileListsTheMacsInContactWithinTheStaleDays() throws {
        let destination = try XCTUnwrap(
            OverviewView.relatedDestinations(for: .activeDevices, shown: 2, staleDays: 30).first)
        let query = try XCTUnwrap(destination.query)
        let rows = query.apply(to: derived(try contactRecords()), resolved: .none).rows
        XCTAssertEqual(rows.compactMap(\.serial).sorted(), ["S1", "S3"])
        XCTAssertEqual(query.shown, ShownFigure(count: 2, figure: .activeMacs))
        XCTAssertEqual(destination.title, "Devices: In contact within 30 days")
    }

    /// The Active count the summary records and the list the tile opens are one verdict
    /// (`StaleRule.isActive`): a Mac at the threshold is in, and a stale Mac, a future date, no
    /// date and no Jamf binary are out, so no sentence has to explain a gap between them.
    func testTheSummaryActiveCountAndTheListTheTileOpensListTheSameMacs() throws {
        let contact = StaleRule(days: 30, basis: [.contact])
        var records = try contactRecords()
        let base = try XCTUnwrap(records.first)
        func add(_ id: String, daysAgo: Int?, _ change: (inout DeviceInventoryRecord) -> Void = { _ in }) {
            var record = base
            (record.id, record.jamfID, record.udid, record.serial) = (id, id, "UDID-\(id)", "S\(id)")
            let date = daysAgo.map { now.addingTimeInterval(-Double($0) * 86_400) }
            (record.checkInDate, record.inventoryDate, record.contactDate) = (date, date, date)
            (record.daysSinceContact, record.stale) = (daysAgo, false)
            change(&record)
            records.append(record)
        }
        add("4", daysAgo: 30)
        add("5", daysAgo: -3)
        add("6", daysAgo: nil)
        add("7", daysAgo: 2) {
            ($0.managedState, $0.checkInDate, $0.daysSinceContact, $0.lastContact) = ("false", nil, nil, "")
        }
        let devices = derived(records, rule: contact)
        let destination = try XCTUnwrap(
            OverviewView.relatedDestinations(for: .activeDevices, shown: 3, staleDays: 30).first)
        let query = try XCTUnwrap(destination.query)
        let listed = query.apply(to: devices, resolved: .none).rows.compactMap(\.serial).sorted()
        XCTAssertEqual(listed, ["S1", "S3", "S4"])

        let ages = StaleAgeCounts(measured: records.map {
            ($0.staleAge(contact, now: now), $0.stale, $0.isBinaryMissing)
        })
        XCTAssertEqual(ages.active(atDays: 30), listed.count)
        XCTAssertEqual(ages.count(atDays: 30), 1, "the 40-day Mac")
        XCTAssertEqual(ages.unaged(atDays: 30), 3, "a future date, no date, no Jamf binary")
        let judged = records.filter {
            contact.isActive($0.staleInputs, binaryMissing: $0.isBinaryMissing, now: now)
        }
        XCTAssertEqual(judged.compactMap(\.serial).sorted(), listed)

        let shown = ShownFigure(count: listed.count, figure: .activeMacs)
        XCTAssertNil(DeviceListText.difference(shown, listed: listed.count, noBinary: 0))
        XCTAssertEqual(
            DeviceListText.difference(
                ShownFigure(count: 5, figure: .activeMacs), listed: listed.count, noBinary: 0),
            "The Overview shows 5, counted when data was collected. This list shows 3 from the "
            + "device inventory.")
    }

    /// A compliance row with a day count beside a `computers` row with no dates: the card's
    /// binary-missing rule (the decoder's) and the Devices record's (the merged one) both say the
    /// Mac has checked in, so the Active card and its list leave it out for the same reason. The
    /// `computers` row alone is what reads never checked in, which is why the merge matters.
    func testAComplianceDayCountBesideABareComputersRowIsOneVerdictOnCardAndList() throws {
        let row = try JSONDecoder().decode(
            DeviceComplianceRow.self,
            from: Data(
                #"{"name":"M","serial":"S9","managed":false,"days_since_contact":"20"}"#.utf8))
        let index = ComputerDateIndex([
            ComputerDates(jamfID: "9", serial: "S9", managedState: "false"),
            ComputerDates(jamfID: "8", serial: "S8", managedState: "false")])
        // A row of the same index with no day count must read binary missing, so the card's
        // `false` below comes from the day count and not from a Mac the index failed to find.
        let bare = try JSONDecoder().decode(
            DeviceComplianceRow.self,
            from: Data(#"{"name":"N","serial":"S8","managed":false}"#.utf8))
        XCTAssertTrue(bare.isBinaryMissing(computers: index), "set up: the index finds the Mac")
        XCTAssertFalse(row.isBinaryMissing(computers: index), "the card")

        var merged = DeviceInventoryRecord.empty(id: "serial:s9", source: "computers.json")
        (merged.serial, merged.managedState, merged.carriesDates) = ("S9", "false", true)
        XCTAssertTrue(merged.isBinaryMissing, "set up: the computers row alone never checked in")
        var compliance = DeviceInventoryRecord.empty(
            id: "serial:s9", source: "device-compliance.json")
        (compliance.serial, compliance.managedState, compliance.daysSinceContact) =
            ("S9", "false", 20)
        merged.merge(compliance)
        XCTAssertEqual(merged.daysSinceContact, 20)
        XCTAssertFalse(merged.isBinaryMissing, "the list")
        // The verdict the Active count asks, on both sides: the day count is the row's whole
        // date under the default basis, 20 days within 30.
        let rule = StaleRule(days: 30)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(row.isActive(rule, computers: index, now: now), "the card")
        XCTAssertTrue(
            rule.isActive(merged.staleInputs, binaryMissing: merged.isBinaryMissing, now: now),
            "the list")
        XCTAssertFalse(
            bare.isActive(rule, computers: index, now: now), "the control is in neither")
    }

    /// A macOS Distribution row opens the Macs on its release ("15.4" takes "15.4.0" too) with
    /// the row's count; a gap from the device store gets the list's sentence. The pooled row
    /// and a workspace with no device list open nothing.
    func testOSDistributionRowsOpenTheirRelease() throws {
        var devices = derived(try contactRecords())
        let versions = ["15.4", "15.4.0", "15.4.1"]
        for index in devices.indices { devices[index].osVersion = versions[index % 3] }
        let row = OSDistribution(version: "macOS 15.4", count: 3, pct: 60, colorHex: 0,
                                 current: true, release: "15.4")
        let query = try XCTUnwrap(OverviewView.osReleaseQuery(row, opensDeviceList: true))
        let rows = query.apply(to: devices, resolved: .none).rows
        XCTAssertEqual(rows.count, 2, "15.4 and 15.4.0, not 15.4.1")
        XCTAssertEqual(query.shown, ShownFigure(count: 3, figure: .other))
        XCTAssertTrue(query.listsWholeFleet)
        XCTAssertNotNil(DeviceListText.difference(
            try XCTUnwrap(query.shown), listed: rows.count, noBinary: 0))
        let other = OSDistribution(version: "Other (2 versions)", count: 4, pct: 40,
                                   colorHex: 0, current: false)
        XCTAssertNil(OverviewView.osReleaseQuery(other, opensDeviceList: true))
        XCTAssertNil(OverviewView.osReleaseQuery(row, opensDeviceList: false))
        let built = OverviewLiveDataLoader.osDistribution(
            counts: ["26.7.0": 2, "26.7": 1, "15.4": 1, "14.7": 1], latestByMajor: [:], limit: 2)
        XCTAssertEqual(built.rows.map(\.release), ["26.7", nil], "the pooled row has no release")
        XCTAssertTrue(DemoData.osDistribution.allSatisfy { $0.release != nil })
        XCTAssertEqual(DemoData.osDistribution.first?.release, "15.4")
    }

    /// A tile outlines while hovered or while its list is showing (Offline Outreach's tiers).
    func testATileOutlinesWhenSelected() {
        XCTAssertTrue(StatTile.outlined(hovering: false, selected: true))
        XCTAssertTrue(StatTile.outlined(hovering: true, selected: false))
        XCTAssertFalse(StatTile.outlined(hovering: false, selected: false))
    }

    /// V2: Group by shows while Needs attention groups by reason, so the grouping can be turned
    /// off, even in a workspace with no department, building or site values.
    func testGroupByOffersTheReasonWhileNeedsAttentionIsOn() {
        XCTAssertEqual(DeviceListView.groupChoices(offered: [], attention: true), [.reason])
        XCTAssertEqual(DeviceListView.groupChoices(offered: [], attention: false), [])
        XCTAssertEqual(DeviceListView.groupChoices(offered: [.site], attention: true),
                       [.reason, .site])
    }

    /// V7: the server's "no value" reads as the device list's "Not reported".
    func testTheServerSectionSaysNotReportedForNoValue() {
        XCTAssertEqual(DeviceDetailSections.shown("N/A"), "Not reported")
        XCTAssertEqual(DeviceDetailSections.shown("n/a "), "Not reported")
        XCTAssertEqual(DeviceDetailSections.shown(""), "Not reported")
        XCTAssertEqual(DeviceDetailSections.shown("Encrypted"), "Encrypted")
    }

    /// V8: each Overview link into the device list opens nothing where the workspace has none.
    func testOverviewDeviceListLinksFollowTheGate() throws {
        let platform = try XCTUnwrap(DemoData.platformOverview(for: "demo").platforms.first)
        let tile = MobileOverviewTile(label: "Stale", value: "2", caption: "", query: DeviceQuery())
        let finding = AuditFinding(name: "Stale", affected: 2, category: "Mobile",
                                   recommendation: "", severity: "WARNING",
                                   mobileFilter: MobileFinding.stale.rawValue)
        let filtered = OverviewChanges.Row(
            label: "Enrolled", value: "2",
            filter: ChangeFilter(kind: .joined, currentStamp: "b", baselineStamp: "a"),
            id: "joined")
        for opens in [false, true] {
            let links: [String: DeviceQuery?] = [
                "Devices tile": OverviewView.devicesTileQuery(opensDeviceList: opens),
                "Mobile card": OverviewView.mobileListQuery(opensDeviceList: opens),
                "Open all Macs": OverviewView.allMacsQuery(opensDeviceList: opens),
                "View all": OverviewView.recentActivityLink(opensDeviceList: opens),
                "Platform card": PlatformOverviewSection.query(
                    for: platform, opensDeviceList: opens),
                "Mobile tile": MobileOverviewCard.query(tile, opensDeviceList: opens),
                "Mobile finding": MobileDevicesSection.countQuery(
                    finding, isSchool: false, opensDeviceList: opens),
            ]
            for (site, query) in links { XCTAssertEqual(query != nil, opens, site) }
            XCTAssertEqual(
                OverviewChangesCard.navigation(for: filtered, opensDeviceList: opens) != nil,
                opens, "changes row")
        }
    }
}
