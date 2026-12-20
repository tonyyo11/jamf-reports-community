import XCTest
@testable import JamfReports

/// The device list's sentences and the small rules beside them (spec sections 2 to 7).
@MainActor
final class DeviceListTextTests: XCTestCase {
    private func device(
        _ key: String, _ platform: DevicePlatform = .macOS, source: DeviceSource = .jamfProComputer
    ) -> FleetDevice {
        FleetDevice(key: key, source: source, platform: platform, name: key, sourceID: key,
                    collected: Date())
    }

    private let dec9 = Date(timeIntervalSince1970: 1_796_817_600)  // 2026-12-09 12:00 UTC

    func testTheFleetScopeReadsAsUnmanagedDevicesLeftOut() {
        let rule = StaleRule(days: 30)
        let query = FleetScope(excludesUnmanaged: true)
            .queryScope(DeviceQuery(platforms: [.macOS]))
        XCTAssertEqual(
            DeviceListText.filters(query, rule: rule, sources: [.jamfProComputer], asOf: nil),
            "macOS · Unmanaged devices left out")
    }

    func testGroupHeadersNameTheGroupAndItsShare() {
        let rows = [device("a"), device("b")]
        XCTAssertEqual(DeviceListText.groupHeader(
            DeviceGroup(name: "Engineering", rows: rows), field: .department),
            "Engineering · 2")
        XCTAssertEqual(DeviceListText.groupHeader(
            DeviceGroup(name: "", rows: rows), field: .department), "Not set · 2")
        XCTAssertEqual(DeviceListText.groupHeader(
            DeviceGroup(name: "", rows: rows), field: .location),
            "Not set: not in Automated Device Enrollment or no location · 2")
        XCTAssertEqual(DeviceListText.groupHeader(
            DeviceGroup(name: AttentionReason.stale.key, rows: rows), field: .reason),
            "Stale · 2")
    }

    func testTheStaleRuleIsWordedPerSource() {
        let rule = StaleRule(days: 30, basis: [.checkIn, .inventory])
        XCTAssertEqual(
            DeviceListText.staleRule(rule, sources: [.jamfSchool, .jamfProComputer, .jamfProMobile]),
            "Macs: no check-in or inventory update for more than 30 days; "
            + "Mobile: no inventory update for more than 30 days; "
            + "Jamf School: no check-in for more than 30 days")
        XCTAssertEqual(DeviceListText.staleRule(StaleRule(days: 1), sources: [.jamfSchool]),
                       "Jamf School: no check-in for more than 1 day")
        XCTAssertEqual(
            DeviceListText.staleRule(
                StaleRule(days: 1, basis: [.checkIn]), sources: [.jamfProComputer, .jamfProMobile]),
            "Macs: no check-in for more than 1 day; Mobile: no inventory update for more than 1 day")
    }

    func testOneDateWhenTheSourcesWereCollectedTogether() {
        let dec7 = dec9.addingTimeInterval(-2 * 86_400)
        let day9 = DeviceListText.day(dec9)
        XCTAssertEqual(DeviceListText.asOf(
            [.jamfProComputer: dec9, .jamfProMobile: dec9.addingTimeInterval(60)],
            sources: [.jamfProComputer, .jamfProMobile]), "as of \(day9)")
        XCTAssertEqual(DeviceListText.asOf(
            [.jamfProComputer: dec9, .jamfProMobile: dec7],
            sources: [.jamfProComputer, .jamfProMobile]),
            "Macs as of \(day9), mobile as of \(DeviceListText.day(dec7))")
        XCTAssertEqual(DeviceListText.asOf(
            [.jamfProComputer: dec9, .jamfProMobile: dec7], sources: [.jamfProComputer]),
            "as of \(day9)", "only the listed sources' dates")
        XCTAssertNil(DeviceListText.asOf([:], sources: [.jamfProComputer]))
        XCTAssertEqual(DeviceListText.asOf(
            [.jamfProComputer: dec9, .jamfSchool: dec7], sources: [.jamfProComputer, .jamfSchool]),
            "Macs as of \(day9), Jamf School as of \(DeviceListText.day(dec7))")
        XCTAssertEqual(DeviceListText.asOf([.jamfSchool: dec7], sources: [.jamfSchool]),
                       "as of \(DeviceListText.day(dec7))")
    }

    /// Choosing a platform redraws the columns: a fact only the Macs report goes with them.
    func testChangingThePlatformChangesTheColumns() {
        var mac = FleetDevice(key: "m", source: .jamfProComputer, platform: .macOS, name: "Mac",
                              sourceID: "1", collected: dec9)
        mac.readings[.fileVault] = .value(FleetDevice.on)
        let pad = FleetDevice(key: "p", source: .jamfProMobile, platform: .iPadOS, name: "Pad",
                              sourceID: "2", collected: dec9)
        var query = DeviceQuery()
        XCTAssertTrue(DeviceColumns.shown(devices: [mac, pad], query: query)
            .contains(.fact(.fileVault)))
        query.platforms = [.iPadOS]
        XCTAssertFalse(DeviceColumns.shown(devices: [mac, pad], query: query)
            .contains(.fact(.fileVault)))
    }

    func testTheFiltersInForceInWords() {
        let rule = StaleRule(days: 30)
        XCTAssertEqual(DeviceListText.filters(
            DeviceQuery(), rule: rule, sources: [.jamfProComputer], asOf: "as of Dec 9"),
            "All devices · as of Dec 9")
        let change = ChangeFilter(kind: .joined, currentStamp: "20261019T080000",
                                  baselineStamp: "20261012T080000")
        let others = DeviceQuery(predicates: [
            .needsAttention, .reason(.highRisk), .ageBand(overDays: 30, upToDays: 90),
            .change(change), .noPrestage(EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)),
        ])
        XCTAssertEqual(
            DeviceListText.filters(others, rule: rule, sources: [.jamfProComputer], asOf: nil),
            "Needs attention · High or critical risk · No contact for 30 to 90 days · Enrolled · No prestage")
        // Fleet's bands in its own words, not "No contact for 0 to 6 days".
        let fleet: [DevicePredicate] = [
            .ageBand(overDays: Int.min, upToDays: 0), .ageBand(overDays: 0, upToDays: 6),
            .ageBand(overDays: 6, upToDays: nil, excludesNever: true), .neverSeen,
        ]
        XCTAssertEqual(fleet.map { DeviceListText.words($0, rule: rule, sources: []) },
                       ["Last seen under a day", "Last seen 1 to 6 days ago",
                        "Last seen 7 days ago or more", "Never seen"])
        let query = DeviceQuery(
            platforms: [.macOS],
            predicates: [.reason(.stale), .reading(.fileVault, .off),
                         .anyOf([.field(.osVersion, "15.6"), .ageBand(overDays: 90, upToDays: nil)])],
            search: " lab ")
        XCTAssertEqual(
            DeviceListText.filters(query, rule: rule, sources: [.jamfProComputer], asOf: nil),
            "macOS · Stale: Macs: no check-in for more than 30 days · FileVault: Off · "
            + "Any of: OS: 15.6, No contact for over 90 days · Search: lab")
        XCTAssertEqual(DeviceListText.filters(
            DeviceQuery(platforms: DevicePlatform.mobile, predicates: [.reason(.jailbroken)]),
            rule: rule, sources: [.jamfProMobile], asOf: nil), "Mobile · Jailbroken")
    }

    func testOnlyUndrawnFactsAreListedAsNotCollected() {
        let missing: [DeviceFact: NotCollectedReason] = [
            .patchFailures: .neverCollected, .protectAgent: .needsProduct("Jamf Protect"),
            .fileVault: .unreadable("too big"),
        ]
        let listed = DeviceListText.listedNotCollected(missing, shown: [.name, .fact(.fileVault)])
        XCTAssertEqual(
            DeviceListText.notCollectedLine(listed),
            "Not collected in this workspace: Patch failures (never collected); "
            + "Jamf Protect agent (needs Jamf Protect)")
        XCTAssertFalse(listed.contains { DeviceListText.isWarning($0.reason) },
                       "the unreadable fact is drawn, so the line is not a warning")
        XCTAssertNil(DeviceListText.notCollectedLine(
            DeviceListText.listedNotCollected([:], shown: [.name])))
        XCTAssertTrue(DeviceListText.isWarning(.unreadable("x")))
        XCTAssertTrue(DeviceListText.isWarning(.collectFailed(dec9)))
        XCTAssertFalse(DeviceListText.isWarning(.turnedOff))
    }

    /// "No device needs attention" only when every check could run; otherwise what was not
    /// checked and why, unreadable sources included.
    func testNothingToDoSaysWhatWasNotChecked() {
        XCTAssertEqual(DeviceListText.nothingToDo(notChecked: DeviceListText.notChecked(
            notCollected: [.patchFailures: .neverCollected], unreadable: [:])),
            "No device needs attention", "patch failures are no attention reason")
        let notChecked = DeviceListText.notChecked(
            notCollected: [.protectConnection: .needsProduct("Jamf Protect")],
            unreadable: [.jamfProMobile: "over the limit"])
        XCTAssertEqual(DeviceListText.nothingToDo(notChecked: notChecked),
                       "No device needs attention among the checks that ran. Not checked: "
                       + "Jamf Protect connection (needs Jamf Protect); "
                       + "Jamf Pro mobile devices (could not be read)")
    }

    /// The requirement shows once per product, not once per fact.
    func testFactsThatNeedOneProductShareItsRequirement() throws {
        let protect = NotCollectedReason.needsProduct("Jamf Protect")
        let all: [(fact: DeviceFact, reason: NotCollectedReason)] = [
            (.protectConnection, protect), (.protectSignatures, protect), (.protectAgent, protect),
        ]
        let titles = ListFormatter.localizedString(byJoining: all.map(\.fact.title))
        XCTAssertEqual(
            DeviceListText.notCollectedLine(all),
            "Not collected in this workspace (needs Jamf Protect): \(titles)")
        XCTAssertFalse(try XCTUnwrap(DeviceListText.notCollectedLine(all))
            .contains("(needs Jamf Protect), "), "the requirement is not repeated per fact")
        let mixed = DeviceListText.notCollectedLine(
            [(.patchFailures, .neverCollected)] + all)
        XCTAssertEqual(
            mixed,
            "Not collected in this workspace: Patch failures (never collected); "
            + "\(titles) (needs Jamf Protect)")
        let platform = DeviceListText.notCollectedLine([
            (.patchFailures, .needsPlatformAPI), (.battery, .needsPlatformAPI)])
        XCTAssertEqual(platform, "Not collected in this workspace (needs the Platform API): "
            + ListFormatter.localizedString(byJoining: [
                DeviceFact.patchFailures.title, DeviceFact.battery.title]),
            "any shared reason is stated once, not only a product's")
        let notChecked = DeviceListText.notChecked(
            notCollected: [.protectConnection: protect, .protectSignatures: protect,
                           .protectAgent: protect], unreadable: [:])
        XCTAssertEqual(notChecked, ["\(titles) (needs Jamf Protect)"])
    }

    func testTheDifferenceSentenceFollowsTheFigure() {
        let stale = ShownFigure(count: 12, figure: .staleMacs)
        XCTAssertNil(DeviceListText.difference(stale, listed: 12, noBinary: 3))
        XCTAssertEqual(
            DeviceListText.difference(stale, listed: 9, noBinary: 3),
            "The Overview counts 12 from compliance data, including Macs with no Jamf binary. "
            + "This list shows 9 stale Macs from the device inventory. 3 more are out of "
            + "contact with no Jamf binary and are listed under that reason.")
        XCTAssertEqual(
            DeviceListText.difference(stale, listed: 1, noBinary: 1),
            "The Overview counts 12 from compliance data, including Macs with no Jamf binary. "
            + "This list shows 1 stale Mac from the device inventory. 1 more is out of contact "
            + "with no Jamf binary and is listed under that reason.")
        XCTAssertEqual(
            DeviceListText.difference(ShownFigure(count: 5, figure: .other), listed: 4, noBinary: 0),
            "That count was 5 when data was collected. "
            + "This list shows 4 from the device inventory.")
    }

    func testPlatformCountsInAFixedOrder() {
        let devices = [device("a", .iPadOS, source: .jamfSchool), device("b"), device("c"),
                       device("d", .unknown, source: .jamfSchool)]
        let counts = DeviceListText.platformCounts(devices, listed: devices)
        XCTAssertEqual(counts.map(\.platform), [.macOS, .iPadOS, .unknown])
        XCTAssertEqual(counts.map(\.count), [2, 1, 1])
        // Under a filter the counts are the list's; a platform it leaves empty stays at 0.
        let filtered = DeviceListText.platformCounts(devices, listed: [devices[1]])
        XCTAssertEqual(filtered.map(\.platform), [.macOS, .iPadOS, .unknown])
        XCTAssertEqual(filtered.map(\.count), [1, 0, 0])
        XCTAssertEqual(DeviceListText.reasonGroupingNote(.reason),
                       "Each device is listed under its first reason.")
        XCTAssertNil(DeviceListText.reasonGroupingNote(.department))
        XCTAssertEqual(DeviceListText.platformName(.unknown), "Other")
    }

    /// Needs attention groups and sorts by reason unless the user chose otherwise, and turning
    /// it off undoes only what it set.
    func testNeedsAttentionGroupsAndSortsByReasonByDefault() {
        let on = DeviceListView.needsAttention(true, in: DeviceQuery())
        XCTAssertEqual(on.predicates, [.needsAttention])
        XCTAssertEqual(on.group, .reason)
        XCTAssertEqual(on.sort, DeviceSort(column: DeviceSort.reason, ascending: true))
        XCTAssertEqual(DeviceListView.needsAttention(false, in: on), DeviceQuery())

        let chosen = DeviceQuery(group: .department, sort: DeviceSort(column: "os", ascending: false))
        let kept = DeviceListView.needsAttention(true, in: chosen)
        XCTAssertEqual(kept.group, .department)
        XCTAssertEqual(kept.sort, chosen.sort)
        XCTAssertEqual(DeviceListView.needsAttention(false, in: kept), chosen)
        XCTAssertEqual(DeviceListView.needsAttention(true, in: on).predicates, [.needsAttention],
                       "never added twice")
    }

    /// Each column sorts the query by its own `DeviceSort` column, and the table's token for a
    /// sort finds that column again.
    func testEveryColumnMapsToItsSortAndBack() {
        let columns: [DeviceColumn] = [.name, .platform, .serial, .os, .lastContact, .user,
                                       .model, .risk, .reason] + DeviceFact.allCases.map { .fact($0) }
        let sorts = columns.map(DeviceColumns.sortColumn)
        XCTAssertEqual(Set(sorts).count, columns.count, "no two columns share a sort")
        for column in columns {
            let sort = DeviceColumnSort(column: column, order: .reverse).deviceSort
            XCTAssertFalse(sort.ascending)
            XCTAssertEqual(DeviceColumnSort.token(for: sort, in: columns).column, column)
        }
        XCTAssertEqual(DeviceColumnSort.token(
            for: DeviceSort(column: DeviceSort.risk, ascending: true), in: [.name, .os]).column,
            .name, "a sort whose column is not shown marks name")
    }

    func testAListedDeviceNamesAFactItLacks() {
        var pad = FleetDevice(key: "p", source: .jamfSchool, platform: .iPadOS, name: "Pad",
                              sourceID: "1", collected: DemoData.referenceDate)
        pad.readings[.battery] = .notCollected(.collectFailed(dec9))
        pad.readings[.managed] = .value(FleetDevice.on)
        let found = DeviceListText.notCollected(in: [pad], shown: [.name])
        XCTAssertEqual(found, [.battery: .collectFailed(dec9)])
        XCTAssertTrue(DeviceListText.notCollected(in: [pad], shown: [.fact(.battery)]).isEmpty,
                      "a drawn column says it in its cells")
    }

    func testASortOnAHiddenFactColumnFallsBackToName() {
        var query = DeviceQuery()
        query.sort = DeviceSort(column: DeviceFact.fileVault.rawValue, ascending: false)
        XCTAssertEqual(DeviceListView.sortingOnShown(query, columns: [.name]).sort,
                       DeviceSort(column: DeviceSort.name, ascending: true))
        XCTAssertEqual(DeviceListView.sortingOnShown(query, columns: [.name, .fact(.fileVault)]),
                       query)
        query.sort = DeviceSort(column: DeviceSort.reason, ascending: false)
        XCTAssertEqual(DeviceListView.sortingOnShown(query, columns: [.name]).sort,
                       DeviceSort(column: DeviceSort.name, ascending: true),
                       "a capped or hidden non-fact column follows too")
        XCTAssertEqual(DeviceListView.sortingOnShown(query, columns: [.name, .reason]), query)
        query.sort = DeviceSort(column: DeviceSort.name, ascending: false)
        XCTAssertEqual(DeviceListView.sortingOnShown(query, columns: [.name]), query,
                       "a descending name sort stays")
    }

    func testRowIdsAndTheCollapseRule() {
        let rows = (0..<26).map { device("d\($0)") }
        let notSet = DeviceTableRow.header(DeviceGroup(name: "", rows: []))
        XCTAssertEqual(notSet.id, DeviceTableRow.notSetID)
        XCTAssertEqual(DeviceTableRow.header(DeviceGroup(name: "notset", rows: [])).id,
                       "group:notset", "a group named like the token keeps its own id")
        XCTAssertEqual(DeviceTableRow.device(device("k")).id, "device:k")
        XCTAssertTrue(DeviceTable.startsExpanded(
            DeviceGroup(name: "x", rows: Array(rows.prefix(25)))))
        XCTAssertFalse(DeviceTable.startsExpanded(DeviceGroup(name: "x", rows: rows)))
    }

    func testTheLayerReasonsSayWhyADeviceIsNotMatched() {
        XCTAssertEqual(
            DeviceListText.reasonText(.noJoinKey(.mobileListWithoutUDID)),
            "not matchable: the mobile device list carries no UDID")
        XCTAssertEqual(
            DeviceListText.reasonText(.inventoryOlderThanSource(hours: 48)),
            "not matched: the inventory is more than 48 hours older than this list")
        XCTAssertEqual(
            DeviceListText.reasonText(.inventoryOlderThanSource(hours: 1)),
            "not matched: the inventory is more than 1 hour older than this list")
        XCTAssertFalse(DeviceListText.isWarning(.inventoryOlderThanSource(hours: 48)))
    }

    // MARK: - Layer state and Security Cloud risk in words

    private let rule30 = StaleRule(days: 30)

    private func words(_ predicate: DevicePredicate) -> String {
        DeviceListText.words(predicate, rule: rule30, sources: [.jamfProComputer])
    }

    func testWordsForLayerStateAndRiskField() {
        XCTAssertEqual(words(.layerState(.protect, .record)), "Jamf Protect: record")
        XCTAssertEqual(words(.layerState(.protect, .noRecord)), "Jamf Protect: no record")
        XCTAssertEqual(words(.layerState(.securityCloud, .noIdentifier)),
                       "Jamf Security Cloud: no identifier")
        XCTAssertEqual(words(.layerState(.securityCloud, .ambiguous)),
                       "Jamf Security Cloud: ambiguous")
        XCTAssertEqual(words(.layerState(.protect, .notCollected)), "Jamf Protect: not collected")
        XCTAssertEqual(words(.field(.securityCloudRisk, "high")), "Security Cloud risk: high")
    }

    func testManagedReportedAndLayerCheckedCollapse() {
        XCTAssertEqual(words(.anyOf([.reading(.managed, .on), .reading(.managed, .off)])),
                       "Managed reported")
        XCTAssertEqual(words(.anyOf([.reading(.fileVault, .on), .reading(.fileVault, .off)])),
                       "FileVault reported")
        XCTAssertEqual(words(.anyOf([.layerState(.protect, .record),
                                     .layerState(.protect, .noRecord)])), "Jamf Protect checked")
        XCTAssertEqual(words(.anyOf([.layerState(.securityCloud, .record),
                                     .layerState(.securityCloud, .noRecord)])),
                       "Jamf Security Cloud checked")
        // Only that pair collapses: another pair, another order or a third option reads in full.
        XCTAssertEqual(words(.anyOf([.reading(.managed, .on), .reading(.fileVault, .off)])),
                       "Any of: Managed: On, FileVault: Off")
        XCTAssertEqual(words(.anyOf([.layerState(.protect, .record),
                                     .layerState(.securityCloud, .noRecord)])),
                       "Any of: Jamf Protect: record, Jamf Security Cloud: no record")
        XCTAssertEqual(words(.anyOf([.reading(.managed, .on), .reading(.managed, .off),
                                     .reading(.managed, .some)])),
                       "Any of: Managed: On, Managed: Off, Managed: 1 or more")
    }

    /// CUJ 7: "Missing a layer" opens Devices with the filter line in words, not
    /// "Any of: Managed, Not managed".
    func testCountSevenFilterLineReadsInWords() {
        let layer = DevicePredicate.anyOf([.layerState(.protect, .record),
                                           .layerState(.protect, .noRecord)])
        let query = DeviceQuery(platforms: [.macOS], predicates: [
            .anyOf([.reading(.managed, .on), .reading(.managed, .off)]), layer,
            .anyOf([.reading(.managed, .off), .layerState(.protect, .noRecord)]),
        ])
        XCTAssertEqual(
            DeviceListText.filters(query, rule: rule30, sources: [.jamfProComputer], asOf: nil),
            "macOS · Managed reported · Jamf Protect checked · "
            + "Any of: Managed: Off, Jamf Protect: no record")
    }

    // MARK: - Changed (change log step 12)

    func testTheChangedSentenceNamesTheWindowAndTheKind() {
        XCTAssertEqual(DeviceListText.changedWords(.days7, nil), "Changed in the last 7 days")
        XCTAssertEqual(DeviceListText.changedWords(.days30, nil), "Changed in the last 30 days")
        XCTAssertEqual(DeviceListText.changedWords(.days7, .os),
                       "OS version: changed in the last 7 days")
        XCTAssertEqual(
            DeviceListText.words(.changed(.days30, nil), rule: StaleRule(days: 30), sources: []),
            "Changed in the last 30 days")
        XCTAssertTrue(DeviceListText.changeWindowTitle(.days30, enabled: false)
            .contains("history starts later"))
    }

    func testRolloutsFollowTheSentenceCappedAtThree() {
        func group(_ index: Int, _ source: DeviceSource = .jamfProComputer) -> ChangeLogGroup {
            ChangeLogGroup(
                source: source, day: "2026-12-0\(index)", fact: .os, a: "26.6", b: "26.7",
                keys: Set((0..<(20 + index)).map { "k\($0)" }))
        }
        var match = ChangeLogMatch(
            groups: (1...5).map { group($0) }, firstDay: [.jamfProComputer: "2026-11-02"])
        let notes = DeviceListText.changeLogNotes(match, sources: [.jamfProComputer])
        XCTAssertEqual(notes.first, "History from \(TimelineText.day("2026-11-02"))")
        XCTAssertEqual(notes[1], "macOS 26.6 → 26.7: 23 Macs on \(TimelineText.day("2026-12-03"))")
        XCTAssertEqual(notes.count, 1 + 3 + 1, "history, three rollouts, the cap line")
        XCTAssertEqual(notes.last, "Showing 3 of 5 rollouts")
        XCTAssertEqual(
            DeviceListText.rolloutLine(group(1, .jamfSchool)),
            "OS 26.6 → 26.7: 21 devices on \(TimelineText.day("2026-12-01"))")
        match.largeDay = true
        match.unreadable = true
        let more = DeviceListText.changeLogNotes(match, sources: [])
        XCTAssertEqual(more.count, notes.count + 2)
    }

    /// A day the older definition counted holds Macs the Active list leaves out, and says so;
    /// a dated day's difference has nothing to add.
    func testAnOlderActiveCountSaysItHoldsMacsTheListLeavesOut() throws {
        let link = try XCTUnwrap(OverviewView.relatedDestinations(
            for: .activeDevices, shown: 3, staleDays: 30, olderActive: true).first?.query)
        let shown = try XCTUnwrap(link.shown)
        XCTAssertEqual(shown, ShownFigure(count: 3, figure: .activeMacsNotStale))
        let older = try XCTUnwrap(DeviceListText.difference(shown, listed: 2, noBinary: 0))
        XCTAssertTrue(older.contains("The Overview shows 3"), older)
        XCTAssertTrue(older.contains("includes Macs with no usable date"), older)
        let longer = try XCTUnwrap(DeviceListText.difference(shown, listed: 4, noBinary: 0))
        XCTAssertFalse(longer.contains("older one"),
                       "a list longer than the count has another cause")
        let dated = try XCTUnwrap(DeviceListText.difference(
            ShownFigure(count: 3, figure: .activeMacs), listed: 2, noBinary: 0))
        XCTAssertFalse(dated.contains("older one"), dated)
        XCTAssertEqual(OverviewView.relatedDestinations(for: .activeDevices, shown: 3)
            .first?.query?.shown, ShownFigure(count: 3, figure: .activeMacs))
    }
}
