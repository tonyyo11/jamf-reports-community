import XCTest
@testable import JamfReports

/// The coverage row's calculator and its words. Each figure is asserted against the list its
/// link opens, so a count and the list cannot drift apart. Devices are built in place: each case
/// sets the layer states it needs.
final class SecurityCoverageTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_762_000_000)
    private typealias Layers = [SecurityLayer: LayerState]

    private func device(
        _ key: String, _ platform: DevicePlatform = .macOS, managed: Bool? = true,
        protect: LayerState? = nil, cloud: LayerState? = nil,
        source: DeviceSource? = nil
    ) -> FleetDevice {
        var device = FleetDevice(
            key: key, source: source ?? (platform == .macOS ? .jamfProComputer : .jamfProMobile),
            platform: platform, name: key, sourceID: key, collected: day)
        device.readings[.managed] = FleetDevice.onOff(managed)
        if let protect { device.layers[.protect] = protect }
        if let cloud { device.layers[.securityCloud] = cloud }
        return device
    }

    /// Seven Macs and four mobile devices. Macs: m1 has every layer; m2 lacks Security Cloud; m3
    /// is unmanaged; m4 reports no managed state; m5 has no Protect identifier; m6 is ambiguous
    /// for Protect; m7 has no record of either layer.
    private var fleet: [FleetDevice] {
        [
            device("m1", protect: .record, cloud: .record),
            device("m2", protect: .record, cloud: .noRecord),
            device("m3", managed: false, protect: .record, cloud: .record),
            device("m4", managed: nil, protect: .record, cloud: .record),
            device("m5", protect: .noIdentifier, cloud: .record),
            device("m6", protect: .ambiguous, cloud: .record),
            device("m7", protect: .noRecord, cloud: .noRecord),
            device("i1", .iPadOS, cloud: .record),
            device("i2", .iOS, cloud: .noRecord),
            device("i3", .iOS, managed: false, cloud: .record),
            device("i4", .iOS, managed: nil, cloud: .record),
        ]
    }

    private let both: Set<SecurityLayer> = [.protect, .securityCloud]

    private func compute(
        _ devices: [FleetDevice]? = nil, counted: Set<SecurityLayer>? = nil,
        inventory: ProtectProCorrelation.Inventory = .jamfPro,
        protect: ProtectProCorrelation? = nil, cloud: SecurityCloudCorrelation? = nil,
        withheld: [SecurityLayer: Int] = [:], dates: SecurityCoverage.Dates = .init(),
        history: Set<SecurityLayer> = [], scope: FleetScope = .whole
    ) -> SecurityCoverage.Result {
        SecurityCoverage.compute(
            devices: devices ?? fleet, counted: counted ?? both, inventory: inventory,
            protect: protect, securityCloud: cloud, withheld: withheld, dates: dates,
            layerHistory: history, scope: scope)
    }

    private func keys(_ figure: SecurityCoverage.Figure?, in devices: [FleetDevice]) -> Set<String> {
        guard let figure else { return [] }
        return Set(figure.query.apply(to: devices, resolved: .none).rows.map(\.key))
    }

    /// A Protect match of `met` of `of`.
    private func protectMatch(_ met: Int, of: Int) -> ProtectProCorrelation {
        var match = ProtectProCorrelation(protectCount: of)
        match.inventorySize = of
        match.matched = met
        return match
    }

    /// A Security Cloud match over `rows` Apple rows, `met` of which name an inventory device,
    /// and `foreign` rows of another platform that name none.
    private func cloudMatch(met: Int, of rows: Int, foreign: Int = 0) -> SecurityCloudCorrelation {
        let inventory = (0..<rows).map { SecurityCloudCorrelation.udidRecord("u\($0)", source: "t") }
        var risk = (0..<rows).map {
            SecurityRiskRow(externalId: $0 < met ? "u\($0)" : "x\($0)", osType: "macOS")
        }
        risk += (0..<foreign).map { SecurityRiskRow(externalId: "f\($0)", osType: "Android") }
        return SecurityCloudCorrelation.build(rows: risk, inventory: inventory)
    }

    private func products(
        _ list: EnvironmentProducts.Product..., composition: EnvironmentComposition = .mixed
    ) -> EnvironmentProducts {
        EnvironmentProducts(products: Set(list), composition: composition)
    }

    // MARK: - The fleet scope

    private let scopeOn = FleetScope(excludesUnmanaged: true)

    func testTheScopeLeavesUnmanagedDevicesOutOfEveryFigureAndItsLink() throws {
        let macs = try XCTUnwrap(compute(scope: scopeOn).macs)
        XCTAssertEqual(macs.devices.count, 6, "m3 is left out")
        XCTAssertEqual(keys(macs.devices, in: fleet), ["m1", "m2", "m4", "m5", "m6", "m7"])
        for figure in [macs.devices, macs.managed, macs.noIdentifierOrAmbiguous]
            + macs.layers.compactMap({ if case .figure(let f) = $0.result { f } else { nil } }) {
            XCTAssertEqual(figure.count, keys(figure, in: fleet).count, "a count is its list")
            XCTAssertFalse(keys(figure, in: fleet).contains("m3"))
        }
        let mobile = try XCTUnwrap(compute(scope: scopeOn).mobile)
        XCTAssertEqual(mobile.devices.count, 3, "i3 is left out")
    }

    func testTheLeftOutFigureListsTheUnmanagedDevicesAndOnlyTheScopedLineHasOne() throws {
        let scoped = try XCTUnwrap(compute(scope: scopeOn).macs)
        let left = try XCTUnwrap(scoped.leftOut)
        XCTAssertEqual(left.count, 1)
        XCTAssertFalse(left.differs, "a flag-read fleet: the count and the list it opens agree")
        XCTAssertEqual(keys(left.figure, in: fleet), ["m3"], "the link lists what it left out")
        XCTAssertNil(try XCTUnwrap(compute().macs).leftOut)
    }

    func testEveryLayerAndMissingStillSplitTheDenominatorWithTheScopeOn() throws {
        for scope in [FleetScope.whole, scopeOn] {
            let macs = try XCTUnwrap(compute(scope: scope).macs)
            let every = try XCTUnwrap(macs.everyLayer), missing = try XCTUnwrap(macs.missing)
            XCTAssertEqual(every.of, missing.of)
            XCTAssertEqual(every.count + missing.count, every.of, "\(scope)")
            XCTAssertTrue(keys(every, in: fleet).isDisjoint(with: keys(missing, in: fleet)))
        }
        let scoped = try XCTUnwrap(compute(scope: scopeOn).macs)
        XCTAssertEqual(scoped.everyLayer?.of, 3, "m1, m2 and m7: managed, and both lists checked")
        XCTAssertEqual(scoped.missing?.count, 2)
        XCTAssertEqual(try XCTUnwrap(compute().macs).missing?.count, 3, "m3 counts when kept")
    }

    // MARK: - Figures and links

    func testTheFiguresAreTheOnesTheFleetGives() throws {
        let result = compute()
        let macs = try XCTUnwrap(result.macs)
        XCTAssertEqual(macs.devices.count, 7)
        XCTAssertEqual([macs.managed.count, macs.managed.of], [5, 6])
        XCTAssertEqual(macs.managedNotReported, 1)
        let figures = macs.layers.compactMap { layer -> [Int?]? in
            guard case .figure(let figure) = layer.result else { return nil }
            return [figure.count, figure.of]
        }
        XCTAssertEqual(figures, [[4, 5], [5, 7]], "Protect, then Security Cloud")
        XCTAssertEqual([macs.everyLayer?.count, macs.everyLayer?.of], [1, 4])
        XCTAssertEqual([macs.missing?.count, macs.missing?.of], [3, 4])
        XCTAssertEqual(macs.noIdentifierOrAmbiguous.count, 2)
        let mobile = try XCTUnwrap(result.mobile)
        XCTAssertEqual(mobile.devices.count, 4)
        XCTAssertEqual([mobile.managed.count, mobile.managed.of], [2, 3])
        XCTAssertEqual([mobile.everyLayer?.count, mobile.everyLayer?.of], [1, 3])
        XCTAssertEqual(mobile.missing?.count, 2)
    }

    func testEveryFigureEqualsApplyTotalOfItsLink() throws {
        let devices = fleet
        let result = compute(devices)
        var walked = 0
        for line in [try XCTUnwrap(result.macs), try XCTUnwrap(result.mobile)] {
            var figures = [line.devices, line.managed, line.noIdentifierOrAmbiguous]
            figures += [line.everyLayer, line.missing].compactMap { $0 }
            for case .figure(let figure) in line.layers.map(\.result) { figures.append(figure) }
            for figure in figures {
                XCTAssertEqual(figure.query.apply(to: devices, resolved: .none).total,
                               figure.count, "\(figure.query.predicates)")
                XCTAssertEqual(figure.query.shown, ShownFigure(count: figure.count, figure: .other))
                if let ofQuery = figure.ofQuery {
                    XCTAssertEqual(ofQuery.apply(to: devices, resolved: .none).total, figure.of)
                }
                walked += 1
            }
        }
        XCTAssertEqual(walked, 13, "seven on the Macs line, six on the mobile line")
    }

    func testEveryLayerPlusMissingEqualsTheDenominator() throws {
        let result = compute()
        for line in [try XCTUnwrap(result.macs), try XCTUnwrap(result.mobile)] {
            let every = try XCTUnwrap(line.everyLayer)
            let missing = try XCTUnwrap(line.missing)
            XCTAssertEqual(every.of, missing.of)
            XCTAssertEqual(every.count + missing.count, every.of)
            XCTAssertEqual(keys(every, in: fleet).intersection(keys(missing, in: fleet)), [])
        }
    }

    func testManagedNotReportedMacIsInNeither() throws {
        let macs = try XCTUnwrap(compute().macs)
        XCTAssertFalse(keys(macs.everyLayer, in: fleet).contains("m4"))
        XCTAssertFalse(keys(macs.missing, in: fleet).contains("m4"))
        XCTAssertEqual(macs.managedNotReported, 1)
        let unmanaged = keys(macs.missing, in: fleet)
        XCTAssertTrue(unmanaged.contains("m3"), "an unmanaged Mac with every record is missing")
    }

    func testNoIdentifierAmbiguousAndNotCollectedMacsAreInNeither() throws {
        var devices = fleet
        devices.append(device("m8", protect: .notCollected(.neverCollected), cloud: .record))
        let macs = try XCTUnwrap(compute(devices).macs)
        for key in ["m5", "m6", "m8"] {
            XCTAssertFalse(keys(macs.everyLayer, in: devices).contains(key), key)
            XCTAssertFalse(keys(macs.missing, in: devices).contains(key), key)
        }
        XCTAssertEqual(keys(macs.noIdentifierOrAmbiguous, in: devices), ["m5", "m6"])
        XCTAssertNil(macs.notCombined, "one Mac not collected is not the whole layer")
    }

    func testNoIdentifierKeptOutOfMissing() throws {
        let macs = try XCTUnwrap(compute().macs)
        XCTAssertEqual(keys(macs.missing, in: fleet), ["m2", "m3", "m7"])
        XCTAssertEqual(keys(macs.everyLayer, in: fleet), ["m1"])
    }

    func testHidingAPartChangesNoFigure() {
        let workspace = products(.jamfPro, .protect, .securityCloud)
        let hidden = TabVisibility.parse("protectDashboard").limited(to: workspace)
        XCTAssertFalse(hidden.isVisible(.protectDashboard), "the part is hidden")
        XCTAssertEqual(SecurityCoverage.countedLayers(products: workspace), both)
        XCTAssertEqual(compute(counted: SecurityCoverage.countedLayers(products: workspace)),
                       compute())
    }

    // MARK: - Not combined

    func testEveryLayerAndMissingAreNilWithATypedReasonWhenNotCollectedWithheldOrLow() throws {
        let notCollected = fleet.map { device -> FleetDevice in
            var copy = device
            if copy.platform == .macOS { copy.layers[.protect] = .notCollected(.neverCollected) }
            return copy
        }
        let a = try XCTUnwrap(compute(notCollected).macs)
        XCTAssertNil(a.everyLayer)
        XCTAssertNil(a.missing)
        XCTAssertEqual(a.notCombined, .layerNotCollected(.protect))
        XCTAssertEqual(a.layers.first?.result, .notCollected(.neverCollected))
        XCTAssertEqual(a.noIdentifierOrAmbiguous.count, 0, "every Protect state is notCollected now")
        guard case .figure = a.layers.last?.result else { return XCTFail("Security Cloud stays") }

        let b = try XCTUnwrap(compute(withheld: [.securityCloud: 24]).macs)
        XCTAssertNil(b.everyLayer)
        XCTAssertEqual(b.notCombined, .layerWithheld(.securityCloud))
        XCTAssertEqual(b.layers.last?.result, .withheld(hours: 24))

        let c = try XCTUnwrap(compute(protect: protectMatch(1, of: 5)).macs)
        XCTAssertNil(c.missing)
        XCTAssertEqual(c.notCombined, .lowMatch(.protect))
        XCTAssertEqual(SecurityCoverageText.leadText(c), "Not combined: Jamf Protect match is low")
    }

    func testReasonOrderWithNotCollectedWithheldAndLowTogether() throws {
        let notCollected = fleet.map { device -> FleetDevice in
            var copy = device
            if copy.platform == .macOS { copy.layers[.protect] = .notCollected(.neverCollected) }
            return copy
        }
        let low = protectMatch(1, of: 5)
        let all = try XCTUnwrap(compute(
            notCollected, protect: low, withheld: [.securityCloud: 24]).macs)
        XCTAssertEqual(all.notCombined, .layerNotCollected(.protect), "not collected first")
        let noneCollected = try XCTUnwrap(compute(protect: low, withheld: [.securityCloud: 24]).macs)
        XCTAssertEqual(noneCollected.notCombined, .layerWithheld(.securityCloud), "then withheld")
        let both = try XCTUnwrap(compute(
            protect: low, cloud: cloudMatch(met: 1, of: 5)).macs)
        XCTAssertEqual(both.notCombined, .lowMatch(.protect), "then low, Protect first")
        let twoWithheld = try XCTUnwrap(compute(withheld: [.protect: 9, .securityCloud: 9]).macs)
        XCTAssertEqual(twoWithheld.notCombined, .layerWithheld(.protect), "within a kind")
    }

    func testAMobileLineIsNotBlankedByAProtectProblem() throws {
        let result = compute(protect: protectMatch(1, of: 5), withheld: [.protect: 9])
        XCTAssertNotNil(result.macs?.notCombined)
        XCTAssertNil(result.mobile?.notCombined)
        XCTAssertNotNil(result.mobile?.everyLayer)
    }

    func testTheMobileListWithoutUDIDsIsNotMatchable() throws {
        let light = fleet.map { device -> FleetDevice in
            var copy = device
            if copy.platform != .macOS {
                copy.layers[.securityCloud] = .notCollected(.noJoinKey(.mobileListWithoutUDID))
            }
            return copy
        }
        let result = compute(light)
        let mobile = try XCTUnwrap(result.mobile)
        XCTAssertEqual(mobile.notCombined, .layerNotCollected(.securityCloud))
        XCTAssertNil(mobile.everyLayer)
        XCTAssertEqual(
            SecurityCoverageText.unavailableText(try XCTUnwrap(mobile.layers.first).result),
            "not matchable: the mobile device list carries no UDID")
        XCTAssertNil(result.macs?.notCombined, "the Macs line reads Security Cloud as usual")
    }

    /// The lead names why the layers are not combined. "Is not collected" holds for a layer that
    /// was never collected, not for one whose list was collected and could not be read or matched.
    func testTheLeadSaysWhyALayerCollectedButUnusableIsNotCombined() throws {
        func lead(
            _ reason: NotCollectedReason, layer: SecurityLayer = .securityCloud,
            mobile: Bool = false
        ) throws -> String {
            let devices = fleet.map { device -> FleetDevice in
                var copy = device
                if (copy.platform != .macOS) == mobile {
                    copy.layers[layer] = .notCollected(reason)
                }
                return copy
            }
            let result = compute(devices)
            let line = try XCTUnwrap(mobile ? result.mobile : result.macs)
            return SecurityCoverageText.leadText(line)
        }
        XCTAssertEqual(try lead(.neverCollected), "Not combined: Security Cloud is not collected")
        XCTAssertEqual(try lead(.collectFailed(day), layer: .protect),
                       "Not combined: Jamf Protect is not collected")
        XCTAssertEqual(try lead(.unreadable("x")), "Not combined: Security Cloud could not be read")
        XCTAssertEqual(try lead(.unreadable("x"), layer: .protect),
                       "Not combined: Jamf Protect could not be read")
        XCTAssertEqual(try lead(.noJoinKey(.mobileListWithoutUDID), mobile: true),
                       "Not combined: the mobile device list carries no UDID")
    }

    func testALayerRowSaysWhyItsListIsUnusableAndNotCollectedOtherwise() {
        XCTAssertEqual(SecurityCoverageText.unavailableText(.notCollected(.neverCollected)),
                       "Not collected")
        XCTAssertEqual(SecurityCoverageText.unavailableText(.notCollected(.unreadable("x"))),
                       "could not be read")
    }

    func testAnUnreadableMobileSnapshotHasItsOwnReasonInTheLeadAndTheRow() throws {
        let devices = fleet.map { device -> FleetDevice in
            var copy = device
            copy.layers[.securityCloud] = .notCollected(.mobileSnapshotUnreadable)
            return copy
        }
        let result = compute(devices)
        XCTAssertEqual(SecurityCoverageText.leadText(try XCTUnwrap(result.macs)),
                       "Not combined: the mobile device snapshot could not be read")
        let reason = NotCollectedReason.mobileSnapshotUnreadable
        XCTAssertEqual(SecurityCoverageText.unavailableText(.notCollected(reason)),
                       "not matched: the mobile device snapshot could not be read")
        XCTAssertTrue(DeviceListText.isWarning(reason))
    }

    func testTheTextForANotCollectedLayerAndEveryReason() {
        XCTAssertEqual(SecurityCoverageText.unavailableText(.notCollected(.neverCollected)),
                       "Not collected")
        XCTAssertEqual(SecurityCoverageText.unavailableText(.withheld(hours: 24)),
                       "Not matched: the inventory is more than 24 hours older than this list.")
        XCTAssertNil(SecurityCoverageText.unavailableText(.figure(SecurityCoverage.Figure(
            count: 1, of: nil, query: DeviceQuery(), ofQuery: nil))))
        let texts = [
            SecurityCoverageText.notCombinedText(.layerNotCollected(.protect)),
            SecurityCoverageText.notCombinedText(.layerNotCollected(.securityCloud)),
            SecurityCoverageText.notCombinedText(.layerWithheld(.protect)),
            SecurityCoverageText.notCombinedText(.layerWithheld(.securityCloud)),
            SecurityCoverageText.notCombinedText(.lowMatch(.protect)),
            SecurityCoverageText.notCombinedText(.lowMatch(.securityCloud)),
        ]
        XCTAssertEqual(texts, [
            "Not combined: Jamf Protect is not collected",
            "Not combined: Security Cloud is not collected",
            "Not combined: the inventory is older than the Jamf Protect list",
            "Not combined: the inventory is older than the Security Cloud list",
            "Not combined: Jamf Protect match is low",
            "Not combined: Security Cloud match is low",
        ])
    }

    func testASingleRowShareAndAOneHourLimitReadInTheSingular() {
        let lines = SecurityCoverageText.matchLines(compute(
            protect: protectMatch(1, of: 1), cloud: cloudMatch(met: 1, of: 1)))
        XCTAssertTrue(lines.contains("Protect match: 1 of 1 Protect computer"))
        XCTAssertTrue(lines.contains("Security Cloud match: 1 of 1 Security Cloud device"))
        XCTAssertEqual(SecurityCoverageText.withheldLine(hours: 1),
                       "Not matched: the inventory is more than 1 hour older than this list.")
        XCTAssertEqual(SecurityCoverageText.withheldLine(hours: 2),
                       "Not matched: the inventory is more than 2 hours older than this list.")
    }

    func testTheLeadSentencePluralises() throws {
        let macs = try XCTUnwrap(compute().macs)
        XCTAssertEqual(SecurityCoverageText.leadText(macs), "1 of 4 Macs have every layer")
        let one = try XCTUnwrap(compute([device("m", protect: .record, cloud: .record)]).macs)
        XCTAssertEqual(SecurityCoverageText.leadText(one), "1 of 1 Mac has every layer")
        let mobile = try XCTUnwrap(compute().mobile)
        XCTAssertEqual(SecurityCoverageText.leadText(mobile),
                       "1 of 3 mobile devices have every layer")
    }

    // MARK: - Lines

    func testALineWithNoDeviceIsNil() {
        let macsOnly = compute(fleet.filter { $0.platform == .macOS })
        XCTAssertNotNil(macsOnly.macs)
        XCTAssertNil(macsOnly.mobile)
        let mobileOnly = compute(fleet.filter { $0.platform != .macOS })
        XCTAssertNil(mobileOnly.macs)
        XCTAssertNotNil(mobileOnly.mobile)
        XCTAssertFalse(compute([]).hasLine)
    }

    func testProtectWithoutSecurityCloudHasMacsLineAndNoMobileLine() throws {
        let result = compute(counted: [.protect])
        XCTAssertEqual(try XCTUnwrap(result.macs).layers.map(\.layer), [.protect])
        XCTAssertNil(result.mobile, "mobile devices carry no Protect layer")
        XCTAssertNil(compute(fleet.filter { $0.platform != .macOS }, counted: [.protect]).mobile)
        XCTAssertFalse(compute(fleet.filter { $0.platform != .macOS }, counted: [.protect]).hasLine)
    }

    func testSecurityCloudWithMobileOnlyHasMobileLineAndNoMacsLine() throws {
        let result = compute(fleet.filter { $0.platform != .macOS }, counted: [.securityCloud])
        XCTAssertNil(result.macs)
        XCTAssertEqual(try XCTUnwrap(result.mobile).layers.map(\.layer), [.securityCloud])
    }

    func testMobileLineHasNoProtectFigureThoughProtectIsCounted() throws {
        let result = compute()
        XCTAssertEqual(try XCTUnwrap(result.mobile).layers.map(\.layer), [.securityCloud])
        XCTAssertEqual(try XCTUnwrap(result.macs).layers.map(\.layer), [.protect, .securityCloud])
        for predicate in try XCTUnwrap(result.mobile?.everyLayer).query.predicates {
            XCTAssertFalse("\(predicate)".contains("protect"), "\(predicate)")
        }
    }

    func testSchoolAndMobileLines() throws {
        let school = (0..<3).map { device("s\($0)", protect: $0 == 0 ? .record : .noRecord,
                                          source: .jamfSchool) }
            + [device("tab", .iPadOS, source: .jamfSchool)]
        let counted = SecurityCoverage.countedLayers(
            products: products(.jamfSchool, .protect, .securityCloud))
        XCTAssertEqual(counted, [.protect], "Security Cloud cannot match on Jamf School")
        let result = compute(school, counted: counted, inventory: .jamfSchool)
        XCTAssertNil(result.mobile, "a School iPad has no Security Cloud layer to count")
        let every = try XCTUnwrap(result.macs?.everyLayer)
        XCTAssertEqual([every.count, every.of], [1, 3])
    }

    func testSchoolBothHasEveryLayerOverManagedAndProtect() throws {
        let school = (0..<2).map { device("s\($0)", protect: .record, source: .jamfSchool) }
        let every = try XCTUnwrap(compute(school, counted: [.protect], inventory: .jamfSchool)
            .macs?.everyLayer)
        XCTAssertEqual(every.query.predicates, [
            .anyOf([.reading(.managed, .on), .reading(.managed, .off)]),
            .anyOf([.layerState(.protect, .record), .layerState(.protect, .noRecord)]),
            .reading(.managed, .on), .layerState(.protect, .record),
        ])
        let pro = try XCTUnwrap(compute(counted: [.securityCloud]).macs?.everyLayer)
        XCTAssertEqual(pro.query.predicates, [
            .anyOf([.reading(.managed, .on), .reading(.managed, .off)]),
            .anyOf([.layerState(.securityCloud, .record), .layerState(.securityCloud, .noRecord)]),
            .reading(.managed, .on), .layerState(.securityCloud, .record),
        ], "Jamf Pro with Security Cloud only: Managed and Security Cloud")
    }

    func testSinceWhenForEmptyAndFullHistory() {
        XCTAssertEqual(compute().sinceWhen, .macsAndMobile)
        XCTAssertEqual(compute(history: both).sinceWhen, .mobile)
        XCTAssertEqual(compute(history: [.protect]).sinceWhen, .macsAndMobile)
        let macs = fleet.filter { $0.platform == .macOS }
        XCTAssertEqual(compute(macs).sinceWhen, .macs)
        XCTAssertNil(compute(macs, history: both).sinceWhen)
        XCTAssertNil(compute([]).sinceWhen)
        XCTAssertEqual(
            SecurityCoverageText.sinceWhenLine(.macsAndMobile),
            "Counts are as of each date. When a Mac or mobile device lost a layer is not recorded yet.")
        XCTAssertTrue(SecurityCoverageText.sinceWhenLine(.mobile).contains("When a mobile device"))
        XCTAssertTrue(SecurityCoverageText.sinceWhenLine(.macs).contains("When a Mac lost"))
    }

    // MARK: - Match, low match, withheld

    func testNonAppleRowsAreLeftOutOfTheMatch() {
        let cloud = cloudMatch(met: 4, of: 4, foreign: 3)
        let result = compute(cloud: cloud)
        XCTAssertEqual(cloud.matchedShare?.of, 7, "the summary counts every row")
        XCTAssertEqual(result.securityCloudMatch, MobileSummary.Share(met: 4, of: 4))
        XCTAssertEqual(result.otherPlatformRows, 3)
        XCTAssertTrue(SecurityCoverageText.matchLines(result)
            .contains("3 other-platform rows not counted"))
    }

    func testRowMatchEqualsTheCardMatch() {
        let cloud = cloudMatch(met: 3, of: 8, foreign: 1)
        let protect = protectMatch(6, of: 9)
        let result = compute(protect: protect, cloud: cloud)
        let card = SecurityCloudPartModel.make(
            read: .rows([SecurityRiskRow(externalId: "u0", riskCategory: "HIGH")]),
            correlation: cloud, devices: [], withheldHours: nil, skipReason: nil, confirmed: true,
            collected: day, matchable: true, opensDeviceList: true)
        XCTAssertEqual(card.match, .share(
            result.securityCloudMatch, otherPlatformRows: result.otherPlatformRows,
            unrecognisedPlatformRows: result.unrecognisedPlatformRows))
        XCTAssertEqual(result.protectMatch, protect.matchedShare)
        let lines = SecurityCoverageText.matchLines(result)
        XCTAssertEqual(lines.first, "Protect match: 6 of 9 Protect computers")
        XCTAssertTrue(lines.contains("Security Cloud match: 3 of 8 Security Cloud devices"))
        for line in SecurityCloudPartModel.matchLines(card.match)
        where line.contains("other-platform") {
            XCTAssertTrue(lines.contains(line), "the card and the row say it the same way")
        }
    }

    func testLowProtectShareIsInLowMatchAndBothLowGiveProtectFirst() throws {
        let protectOnly = compute(protect: protectMatch(1, of: 5), cloud: cloudMatch(met: 5, of: 5))
        XCTAssertEqual(protectOnly.lowMatch, [.protect])
        XCTAssertEqual(try XCTUnwrap(protectOnly.macs).notCombined, .lowMatch(.protect))
        XCTAssertEqual(SecurityCoverageText.lowMatchLines(protectOnly), [
            "Only 1 of 5 Protect computers match this Jamf Pro inventory, so “missing a layer” is more likely a matching problem than a missing product."
        ])
        let both = compute(protect: protectMatch(1, of: 5), cloud: cloudMatch(met: 1, of: 5))
        XCTAssertEqual(both.lowMatch, [.protect, .securityCloud])
        XCTAssertEqual(SecurityCoverageText.lowMatchLines(both).count, 2)
        XCTAssertTrue(try XCTUnwrap(SecurityCoverageText.lowMatchLines(both).first)
            .contains("Protect computers"))
        XCTAssertEqual(try XCTUnwrap(both.mobile).notCombined, .lowMatch(.securityCloud))
        let ok = compute(protect: protectMatch(3, of: 5))
        XCTAssertEqual(ok.lowMatch, [], "3 of 5 is not under half")
        XCTAssertEqual(compute(protect: protectMatch(1, of: 4)).lowMatch, [], "4 is too few")
    }

    func testTheLowMatchLineNamesTheInventoryProduct() {
        let school = compute(counted: [.protect], inventory: .jamfSchool,
                             protect: protectMatch(1, of: 5))
        XCTAssertTrue(SecurityCoverageText.lowMatchLines(school)[0]
            .contains("match this Jamf School inventory"))
        let line = SecurityCoverageText.lowMatchLine(
            .securityCloud, MobileSummary.Share(met: 1, of: 6), product: "Jamf Pro")
        XCTAssertTrue(line.hasPrefix("Only 1 of 6 Security Cloud devices match this Jamf Pro"))
    }

    func testWithheldSecurityCloudHasNilMatchAndWithheldHours() {
        let result = compute(cloud: cloudMatch(met: 4, of: 4), withheld: [.securityCloud: 168])
        XCTAssertNil(result.securityCloudMatch)
        XCTAssertEqual(result.withheld[.securityCloud], 168)
        XCTAssertEqual(result.otherPlatformRows, 0)
        XCTAssertTrue(SecurityCoverageText.matchLines(result).contains(
            "Not matched: the inventory is more than 168 hours older than this list."))
        let card = SecurityCloudPartModel.make(
            read: .rows([SecurityRiskRow(externalId: "u0")]), correlation: nil, devices: [],
            withheldHours: 168, skipReason: nil, confirmed: true, collected: day, matchable: true,
            opensDeviceList: true)
        XCTAssertEqual(card.match, .withheld(hours: 168))
        XCTAssertNil(compute(counted: [.securityCloud], withheld: [.protect: 5]).withheld[.protect],
                     "a layer that is not counted is not withheld here")
    }

    func testMatchLabelNamesProductRowsNeverMacs() {
        let lines = SecurityCoverageText.matchLines(compute(
            protect: protectMatch(6, of: 9), cloud: cloudMatch(met: 3, of: 8)))
        XCTAssertEqual(lines.count, 2)
        for line in lines {
            XCTAssertFalse(line.contains("Mac"), line)
            XCTAssertTrue(line.hasSuffix("Protect computers")
                || line.hasSuffix("Security Cloud devices"), line)
        }
    }

    // MARK: - Dates

    func testDatesOnDifferentDaysAreEachLabelledAndFlagged() {
        let inventory = Date(timeIntervalSince1970: 1_762_000_000)
        let protect = inventory.addingTimeInterval(-3 * 86_400)
        let cloud = inventory.addingTimeInterval(-6 * 86_400)
        let result = compute(dates: .init(inventory: inventory, protect: protect, securityCloud: cloud))
        XCTAssertTrue(result.differentDays)
        XCTAssertEqual(
            SecurityCoverageText.datesLine(result),
            "Jamf Pro inventory \(DeviceListText.day(inventory)) · "
                + "Jamf Protect \(DeviceListText.day(protect)) · "
                + "Jamf Security Cloud \(DeviceListText.day(cloud))")
        let same = compute(dates: .init(inventory: inventory, protect: inventory, securityCloud: inventory))
        XCTAssertFalse(same.differentDays)
        let school = compute(counted: [.protect], inventory: .jamfSchool,
                             dates: .init(inventory: inventory, protect: inventory))
        XCTAssertEqual(SecurityCoverageText.datesLine(school), """
            Jamf School inventory \(DeviceListText.day(inventory)) \
            · Jamf Protect \(DeviceListText.day(inventory))
            """)
        XCTAssertNil(SecurityCoverageText.datesLine(compute()))
    }

    func testADateOfALayerThatIsNotCountedIsLeftOut() {
        let inventory = day
        let stray = day.addingTimeInterval(-5 * 86_400)
        let result = compute(counted: [.protect], dates: .init(
            inventory: inventory, protect: inventory, securityCloud: stray))
        XCTAssertNil(result.dates.securityCloud)
        XCTAssertFalse(result.differentDays)
    }

    // MARK: - Which layers, and the fixed lines

    func testCountedLayersAndRowExpectedForEverySection9Row() {
        // (workspace, counted, expected)
        let rows: [(String, EnvironmentProducts, Set<SecurityLayer>, Bool)] = [
            ("Jamf Pro only", products(.jamfPro), [], false),
            ("Pro + Protect", products(.jamfPro, .protect), [.protect], true),
            ("Pro + Security Cloud", products(.jamfPro, .securityCloud), [.securityCloud], true),
            ("Pro + both", products(.jamfPro, .protect, .securityCloud), both, true),
            ("Pro mobile only, Security Cloud",
             products(.jamfPro, .securityCloud, composition: .mobileOnly), [.securityCloud], true),
            ("Pro mobile only, Protect",
             products(.jamfPro, .protect, composition: .mobileOnly), [.protect], false),
            ("Pro unknown composition, Protect",
             products(.jamfPro, .protect, composition: .unknown), [.protect], true),
            ("Protect only", products(.protect), [.protect], false),
            ("Protect + Security Cloud", products(.protect, .securityCloud), both, false),
            ("Security Cloud only", products(.securityCloud), [.securityCloud], false),
            ("School", products(.jamfSchool), [], false),
            ("School + Protect", products(.jamfSchool, .protect), [.protect], true),
            ("School + Security Cloud", products(.jamfSchool, .securityCloud), [], false),
            ("School + both", products(.jamfSchool, .protect, .securityCloud), [.protect], true),
        ]
        for (name, workspace, counted, expected) in rows {
            XCTAssertEqual(SecurityCoverage.countedLayers(products: workspace), counted, name)
            XCTAssertEqual(
                SecurityCoverage.rowExpected(
                    products: workspace, composition: workspace.composition),
                expected, name)
        }
    }

    func testNoticeForEverySection9RowAndNeverBoth() {
        let noInventory = "Coverage against inventory is not possible: this workspace has no Jamf Pro or Jamf School."
        let notMatched = "Jamf Security Cloud is not matched on Jamf School: Jamf School devices reach Security Cloud by management ID, which is not collected."
        XCTAssertEqual(SecurityCoverage.Notice.noInventory.text, noInventory)
        XCTAssertEqual(SecurityCoverage.Notice.schoolSecurityCloudNotMatched.text, notMatched)
        let rows: [(String, EnvironmentProducts, row: SecurityCoverage.Notice?,
                    protect: SecurityCoverage.Notice?, cloud: SecurityCoverage.Notice?)] = [
            ("Protect only", products(.protect), nil, .noInventory, .noInventory),
            ("Protect + Security Cloud", products(.protect, .securityCloud), nil,
             .noInventory, .noInventory),
            ("Security Cloud only", products(.securityCloud), nil, .noInventory, .noInventory),
            ("Pro", products(.jamfPro), nil, nil, nil),
            ("Pro + both", products(.jamfPro, .protect, .securityCloud), nil, nil, nil),
            ("School + Protect", products(.jamfSchool, .protect), nil, nil, nil),
            ("School + Protect + Security Cloud", products(.jamfSchool, .protect, .securityCloud),
             .schoolSecurityCloudNotMatched, nil, nil),
            ("School + Security Cloud", products(.jamfSchool, .securityCloud), nil, nil,
             .schoolSecurityCloudNotMatched),
        ]
        for (name, workspace, row, protect, cloud) in rows {
            XCTAssertEqual(SecurityCoverage.notice(in: .row, products: workspace), row, name)
            XCTAssertEqual(SecurityCoverage.notice(
                in: .part(.protectDashboard), products: workspace), protect, name)
            XCTAssertEqual(SecurityCoverage.notice(
                in: .part(.securityCloud), products: workspace), cloud, name)
            XCTAssertNil(SecurityCoverage.notice(in: .part(.securityPosture), products: workspace),
                         "Posture needs Jamf Pro, so it never gets one: \(name)")
            XCTAssertFalse(row != nil && cloud != nil, "never both on one page: \(name)")
        }
    }

    // MARK: - Shape

    func testTheResultHoldsOnlyCountedLayers() {
        let result = compute(counted: [.securityCloud], protect: protectMatch(1, of: 5),
                             withheld: [.protect: 9])
        XCTAssertNil(result.protectMatch)
        XCTAssertEqual(result.withheld, [:])
        XCTAssertEqual(result.lowMatch, [])
        XCTAssertEqual(result.counted, [.securityCloud])
    }

    func testValueTextReadsCountOfDenominatorAndPercent() {
        let figure = SecurityCoverage.Figure(
            count: 940, of: 1000, query: DeviceQuery(), ofQuery: nil)
        XCTAssertEqual(SecurityCoverageText.valueText(figure, format: .standard), "940 of 1000 · 94.0%")
        XCTAssertEqual(SecurityCoverageText.valueText(figure, format: .whole), "940 of 1000 · 94%")
        let bare = SecurityCoverage.Figure(count: 7, of: nil, query: DeviceQuery(), ofQuery: nil)
        XCTAssertEqual(SecurityCoverageText.valueText(bare, format: .standard), "7")
    }
}
