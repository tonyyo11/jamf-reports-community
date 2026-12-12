import Foundation

/// The demo fleet's mobile figures for the Overview, taken from the same 25 devices the Mobile
/// Devices screen lists (`DemoData.makeDemoSnapshot`) through the reader a live
/// summary uses, so the two screens cannot disagree. Reads no disk and runs no jamf-cli.
extension DemoData {

    /// The demo fleet holds Macs and mobile devices.
    static let composition = EnvironmentComposition.mixed

    /// The newest iOS and iPadOS release of each major the demo devices run, as an iOS feed
    /// would list them: the devices on 18.2.1 and 17.6.1 are current, those on 18.1.1 are not.
    /// No tvOS or visionOS feed, so a demo Apple TV stays unknown.
    static let demoLatestByFeed: [String: [Int: String]] = ["ios": [18: "18.2.1", 17: "17.6.1"]]

    static let mobileSummary: MobileSummary? = {
        let devices = DemoData.makeDemoSnapshot().richDevices
            .map { MobileSummary.device($0) }
        return MobileSummary.build(
            devices, latestByFeed: demoLatestByFeed, staleDays: 30, now: referenceDate)
    }()

    /// The 524 demo Macs and 25 mobile devices as `SummaryDeviceMaps` writes a live summary's
    /// maps, for Fleet's device tiles, model families included.
    static let summaryDeviceMaps: SummaryDeviceMaps.Fields = {
        let macs = SummaryDeviceMaps.computers(
            outreachRecords, rule: StaleRule(days: 30), now: referenceDate)
        let mobile = SummaryDeviceMaps.mobile(
            DemoData.makeDemoSnapshot().richDevices, now: referenceDate)
        return SummaryDeviceMaps.Fields(
            osMajor: macs.osMajor.merging(mobile.osMajor, uniquingKeysWith: +),
            modelFamily: macs.modelFamily.isEmpty ? nil : macs.modelFamily,
            formFactor: mobile.formFactor,
            lastSeen: LastSeenBuckets(computers: macs.lastSeen, mobile: mobile.lastSeen),
            osVersion: macs.osVersion.merging(mobile.osVersion, uniquingKeysWith: +))
    }()

    /// The same 25 devices by type, as `SummaryDeviceMaps` writes a live summary's map.
    static let mobileFormFactorCounts: [String: Int]? = SummaryDeviceMaps.mobile(
        DemoData.makeDemoSnapshot().richDevices, now: referenceDate).formFactor
}

// MARK: - The demo mobile fleet

extension DemoData {
    // nonisolated: evaluated from the static-let initializer, which Swift 6.0
    // treats as a nonisolated context (6.1+ tolerates the isolated call).
    // Internal so the demo tests can check the fleet it builds. Moved from MobileFleetView,
    // which Fleet and the Devices list outlive.
    nonisolated static func makeDemoSnapshot() -> MobileFleetService.Snapshot {
        let devices: [MobileDeviceInventoryItem] =
            (1...mobileDeviceCount).map(makeDemoDevice)
        let profiles: [MobileConfigProfileRow] = makeDemoProfiles()
        return MobileFleetService.Snapshot(
            isDetected: true,
            lightDevices: [],
            richDevices: devices,
            profiles: profiles,
            sourceFile: nil,
            snapshotDate: referenceDate
        )
    }

    private nonisolated static let demoOSVersions: [String] = ["18.2.1", "18.1.1", "17.6.1"]

    /// Each demo device's owner: username, first name and department. The
    /// iPhones belong to the Devices screen's Mac users, in their departments.
    private nonisolated static let demoOwners: [(user: String, first: String, dept: String)] = [
        ("a.thompson", "Amara", "Clinical"), ("k.okafor", "Kofi", "Clinical"),
        ("s.nguyen", "Sofia", "Clinical"), ("t.walsh", "Tomas", "Clinical"),
        ("e.moreau", "Elena", "Research"), ("h.bauer", "Hanna", "Clinical"),
        ("n.patel", "Nikhil", "Operations"), ("c.alvarez", "Carmen", "Clinical"),
        ("g.lindqvist", "Greta", "Research"), ("o.haddad", "Omar", "Engineering"),
        ("w.zhang", "Wei", "Clinical"), ("y.sato", "Yuki", "Clinical"),
        ("f.rossi", "Francesca", "Operations"), ("i.kovac", "Ivan", "IT"),
        ("v.mehta", "Vikram", "Finance"), ("j.silva", "Joana", "Engineering"),
        ("r.chen", "Rui", "Design"), ("d.kim", "Daniel", "Finance"),
        ("m.rodriguez", "Marco", "IT"), ("l.vasquez", "Lucia", "Operations"),
        ("p.tanaka", "Peter", "Research"), ("b.singh", "Bina", "Engineering"),
        ("u.dimitrov", "Uma", "IT"), ("z.cohen", "Zara", "Finance"),
        ("q.ibrahim", "Qadir", "Operations"),
    ]

    /// Supervised devices came through Automated Device Enrollment with the
    /// iPad or iPhone prestage. The rest are personal devices their owners
    /// enrolled (i = 5, 15, 25 User Enrollment; 10 and 20 account-driven, and
    /// since unenrolled), so none of them reads as supervised.
    private nonisolated static func makeDemoDevice(index i: Int) -> MobileDeviceInventoryItem {
        let isIPad = i <= 15
        let kind = isIPad ? "iPad" : "iPhone"
        let supervised = i % 5 != 0
        let owner = demoOwners[(i - 1) % demoOwners.count]
        let number = String(format: "%02d", isIPad ? i : i - 15)
        let displayName = supervised
            ? "MERIDIAN-\(kind.uppercased())-\(number)"
            : "\(owner.first)'s \(kind)"
        let serial = isIPad
            ? "DMPW" + String(0x3A10 + i * 0x2F, radix: 16, uppercase: true) + "Q1GH"
            : "F2LX" + String(0x51C0 + i * 0x3B, radix: 16, uppercase: true) + "N0DV"
        // Inventoried in the week before the demo's "now", never after it.
        let age = TimeInterval((i % 7) * 86_400 + (i * 37 % 300 + 20) * 60)
        let lastUpdate = ISO8601Time.string(referenceDate.addingTimeInterval(-age))
        let ownership = supervised
            ? "Institutional"
            : (i % 10 == 0 ? "AccountDrivenUserEnrollment" : "UserEnrollment")
        let prestage: MobileDevicePrestage? = supervised
            ? MobileDevicePrestage(
                mobileDevicePrestageId: isIPad ? "1" : "2",
                profileName: isIPad ? L("Meridian iPad ADE") : L("Meridian iPhone ADE"))
            : nil
        let general = MobileDeviceGeneral(
            displayName: displayName,
            serialNumber: serial,
            osVersion: demoOSVersions[i % 3],
            managed: i % 10 != 0,
            supervised: supervised,
            lastInventoryUpdateDate: lastUpdate,
            deviceOwnershipType: ownership,
            activationLockEnabled: i % 6 != 0,
            passcodeCompliant: i % 8 != 0,
            dataProtectionEnabled: true,
            jailbreakDetected: L("None"),
            enrollmentMethodPrestage: prestage
        )
        let userLoc = MobileDeviceUserLocation(
            username: owner.user,
            emailAddress: L("\(owner.user)@meridian.health"),
            department: owner.dept,
            building: i % 2 == 0 ? L("Meridian East") : L("HQ")
        )
        let apps: [MobileDeviceApplication] = (0..<((i * 3) % 12)).map { idx in
            MobileDeviceApplication(identifier: "com.demo.app\(idx)", name: L("Demo App \(idx)"))
        }
        return MobileDeviceInventoryItem(
            mobileDeviceId: "\(1000 + i)",
            deviceType: kind,
            general: general,
            userAndLocation: userLoc,
            applications: apps
        )
    }

    private nonisolated static func makeDemoProfiles() -> [MobileConfigProfileRow] {
        let raw: [(String, String, String)] = [
            ("1", "Corporate WiFi", "Network"), ("2", "MDM Enrollment", "Device"),
            ("3", "Email Configuration", "Exchange"), ("4", "Security Baseline", "Security"),
            ("5", "App Restrictions", "Restrictions"), ("6", "VPN Access", "Network"),
            ("7", "Compliance Policy", "Security"), ("8", "Certificate Authority", "Certificate"),
        ]
        return raw.map { tuple in
            MobileConfigProfileRow(
                id: AnyCodable(tuple.0),
                name: tuple.1,
                category: tuple.2,
                site: L("Default"),
                description: nil
            )
        }
    }
}
