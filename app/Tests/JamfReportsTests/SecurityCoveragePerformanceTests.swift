import XCTest
@testable import JamfReports

/// The coverage row's calculation on synthetic fleets. Opt-in: `JRC_DEVICE_PERF=<profile>[,…]`
/// with `JRC_TEST_WORKSPACES_ROOT` at the fleets' root. Prints one line per measure; asserts
/// nothing about time.
@MainActor
final class SecurityCoveragePerformanceTests: XCTestCase {
    func testComputeOnFleets() async throws {
        let profiles = (ProcessInfo.processInfo.environment["JRC_DEVICE_PERF"] ?? "")
            .split(separator: ",").map(String.init)
        try XCTSkipIf(profiles.isEmpty, "Set JRC_DEVICE_PERF to measure")
        let rules = DeviceRules(
            staleRule: StaleRule(days: 30), contactGapDays: 7, securityPolicy: .default,
            certWarningDays: 30, diskLevels: .defaults, securityAgent: nil)
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro, .protect, .securityCloud]
        for profile in profiles {
            let store = FleetDeviceStore()
            await store.load(workspace: profile, rules: rules, demoMode: false, products: products)
            XCTAssertFalse(store.devices.isEmpty, "\(profile): \(store.unreadable)")
            let clock = ContinuousClock.now
            let result = SecurityCoverage.compute(
                devices: store.devices, counted: [.protect, .securityCloud], inventory: .jamfPro,
                protect: store.protectCorrelation, securityCloud: store.securityCloudCorrelation,
                withheld: store.layerWithheld, dates: .init(), layerHistory: [])
            let took = ContinuousClock.now - clock
            print("[perf] \(profile) coverage over \(store.devices.count) devices: \(took), "
                  + "macs line \(result.macs != nil), mobile line \(result.mobile != nil)")
        }
    }
}
