import XCTest
@testable import JamfReports

final class DeviceQueryTests: XCTestCase {
    private func device(
        _ key: String, _ platform: DevicePlatform = .macOS, name: String? = nil,
        age: StaleAge? = nil, department: String? = nil, reasons: [AttentionReason] = [],
        fileVault: Reading<String>? = nil
    ) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: platform == .macOS ? .jamfProComputer : .jamfProMobile,
            platform: platform, name: name ?? key, sourceID: key, collected: Date())
        device.staleAge = age
        device.groups.department = department
        device.reasons = reasons
        if let fileVault { device.readings[.fileVault] = fileVault }
        return device
    }

    func testPredicatesPlatformsAndSearchCombine() {
        let devices = [
            device("a", age: .days(40), reasons: [.stale]),
            device("b", .iPadOS, age: .days(40), reasons: [.stale]),
            device("c", age: .days(10)),
            device("d", age: .never, reasons: [.stale]),
            device("e"),
        ]
        func keys(_ query: DeviceQuery) -> [String] {
            query.apply(to: devices, resolved: .none).rows.map(\.key)
        }
        XCTAssertEqual(keys(DeviceQuery(predicates: [.needsAttention])), ["a", "b", "d"])
        XCTAssertEqual(keys(DeviceQuery(platforms: [.macOS], predicates: [.reason(.stale)])),
                       ["a", "d"])
        XCTAssertEqual(keys(DeviceQuery(predicates: [.ageBand(overDays: 30, upToDays: 90)])),
                       ["a", "b"], "no age matches no band")
        XCTAssertEqual(keys(DeviceQuery(predicates: [.ageBand(overDays: 180, upToDays: nil)])),
                       ["d"], "never contacted is the oldest band")
        XCTAssertEqual(keys(DeviceQuery(predicates: [.anyOf([.reason(.stale), .ageBand(
            overDays: -1, upToDays: 30)])], search: "C")), ["c"])
    }

    func testSearchIgnoresAccentsOnBothSides() {
        let devices = [device("a", name: "René's Mac"), device("b", name: "Zoe")]
        func keys(_ search: String) -> [String] {
            DeviceQuery(search: search).apply(to: devices, resolved: .none).rows.map(\.key)
        }
        XCTAssertEqual(keys("rene"), ["a"])
        XCTAssertEqual(keys("Zoë"), ["b"])
        XCTAssertEqual(DeviceQuery(search: "RENE").count(in: devices, resolved: .none), 1)
    }

    /// Fleet's last-seen bands: never seen apart, the oldest band without it, and under a day
    /// taking in the negative days a future date gives. An open band without the flag still
    /// matches never seen, as the Overview's links expect.
    func testNeverSeenAndFleetsBands() {
        let devices = [
            device("never", age: .never), device("future", age: .days(-2)),
            device("today", age: .days(0)), device("one", age: .days(1)),
            device("six", age: .days(6)), device("seven", age: .days(7)), device("none"),
        ]
        func keys(_ predicate: DevicePredicate) -> [String] {
            DeviceQuery(predicates: [predicate]).apply(to: devices, resolved: .none).rows
                .map(\.key).sorted()
        }
        XCTAssertEqual(keys(.neverSeen), ["never"])
        XCTAssertEqual(keys(.ageBand(overDays: Int.min, upToDays: 0)), ["future", "today"])
        XCTAssertEqual(keys(.ageBand(overDays: 0, upToDays: 6)), ["one", "six"])
        XCTAssertEqual(keys(.ageBand(overDays: 6, upToDays: nil, excludesNever: true)), ["seven"])
        XCTAssertEqual(keys(.ageBand(overDays: 6, upToDays: nil)), ["never", "seven"])
        XCTAssertEqual(keys(.ageBand(overDays: 6, upToDays: nil, excludesNever: false)),
                       ["never", "seven"])
    }

    /// A query saved before `excludesNever` existed decodes with it nil, so its meaning holds.
    func testAnOldSavedBandDecodes() throws {
        let old = #"{"ageBand":{"overDays":30,"upToDays":90}}"#
        XCTAssertEqual(try JSONDecoder().decode(DevicePredicate.self, from: Data(old.utf8)),
                       .ageBand(overDays: 30, upToDays: 90, excludesNever: nil))
        let open = #"{"ageBand":{"overDays":180}}"#
        XCTAssertEqual(try JSONDecoder().decode(DevicePredicate.self, from: Data(open.utf8)),
                       .ageBand(overDays: 180, upToDays: nil))
        for predicate in [DevicePredicate.neverSeen,
                          .ageBand(overDays: 6, upToDays: nil, excludesNever: true)] {
            let data = try JSONEncoder().encode(predicate)
            XCTAssertEqual(try JSONDecoder().decode(DevicePredicate.self, from: data), predicate)
        }
    }

    func testReadingStatesKeepAbsentApart() {
        let devices = [
            device("on", fileVault: .value(FleetDevice.on)),
            device("off", fileVault: .value(FleetDevice.off)),
            device("unreported", fileVault: .notReported),
            device("uncollected", fileVault: .notCollected(.neverCollected)),
            device("none"),
        ]
        func keys(_ state: ReadingState) -> [String] {
            DeviceQuery(predicates: [.reading(.fileVault, state)])
                .apply(to: devices, resolved: .none).rows.map(\.key)
        }
        XCTAssertEqual(keys(.off), ["off"])
        XCTAssertEqual(keys(.notReported), ["unreported"])
        XCTAssertEqual(keys(.notCollected), ["uncollected"])
        let counts = [device("p", fileVault: .value("3")), device("q", fileVault: .value("0"))]
        XCTAssertEqual(DeviceQuery(predicates: [.reading(.fileVault, .some)])
            .apply(to: counts, resolved: .none).rows.map(\.key), ["p"])
    }

    func testResolvedSetsMatchNothingUntilResolved() {
        let devices = [device("a"), device("b")]
        let stamps = EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)
        let query = DeviceQuery(predicates: [.noPrestage(stamps)])
        XCTAssertTrue(query.apply(to: devices, resolved: .none).rows.isEmpty)
        XCTAssertEqual(query.apply(to: devices, resolved: .init(noPrestageKeys: ["b"]))
            .rows.map(\.key), ["b"])
    }

    func testGroupsPutNotSetLastAndOfferOnlyVaryingFields() throws {
        let devices = [
            device("a", department: "Sales"), device("b"), device("c", department: "Finance"),
        ]
        let result = DeviceQuery(group: .department).apply(to: devices, resolved: .none)
        XCTAssertEqual(try XCTUnwrap(result.groups).map(\.name), ["Finance", "Sales", ""])
        XCTAssertEqual(result.groups?.map(\.rows.count), [1, 1, 1])
        XCTAssertEqual(DeviceQuery.offeredGroupFields(in: devices), [.department])
        XCTAssertEqual(DeviceQuery.offeredGroupFields(in: [device("x", department: "A")]), [])
    }

    /// Jamf's own "None" site and a missing site field are one "Not set" group, and "None" is
    /// not a second site for the Group by control to offer.
    func testJamfNoneSiteIsNotSet() throws {
        var record = DeviceInventoryRecord.empty(id: "1", source: "test")
        record.site = " None "
        let converted = FleetDeviceConverters.device(
            mac: record, collected: Date(), policy: .default, patchCollected: false)
        XCTAssertNil(converted.groups.site)
        var east = device("east"); east.groups = DeviceGroups(site: "East")
        var none = device("none"); none.groups = DeviceGroups(site: "None")
        let unset = device("unset")
        let devices = [east, none, unset]
        let result = DeviceQuery(group: .site).apply(to: devices, resolved: .none)
        XCTAssertEqual(try XCTUnwrap(result.groups).map(\.name), ["East", ""])
        XCTAssertEqual(result.groups?.map(\.rows.count), [1, 2])
        XCTAssertEqual(DeviceQuery.offeredGroupFields(in: [none, unset]), [],
                       "only None and unset: no site to group by")
        XCTAssertEqual(DeviceGroups(site: "None Of Them").site, "None Of Them")
    }

    /// A reason whose issues-block figure is over its level groups and sorts first; each part
    /// keeps the severity order.
    func testAReasonOverItsLevelComesFirst() throws {
        let devices = [device("a", reasons: [.stale]), device("b", reasons: [.noJamfBinary])]
        var resolved = DeviceQueryInputs()
        func groups(_ query: DeviceQuery) -> [String] {
            query.apply(to: devices, resolved: resolved).groups?.map(\.name) ?? []
        }
        func sorted() -> [String] {
            DeviceQuery(sort: DeviceSort(column: DeviceSort.reason, ascending: true))
                .apply(to: devices, resolved: resolved).rows.map(\.key)
        }
        let byReason = DeviceQuery(group: .reason)
        XCTAssertEqual(groups(byReason), ["noJamfBinary", "stale"])
        XCTAssertEqual(sorted(), ["b", "a"])
        resolved.reasonOrder = DeviceRules(
            staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
            certWarningDays: 30, diskLevels: .defaults, overLevel: [.staleMacs]).reasonOrder
        XCTAssertEqual(groups(byReason), ["stale", "noJamfBinary"])
        XCTAssertEqual(sorted(), ["a", "b"])
    }

    func testSortPutsMissingValuesLastBothWays() {
        let devices = [
            device("b", name: "Bravo"), device("n", name: ""), device("a", name: "Alpha"),
        ]
        for ascending in [true, false] {
            let rows = DeviceSort(column: DeviceSort.name, ascending: ascending).sorted(devices)
            XCTAssertEqual(rows.last?.key, "n")
        }
        XCTAssertEqual(DeviceSort(column: DeviceSort.name, ascending: false).sorted(devices)
            .map(\.key), ["b", "a", "n"])
    }

    func testALinkRoundTripsAndABadChangeFilterIsRefused() throws {
        let query = DeviceQuery(platforms: [.iPadOS], predicates: [.reason(.stale)],
                                group: .reason, shown: ShownFigure(count: 4, figure: .staleMacs))
        let info = query.navigationUserInfo()
        XCTAssertEqual(info["tab"] as? String, Tab.devices.rawValue)
        XCTAssertEqual(DeviceQuery(userInfo: info), query)
        XCTAssertNil(DeviceQuery(userInfo: ["tab": Tab.devices.rawValue]))
        XCTAssertNil(DeviceQuery(userInfo: [DeviceQuery.userInfoKey: "{not json"]))

        let good = ChangeFilter(kind: .joined, currentStamp: "20261019T080000",
                                baselineStamp: "20261012T080000")
        let linked = DeviceQuery(predicates: [.anyOf([.change(good)])])
        XCTAssertEqual(DeviceQuery(userInfo: linked.navigationUserInfo()), linked)
        var bad = good
        bad.baselineStamp = "../../secrets"
        let planted = DeviceQuery(predicates: [.anyOf([.change(bad)])]).navigationUserInfo()
        XCTAssertNil(DeviceQuery(userInfo: planted), "a stamp that is not a stamp is refused")
    }

    /// Risk sorts by level, then score within the level; a Mac with no rating sorts last.
    func testRiskSortsByLevelThenScore() {
        func rated(_ key: String, _ level: DeviceRisk.Level?, _ score: Int?) -> FleetDevice {
            var mac = device(key)
            mac.riskLevel = level
            mac.riskScore = score
            return mac
        }
        let devices = [rated("low", .low, 5), rated("none", nil, nil), rated("crit", .critical, 30),
                       rated("high2", .high, 22), rated("high1", .high, 18), rated("med", .medium, nil)]
        func order(_ ascending: Bool) -> [String] {
            DeviceSort(column: DeviceSort.risk, ascending: ascending).sorted(devices).map(\.key)
        }
        XCTAssertEqual(order(false), ["crit", "high2", "high1", "med", "low", "none"])
        XCTAssertEqual(order(true), ["low", "med", "high1", "high2", "crit", "none"])
    }

    /// A "nan" reading parses as a number that equals nothing; it sorts last, either way, and
    /// the readings around it keep a strict order.
    func testANotANumberFactReadingSortsLastInBothDirections() {
        let devices = [
            device("two", fileVault: .value("2")), device("nan", fileVault: .value("nan")),
            device("one", fileVault: .value("1")),
        ]
        func order(_ ascending: Bool) -> [String] {
            DeviceSort(column: DeviceFact.fileVault.rawValue, ascending: ascending)
                .sorted(devices).map(\.key)
        }
        XCTAssertEqual(order(true), ["one", "two", "nan"])
        XCTAssertEqual(order(false), ["two", "one", "nan"])
    }

    /// Same level and score keep name order, whichever way risk sorts.
    func testEqualRisksKeepNameOrder() {
        func rated(_ key: String, _ level: DeviceRisk.Level, _ score: Int) -> FleetDevice {
            var mac = device(key)
            mac.riskLevel = level
            mac.riskScore = score
            return mac
        }
        let devices = [rated("c", .high, 22), rated("d", .low, 0), rated("b", .high, 22),
                       rated("a", .high, 22), rated("z", .high, 12)]
        for ascending in [false, true] {
            let order = DeviceSort(column: DeviceSort.risk, ascending: ascending)
                .sorted(devices).map(\.key)
            XCTAssertEqual(order, ascending ? ["d", "z", "a", "b", "c"] : ["a", "b", "c", "z", "d"])
        }
    }

    /// Oldest contact first; a Mac with no date sorts last, ascending or not.
    func testLastContactSortsByDateAndAMissingDateLast() {
        func seen(_ key: String, daysAgo: Int?) -> FleetDevice {
            var mac = device(key)
            mac.lastContact = daysAgo.map {
                LastContact(date: Date(timeIntervalSince1970: 1_800_000_000 - Double($0) * 86_400),
                            kind: .checkIn)
            }
            return mac
        }
        let devices = [seen("old", daysAgo: 90), seen("never", daysAgo: nil),
                       seen("today", daysAgo: 0), seen("mid", daysAgo: 7)]
        func order(_ ascending: Bool) -> [String] {
            DeviceSort(column: DeviceSort.lastContact, ascending: ascending)
                .sorted(devices).map(\.key)
        }
        XCTAssertEqual(order(true), ["old", "mid", "today", "never"])
        XCTAssertEqual(order(false), ["today", "mid", "old", "never"])
    }

    func testPatchSortsByFailureCountWithTiesInNameOrder() {
        func patched(_ key: String, _ failures: Int) -> FleetDevice {
            var mac = device(key)
            mac.readings[.patchFailures] = .value("\(failures)")
            return mac
        }
        let devices = [patched("b", 2), patched("c", 0), patched("a", 2), patched("d", 5)]
        func order(_ ascending: Bool) -> [String] {
            DeviceSort(column: DeviceFact.patchFailures.rawValue, ascending: ascending)
                .sorted(devices).map(\.key)
        }
        XCTAssertEqual(order(true), ["c", "a", "b", "d"])
        XCTAssertEqual(order(false), ["d", "a", "b", "c"])
    }

    /// A request is held only for a navigation to Devices, so a stale one cannot apply to a
    /// later visit.
    func testAQueryRidesOnlyANavigationToDevices() {
        let carried = DeviceQuery(predicates: [.reason(.jailbroken)])
        let info = carried.navigationUserInfo()
        XCTAssertEqual(DeviceQuery.pending(from: info, destination: .devices), carried)
        XCTAssertNil(DeviceQuery.pending(from: info, destination: .overview))
        XCTAssertNil(DeviceQuery.pending(from: ["tab": Tab.devices.rawValue], destination: .devices),
                     "a plain visit keeps the list as it was")
        XCTAssertNil(DeviceQuery.pending(from: nil, destination: .devices))
    }

    func testARefusedLinkIsToldAndAPlainVisitIsNot() {
        var bad = DeviceQuery(predicates: [.change(ChangeFilter(
            kind: .joined, currentStamp: "../x", baselineStamp: "20261012T080000"))])
            .navigationUserInfo()
        XCTAssertNil(DeviceQuery.pending(from: bad, destination: .devices))
        XCTAssertTrue(DeviceQuery.refusedLink(bad, destination: .devices))
        XCTAssertFalse(DeviceQuery.refusedLink(bad, destination: .audit))
        bad[DeviceQuery.userInfoKey] = "{not json"
        XCTAssertTrue(DeviceQuery.refusedLink(bad, destination: .devices))
        XCTAssertFalse(DeviceQuery.refusedLink(
            DeviceQuery().navigationUserInfo(), destination: .devices))
        XCTAssertFalse(DeviceQuery.refusedLink(["tab": "devices"], destination: .devices))
    }

    // MARK: - Layer state and the Security Cloud risk field

    private func layered(
        _ key: String, protect: LayerState? = nil, securityCloud: LayerState? = nil,
        risk: String? = nil
    ) -> FleetDevice {
        var device = device(key)
        if let protect { device.layers[.protect] = protect }
        if let securityCloud { device.layers[.securityCloud] = securityCloud }
        if let risk { device.securityCloud = SecurityCloudFacts(riskCategory: risk) }
        return device
    }

    private func keys(_ predicate: DevicePredicate, in devices: [FleetDevice]) -> [String] {
        DeviceQuery(predicates: [predicate]).apply(to: devices, resolved: .none).rows
            .map(\.key).sorted()
    }

    func testLayerStateMatchesEachKind() {
        let devices = [
            layered("record", protect: .record),
            layered("none", protect: .noRecord),
            layered("noid", protect: .noIdentifier),
            layered("many", protect: .ambiguous),
            layered("off", protect: .notCollected(.neverCollected)),
            layered("cloud", securityCloud: .record),
        ]
        XCTAssertEqual(keys(.layerState(.protect, .record), in: devices), ["record"])
        XCTAssertEqual(keys(.layerState(.protect, .noRecord), in: devices), ["none"])
        XCTAssertEqual(keys(.layerState(.protect, .noIdentifier), in: devices), ["noid"])
        XCTAssertEqual(keys(.layerState(.protect, .ambiguous), in: devices), ["many"])
        XCTAssertEqual(keys(.layerState(.protect, .notCollected), in: devices), ["off"],
                       "the kind ignores the reason")
        XCTAssertEqual(keys(.layerState(.securityCloud, .record), in: devices), ["cloud"],
                       "a layer is read from its own entry")
    }

    func testAbsentLayerEntryMatchesNothing() {
        let devices = [device("a"), layered("b", securityCloud: .record)]
        for kind in [LayerState.Kind.record, .noRecord, .noIdentifier, .ambiguous, .notCollected] {
            XCTAssertEqual(keys(.layerState(.protect, kind), in: devices), [], "\(kind)")
        }
    }

    /// `reading(.protectConnection, .notReported)` also holds a paired Mac whose Protect status
    /// is blank; the layer state does not, so a Mac with a record is never "no record".
    func testPairedMacWithBlankProtectStatusIsRecordNotNoRecord() {
        var paired = layered("paired", protect: .record)
        paired.readings[.protectConnection] = .notReported
        XCTAssertEqual(keys(.reading(.protectConnection, .notReported), in: [paired]), ["paired"])
        XCTAssertEqual(keys(.layerState(.protect, .record), in: [paired]), ["paired"])
        XCTAssertEqual(keys(.layerState(.protect, .noRecord), in: [paired]), [])
    }

    func testDeviceWithNoIdentifierIsNotNoRecord() {
        let noID = layered("noid", protect: .noIdentifier, securityCloud: .noIdentifier)
        XCTAssertEqual(keys(.layerState(.protect, .noRecord), in: [noID]), [])
        XCTAssertEqual(keys(.layerState(.securityCloud, .noRecord), in: [noID]), [])
        XCTAssertEqual(keys(.anyOf([.layerState(.protect, .record), .layerState(.protect, .noRecord)]),
                            in: [noID]), [], "it is not among the Macs the layer checked")
    }

    func testLayerStatePredicateRoundTripsThroughCodable() throws {
        let query = DeviceQuery(platforms: [.macOS], predicates: [
            .layerState(.securityCloud, .ambiguous),
            .anyOf([.layerState(.protect, .record), .layerState(.protect, .noRecord)]),
            .field(.securityCloudRisk, "high"),
        ])
        let decoded = try JSONDecoder().decode(DeviceQuery.self, from: JSONEncoder().encode(query))
        XCTAssertEqual(decoded, query)
        XCTAssertEqual(DeviceQuery(userInfo: query.navigationUserInfo()), query)
    }

    /// The text a saved query or a link stores. Pinned by hand: a round trip passes for any
    /// encoding, so it would not catch a renamed case or raw value.
    func testEncodedJSONOfALayerStateQueryIsFixed() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(
            DevicePredicate.layerState(.protect, .noRecord)), as: UTF8.self)
        XCTAssertEqual(json, #"{"layerState":{"_0":"protect","_1":"noRecord"}}"#)
    }

    func testEncodedJSONOfAFieldSecurityCloudRiskQueryIsFixed() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(
            DevicePredicate.field(.securityCloudRisk, "high")), as: UTF8.self)
        XCTAssertEqual(json, #"{"field":{"_0":"securityCloudRisk","_1":"high"}}"#)
    }

    func testSecurityLayerAndLayerStateKindRawValuesAreTheLiteralStrings() {
        XCTAssertEqual(SecurityLayer.protect.rawValue, "protect")
        XCTAssertEqual(SecurityLayer.securityCloud.rawValue, "securityCloud")
        let kinds: [LayerState.Kind: String] = [
            .record: "record", .noRecord: "noRecord", .noIdentifier: "noIdentifier",
            .ambiguous: "ambiguous", .notCollected: "notCollected",
        ]
        for (kind, raw) in kinds { XCTAssertEqual(kind.rawValue, raw) }
        XCTAssertEqual(kinds.count, 5)
        let states: [LayerState] = [
            .record, .noRecord, .noIdentifier, .ambiguous, .notCollected(.turnedOff),
        ]
        XCTAssertEqual(states.map(\.kind.rawValue),
                       ["record", "noRecord", "noIdentifier", "ambiguous", "notCollected"])
    }

    func testSecurityCloudRiskFieldTrimsAndLowercases() {
        let devices = [
            layered("a", risk: " High "), layered("b", risk: "HIGH"), layered("c", risk: "Medium"),
            layered("d", risk: "  "),
        ]
        XCTAssertEqual(DeviceField.securityCloudRisk.value(of: devices[0]), "high")
        XCTAssertEqual(keys(.field(.securityCloudRisk, "high"), in: devices), ["a", "b"])
        XCTAssertEqual(keys(.field(.securityCloudRisk, "medium"), in: devices), ["c"])
        XCTAssertNil(DeviceField.securityCloudRisk.value(of: devices[3]),
                     "a blank category is no category, as the summary's counts read it")
    }

    func testSecurityCloudRiskIsNilWithoutFacts() {
        var noCategory = layered("b")
        noCategory.securityCloud = SecurityCloudFacts()
        XCTAssertNil(DeviceField.securityCloudRisk.value(of: layered("a", securityCloud: .noRecord)))
        XCTAssertNil(DeviceField.securityCloudRisk.value(of: noCategory))
        XCTAssertEqual(keys(.field(.securityCloudRisk, ""), in: [noCategory]), [],
                       "an absent value matches no value, not the empty one")
    }

    /// A count is `apply`'s total for the same query, whatever the predicate, platform or search.
    func testCountEqualsApplyTotalForEveryPredicateCase() {
        var mac = device("a", age: .days(40), reasons: [.stale], fileVault: .value(FleetDevice.on))
        mac.layers = [.protect: .record, .securityCloud: .noIdentifier]
        mac.securityCloud = SecurityCloudFacts(riskCategory: " High ")
        var pad = device("b", .iPadOS, age: .never)
        pad.layers = [.securityCloud: .record]
        let devices = [mac, pad, device("c"), device("d", age: .days(3))]
        let change = ChangeFilter(kind: .joined, currentStamp: "20261019T080000",
                                  baselineStamp: "20261012T080000")
        let predicates: [DevicePredicate] = [
            .needsAttention, .reason(.stale), .ageBand(overDays: 30, upToDays: nil),
            .ageBand(overDays: 0, upToDays: 6), .neverSeen,
            .reading(.fileVault, .on), .reading(.fileVault, .notReported),
            .field(.securityCloudRisk, "high"), .field(.osVersion, "none"),
            .anyOf([.layerState(.protect, .record), .layerState(.securityCloud, .record)]),
            .layerState(.securityCloud, .noIdentifier), .layerState(.protect, .notCollected),
            .change(change), .noPrestage(EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)),
        ]
        var queries = predicates.map { DeviceQuery(predicates: [$0]) }
        queries += [DeviceQuery(), DeviceQuery(platforms: [.macOS]),
                    DeviceQuery(platforms: DevicePlatform.mobile, predicates: [.neverSeen]),
                    DeviceQuery(predicates: [.needsAttention], search: "A"),
                    DeviceQuery(search: "zzz")]
        for query in queries {
            XCTAssertEqual(query.count(in: devices, resolved: .none),
                           query.apply(to: devices, resolved: .none).total, "\(query)")
        }
        XCTAssertGreaterThan(DeviceQuery().count(in: devices, resolved: .none), 0)
        XCTAssertEqual(DeviceQuery(search: "zzz").count(in: devices, resolved: .none), 0)
    }

    // MARK: - Changed (change log step 12)

    private func changed(_ keys: Set<String>, _ window: ChangeWindow = .days7,
                         _ fact: ChangeFact? = nil) -> DeviceQueryInputs {
        var inputs = DeviceQueryInputs()
        inputs.changeLogMatches[.changed(window, fact)] = ChangeLogMatch(keys: keys)
        return inputs
    }

    func testTheChangedPredicateMatchesTheLogsDevicesAndNothingWhileUnresolved() {
        let devices = [device("a"), device("b"), device("c")]
        let query = DeviceQuery(predicates: [.changed(.days7, nil)])
        XCTAssertEqual(query.apply(to: devices, resolved: changed(["a", "c"])).rows.map(\.key),
                       ["a", "c"])
        XCTAssertTrue(query.apply(to: devices, resolved: .none).rows.isEmpty,
                      "still being resolved matches nothing")
        // A fact and a window are part of the predicate: another pair's set is not this one's.
        XCTAssertTrue(query.apply(to: devices, resolved: changed(["a"], .days30)).rows.isEmpty)
        XCTAssertTrue(query.apply(to: devices, resolved: changed(["a"], .days7, .os)).rows.isEmpty)
    }

    func testAChangedQueryRoundTripsAndAnUnknownWindowOrFactRefusesTheLink() throws {
        let query = DeviceQuery(predicates: [.changed(.days30, .fileVault)])
        XCTAssertEqual(DeviceQuery(userInfo: query.navigationUserInfo()), query)
        let json = try XCTUnwrap(query.navigationUserInfo()[DeviceQuery.userInfoKey])
        for (old, new) in [("days30", "days365"), ("fileVault", "rootkit")] {
            XCTAssertTrue(json.contains(old), json)
            let planted = [DeviceQuery.userInfoKey: json.replacingOccurrences(of: old, with: new)]
            XCTAssertNil(DeviceQuery(userInfo: planted), "\(new) is not a known value")
        }
    }

    func testTheChangedMenuReplacesItsOwnFilterAndKeepsTheOthers() {
        var query = DeviceQuery(predicates: [.needsAttention])
        query = DeviceListView.choosingChange(window: .days7, fact: nil, in: query)
        query = DeviceListView.choosingChange(window: .days30, fact: .os, in: query)
        XCTAssertEqual(query.predicates, [.needsAttention, .changed(.days30, .os)])
        XCTAssertEqual(DeviceListView.chosenChange(query)?.window, .days30)
        XCTAssertEqual(DeviceListView.chosenChange(query)?.fact, .os)
        query = DeviceListView.choosingChange(window: nil, fact: .os, in: query)
        XCTAssertEqual(query.predicates, [.needsAttention])
        XCTAssertNil(DeviceListView.chosenChange(query))
    }
}
