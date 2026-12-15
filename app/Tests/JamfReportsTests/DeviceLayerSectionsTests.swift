import XCTest
@testable import JamfReports

/// What the device page draws for the Jamf Protect and Security Cloud layers: the Security Cloud
/// section for a device with a row, one line with the state's words for a device without, and
/// nothing for a layer the workspace lacks.
@MainActor
final class DeviceLayerSectionsTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_796_000_000)

    private func device(
        _ layers: [SecurityLayer: LayerState] = [:], securityCloud: SecurityCloudFacts? = nil
    ) -> FleetDevice {
        var device = FleetDevice(
            key: "k", source: .jamfProComputer, platform: .macOS, name: "k", sourceID: "1",
            collected: day)
        device.layers = layers
        device.securityCloud = securityCloud
        return device
    }

    func testRecordWithFactsGivesTheSection() {
        let facts = SecurityCloudFacts(
            riskCategory: "High", status: "Active", connectorState: "Connected",
            deploymentState: "Deployed", osType: "macOS", lastDnsTraffic: day)
        let sections = DevicePageView.layerSections(
            for: device([.securityCloud: .record], securityCloud: facts),
            collected: [.securityCloud: day])
        XCTAssertEqual(sections, [.securityCloud(facts, collected: day)])
        XCTAssertEqual(
            DevicePageView.securityCloudRows(facts).map { $0.title },
            ["Risk category", "Status", "Connector state", "Deployment state", "Last DNS traffic"])
        XCTAssertEqual(
            DevicePageView.securityCloudRows(facts).prefix(4).map { $0.value },
            ["High", "Active", "Connected", "Deployed"], "each as Jamf reports it")
        XCTAssertEqual(
            DevicePageView.securityCloudRows(SecurityCloudFacts()).map { $0.value },
            Array(repeating: "Not reported", count: 5), "an absent value is not a blank")
    }

    func testNoRecordNoIdentifierAmbiguousAndNotCollectedGiveALineWithTheReasonsWords() {
        func lines(_ layer: SecurityLayer, _ state: LayerState) -> [DevicePageView.LayerSection] {
            DevicePageView.layerSections(for: device([layer: state]), collected: [:])
        }
        XCTAssertEqual(lines(.protect, .noRecord),
                       [.line(.protect, "No Jamf Protect record for this Mac")])
        XCTAssertEqual(lines(.securityCloud, .noRecord),
                       [.line(.securityCloud, "No Jamf Security Cloud record for this device")])
        XCTAssertEqual(lines(.securityCloud, .noIdentifier),
                       [.line(.securityCloud, "No identifier")])
        XCTAssertEqual(lines(.protect, .ambiguous), [.line(.protect, "Ambiguous")])
        XCTAssertEqual(lines(.securityCloud, .notCollected(.neverCollected)),
                       [.line(.securityCloud, "Never collected")])
        XCTAssertEqual(
            lines(.securityCloud, .notCollected(.noJoinKey(.mobileListWithoutUDID))),
            [.line(.securityCloud, "Not matchable: the mobile device list carries no UDID")])
    }

    func testJamfProOnlyDeviceGivesAnEmptyArray() {
        XCTAssertEqual(DevicePageView.layerSections(for: device(), collected: [:]), [])
    }

    /// The Jamf Protect section is drawn from `device.protect`, so a record adds no line here.
    func testAProtectRecordAddsNoLine() {
        XCTAssertEqual(
            DevicePageView.layerSections(for: device([.protect: .record]), collected: [:]), [])
    }

    func testWithheldLayerGivesOneLineAndNoSection() {
        let withheld = device([.securityCloud: .notCollected(.inventoryOlderThanSource(hours: 24))])
        XCTAssertEqual(
            DevicePageView.layerSections(for: withheld, collected: [.securityCloud: day]),
            [.line(.securityCloud,
                   "Not matched: the inventory is more than 24 hours older than this list")])
    }

    /// Both layers at once: Jamf Protect first, as the page lists them.
    func testBothLayersKeepOneOrder() {
        let both = device([.securityCloud: .noRecord, .protect: .noRecord])
        let layers: [SecurityLayer] = DevicePageView.layerSections(for: both, collected: [:])
            .compactMap { section in
                if case .line(let layer, _) = section { return layer }
                return nil
            }
        XCTAssertEqual(layers, [.protect, .securityCloud])
    }
}
