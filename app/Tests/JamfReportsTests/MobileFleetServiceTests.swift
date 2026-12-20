import XCTest
@testable import JamfReports

@MainActor
final class MobileFleetServiceTests: XCTestCase {

    func testLoadWithAllNilURLsReturnsEmpty() throws {
        let snapshot = MobileFleetService.load(listURL: nil, inventoryURL: nil, profilesURL: nil)

        XCTAssertEqual(snapshot, MobileFleetService.Snapshot.empty)
        XCTAssertFalse(snapshot.isDetected)
        XCTAssertEqual(snapshot.totalDevices, 0)
    }

    func testDecodeParityListOnly() throws {
        let listJSON = """
        [
            {
                "id": "1001",
                "name": "iPad-Lab-001",
                "model": "iPad",
                "serialNumber": "DMPH12345678",
                "username": "student001",
                "type": "iPad"
            },
            {
                "id": "1002",
                "name": "iPhone-Executive-002",
                "model": "iPhone 15",
                "serialNumber": "F2LW87654321",
                "username": "jexecutive",
                "type": "iPhone"
            },
            {
                "id": "1003",
                "name": "iPad-Marketing-003",
                "model": "iPad Pro",
                "serialNumber": "DMPH87654321",
                "username": "muser",
                "type": "iPad"
            }
        ]
        """

        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("test-mobile-list.json")
        try listJSON.write(to: tempURL, atomically: true, encoding: .utf8)

        let snapshot = MobileFleetService.load(listURL: tempURL, inventoryURL: nil, profilesURL: nil)

        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.totalDevices, 3)
        XCTAssertEqual(snapshot.iPadCount, 2)
        XCTAssertEqual(snapshot.iPhoneCount, 1)
        XCTAssertEqual(snapshot.appleTVCount, 0)
        XCTAssertEqual(snapshot.lightDevices.count, 3)
        XCTAssertEqual(snapshot.richDevices.count, 0)

        // Clean up
        try? FileManager.default.removeItem(at: tempURL)
    }

    func testDecodeParityInventoryDetails() throws {
        let inventoryJSON = """
        [
            {
                "mobileDeviceId": "1001",
                "deviceType": "iPad",
                "general": {
                    "displayName": "iPad-Lab-001",
                    "serialNumber": "DMPH12345678",
                    "osVersion": "18.2.1",
                    "managed": true,
                    "supervised": true,
                    "lastInventoryUpdateDate": "2025-01-10T14:30:00Z",
                    "deviceOwnershipType": "Institutional",
                    "activationLockEnabled": true,
                    "passcodeCompliant": true,
                    "dataProtectionEnabled": true,
                    "jailbreakDetected": "None"
                },
                "userAndLocation": {
                    "username": "student001",
                    "emailAddress": "student001@example.com",
                    "department": "Education",
                    "building": "Main Campus"
                }
            },
            {
                "mobileDeviceId": "1002",
                "deviceType": "iPhone",
                "general": {
                    "displayName": "iPhone-Executive-002",
                    "serialNumber": "F2LW87654321",
                    "osVersion": "18.1.1",
                    "managed": true,
                    "supervised": false,
                    "lastInventoryUpdateDate": "2025-01-09T16:45:00Z",
                    "deviceOwnershipType": "UserEnrollment",
                    "activationLockEnabled": false,
                    "passcodeCompliant": false,
                    "dataProtectionEnabled": true,
                    "jailbreakDetected": "Detected"
                },
                "userAndLocation": {
                    "username": "jexecutive",
                    "emailAddress": "j.executive@example.com",
                    "department": "Executive",
                    "building": "HQ"
                }
            }
        ]
        """

        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("test-mobile-inventory.json")
        try inventoryJSON.write(to: tempURL, atomically: true, encoding: .utf8)

        let snapshot = MobileFleetService.load(listURL: nil, inventoryURL: tempURL, profilesURL: nil)

        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.totalDevices, 2)
        XCTAssertEqual(snapshot.iPadCount, 1)
        XCTAssertEqual(snapshot.iPhoneCount, 1)
        XCTAssertEqual(snapshot.managedCount, 2)
        XCTAssertEqual(snapshot.supervisedCount, 1)
        XCTAssertEqual(snapshot.passcodeCompliantCount, 1)
        XCTAssertEqual(snapshot.activationLockEnabledCount, 1)
        XCTAssertEqual(snapshot.jailbreakDetectedCount, 1)
        XCTAssertEqual(snapshot.richDevices.count, 2)
        XCTAssertEqual(snapshot.lightDevices.count, 0)

        // The screen reads these once per load; they must be the snapshot's own figures.
        let figures = MobileFleetService.Figures(snapshot)
        XCTAssertEqual(figures.iPadCount, 1)
        XCTAssertEqual(figures.iPhoneCount, 1)
        XCTAssertEqual(figures.passcodeCompliantCount, 1)
        XCTAssertEqual(figures.activationLockEnabledCount, 1)
        XCTAssertEqual(figures.jailbreakDetectedCount, 1)
        XCTAssertEqual(figures.supervisionBreakdown.map(\.count),
                       snapshot.supervisionBreakdown.map(\.count))
        XCTAssertEqual(figures.supervisionSlices.map(\.count), [1, 1])
        XCTAssertEqual(figures.enrollmentMethodDistribution.map(\.count), [1, 1])
        XCTAssertEqual(figures.osDistribution.map(\.osVersion), ["18.2.1", "18.1.1"])
        XCTAssertTrue(figures.lightDevicesByID.isEmpty)

        // Clean up
        try? FileManager.default.removeItem(at: tempURL)
    }

    /// Tied counts list the newer version first, compared numerically, on
    /// every run: the rows no longer swap places between renders. Asserted on
    /// the comparator itself, because Dictionary order is fixed within one
    /// process and a count-only sort could pass by luck.
    func testOSDistributionOrderBreaksTiesByVersionDescending() {
        let order = MobileFleetService.osDistributionOrder
        XCTAssertTrue(order(("18.2.1", 2), ("17.6.1", 2)))
        XCTAssertFalse(order(("17.6.1", 2), ("18.2.1", 2)))
        XCTAssertTrue(order(("18.10", 1), ("18.2", 1)))
        XCTAssertFalse(order(("18.2", 1), ("18.10", 1)))
        XCTAssertTrue(order(("18.10", 1), ("9.3.6", 1)))
        XCTAssertFalse(order(("9.3.6", 1), ("18.10", 1)))
        XCTAssertTrue(order(("9.3.6", 3), ("18.10", 1)))
        XCTAssertFalse(order(("18.2.1", 2), ("18.2.1", 2)))
    }

    /// Six versions tied at one device each: a sort that ignored the tiebreak
    /// would land this exact order about once in 720 runs.
    func testOSDistributionUsesTheVersionTiebreak() {
        let versions = ["17.6.1", "18.2", "9.3.6", "18.10", "16.7.10", "18.2.1", "18.2.1"]
        let fleet = versions.map { version in
            MobileDeviceInventoryItem(
                mobileDeviceId: UUID().uuidString,
                general: MobileDeviceGeneral(
                    displayName: nil, serialNumber: nil, osVersion: version,
                    managed: nil, supervised: nil,
                    lastInventoryUpdateDate: nil, deviceOwnershipType: nil,
                    activationLockEnabled: nil, passcodeCompliant: nil,
                    dataProtectionEnabled: nil, jailbreakDetected: nil,
                    enrollmentMethodPrestage: nil
                )
            )
        }
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [], richDevices: fleet,
            profiles: [], sourceFile: nil, snapshotDate: nil
        )
        XCTAssertEqual(snapshot.osDistribution.map { $0.osVersion },
                       ["18.2.1", "18.10", "18.2", "17.6.1", "16.7.10", "9.3.6"])
        XCTAssertEqual(snapshot.osDistribution.map { $0.count }, [2, 1, 1, 1, 1, 1])
    }

    func testOSDistributionSortedAndComplete() throws {
        let inventoryJSON = """
        [
            {"mobileDeviceId": "1", "deviceType": "iPad", "general": {"osVersion": "18.2.1"}},
            {"mobileDeviceId": "2", "deviceType": "iPad", "general": {"osVersion": "18.2.1"}},
            {"mobileDeviceId": "3", "deviceType": "iPad", "general": {"osVersion": "18.2.1"}},
            {"mobileDeviceId": "4", "deviceType": "iPad", "general": {"osVersion": "18.1.1"}},
            {"mobileDeviceId": "5", "deviceType": "iPad", "general": {"osVersion": "18.1.1"}},
            {"mobileDeviceId": "6", "deviceType": "iPad", "general": {"osVersion": "17.6.1"}},
            {"mobileDeviceId": "7", "deviceType": "iPad", "general": {"osVersion": "17.5.1"}},
            {"mobileDeviceId": "8", "deviceType": "iPad", "general": {"osVersion": "17.4.1"}},
            {"mobileDeviceId": "9", "deviceType": "iPad", "general": {"osVersion": "17.3.1"}},
            {"mobileDeviceId": "10", "deviceType": "iPad", "general": {"osVersion": "17.2.1"}},
            {"mobileDeviceId": "11", "deviceType": "iPad", "general": {"osVersion": "17.1.1"}},
            {"mobileDeviceId": "12", "deviceType": "iPad", "general": {"osVersion": "16.7.1"}},
            {"mobileDeviceId": "13", "deviceType": "iPad", "general": {"osVersion": "16.6.1"}},
            {"mobileDeviceId": "14", "deviceType": "iPad", "general": {"osVersion": "16.5.1"}},
            {"mobileDeviceId": "15", "deviceType": "iPad", "general": {"osVersion": "16.4.1"}}
        ]
        """

        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("test-os-distribution.json")
        try inventoryJSON.write(to: tempURL, atomically: true, encoding: .utf8)

        let snapshot = MobileFleetService.load(listURL: nil, inventoryURL: tempURL, profilesURL: nil)

        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.totalDevices, 15)

        // Sorted by count (descending) with every version: the screen caps it and says "N of M"
        let osDistribution = snapshot.osDistribution
        XCTAssertEqual(osDistribution.count, 12)

        // First should be most common (18.2.1 with 3 devices)
        XCTAssertEqual(osDistribution.first?.osVersion, "18.2.1")
        XCTAssertEqual(osDistribution.first?.count, 3)

        // Second should be second most common (18.1.1 with 2 devices)
        if osDistribution.count > 1 {
            XCTAssertEqual(osDistribution[1].osVersion, "18.1.1")
            XCTAssertEqual(osDistribution[1].count, 2)
        }

        // Clean up
        try? FileManager.default.removeItem(at: tempURL)
    }

    func testEmptyArraysStillDetected() throws {
        let emptyListJSON = "[]"

        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("test-empty-list.json")
        try emptyListJSON.write(to: tempURL, atomically: true, encoding: .utf8)

        let snapshot = MobileFleetService.load(listURL: tempURL, inventoryURL: nil, profilesURL: nil)

        XCTAssertTrue(snapshot.isDetected) // File exists, so detected = true
        XCTAssertEqual(snapshot.totalDevices, 0)
        XCTAssertEqual(snapshot.iPadCount, 0)
        XCTAssertEqual(snapshot.iPhoneCount, 0)

        // Clean up
        try? FileManager.default.removeItem(at: tempURL)
    }

    func testAProfilesOnlySnapshotIsDetected() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("profiles-only-\(UUID().uuidString).json")
        try "[]".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let snapshot = MobileFleetService.load(listURL: nil, inventoryURL: nil, profilesURL: url)

        XCTAssertTrue(snapshot.isDetected)
    }


    // MARK: - CacheSource derivation

    func testCacheSourceWithNilSnapshotDate() {
        let snapshot = MobileFleetService.Snapshot(
            isDetected: false,
            lightDevices: [],
            richDevices: [],
            profiles: [],
            sourceFile: nil,
            snapshotDate: nil
        )
        XCTAssertEqual(snapshot.cacheSource, .neverFetchedLive)
    }

    func testCacheSourceWithFreshSnapshotDate() {
        let recent = Date(timeIntervalSinceNow: -1800) // 30 minutes ago
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true,
            lightDevices: [],
            richDevices: [],
            profiles: [],
            sourceFile: nil,
            snapshotDate: recent
        )
        XCTAssertEqual(snapshot.cacheSource, .fresh)
    }

    func testCacheSourceWithStaleSnapshotDate() {
        // Inventory tier: stale after three missed 2-day collects.
        let stale = Date(timeIntervalSinceNow: -7 * 86_400)
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true,
            lightDevices: [],
            richDevices: [],
            profiles: [],
            sourceFile: nil,
            snapshotDate: stale
        )
        XCTAssertEqual(snapshot.cacheSource, .stale(at: stale))
    }

    // MARK: - Enrollment method + supervision (PR-3 surface)

    func testEnrollmentMethodLabelMapsKnownEnums() {
        XCTAssertEqual(
            MobileFleetService.Snapshot.enrollmentMethodLabel(for: "Institutional"),
            "ADE / Institutional"
        )
        XCTAssertEqual(
            MobileFleetService.Snapshot.enrollmentMethodLabel(for: "UserEnrollment"),
            "User Enrollment"
        )
        XCTAssertEqual(
            MobileFleetService.Snapshot.enrollmentMethodLabel(for: "AccountDrivenUserEnrollment"),
            "Account-Driven User Enrollment"
        )
        XCTAssertEqual(
            MobileFleetService.Snapshot.enrollmentMethodLabel(for: "AccountDrivenDeviceEnrollment"),
            "Account-Driven Device Enrollment"
        )
    }

    func testEnrollmentMethodLabelPassesUnknownValueThrough() {
        XCTAssertEqual(
            MobileFleetService.Snapshot.enrollmentMethodLabel(for: "SomeNewServerEnum"),
            "SomeNewServerEnum"
        )
    }

    func testEnrollmentMethodDistributionAndSupervisionCounts() throws {
        let inventoryJSON = """
        [
            {
                "mobileDeviceId": "1",
                "deviceType": "iPad",
                "general": {
                    "managed": true, "supervised": true,
                    "deviceOwnershipType": "Institutional"
                },
                "applications": [
                    {"identifier": "com.apple.x", "name": "X"},
                    {"identifier": "com.apple.y", "name": "Y"}
                ]
            },
            {
                "mobileDeviceId": "2",
                "deviceType": "iPad",
                "general": {
                    "managed": true, "supervised": false,
                    "deviceOwnershipType": "Institutional"
                }
            },
            {
                "mobileDeviceId": "3",
                "deviceType": "iPhone",
                "general": {
                    "managed": true, "supervised": true,
                    "deviceOwnershipType": "UserEnrollment"
                }
            },
            {
                "mobileDeviceId": "4",
                "deviceType": "iPhone",
                "general": {
                    "managed": false, "supervised": false,
                    "deviceOwnershipType": "AccountDrivenUserEnrollment"
                }
            }
        ]
        """
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("test-mobile-enrollment.json")
        try inventoryJSON.write(to: tempURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let snapshot = MobileFleetService.load(
            listURL: nil,
            inventoryURL: tempURL,
            profilesURL: nil
        )

        XCTAssertEqual(snapshot.managedCount, 3)
        XCTAssertEqual(snapshot.unmanagedCount, 1)
        XCTAssertEqual(snapshot.supervisedCount, 2)

        let distribution = snapshot.enrollmentMethodDistribution
        // Sorted descending by count; Institutional has 2, the rest 1 each.
        XCTAssertEqual(distribution.first?.method, "ADE / Institutional")
        XCTAssertEqual(distribution.first?.count, 2)
        XCTAssertEqual(distribution.count, 3)

        let breakdown = snapshot.supervisionBreakdown
        let supervised = breakdown.first { $0.role == .supervised }?.count
        let unsupervised = breakdown.first { $0.role == .unsupervised }?.count
        let unmanaged = breakdown.first { $0.role == .unmanaged }?.count
        XCTAssertEqual(supervised, 2)
        XCTAssertEqual(unsupervised, 1)
        XCTAssertEqual(unmanaged, 1)
    }

    /// No device carries `applications`: the collect never asks for that section.
    func testApplicationsAreAbsentWhenTheCollectDidNotAskForThem() throws {
        let inventoryJSON = """
        [
            {
                "mobileDeviceId": "1",
                "deviceType": "iPad",
                "general": {"managed": true, "supervised": true}
            }
        ]
        """
        let tempURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("test-mobile-null-apps.json")
        try inventoryJSON.write(to: tempURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let snapshot = MobileFleetService.load(
            listURL: nil,
            inventoryURL: tempURL,
            profilesURL: nil
        )
        let device = try XCTUnwrap(snapshot.richDevices.first)
        XCTAssertNil(device.applications)
    }

    // MARK: - Fields the collected inventory never carries

    /// Devices whose GENERAL section lacks every posture field (the collected
    /// shape) report unknown counts, not zeros and not "Clean".
    func testPostureCountsAreNilWhenNoDeviceCarriesTheFields() throws {
        let inventoryJSON = """
        [
            {"mobileDeviceId": "1", "deviceType": "iOS",
             "general": {"managed": true, "supervised": false, "sharedIpad": false}},
            {"mobileDeviceId": "2", "deviceType": "iOS",
             "general": {"managed": true, "supervised": true, "jailbreakDetected": "  "}}
        ]
        """
        let snapshot = try loadInventory(inventoryJSON)

        XCTAssertEqual(snapshot.totalDevices, 2)
        XCTAssertNil(snapshot.passcodeCompliantCount)
        XCTAssertNil(snapshot.activationLockEnabledCount)
        XCTAssertNil(snapshot.jailbreakDetectedCount, "a blank status is not a report")
    }

    /// One device carrying a field is enough to make the count real, and a
    /// reported `false` counts as reported.
    func testPostureCountIsReportedWhenOneDeviceCarriesTheField() throws {
        let inventoryJSON = """
        [
            {"mobileDeviceId": "1", "deviceType": "iOS",
             "general": {"passcodeCompliant": false, "activationLockEnabled": true,
                         "jailbreakDetected": "None"},
             "applications": []},
            {"mobileDeviceId": "2", "deviceType": "iOS", "general": {"managed": true}}
        ]
        """
        let snapshot = try loadInventory(inventoryJSON)

        XCTAssertEqual(snapshot.passcodeCompliantCount, 0)
        XCTAssertEqual(snapshot.activationLockEnabledCount, 1)
        XCTAssertEqual(snapshot.jailbreakDetectedCount, 0)
    }

    /// The real collected shape: GENERAL only, `applications` null everywhere.
    func testCollectedInventoryFixtureReportsUnknownPostureCounts() throws {
        let url = TestFixtures.dir(
            "jamf-cli-data/mobile-device-inventory-details/mobile-device-inventory-details.json"
        )
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw XCTSkip("mobile-device-inventory-details fixture not available")
        }
        let snapshot = MobileFleetService.load(listURL: nil, inventoryURL: url, profilesURL: nil)

        XCTAssertNil(snapshot.passcodeCompliantCount)
        XCTAssertNil(snapshot.activationLockEnabledCount)
        XCTAssertNil(snapshot.jailbreakDetectedCount)
    }

    private func loadInventory(_ json: String) throws -> MobileFleetService.Snapshot {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mobile-inventory-\(UUID().uuidString).json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        return MobileFleetService.load(listURL: nil, inventoryURL: url, profilesURL: nil)
    }

    // MARK: - sourceDates (freshness chip row)

    func testSourceDatesPopulatedForPresentKinds() throws {
        let tmp = FileManager.default.temporaryDirectory
        let listURL = tmp.appendingPathComponent("sourcedates-mobile-list-\(UUID().uuidString).json")
        let inventoryURL = tmp.appendingPathComponent("sourcedates-mobile-inventory-\(UUID().uuidString).json")
        try "[]".write(to: listURL, atomically: true, encoding: .utf8)
        try "[]".write(to: inventoryURL, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: listURL)
            try? FileManager.default.removeItem(at: inventoryURL)
        }

        let snapshot = MobileFleetService.load(
            listURL: listURL, inventoryURL: inventoryURL, profilesURL: nil
        )

        XCTAssertNotNil(snapshot.sourceDates["mobile-devices-list"])
        XCTAssertNil(snapshot.sourceDates["mobile-device-inventory-details"],
                     "the retired kind has no freshness chip")
        XCTAssertNil(snapshot.sourceDates["classic-ios-profiles"])
    }

    func testSourceDatesEmptyWhenAllURLsNil() {
        let snapshot = MobileFleetService.load(listURL: nil, inventoryURL: nil, profilesURL: nil)
        XCTAssertTrue(snapshot.sourceDates.isEmpty)
    }

    // MARK: - Form factor classification (iPad/iPhone bug)

    func testClassifyFormFactorPrefersModelIdentifier() {
        XCTAssertEqual(
            MobileFleetService.classifyFormFactor(
                model: "iPhone 5 (CDMA)", modelIdentifier: "iPhone5,2", deviceType: "iOS"),
            .iPhone)
        XCTAssertEqual(
            MobileFleetService.classifyFormFactor(
                model: "iPad Air", modelIdentifier: "iPad13,1", deviceType: "iOS"),
            .iPad)
        XCTAssertEqual(
            MobileFleetService.classifyFormFactor(
                model: "Apple TV 4K", modelIdentifier: "AppleTV5,3", deviceType: "tvOS"),
            .appleTV)
    }

    /// Jamf Pro 11.34 reports Apple Vision Pro in update plans as `VISION_PRO`. Shapes follow
    /// Apple's model identifier and Jamf's type name; no real inventory row was captured yet.
    func testClassifyFormFactorKnowsVisionPro() {
        XCTAssertEqual(MobileFleetService.classifyFormFactor(
            model: "Apple Vision Pro", modelIdentifier: "RealityDevice14,1", deviceType: "visionOS"),
            .visionPro)
        XCTAssertEqual(MobileFleetService.classifyFormFactor(
            model: nil, modelIdentifier: nil, deviceType: "VISION_PRO"), .visionPro)
        XCTAssertEqual(MobileFleetService.classifyFormFactor(
            model: "Apple Vision Pro", modelIdentifier: nil, deviceType: nil), .visionPro)
        XCTAssertEqual(MobileFleetService.typeLabel(for: .visionPro, deviceType: nil),
                       "Apple Vision Pro")
    }

    func testClassifyFormFactorDeviceTypeIsOnlyOSFamily() {
        // deviceType "iOS" alone carries no form factor → other.
        XCTAssertEqual(
            MobileFleetService.classifyFormFactor(
                model: nil, modelIdentifier: nil, deviceType: "iOS"),
            .other)
        // Legacy/list shapes that put the form factor in deviceType still classify.
        XCTAssertEqual(
            MobileFleetService.classifyFormFactor(
                model: nil, modelIdentifier: nil, deviceType: "iPad"),
            .iPad)
        XCTAssertEqual(
            MobileFleetService.classifyFormFactor(
                model: nil, modelIdentifier: nil, deviceType: "tvOS"),
            .appleTV)
    }

    /// The production/dummy shape: rich `mobile-device-inventory-details` arrives
    /// with `hardware: null` and `deviceType: "iOS"`, while the lighter
    /// `mobile-devices-list` carries `hardware.model`. Counts must classify from
    /// the populated source, not collapse to 0.
    func testCountsClassifyFromListWhenInventoryHardwareNull() throws {
        let inventoryJSON = """
        [
          {"mobileDeviceId":"1","deviceType":"iOS","hardware":null},
          {"mobileDeviceId":"2","deviceType":"iOS","hardware":null},
          {"mobileDeviceId":"3","deviceType":"iOS","hardware":null}
        ]
        """
        let listJSON = """
        [
          {"id":"1","deviceType":"iOS",
           "hardware":{"model":"iPhone 5 (CDMA)","modelIdentifier":"iPhone5,2"}},
          {"id":"2","deviceType":"iOS",
           "hardware":{"model":"iPad Air","modelIdentifier":"iPad13,1"}},
          {"id":"3","deviceType":"tvOS",
           "hardware":{"model":"Apple TV 4K","modelIdentifier":"AppleTV5,3"}}
        ]
        """
        let tmp = FileManager.default.temporaryDirectory
        let listURL = tmp.appendingPathComponent("ff-list-\(UUID().uuidString).json")
        let inventoryURL = tmp.appendingPathComponent("ff-inv-\(UUID().uuidString).json")
        try listJSON.write(to: listURL, atomically: true, encoding: .utf8)
        try inventoryJSON.write(to: inventoryURL, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: listURL)
            try? FileManager.default.removeItem(at: inventoryURL)
        }

        let snapshot = MobileFleetService.load(
            listURL: listURL, inventoryURL: inventoryURL, profilesURL: nil)

        // total stays richDevices.count (inventory-details wins), but form factor
        // is read from the list, which carries the model data.
        XCTAssertEqual(snapshot.totalDevices, 3)
        XCTAssertEqual(snapshot.iPhoneCount, 1)
        XCTAssertEqual(snapshot.iPadCount, 1)
        XCTAssertEqual(snapshot.appleTVCount, 1)
    }

    /// The families and "Other" count the devices `totalDevices` counts. A list row no
    /// inventory device joins is no device of the total, and an inventory device with no list
    /// row and no hardware of its own is one no family names.
    func testTheFamiliesAndOtherCountTheDevicesTheTotalCounts() throws {
        let inventory = try JSONDecoder().decode([MobileDeviceInventoryItem].self, from: Data("""
        [
          {"mobileDeviceId":"1","deviceType":"iOS","hardware":null},
          {"mobileDeviceId":"2","deviceType":"iOS","hardware":null},
          {"mobileDeviceId":"3","deviceType":"iOS","hardware":null},
          {"mobileDeviceId":"4","deviceType":"iOS","hardware":null}
        ]
        """.utf8))
        let list = try JSONDecoder().decode([MobileDeviceListRow].self, from: Data("""
        [
          {"id":"1","hardware":{"model":"iPhone 15","modelIdentifier":"iPhone16,1"}},
          {"id":"2","hardware":{"model":"iPad Air","modelIdentifier":"iPad13,1"}},
          {"id":"3","hardware":{"model":"Pixel 8"},"deviceType":"Android"},
          {"id":"8","hardware":{"model":"iPad Air","modelIdentifier":"iPad13,1"}},
          {"id":"9","hardware":{"model":"iPad Air","modelIdentifier":"iPad13,1"}}
        ]
        """.utf8))
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: list, richDevices: inventory, profiles: [],
            sourceFile: nil, snapshotDate: nil)

        XCTAssertEqual(snapshot.totalDevices, 4)
        XCTAssertEqual(snapshot.iPhoneCount, 1)
        XCTAssertEqual(snapshot.iPadCount, 1, "the two rows no device joins are not counted")
        XCTAssertEqual(snapshot.otherCount, 2, "the Pixel and the device with no list row")
        XCTAssertEqual(
            snapshot.iPadCount + snapshot.iPhoneCount + snapshot.appleTVCount
                + snapshot.visionProCount + snapshot.otherCount, snapshot.totalDevices)

        let listOnly = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: list, richDevices: [], profiles: [],
            sourceFile: nil, snapshotDate: nil)
        XCTAssertEqual(listOnly.totalDevices, 5)
        XCTAssertEqual(listOnly.iPadCount, 3)
        XCTAssertEqual(listOnly.otherCount, 1)
    }

    /// When rich inventory-details DOES carry hardware, counts classify from it.
    func testCountsClassifyFromInventoryHardwareWhenPresent() throws {
        let inventoryJSON = """
        [
          {"mobileDeviceId":"1","deviceType":"iOS",
           "hardware":{"model":"iPhone 15","modelIdentifier":"iPhone16,1"}},
          {"mobileDeviceId":"2","deviceType":"iOS",
           "hardware":{"model":"iPad Pro","modelIdentifier":"iPad14,3"}}
        ]
        """
        let tmp = FileManager.default.temporaryDirectory
        let inventoryURL = tmp.appendingPathComponent("ff-inv2-\(UUID().uuidString).json")
        try inventoryJSON.write(to: inventoryURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: inventoryURL) }

        let snapshot = MobileFleetService.load(
            listURL: nil, inventoryURL: inventoryURL, profilesURL: nil)

        XCTAssertEqual(snapshot.totalDevices, 2)
        XCTAssertEqual(snapshot.iPhoneCount, 1)
        XCTAssertEqual(snapshot.iPadCount, 1)
        XCTAssertEqual(snapshot.appleTVCount, 0)
    }

    // MARK: - Devices table Type pill

    /// The collected shape: the inventory row says only "iOS" and has no
    /// hardware, so the form factor comes from the list row with the same id.
    func testFormFactorOfInventoryRowReadsTheMatchingListRow() throws {
        let json = """
        [{"id": "7", "name": "Device 7", "model": "iPad Air", "type": "ios"}]
        """
        let rows = try JSONDecoder().decode([MobileDeviceListRow].self, from: Data(json.utf8))
        let device = MobileDeviceInventoryItem(mobileDeviceId: "7", deviceType: "iOS")

        let joined = MobileFleetService.formFactor(of: device, listRow: rows.first)
        XCTAssertEqual(joined, .iPad)
        XCTAssertEqual(MobileFleetService.typeLabel(for: joined, deviceType: "iOS"), "iPad")

        let alone = MobileFleetService.formFactor(of: device, listRow: nil)
        XCTAssertEqual(alone, .other)
        XCTAssertEqual(MobileFleetService.typeLabel(for: alone, deviceType: "iOS"), "iOS")
        XCTAssertEqual(MobileFleetService.typeLabel(for: .other, deviceType: nil), "Unknown")
        XCTAssertEqual(MobileFleetService.typeLabel(for: .other, deviceType: "  "), "Unknown")
        XCTAssertEqual(MobileFleetService.typeLabel(for: .appleTV, deviceType: "tvOS"), "Apple TV")
    }

    /// A row's own hardware section wins over its list row.
    func testFormFactorOfInventoryRowPrefersItsOwnHardware() throws {
        let json = """
        [{"id": "7", "model": "iPad Air"}]
        """
        let rows = try JSONDecoder().decode([MobileDeviceListRow].self, from: Data(json.utf8))
        let device = MobileDeviceInventoryItem(
            mobileDeviceId: "7",
            deviceType: "iOS",
            hardware: MobileDeviceHardware(model: "iPhone 15", modelIdentifier: "iPhone16,1")
        )
        XCTAssertEqual(MobileFleetService.formFactor(of: device, listRow: rows.first), .iPhone)
    }

    func testLightDevicesByIDKeepsTheFirstRowForARepeatedID() throws {
        let json = """
        [{"id": "1", "name": "First"}, {"id": "1", "name": "Second"}, {"name": "No ID"}]
        """
        let rows = try JSONDecoder().decode([MobileDeviceListRow].self, from: Data(json.utf8))
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: rows, richDevices: [], profiles: [],
            sourceFile: nil, snapshotDate: nil
        )
        XCTAssertEqual(snapshot.lightDevicesByID.count, 1)
        XCTAssertEqual(snapshot.lightDevicesByID["1"]?.name, "First")
    }

    /// Per-row pills over the collected fixtures agree with the iPad and iPhone
    /// tiles, and no row falls back to the OS family.
    func testTypePillsOverCollectedFixturesMatchTheFormFactorTiles() throws {
        let listURL = TestFixtures.dir("jamf-cli-data/mobile-devices-list/mobile-devices-list.json")
        let inventoryURL = TestFixtures.dir(
            "jamf-cli-data/mobile-device-inventory-details/mobile-device-inventory-details.json"
        )
        guard FileManager.default.fileExists(atPath: listURL.path),
              FileManager.default.fileExists(atPath: inventoryURL.path) else {
            throw XCTSkip("mobile fixtures not available")
        }
        let snapshot = MobileFleetService.load(
            listURL: listURL, inventoryURL: inventoryURL, profilesURL: nil
        )
        let byID = snapshot.lightDevicesByID
        let labels = snapshot.richDevices.map { device in
            MobileFleetService.typeLabel(
                for: MobileFleetService.formFactor(
                    of: device, listRow: device.mobileDeviceId.flatMap { byID[$0] }
                ),
                deviceType: device.deviceType
            )
        }

        XCTAssertGreaterThan(snapshot.iPadCount + snapshot.iPhoneCount, 0)
        XCTAssertEqual(labels.filter { $0 == "iPad" }.count, snapshot.iPadCount)
        XCTAssertEqual(labels.filter { $0 == "iPhone" }.count, snapshot.iPhoneCount)
        XCTAssertFalse(labels.contains("iOS"), "no row should fall back to the OS family")
    }

    // MARK: - deviceCount(fromMobileDevicesListData:) — Managed Devices summary field

    /// Real jamf-cli shape: a bare array, no envelope. Mirrors `loadDeviceList`.
    func testDeviceCountFromBareArrayFixture() throws {
        let url = TestFixtures.dir("jamf-cli-data/mobile-devices-list/mobile-devices-list.json")
        let data = try Data(contentsOf: url)

        let count = MobileFleetService.deviceCount(fromMobileDevicesListData: data)

        // Fixture is decoded elsewhere against this same file; assert only
        // that the bare-array path decodes and returns a positive count —
        // avoids pinning the fixture's exact row count in two places.
        XCTAssertNotNil(count)
        XCTAssertGreaterThan(count ?? 0, 0)
    }

    func testDeviceCountFromEnvelopePrefersTotalCount() throws {
        let json = """
        {"totalCount": 42, "results": [{"id": "1", "name": "iPad-1"}]}
        """
        let count = MobileFleetService.deviceCount(fromMobileDevicesListData: Data(json.utf8))
        XCTAssertEqual(count, 42, "totalCount must win over results.count when both are present")
    }

    func testDeviceCountFromEnvelopeFallsBackToResultsCountWhenTotalCountAbsent() throws {
        let json = """
        {"results": [{"id": "1", "name": "iPad-1"}, {"id": "2", "name": "iPad-2"}]}
        """
        let count = MobileFleetService.deviceCount(fromMobileDevicesListData: Data(json.utf8))
        XCTAssertEqual(count, 2)
    }

    func testDeviceCountFromBareArrayCountsRows() throws {
        let json = """
        [{"id": "1", "name": "iPad-1"}, {"id": "2", "name": "iPad-2"}, {"id": "3", "name": "iPad-3"}]
        """
        let count = MobileFleetService.deviceCount(fromMobileDevicesListData: Data(json.utf8))
        XCTAssertEqual(count, 3)
    }

    func testDeviceCountReturnsNilForUndecodableData() throws {
        let count = MobileFleetService.deviceCount(fromMobileDevicesListData: Data("not json".utf8))
        XCTAssertNil(count, "undecodable data must be nil, never a fabricated 0")
    }

    // MARK: - Supervision donut filter

    private func inventoryItem(managed: Bool?, supervised: Bool?) -> MobileDeviceInventoryItem {
        MobileDeviceInventoryItem(
            mobileDeviceId: UUID().uuidString,
            general: MobileDeviceGeneral(
                displayName: nil, serialNumber: nil, osVersion: nil,
                managed: managed, supervised: supervised,
                lastInventoryUpdateDate: nil, deviceOwnershipType: nil,
                activationLockEnabled: nil, passcodeCompliant: nil,
                dataProtectionEnabled: nil, jailbreakDetected: nil,
                enrollmentMethodPrestage: nil
            )
        )
    }

    func testSupervisionRolePlacesEachManagedAndSupervisedPair() {
        typealias Role = MobileFleetService.SupervisionRole
        let cases: [(managed: Bool?, supervised: Bool?, role: Role?)] = [
            (nil, true, nil),
            (nil, nil, nil),
            (false, true, .unmanaged),
            (false, false, .unmanaged),
            (false, nil, .unmanaged),
            (true, true, .supervised),
            (true, false, .unsupervised),
            (true, nil, nil),
        ]
        for (index, entry) in cases.enumerated() {
            let item = inventoryItem(managed: entry.managed, supervised: entry.supervised)
            XCTAssertEqual(
                MobileFleetService.supervisionRole(of: item), entry.role, "case \(index)"
            )
        }
        let noGeneral = MobileDeviceInventoryItem(mobileDeviceId: "1", deviceType: "iOS")
        XCTAssertNil(MobileFleetService.supervisionRole(of: noGeneral))
    }

    /// The donut's buckets are exactly what the table filter selects.
    func testSupervisionBreakdownCountsThroughSupervisionRole() {
        let fleet = [
            inventoryItem(managed: true, supervised: true),
            inventoryItem(managed: true, supervised: true),
            inventoryItem(managed: true, supervised: false),
            inventoryItem(managed: false, supervised: true),
            inventoryItem(managed: nil, supervised: true),
            inventoryItem(managed: true, supervised: nil),
        ]
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [], richDevices: fleet, profiles: [],
            sourceFile: nil, snapshotDate: nil
        )

        let breakdown = snapshot.supervisionBreakdown
        XCTAssertEqual(breakdown.map { $0.role }, MobileFleetService.SupervisionRole.allCases)
        XCTAssertEqual(
            breakdown.map { $0.label }, ["Supervised", "Unsupervised", "Unmanaged", "Unknown"]
        )
        XCTAssertEqual(breakdown.map { $0.count }, [2, 1, 1, 2])
        XCTAssertEqual(breakdown.reduce(0) { $0 + $1.count }, snapshot.totalDevices)
        for slice in breakdown {
            XCTAssertEqual(
                MobileFleetService.devices(fleet, in: slice.role).count, slice.count, slice.label
            )
        }
        XCTAssertEqual(MobileFleetService.devices(fleet, in: nil).count, fleet.count)
        XCTAssertEqual(snapshot.supervisionSlices.map { $0.role }.last, .unknown)
    }

    /// A fleet whose every device has a supervision state shows no Unknown
    /// row, while an empty known bucket keeps its row.
    func testSupervisionBreakdownOmitsAnEmptyUnknownRow() {
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [],
            richDevices: [
                inventoryItem(managed: true, supervised: true),
                inventoryItem(managed: false, supervised: nil),
            ],
            profiles: [], sourceFile: nil, snapshotDate: nil
        )
        let breakdown = snapshot.supervisionBreakdown
        XCTAssertEqual(breakdown.map { $0.role }, [.supervised, .unsupervised, .unmanaged])
        XCTAssertEqual(breakdown.map { $0.count }, [1, 0, 1])
    }

    func testSupervisionSlicesDropEmptyBuckets() {
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [],
            richDevices: [
                inventoryItem(managed: true, supervised: true),
                inventoryItem(managed: false, supervised: nil),
            ],
            profiles: [], sourceFile: nil, snapshotDate: nil
        )
        let slices = snapshot.supervisionSlices
        XCTAssertEqual(slices.map { $0.role }, [.supervised, .unmanaged])
        XCTAssertEqual(slices.map { $0.count }, [1, 1])
    }

    /// An angle value is the running device count at an angle; each slice
    /// owns the values up to and including its running total.
    func testRoleAtAngleValueWalksRunningTotals() {
        let slices: [MobileFleetService.SupervisionSlice] = [
            (role: .supervised, count: 20),
            (role: .unsupervised, count: 3),
            (role: .unmanaged, count: 2),
        ]
        let expected: [(value: Double, role: MobileFleetService.SupervisionRole?)] = [
            (0, .supervised), (19.5, .supervised), (20, .supervised),
            (20.5, .unsupervised), (21, .unsupervised), (23, .unsupervised),
            (23.5, .unmanaged), (24, .unmanaged), (25, .unmanaged),
            (26, nil), (-0.5, nil),
        ]
        for entry in expected {
            XCTAssertEqual(
                MobileFleetService.role(atAngleValue: entry.value, in: slices), entry.role,
                "value \(entry.value)"
            )
        }
        XCTAssertNil(MobileFleetService.role(atAngleValue: .nan, in: slices))
    }

    /// An empty bucket owns no angle, not even 0.
    func testRoleAtAngleValueSkipsEmptySlices() {
        let slices: [MobileFleetService.SupervisionSlice] = [
            (role: .supervised, count: 0),
            (role: .unsupervised, count: 5),
        ]
        XCTAssertEqual(MobileFleetService.role(atAngleValue: 0, in: slices), .unsupervised)
        XCTAssertNil(MobileFleetService.role(atAngleValue: 1, in: []))
    }

    private static let ringSlices: [MobileFleetService.SupervisionSlice] = [
        (role: .supervised, count: 20),
        (role: .unsupervised, count: 3),
        (role: .unmanaged, count: 2),
    ]

    /// A point `radius` from the plot's centre at `degrees` clockwise from 12 o'clock.
    private func point(degrees: Double, radius: Double, in size: CGSize) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(
            x: size.width / 2 + radius * sin(radians),
            y: size.height / 2 - radius * cos(radians)
        )
    }

    private func roleAt(
        degrees: Double, radius: Double, in size: CGSize,
        slices: [MobileFleetService.SupervisionSlice]? = nil
    ) -> MobileFleetService.SupervisionRole? {
        MobileFleetService.role(
            at: point(degrees: degrees, radius: radius, in: size), plotSize: size,
            innerRadiusRatio: 0.62, in: slices ?? Self.ringSlices
        )
    }

    /// 20/3/2 devices: supervised spans 0–288°, unsupervised to 331.2°, unmanaged to 360°.
    func testRoleAtPointWalksTheRingClockwiseFrom12() {
        let size = CGSize(width: 200, height: 200)
        let expected: [(degrees: Double, role: MobileFleetService.SupervisionRole)] = [
            (1, .supervised), (90, .supervised), (180, .supervised),
            (300, .unsupervised), (345, .unmanaged), (359, .unmanaged),
        ]
        for entry in expected {
            XCTAssertEqual(
                roleAt(degrees: entry.degrees, radius: 80, in: size), entry.role,
                "\(entry.degrees)°"
            )
        }
    }

    /// Two equal slices: 3 o'clock is the first, 9 o'clock the second. A
    /// counterclockwise or flipped conversion swaps them.
    func testRoleAtPointIsClockwise() {
        let size = CGSize(width: 200, height: 200)
        let halves: [MobileFleetService.SupervisionSlice] = [
            (role: .supervised, count: 1), (role: .unmanaged, count: 1),
        ]
        XCTAssertEqual(roleAt(degrees: 90, radius: 80, in: size, slices: halves), .supervised)
        XCTAssertEqual(roleAt(degrees: 270, radius: 80, in: size, slices: halves), .unmanaged)
    }

    func testRoleAtPointIgnoresTheHoleAndOutsideTheRing() {
        let size = CGSize(width: 200, height: 200)
        let hole = MobileFleetService.role(
            at: CGPoint(x: 100, y: 100), plotSize: size, innerRadiusRatio: 0.62,
            in: Self.ringSlices
        )
        XCTAssertNil(hole)
        XCTAssertNil(roleAt(degrees: 45, radius: 50, in: size))
        XCTAssertNil(roleAt(degrees: 45, radius: 61, in: size))
        XCTAssertNotNil(roleAt(degrees: 45, radius: 62, in: size))
        XCTAssertNotNil(roleAt(degrees: 45, radius: 100, in: size))
        for corner in [CGPoint(x: 5, y: 5), CGPoint(x: 100, y: -1)] {
            XCTAssertNil(
                MobileFleetService.role(
                    at: corner, plotSize: size, innerRadiusRatio: 0.62, in: Self.ringSlices
                ),
                "\(corner)"
            )
        }
    }

    /// The ring's radius is half the plot's shorter side, not its width.
    func testRoleAtPointUsesThePlotsShorterSide() {
        let size = CGSize(width: 300, height: 200)
        XCTAssertEqual(roleAt(degrees: 0, radius: 85, in: size), .supervised)
        XCTAssertNil(roleAt(degrees: 90, radius: 110, in: size))
    }

    func testRoleAtPointNeedsSlicesAndASize() {
        let size = CGSize(width: 200, height: 200)
        XCTAssertNil(roleAt(degrees: 90, radius: 80, in: size, slices: []))
        XCTAssertNil(roleAt(degrees: 90, radius: 80, in: .zero))
        let empty: [MobileFleetService.SupervisionSlice] = [
            (role: .supervised, count: 0), (role: .unmanaged, count: 0),
        ]
        XCTAssertNil(roleAt(degrees: 90, radius: 80, in: size, slices: empty))
    }

    /// The table filters before its 50-row cap, so a bucket whose devices all
    /// sit after the fleet's first 50 still reaches the table, in order.
    func testDevicesInRoleFiltersTheWholeFleetInOrder() {
        let supervised = (0..<55).map { _ in inventoryItem(managed: true, supervised: true) }
        let unmanaged = (0..<5).map { _ in inventoryItem(managed: false, supervised: nil) }
        let fleet = supervised + unmanaged

        let filtered = MobileFleetService.devices(fleet, in: .unmanaged)
        XCTAssertEqual(filtered.map { $0.mobileDeviceId }, unmanaged.map { $0.mobileDeviceId })
        XCTAssertEqual(MobileFleetService.devices(fleet, in: nil).count, 60)
    }

    // MARK: - Posture flags: security section first, general as the older location

    private func decodeDevice(_ json: String) throws -> MobileDeviceInventoryItem {
        try JSONDecoder().decode(MobileDeviceInventoryItem.self, from: Data(json.utf8))
    }

    /// Jamf calls a device compliant when no profile requires a passcode; none is set.
    func testNoPasscodeSetIsNotCompliantWhateverJamfSays() throws {
        let none = try decodeDevice(
            #"{"mobileDeviceId": "1", "security": "#
            + #"{"passcodeCompliant": true, "passcodePresent": false}}"#)
        let set = try decodeDevice(
            #"{"mobileDeviceId": "2", "security": "#
            + #"{"passcodeCompliant": true, "passcodePresent": true}}"#)
        let unknown = try decodeDevice(
            #"{"mobileDeviceId": "3", "security": {"passcodePresent": true}}"#)
        XCTAssertEqual(MobileFleetService.passcodeCompliant(of: none), false)
        XCTAssertEqual(MobileFleetService.passcodeCompliant(of: set), true)
        XCTAssertNil(MobileFleetService.passcodeCompliant(of: unknown))
        XCTAssertEqual(MobileSummary.device(none).passcodeCompliant, false)
    }

    /// The flags are under `security`; earlier decoders read `general`, kept as a fallback.
    /// A device reporting neither is unknown and counts toward nothing.
    func testPostureCountsReadSecurityThenGeneral() throws {
        let fleet = [
            try decodeDevice("""
            {"mobileDeviceId": "1", "security": {"passcodeCompliant": true,
             "activationLockEnabled": true, "jailBreakDetected": true}}
            """),
            try decodeDevice("""
            {"mobileDeviceId": "2", "general": {"passcodeCompliant": true,
             "activationLockEnabled": false, "jailbreakDetected": "None"}}
            """),
            try decodeDevice(#"{"mobileDeviceId": "3", "general": {"displayName": "C"}}"#),
        ]
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [], richDevices: fleet,
            profiles: [], sourceFile: nil, snapshotDate: nil
        )
        XCTAssertEqual(snapshot.passcodeCompliantCount, 2)
        XCTAssertEqual(snapshot.activationLockEnabledCount, 1)
        XCTAssertEqual(snapshot.jailbreakDetectedCount, 1)
    }

    /// Only the security section: no device reports the old `general` fields at all.
    func testPostureCountsAreMeasuredWhenOnlySecurityReportsThem() throws {
        let device = try decodeDevice("""
        {"mobileDeviceId": "1", "security": {"passcodeCompliant": false,
         "activationLockEnabled": false, "jailBreakDetected": false}}
        """)
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [], richDevices: [device],
            profiles: [], sourceFile: nil, snapshotDate: nil
        )
        XCTAssertEqual(snapshot.passcodeCompliantCount, 0)
        XCTAssertEqual(snapshot.activationLockEnabledCount, 0)
        XCTAssertEqual(snapshot.jailbreakDetectedCount, 0)
    }

    // MARK: - Per-file entry points (change log step 2)

    private func capturedBytes(_ path: String) throws -> Data {
        try Data(contentsOf: TestFixtures.dir("jamf-cli-data/\(path)"))
    }

    /// `inventoryRows(at:)` answers nil for a file that did not read and one that did not decode;
    /// the bytes decoders say which.
    func testDecodeFailureThrowsUndecodableNotNil() throws {
        let broken = Data("{\"not\": \"a list\"}".utf8)
        XCTAssertThrowsError(try MobileFleetService.listRows(decoding: broken)) {
            XCTAssertEqual(($0 as? SnapshotReadFailure)?.reason, .undecodable)
        }
        XCTAssertThrowsError(try MobileFleetService.inventoryRows(decoding: broken)) {
            XCTAssertEqual(($0 as? SnapshotReadFailure)?.reason, .undecodable)
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mobile-broken-\(UUID().uuidString).json")
        try broken.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(MobileFleetService.inventoryRows(at: url))
    }

    func testInventoryChoiceOverBytesMatchesInventorySource() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("mobile-choice-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let flatList = folder.appendingPathComponent("mobile-devices-list_20261102T060000.json")
        let rich = folder.appendingPathComponent(
            "mobile-device-inventory-details_20261101T060000.json")
        let undecodable = folder.appendingPathComponent(
            "mobile-device-inventory-details_20261103T060000.json")
        try capturedBytes("mobile-devices-list/mobile-devices-list.json").write(to: flatList)
        try capturedBytes(
            "mobile-device-inventory-details/mobile-device-inventory-details.json"
        ).write(to: rich)
        try Data("nope".utf8).write(to: undecodable)

        // The newer flat list has no inventory rows and the newest file does not decode: the
        // older file that has rows is the one chosen.
        let candidates = [flatList, rich, undecodable]
        let fromFiles = try XCTUnwrap(MobileFleetService.inventorySource(among: candidates))
        let fromBytes = try XCTUnwrap(MobileFleetService.inventoryChoice(among: candidates) {
            try? Data(contentsOf: $0)
        })
        XCTAssertEqual(fromBytes.url, rich)
        XCTAssertEqual(fromBytes.url, fromFiles.url)
        XCTAssertFalse(fromBytes.devices.isEmpty)
        XCTAssertEqual(
            fromBytes.devices.map(\.mobileDeviceId), fromFiles.devices.map(\.mobileDeviceId))
        XCTAssertEqual(fromBytes.data, fromFiles.data)

        // Only the flat list: readable but empty, the newest readable file, still chosen.
        let flatOnly = try XCTUnwrap(MobileFleetService.inventoryChoice(among: [flatList]) {
            try? Data(contentsOf: $0)
        })
        XCTAssertEqual(flatOnly.url, flatList)
        XCTAssertTrue(flatOnly.devices.isEmpty)
        XCTAssertEqual(MobileFleetService.inventorySource(among: [flatList])?.url, flatList)

        // Lazy: the older file is not asked for once the newest candidate has rows.
        var asked: [URL] = []
        _ = MobileFleetService.inventoryChoice(among: [rich, flatList]) { url in
            asked.append(url)
            return try? Data(contentsOf: url)
        }
        XCTAssertEqual(asked, [flatList, rich])
    }
}
