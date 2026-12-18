import XCTest
@testable import JamfReports

/// The demo's Security, Protect, Security Cloud and Devices figures describe one inventory, so a
/// figure computed from the summary and the same figure read off the device store agree. The
/// only differences are the deliberate gaps named in `DemoData+SecurityCloud.swift` and
/// `DemoData+Security.swift`.
@MainActor
final class DemoSecurityAgreementTests: XCTestCase {
    private func loadedStore() async -> FleetDeviceStore {
        let store = FleetDeviceStore()
        await store.load(
            workspace: DemoData.org.profile,
            rules: DeviceRules(
                staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
                certWarningDays: 30, diskLevels: .defaults, securityAgent: nil),
            demoMode: true, products: DemoData.environmentProducts(for: DemoData.org.profile))
        return store
    }

    private func recordCount(
        _ store: FleetDeviceStore, _ layer: SecurityLayer, platform: DevicePlatform? = nil
    ) -> Int {
        store.devices.filter {
            $0.layers[layer]?.kind == .record && (platform == nil || $0.platform == platform)
        }.count
    }

    func testTheSummaryAndTheStoreMatchTheSameSecurityCloudDevices() async throws {
        let store = await loadedStore()
        let figures = try XCTUnwrap(DemoData.securityCloudFigures(for: DemoData.org.profile, scope: .whole))
        let share = try XCTUnwrap(store.securityCloudCorrelation?.matchedShare)
        XCTAssertEqual(figures.matched, share, "one match, whichever way it is computed")
        XCTAssertEqual(figures.count, DemoData.securityRiskRows.count)
        XCTAssertEqual(recordCount(store, .securityCloud), share.met,
                       "each matched device carries its row on the Devices screen")
        XCTAssertEqual(store.devices.filter { $0.platform == .macOS }.count,
                       DemoData.fleetMacs.count, "the Devices screen lists the whole fleet")
    }

    func testTheProtectCardAndTheDevicesLayerCountTheSameMacs() async throws {
        let store = await loadedStore()
        let figures = try XCTUnwrap(DemoData.protectFigures(for: DemoData.org.profile))
        let computers = try XCTUnwrap(figures.computers)
        XCTAssertEqual(computers.count, DemoData.protectSnapshot.computers.count)
        XCTAssertEqual(computers.matched, store.protectCorrelation?.matchedShare)
        XCTAssertEqual(recordCount(store, .protect), computers.matched?.met)
        XCTAssertEqual(recordCount(store, .protect), computers.count,
                       "every Protect computer is a Jamf Pro Mac")
    }

    /// The story the demo tells: a few Macs Jamf manages that Protect or Security Cloud never
    /// saw, one in neither, on the Devices screen as well as in the counts.
    func testTheDeliberateGapsAreTheOnlyMacsWithoutALayerRecord() async {
        let store = await loadedStore()
        let macs = store.devices.filter { $0.platform == .macOS }
        let idOf = { (device: FleetDevice) in
            DemoData.fleetMacs.first { $0.serial == device.serial }?.jamfID ?? ""
        }
        let noProtect = Set(macs.filter { $0.layers[.protect]?.kind != .record }.map(idOf))
        let noCloud = Set(macs.filter { $0.layers[.securityCloud]?.kind != .record }.map(idOf))
        XCTAssertEqual(noProtect, DemoData.protectGapMacs)
        XCTAssertEqual(noCloud, DemoData.securityCloudGapMacs)
        XCTAssertEqual(noProtect.intersection(noCloud).count, 1, "one Mac is in neither")
        let shown = Set(macs.prefix(8).map(idOf))
        XCTAssertFalse(shown.isDisjoint(with: DemoData.protectGapMacs), "visible on Devices")
        XCTAssertFalse(shown.isDisjoint(with: DemoData.securityCloudGapMacs))
        let mobile = store.devices.filter { $0.source == .jamfProMobile }
        XCTAssertEqual(mobile.filter { $0.layers[.securityCloud]?.kind != .record }.count,
                       DemoData.securityCloudGapMobile.count)
    }

    func testTheCoverageRowReadsTheSameMatchesAsTheCards() async throws {
        let store = await loadedStore()
        let products = DemoData.environmentProducts(for: DemoData.org.profile)
        let result = SecurityCoverage.compute(
            devices: store.devices, counted: SecurityCoverage.countedLayers(products: products),
            inventory: .jamfPro, protect: store.protectCorrelation,
            securityCloud: store.securityCloudCorrelation, withheld: store.layerWithheld,
            dates: SecurityCoverage.Dates(), layerHistory: [])
        let macs = try XCTUnwrap(result.macs)
        XCTAssertEqual(macs.devices.count, DemoData.fleetMacs.count)
        let protect = try XCTUnwrap(macs.layers.first { $0.layer == .protect })
        guard case .figure(let figure) = protect.result else { return XCTFail("Protect withheld") }
        XCTAssertEqual(figure.count, DemoData.protectSnapshot.computers.count)
    }
}
