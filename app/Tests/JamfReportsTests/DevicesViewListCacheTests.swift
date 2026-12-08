import XCTest
@testable import JamfReports

/// The Computers list is built once per input change, not once per redraw (#305), and what it
/// builds equals what the screen computed on every redraw before.
@MainActor
final class DevicesViewListCacheTests: XCTestCase {
    typealias Screen = DevicesView

    private let policy = SecurityControlPolicy.default
    private let rule = StaleRule(days: 30)

    private func fleet(_ count: Int) -> [DeviceInventoryRecord] {
        let versions = ["15.6", "15.7.3", "26.0", "26.1"]
        let states = ["Encrypted", "Not Encrypted", "Encrypted", ""]
        return (0..<count).map { i in
            var record = DeviceInventoryRecord.empty(id: "serial:C\(i)", source: "computers.json")
            record.name = "Mac-\((i * 7919) % count)"
            record.serial = "C\(i)"
            record.osVersion = versions[i % versions.count]
            record.fileVault = states[i % states.count]
            record.sip = i % 5 == 0 ? "Disabled" : "Enabled"
            record.daysSinceContact = i % 11 == 0 ? nil : i % 90
            record.patchFailures = (0..<(i % 4)).map {
                DevicePatchFailure(title: "T\($0)", status: "failed", date: "", latestVersion: "")
            }
            record.user = i % 3 == 0 ? "user\(i)" : ""
            return record
        }
    }

    private func risk(_ device: DeviceInventoryRecord) -> DeviceRisk {
        RiskScoringService.risk(for: device, policy: policy, staleRule: rule, now: Date())
    }

    /// The pipeline the view ran per redraw before the cache: the same predicates, written
    /// out in full, then the shared sort.
    private func legacyRows(
        _ devices: [DeviceInventoryRecord], query: String, osFilter: String?,
        filter: Screen.DeviceFilter, sortOrder: [KeyPathComparator<DeviceSortRow>]
    ) -> [DeviceSortRow] {
        let matching = devices.filter { device in
            if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !device.searchableText.contains(query.lowercased()) { return false }
            if let osFilter, device.osVersion != osFilter { return false }
            switch filter {
            case .all: return true
            case .stale: return device.isStale(rule, now: Date())
            case .contactGap: return device.contactGap(rule: rule, gapDays: 14, now: Date()) != nil
            case .binaryMissing: return device.isBinaryMissing
            case .management, .noPrestage: return false
            case .patch: return device.patchFailureCount > 0
            case .security: return device.securityGapCount(policy: policy) > 0
            case .priorityAction: return risk(device).level >= .high
            case .fileVaultOff: return policy.reading(device.fileVault, for: .fileVault) == false
            case .sipOff: return policy.reading(device.sip, for: .sip) == false
            case .firewallOff: return policy.reading(device.firewall, for: .firewall) == false
            case .gatekeeperOff:
                return policy.reading(device.gatekeeper, for: .gatekeeper) == false
            }
        }
        return DeviceSortRow.sorted(
            matching, using: sortOrder,
            securityGaps: { $0.securityGapCount(policy: policy) }, riskScore: { risk($0).score })
    }

    private func cachedRows(
        _ devices: [DeviceInventoryRecord], query: String, osFilter: String?,
        filter: Screen.DeviceFilter, sortOrder: [KeyPathComparator<DeviceSortRow>]
    ) -> [DeviceSortRow] {
        Screen.buildRows(
            devices: devices, query: query, osFilter: osFilter, filter: filter,
            sortOrder: sortOrder, policy: policy, staleRule: rule, contactGapDays: 14, now: Date(),
            searchableText: { $0.searchableText }, risk: risk)
    }

    private let sorts: [KeyPathComparator<DeviceSortRow>] = [
        KeyPathComparator(\DeviceSortRow.device.displayName),
        KeyPathComparator(\DeviceSortRow.contactDays, order: .reverse),
        KeyPathComparator(\DeviceSortRow.patchFailures, order: .reverse),
        KeyPathComparator(\DeviceSortRow.securityGaps, order: .reverse),
        KeyPathComparator(\DeviceSortRow.riskScore, order: .reverse),
    ]

    /// A "Since last collect" list keeps only the Macs it names, by Jamf ID or serial, never
    /// by name, and nothing until its Macs are known.
    func testAChangeListKeepsOnlyItsMacs() {
        var devices = fleet(6)
        devices[0].jamfID = "100"
        devices[3].name = "C1"
        let match = ChangeMatch([MacKey(jamfID: "100"), MacKey(serial: "c2"), MacKey(serial: "C1")])
        func rows(_ result: ChangeFilterResult?) -> [String] {
            Screen.buildRows(
                devices: devices, query: "", osFilter: nil, filter: .all,
                sortOrder: [KeyPathComparator(\DeviceSortRow.device.serial)], policy: policy,
                staleRule: rule, contactGapDays: 14, now: Date(),
                changeKeep: Screen.changeKeep(result, match: match),
                searchableText: { $0.searchableText }, risk: risk).map(\.device.serial)
        }
        let keys = ChangeFilterResult(outcome: .macs([]))
        XCTAssertEqual(rows(keys), ["C0", "C1", "C2"], "C3 is named C1 and is not kept")
        XCTAssertEqual(rows(nil), [], "comparing")
        XCTAssertEqual(rows(ChangeFilterResult(outcome: .left([]))), [])
        XCTAssertEqual(rows(ChangeFilterResult(outcome: .fileGone)), [])
        XCTAssertEqual(rows(ChangeFilterResult(outcome: .unreadable(.tooLarge))), [])
        XCTAssertEqual(match.unmatchedCount(in: devices), 0)
        XCTAssertEqual(match.unmatchedCount(in: Array(devices.dropFirst())), 1, "Mac 100 is gone")
    }

    func testEveryFilterSortAndSearchEqualsThePreviousPipeline() {
        let devices = fleet(300)
        for filter in Screen.DeviceFilter.allCases {
            for sort in sorts {
                for (query, os) in [("", nil), ("  ", nil), ("MAC-1", nil), ("", "26.0"), ("c2", "15.6")]
                    as [(String, String?)] {
                    let expected = legacyRows(
                        devices, query: query, osFilter: os, filter: filter, sortOrder: [sort])
                    let actual = cachedRows(
                        devices, query: query, osFilter: os, filter: filter, sortOrder: [sort])
                    XCTAssertEqual(
                        actual.map(\.device.id), expected.map(\.device.id),
                        "\(filter) \(sort.keyPath) \(query) \(os ?? "-")")
                    XCTAssertEqual(actual.map(\.riskScore), expected.map(\.riskScore))
                    XCTAssertEqual(actual.map(\.securityGaps), expected.map(\.securityGaps))
                }
            }
        }
    }

    // MARK: - Cache

    private func listKey(
        revision: Int = 0, query: String = "", os: String? = nil,
        filter: Screen.DeviceFilter = .all, staleDays: Int = 30,
        hourBucket: Int = 490_000, warningDays: Int = 90,
        sort: KeyPathComparator<DeviceSortRow> = KeyPathComparator(\DeviceSortRow.device.displayName)
    ) -> Screen.ListKey {
        Screen.ListKey(
            data: Screen.DataKey(
                dataRevision: revision, demoMode: false, staleDays: staleDays,
                agentConnectedValue: nil, warningDays: warningDays, hourBucket: hourBucket),
            query: query, osFilter: os, filter: filter, sortOrder: [sort])
    }

    func testTenRedrawsWithUnchangedInputsBuildTheListOnce() {
        let devices = fleet(200)
        let cache = Screen.ListCache()
        let key = listKey()
        var results: [Screen.DerivedList] = []
        for _ in 0..<10 {
            results.append(cache.list(for: key) {
                cachedRows(devices, query: "", osFilter: nil, filter: .all, sortOrder: key.sortOrder)
            })
        }
        XCTAssertEqual(cache.listBuilds, 1)
        XCTAssertEqual(Set(results.map { $0.devices.map(\.id) }).count, 1)
    }

    func testEachInputRebuildsTheListAndNothingElseDoes() {
        let cache = Screen.ListCache()
        let keys = [
            listKey(), listKey(query: "mac"), listKey(os: "26.0"), listKey(filter: .stale),
            listKey(sort: KeyPathComparator(\DeviceSortRow.riskScore)), listKey(staleDays: 45),
            listKey(revision: 1), listKey(revision: 1, hourBucket: 490_001),
        ]
        for (index, key) in keys.enumerated() {
            _ = cache.list(for: key) { [] }
            _ = cache.list(for: key) { [] }
            XCTAssertEqual(cache.listBuilds, index + 1, "\(key)")
        }
    }

    private func figuresKey(
        revision: Int = 1, demo: Bool = false, staleDays: Int = 30, warningDays: Int = 90,
        hour: Int = 490_000
    ) -> Screen.FiguresKey {
        Screen.FiguresKey(
            snapshotRevision: revision, demoMode: demo, staleDays: staleDays,
            warningDays: warningDays, hourBucket: hour)
    }

    func testFiguresMatchTheSnapshotsOwnCalculations() {
        let snapshot = DeviceInventorySnapshot(
            devices: fleet(50), patchTitles: [], sourceFiles: [], warnings: [],
            generatedAt: "", generatedDate: nil, isDemo: false)
        let now = Date()
        let built = Screen.Figures(snapshot: snapshot, rule: rule, warningDays: 90, now: now)
        XCTAssertEqual(built.patchIssueCount, snapshot.patchIssueCount)
        XCTAssertEqual(built.osDistribution, snapshot.osDistribution)
        XCTAssertEqual(built.fileVaultPercent, snapshot.fileVaultPercent)
        XCTAssertEqual(built.staleCount, snapshot.staleCount(rule, now: now))
        XCTAssertEqual(built.securityGapCount, snapshot.securityGapCount)
    }

    /// Another snapshot's figures are never drawn beside this one (L104).
    func testFiguresOfAnotherSnapshotOrModeAreNotShown() {
        let figures = Screen.Figures(
            snapshot: .empty, rule: rule, warningDays: 90, now: Date())
        let state = Screen.FiguresState(key: figuresKey(), figures: figures)
        XCTAssertNil(Screen.figuresToShow(state, for: figuresKey(revision: 2)).figures)
        XCTAssertNil(Screen.figuresToShow(state, for: figuresKey(demo: true)).figures)
        XCTAssertNil(Screen.figuresToShow(nil, for: figuresKey()).figures)
        let same = Screen.figuresToShow(state, for: figuresKey())
        XCTAssertNotNil(same.figures)
        XCTAssertTrue(same.ruleCurrent)
    }

    /// A new stale window, hour or warning window keeps the snapshot's figures on screen but
    /// marks the rule-dependent ones (the stale count) not current until the rebuild lands.
    func testARuleHourOrWarningChangeKeepsTheFiguresButNotAsCurrent() {
        let figures = Screen.Figures(
            snapshot: .empty, rule: rule, warningDays: 90, now: Date())
        let state = Screen.FiguresState(key: figuresKey(), figures: figures)
        for moved in [figuresKey(staleDays: 60), figuresKey(hour: 490_001),
                      figuresKey(warningDays: 30)] {
            let shown = Screen.figuresToShow(state, for: moved)
            XCTAssertNotNil(shown.figures, "\(moved)")
            XCTAssertFalse(shown.ruleCurrent, "\(moved)")
        }
    }

    /// Only the Management filter reads the figures, so only its rows are keyed on them.
    func testOnlyTheManagementFilterIsKeyedOnTheFigures() {
        let state = Screen.FiguresState(
            key: figuresKey(),
            figures: Screen.Figures(snapshot: .empty, rule: rule, warningDays: 90, now: Date()))
        XCTAssertEqual(Screen.managementKey(filter: .management, state: state), figuresKey())
        for filter in Screen.DeviceFilter.allCases where filter != .management {
            XCTAssertNil(Screen.managementKey(filter: filter, state: state), "\(filter)")
        }
        XCTAssertNil(Screen.managementKey(filter: .management, state: nil))
    }

    func testARiskIsRatedOncePerDataAndRatedAgainWhenTheDataMoves() {
        let cache = Screen.ListCache()
        let device = fleet(1)[0]
        var rated = 0
        func read(_ key: Screen.DataKey) {
            _ = cache.risk(of: device, key: key) { rated += 1; return risk(device) }
        }
        let key = listKey().data
        (0..<5).forEach { _ in read(key) }
        XCTAssertEqual(rated, 1)
        read(listKey(revision: 1).data)
        XCTAssertEqual(rated, 2)
        read(listKey(staleDays: 60).data)
        XCTAssertEqual(rated, 3, "the stale window is a factor of the rating")
    }

    func testListLookupFindsTheSelectedRowAndTheFirstOtherwise() {
        let devices = fleet(5)
        let list = Screen.DerivedList(
            rows: cachedRows(devices, query: "", osFilter: nil, filter: .all, sortOrder: sorts))
        XCTAssertEqual(list.device(withID: "serial:C3")?.serial, "C3")
        XCTAssertNil(list.device(withID: "serial:nope"))
        XCTAssertNil(list.device(withID: nil))
        XCTAssertEqual(list.devices.count, 5)
    }

    // MARK: - Measurement

    /// Before: a redraw ran the filter and sort about eight times (the header, the filter
    /// strip, the table, its overlay, the detail panel). After: once per input change. The
    /// times are printed for the report; the assertions are the build counts.
    func testTimingOfARedrawBurstOn200Records() {
        let devices = fleet(200)
        let passesPerRedraw = 8
        let redraws = 5
        let clock = ContinuousClock()
        // The Priority filter sorted by risk rates every Mac; All sorted by name rates none.
        let cases: [(String, Screen.DeviceFilter, String, KeyPathComparator<DeviceSortRow>)] = [
            ("priority/risk", .priorityAction, "mac", KeyPathComparator(\DeviceSortRow.riskScore, order: .reverse)),
            ("all/name", .all, "", KeyPathComparator(\DeviceSortRow.device.displayName)),
        ]
        for (label, filter, query, sort) in cases {
            let before = clock.measure {
                for _ in 0..<(redraws * passesPerRedraw) {
                    _ = legacyRows(devices, query: query, osFilter: nil, filter: filter, sortOrder: [sort])
                }
            }
            let cache = Screen.ListCache()
            let key = listKey(query: query, filter: filter, sort: sort)
            let after = clock.measure {
                for _ in 0..<(redraws * passesPerRedraw) {
                    _ = cache.list(for: key) {
                        Screen.buildRows(
                            devices: devices, query: query, osFilter: nil, filter: filter,
                            sortOrder: [sort], policy: policy, staleRule: rule, contactGapDays: 14, now: Date(),
                            searchableText: { cache.searchableText(of: $0, key: key.data) },
                            risk: { device in
                                cache.risk(of: device, key: key.data) { self.risk(device) }
                            })
                    }
                }
            }
            XCTAssertEqual(cache.listBuilds, 1)
            print("[6.5 timing] \(label), \(redraws) redraws x \(passesPerRedraw) passes, "
                  + "200 records: before \(before), after \(after)")
        }
    }

    func testTheKeyChangesWhenTheCertWarningWindowChanges() {
        XCTAssertNotEqual(listKey(warningDays: 90), listKey(warningDays: 30))
        XCTAssertEqual(listKey(warningDays: 90), listKey(warningDays: 90))
    }
}
