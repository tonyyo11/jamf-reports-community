import XCTest
@testable import JamfReports

/// Fleet's store-backed cards: each row's count is its own query over the store's devices, and
/// the rows agree with the calculators the Mobile and School screens use.
@MainActor
final class FleetCountsTests: XCTestCase {
    private func device(
        _ key: String, _ platform: DevicePlatform = .iPadOS,
        managed: Bool?, supervised: Bool?, method: String? = nil
    ) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: platform == .macOS ? .jamfProComputer : .jamfProMobile,
            platform: platform, name: key, enrollmentMethod: method, sourceID: key,
            collected: Date())
        device.readings[.managed] = FleetDevice.onOff(managed)
        device.readings[.supervised] = FleetDevice.onOff(supervised)
        return device
    }

    private func counts(_ rows: [FleetCountRow]) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.count) })
    }

    func testSupervisionFollowsTheRoleRuleOnMobileOnly() {
        let devices = [
            device("a", managed: true, supervised: true),
            device("b", managed: true, supervised: false),
            device("c", managed: false, supervised: true),
            device("d", managed: false, supervised: nil),
            device("e", managed: nil, supervised: true),
            device("f", managed: true, supervised: nil),
            device("mac", .macOS, managed: true, supervised: true),
        ]
        let rows = FleetCounts.supervisionRows(devices)
        XCTAssertEqual(counts(rows), [
            "Supervised": 1, "Unsupervised": 1, "Unknown": 2,
            "Unmanaged": 2,
        ], "unmanaged wins over a supervised flag; unmanaged with supervision not reported "
            + "counts only as Unmanaged; the Mac is left out")
        XCTAssertEqual(rows.map(\.count).reduce(0, +), 6, "the rows sum to the mobile devices")
        for row in rows {
            XCTAssertEqual(row.query?.apply(to: devices, resolved: .none).total, row.count)
            XCTAssertEqual(row.query?.shown?.count, row.count)
        }
    }

    func testTheScopeLeavesUnmanagedMobileDevicesOutOfEveryRowAndItsLink() {
        let scope = FleetScope(excludesUnmanaged: true)
        let devices = [
            device("a", managed: true, supervised: true, method: "Institutional"),
            device("b", managed: true, supervised: false, method: "Institutional"),
            device("c", managed: false, supervised: true, method: "Institutional"),
            device("d", managed: false, supervised: nil),
            device("e", managed: nil, supervised: true),
        ]
        let rows = FleetCounts.supervisionRows(devices, scope: scope)
        XCTAssertEqual(counts(rows), ["Supervised": 1, "Unsupervised": 1, "Unknown": 1],
                       "the Unmanaged row is dropped and no unmanaged device is in another")
        for row in rows {
            XCTAssertEqual(row.query?.apply(to: devices, resolved: .none).total, row.count,
                           "a row's link lists what it counts")
        }
        let card = FleetCounts(devices: devices, isSchool: false, scope: scope)
        guard case .rows(let enrollment, let total)? = card.enrollment else {
            return XCTFail("no enrollment card")
        }
        XCTAssertEqual(total, 3)
        XCTAssertEqual(enrollment.map(\.count), [2, 1], "Institutional 2 and one reporting none")
        XCTAssertEqual(
            FleetCounts(devices: devices, isSchool: false).enrollment.map { card -> Int in
                if case .rows(_, let total) = card { total } else { 0 }
            }, 5)
    }

    func testEnrollmentRowsLinkOnTheRawValueForMobileOnly() {
        let devices = [
            device("a", managed: true, supervised: true, method: "Institutional"),
            device("b", managed: true, supervised: true, method: "Institutional"),
            device("c", managed: true, supervised: false, method: "UserEnrollment"),
            device("mac", .macOS, managed: true, supervised: nil, method: "Institutional"),
        ]
        let rows = FleetCounts.enrollmentRows(devices)
        XCTAssertEqual(rows.map(\.id), ["Institutional", "UserEnrollment"])
        XCTAssertEqual(rows.map(\.count), [2, 1], "the Mac with the same value is left out")
        XCTAssertEqual(rows.first?.label, "ADE / Institutional")
        XCTAssertEqual(rows.first?.query?.predicates, [.field(.enrollmentMethod, "Institutional")])
    }

    /// Devices reporting no method get an unlinked row that says why, so the rows add up to the
    /// mobile devices the card's shares divide by.
    func testEnrollmentRowsCountTheDevicesReportingNoMethod() throws {
        let devices = [
            device("a", managed: true, supervised: true, method: "Institutional"),
            device("b", managed: true, supervised: true),
            device("c", managed: true, supervised: true),
            device("mac", .macOS, managed: true, supervised: nil),
        ]
        let rows = FleetCounts.enrollmentRows(devices)
        XCTAssertEqual(rows.map(\.count), [1, 2])
        let missing = try XCTUnwrap(rows.last)
        XCTAssertEqual(missing.label, "Not reported")
        XCTAssertNil(missing.query)
        XCTAssertEqual(missing.help, .enrollmentNotReported)
        guard case .rows(let cardRows, let total)? = FleetCounts(
            devices: devices, isSchool: false).enrollment else { return XCTFail("no card") }
        XCTAssertEqual(cardRows.map(\.count).reduce(0, +), total)
        XCTAssertEqual(total, 3)
    }

    func testEncryptionCountsOnOffAndNotReportedAndSaysWhenNotCollected() {
        var on = device("on", .macOS, managed: true, supervised: nil)
        on.readings[.fileVault] = .value(FleetDevice.on)
        var off = device("off", .macOS, managed: true, supervised: nil)
        off.readings[.fileVault] = .value(FleetDevice.off)
        var silent = device("silent", .macOS, managed: true, supervised: nil)
        silent.readings[.fileVault] = .notReported
        let ipad = device("ipad", managed: true, supervised: true)
        guard case .rows(let rows, let total)? = FleetCounts(
            devices: [on, off, silent, ipad], isSchool: false).fileVault else {
            return XCTFail("Macs give FileVault rows")
        }
        XCTAssertEqual(rows.map(\.count), [1, 1, 1])
        XCTAssertEqual(total, 3, "Macs only")

        var unread = on
        unread.readings[.fileVault] = .notCollected(.neverCollected)
        guard case .notCollected(let line)? = FleetCounts(
            devices: [unread], isSchool: false).fileVault else {
            return XCTFail("a fact no Mac holds says so")
        }
        XCTAssertTrue(line.contains("never collected"), line)
        XCTAssertNil(FleetCounts(devices: [ipad], isSchool: false).fileVault, "no Macs, no card")
    }

    func testSchoolSupervisedLeavesOutAnUnmanagedSupervisedDevice() throws {
        let devices = [
            device("a", managed: true, supervised: true),
            device("b", managed: false, supervised: true),
            device("c", managed: true, supervised: false),
            device("d", managed: nil, supervised: nil),
        ]
        let school = try XCTUnwrap(FleetCounts(devices: devices, isSchool: true).school)
        XCTAssertEqual(school.managed.count, 2)
        XCTAssertEqual(school.managedReporting, 3)
        XCTAssertEqual(school.supervised.count, 1)
        XCTAssertEqual(school.supervisedReporting, 2, "managed devices reporting supervision")
        XCTAssertNil(FleetCounts(devices: devices, isSchool: true).supervision)
    }

    func testTheSchoolTilesStayWholeFleetUnderTheScopeAndSayWhenItIsOn() throws {
        let devices = [
            device("a", managed: true, supervised: true),
            device("b", managed: false, supervised: true),
            device("c", managed: true, supervised: false),
        ]
        let scope = FleetScope(excludesUnmanaged: true)
        let on = FleetCounts(devices: devices, isSchool: true, scope: scope)
        let off = FleetCounts(devices: devices, isSchool: true)
        XCTAssertEqual(on.school, off.school, "a kept device is managed, so scoping would empty them")
        XCTAssertTrue(on.schoolWholeFleet)
        XCTAssertFalse(off.schoolWholeFleet)
        XCTAssertFalse(FleetCounts(devices: devices, isSchool: false, scope: scope).schoolWholeFleet)
    }

    /// The bar with two platforms or more; one platform shows Macs, or every device when the
    /// fleet has no Mac, never "Macs 0". Jamf School summaries count Macs the same way.
    func testTheTotalTileShowsTheBarOrTheOnePlatform() throws {
        func summary(_ macs: Int, _ mobile: Int?, _ forms: String) throws -> DailySummary {
            let mobileJSON = mobile.map { #","mobileDeviceCount":\#($0)"# } ?? ""
            let json = #"{"date":"2026-10-18","totalDevices":\#(macs),"source":"jamf-cli""#
                + mobileJSON + #","mobileFormFactorCounts":{\#(forms)}}"#
            return try JSONDecoder().decode(DailySummary.self, from: Data(json.utf8))
        }
        let mixed = FleetView.totalTile(try summary(10, 5, #""iPad":5"#))
        XCTAssertEqual(mixed.label, "Devices")
        XCTAssertEqual(mixed.count, 15)
        XCTAssertEqual(mixed.query.platforms, [])
        XCTAssertEqual(mixed.query.shown, ShownFigure(count: 15, figure: .fleet))
        XCTAssertEqual(mixed.breakdown?.segments.map(\.key), ["Mac", "iPad"])

        let macs = FleetView.totalTile(try summary(10, nil, ""))
        XCTAssertNil(macs.breakdown)
        XCTAssertEqual(macs.label, "Macs")
        XCTAssertEqual(macs.query.platforms, [.macOS])
        XCTAssertEqual(macs.query.shown, ShownFigure(count: 10, figure: .fleet))

        let ipads = FleetView.totalTile(try summary(0, 5, #""iPad":5"#))
        XCTAssertNil(ipads.breakdown)
        XCTAssertEqual(ipads.label, "Devices")
        XCTAssertEqual(ipads.count, 5)
        XCTAssertEqual(ipads.query.platforms, [])
    }

    func testUnreadableSourcesAreNamedAndSchoolTilesWaitForDevices() {
        let counts = FleetCounts(devices: [], isSchool: true,
                                 unreadable: [.jamfSchool: "bad JSON"])
        XCTAssertNil(counts.school, "no School device, no tiles")
        XCTAssertEqual(counts.unreadable, ["Jamf School devices could not be read: bad JSON"])
        XCTAssertEqual(FleetCounts(devices: [], isSchool: false).unreadable, [])
    }

    /// The light list row reports nothing: every device is Unknown, and enrollment shows only
    /// its unlinked Not reported row.
    func testLightMobileRowsAreUnknownWithNoEnrollmentMethod() {
        let devices = (0..<3).map { device("l\($0)", managed: nil, supervised: nil) }
        let fleet = FleetCounts(devices: devices, isSchool: false)
        guard case .rows(let rows, let total)? = fleet.supervision else {
            return XCTFail("light rows still give the supervision card")
        }
        XCTAssertEqual(counts(rows)["Unknown"], 3)
        XCTAssertEqual(total, 3)
        XCTAssertEqual(fleet.enrollment, .rows([FleetCountRow(
            unlinked: "notReported", label: "Not reported", count: 3,
            help: .enrollmentNotReported)], total: 3))
    }

    func testMobileCardsSayWhenAFactWasNotCollected() {
        var unread = device("u", managed: true, supervised: true)
        unread.readings[.managed] = .notCollected(.neverCollected)
        unread.readings[.dataProtection] = .notCollected(.turnedOff)
        let counts = FleetCounts(devices: [unread], isSchool: false)
        guard case .notCollected? = counts.supervision,
              case .notCollected(let line)? = counts.dataProtection else {
            return XCTFail("a fact no mobile device holds says so")
        }
        XCTAssertTrue(line.contains("turned off"), line)
    }

    func testDataProtectionCountsMobileDevicesOnly() {
        var on = device("on", managed: true, supervised: true)
        on.readings[.dataProtection] = .value(FleetDevice.on)
        var off = device("off", managed: true, supervised: true)
        off.readings[.dataProtection] = .value(FleetDevice.off)
        var mac = device("mac", .macOS, managed: true, supervised: nil)
        mac.readings[.dataProtection] = .value(FleetDevice.on)
        guard case .rows(let rows, let total)? = FleetCounts(
            devices: [on, off, mac], isSchool: false).dataProtection else {
            return XCTFail("mobile devices give data protection rows")
        }
        XCTAssertEqual(counts(rows), ["on": 1, "off": 1, "notReported": 0])
        XCTAssertEqual(total, 2)
    }

    /// Counts worked out for an earlier load never show: a workspace switch clears the store and
    /// raises its revision.
    func testCountsShowOnlyForTheStoresCurrentDevices() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: Self.rules, demoMode: true, products: .demo)
        let counts = (revision: store.revision,
                      value: FleetCounts(devices: store.devices, isSchool: false))
        XCTAssertNotNil(FleetCounts.current(counts, revision: store.revision,
                                            loaded: store.state == .loaded))
        XCTAssertNil(FleetCounts.current(counts, revision: store.revision, loaded: false))
        store.clear()
        XCTAssertNil(FleetCounts.current(counts, revision: store.revision,
                                         loaded: store.state == .loaded))
        XCTAssertNil(FleetCounts.current(nil, revision: store.revision, loaded: true))
    }

    // MARK: - Parity with the screens' own calculators, through the real store

    func testDemoMobileRowsMatchTheMobileScreen() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: Self.rules, demoMode: true,
                         products: .demo)
        let snapshot = DemoData.makeDemoSnapshot()
        let supervision = counts(FleetCounts.supervisionRows(store.devices))
        XCTAssertEqual(Set(supervision.keys),
                       Set(MobileFleetService.SupervisionRole.allCases.map(\.rawValue)))
        let breakdown = Dictionary(uniqueKeysWithValues: snapshot.supervisionBreakdown.map {
            ($0.role.rawValue, $0.count) })
        for role in MobileFleetService.SupervisionRole.allCases {
            XCTAssertEqual(supervision[role.rawValue], breakdown[role.rawValue] ?? 0, role.label)
        }
        let enrollment = FleetCounts.enrollmentRows(store.devices)
            .map { (method: $0.label, count: $0.count) }
        XCTAssertEqual(enrollment.map(\.method), snapshot.enrollmentMethodDistribution.map(\.method))
        XCTAssertEqual(enrollment.map(\.count), snapshot.enrollmentMethodDistribution.map(\.count))
    }

    func testDemoSchoolRowsMatchTheSchoolTiles() async throws {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: Self.rules, demoMode: true,
                         products: DemoData.environmentProducts(for: DemoData.schoolWorkspace))
        let school = try XCTUnwrap(FleetCounts(devices: store.devices, isSchool: true).school)
        let values = SchoolTileValues.make(
            snapshot: DemoData.schoolSnapshot, staleDays: 30, now: DemoData.referenceDate)
        func opened(_ filter: SchoolDeviceFilter) -> Int {
            values.query(filter).apply(to: store.devices, resolved: .none).total
        }
        XCTAssertEqual(school.managed.count, opened(.managed))
        XCTAssertEqual(school.supervised.count, opened(.supervised))
    }

    private static let rules = DeviceRules(
        staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
        certWarningDays: 30, diskLevels: .defaults, securityAgent: nil)

    /// Every source unreadable leaves the store loaded with no devices: Fleet draws the warning
    /// lines and no store card. An unreadable data folder names no source, so its one reason
    /// is the line.
    func testEveryUnreadableSourceStillSaysWhy() {
        let sources = FleetCounts(devices: [], isSchool: false, unreadable: [
            .jamfProComputer: "bad", .jamfProMobile: "worse",
        ])
        XCTAssertEqual(sources.unreadable, ["Jamf Pro computers could not be read: bad",
                                            "Jamf Pro mobile devices could not be read: worse"])
        XCTAssertNil(sources.fileVault)
        XCTAssertNil(sources.supervision)
        let folder = FleetCounts(devices: [], isSchool: true, notCollected: Dictionary(
            uniqueKeysWithValues: DeviceFact.allCases.map { ($0, .unreadable("No folder")) }))
        XCTAssertEqual(folder.unreadable, ["No folder"])
        XCTAssertNil(folder.school)
        let mixed = FleetCounts(devices: [], isSchool: false, unreadable: [.jamfSchool: "gone"],
                                notCollected: Dictionary(uniqueKeysWithValues: DeviceFact.allCases
                                    .map { ($0, .unreadable("No folder")) }))
        XCTAssertEqual(mixed.unreadable,
                       ["Jamf School devices could not be read: gone", "No folder"])
        XCTAssertTrue(FleetCounts(devices: [], isSchool: false,
                                  notCollected: [.patchFailures: .unreadable("x")])
            .unreadable.isEmpty, "one unreadable fact is the Devices list's line, not Fleet's")
    }

    /// Each platform bar segment opens its platforms with its count as Fleet's figure; Other
    /// reports no platform the list filters by, so it opens nothing.
    func testPlatformBarSegmentsOpenTheirPlatforms() {
        typealias Segment = DevicePlatformBreakdown.Segment
        let expected: [String: Set<DevicePlatform>?] = [
            "Mac": [.macOS], "iPad": [.iPadOS], "iPhone": [.iOS], "Apple TV": [.tvOS],
            "Vision Pro": [.visionOS], "Mobile": DevicePlatform.mobile, "Other": nil,
        ]
        XCTAssertEqual(Set(expected.keys), Set(DevicePlatformBreakdown.order))
        for (key, platforms) in expected {
            let query = FleetView.segmentQuery(Segment(key: key, count: 7), isSchool: false)
            XCTAssertEqual(query, platforms.map {
                DeviceQuery(platforms: $0, shown: ShownFigure(count: 7, figure: .fleet))
            }, key)
        }
    }

    /// A Jamf School summary leaves out devices of no known platform, so its mobile links do.
    func testSchoolMobileLinksLeaveOutUnknownPlatforms() {
        let segment = DevicePlatformBreakdown.Segment(key: "Mobile", count: 50)
        XCTAssertEqual(FleetView.segmentQuery(segment, isSchool: true)?.platforms,
                       DevicePlatform.mobile.subtracting([.unknown]))
        XCTAssertEqual(FleetView.segmentQuery(segment, isSchool: false)?.platforms,
                       DevicePlatform.mobile)
        let summary = DailySummary(
            date: "2026-11-12", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            lastSeenBuckets: LastSeenBuckets(computers: nil, mobile: .init(underOneDay: 50)))
        XCTAssertEqual(FleetDeviceMapTile.tiles(summary, isSchool: true).first?.rows.first?
            .query.platforms, DevicePlatform.mobile.subtracting([.unknown]))
        var ipad = FleetDevice(key: "i", source: .jamfSchool, platform: .iPadOS, name: "i",
                               sourceID: "i", collected: Date())
        ipad.staleAge = .days(0)
        var other = ipad
        (other.key, other.platform) = ("u", .unknown)
        let query = DeviceQuery(platforms: DevicePlatform.mobile(school: true),
                                predicates: [.ageBand(overDays: Int.min, upToDays: 0)])
        XCTAssertEqual(query.apply(to: [ipad, other], resolved: .none).total, 1)
        XCTAssertTrue(DevicePlatform.isMobile(query.platforms))
        XCTAssertTrue(DevicePlatform.isMobile(DevicePlatform.mobile))
        XCTAssertFalse(DevicePlatform.isMobile([.iPadOS]))
        XCTAssertTrue(DeviceListText.filters(
            query, rule: StaleRule(days: 30), sources: [], asOf: nil).hasPrefix("Mobile"),
            "the School mobile set reads Mobile, not five platform names")
    }
}
