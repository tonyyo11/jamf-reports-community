import Foundation

/// The demo's Jamf Security Cloud risk list, for the largest demo workspace: its Macs and mobile
/// devices as Security Cloud writes them, and the rows a join cannot use (another platform, a
/// UDID no device has, no identifier, an older row of a device). The rows decode through
/// `SecurityRiskRow` as a live `security-risk` snapshot does, and the summary figures come from
/// the same calculator, so the Security screens, the Overview cards and Trends agree.
extension DemoData {

    /// A demo Mac's hardware UUID, upper-case as Jamf Pro writes it. Distinct per `jamfID`.
    nonisolated static func macUDID(jamfID: String) -> String {
        String(format: "D3A10000-0000-4000-8000-%012llX", Int(jamfID) ?? 0)
    }

    /// A demo mobile device's UDID (`index` is 1 to `mobileDeviceCount`), upper-case.
    nonisolated static func mobileUDID(index: Int) -> String {
        String(format: "00008110-%016llX", 0x001A_2B3C_4D00_0000 + index)
    }

    static let securityRiskRows: [SecurityRiskRow] = makeSecurityRiskRows()

    /// The figures a summary records from `securityRiskRows`, matched against the inventory
    /// `scope` counts (a device it leaves out is not a match, as `SecurityCloudCorrelation.load`
    /// builds it); nil for a workspace with no Security Cloud login. The risk list itself is
    /// Security Cloud's and does not change with the scope.
    static func securityCloudFigures(
        for workspace: String, scope: FleetScope
    ) -> SecurityCloudSummaryFigures? {
        guard environmentProfiles(for: workspace).securityCloud != nil else { return nil }
        return scope.excludesUnmanaged ? keptSecurityCloudFigures : largestSecurityCloudFigures
    }

    /// The match the Security Cloud screen shows with the switch on: the one the summary's
    /// figures are made from.
    static let keptSecurityCloudCorrelation =
        makeSecurityCloudCorrelation(FleetScope(excludesUnmanaged: true))

    private static let largestSecurityCloudFigures = SecurityCloudSummaryFigures(
        rows: securityRiskRows, correlation: makeSecurityCloudCorrelation(.whole))
    private static let keptSecurityCloudFigures = SecurityCloudSummaryFigures(
        rows: securityRiskRows, correlation: keptSecurityCloudCorrelation)

    private static func makeSecurityCloudCorrelation(_ scope: FleetScope) -> SecurityCloudCorrelation {
        let fleet = scoped(scope)
        func udid(_ device: MobileDeviceInventoryItem) -> DeviceInventoryRecord {
            SecurityCloudCorrelation.udidRecord(device.general?.udid, source: "mobile")
        }
        // The devices the scope leaves out are matched too, so their rows leave the figures.
        let leftOut = makeDemoSnapshot().richDevices.filter {
            !scope.keeps(managed: MobileSummary.managedFlag(of: $0))
        }
        let kept = fleet.macRecords + fleet.mobile.richDevices.map(udid)
        return SecurityCloudCorrelation.build(
            rows: securityRiskRows, inventory: kept, leftOut: leftOut.map(udid))
    }

    /// One in twenty devices is HIGH; the first Mac is, and the first eight Macs show all four.
    private static let riskCycle = [
        "HIGH", "SECURE", "MEDIUM", "SECURE", "SECURE", "LOW", "SECURE", "MEDIUM", "SECURE",
        "SECURE", "LOW", "SECURE", "SECURE", "MEDIUM", "SECURE", "SECURE", "LOW", "SECURE",
        "SECURE", "MEDIUM",
    ]

    /// Story: Jamf Pro manages these Macs but Security Cloud never registered them (positions in
    /// `fleetMacs`; 4 is on the Devices screen, 6 is also missing from Protect), and two mobile
    /// devices (numbers in `mobileDeviceCount`) are missing too.
    static let securityCloudGapMacs: Set<String> = Set(
        [4, 6, 95, 330, 407].map { fleetMacs[$0].jamfID })
    static let securityCloudGapMobile: Set<Int> = [7, 19]

    private static func makeSecurityRiskRows() -> [SecurityRiskRow] {
        var objects: [[String: Any]] = []
        for (index, mac) in fleetMacs.enumerated() where !securityCloudGapMacs.contains(mac.jamfID) {
            objects.append(riskObject(
                udid: macUDID(jamfID: mac.jamfID), osType: "macOS",
                category: riskCycle[index % riskCycle.count], minutesAgo: 5 + index * 53 % 2_000))
        }
        for number in 1...mobileDeviceCount where !securityCloudGapMobile.contains(number) {
            objects.append(riskObject(
                udid: mobileUDID(index: number), osType: number <= 15 ? "iPadOS" : "iOS",
                category: riskCycle[(number + 3) % riskCycle.count],
                minutesAgo: 20 + number * 41 % 1_500))
        }
        // Story: rows for devices Jamf Pro does not manage: Android devices, two iPhones that are
        // not enrolled, one row with no identifier, and an older row of the first Mac (the newest
        // row wins).
        for number in 1...3 {
            objects.append(riskObject(
                udid: String(format: "a0d00000-0000-4000-8000-%012llx", number), osType: "ANDROID",
                category: riskCycle[number * 2], minutesAgo: 90 * number))
        }
        for number in 1...2 {
            objects.append(riskObject(
                udid: String(format: "b0d00000-0000-4000-8000-%012llx", number), osType: "iOS",
                category: "SECURE", minutesAgo: 300 * number))
        }
        objects.append(riskObject(udid: nil, osType: "iOS", category: "LOW", minutesAgo: 600))
        objects.append(riskObject(
            udid: fleetMacs.first.map { macUDID(jamfID: $0.jamfID) }, osType: "macOS",
            category: "MEDIUM", minutesAgo: 40 * 1_440))
        guard let data = try? JSONSerialization.checkedData(withJSONObject: objects),
              let rows = SecurityRiskRow.rows(from: data) else { return [] }
        return rows
    }

    /// One row as jamf-cli prints it, with the fields the app reads. The status, connector and
    /// deployment values are the fixture's, the only ones seen.
    private static func riskObject(
        udid: String?, osType: String, category: String, minutesAgo: Int
    ) -> [String: Any] {
        let traffic = referenceDate.addingTimeInterval(-Double(minutesAgo) * 60)
        var object: [String: Any] = [
            "guid": "meridian-risk-\(udid ?? "none")-\(minutesAgo)",
            "status": "NOTIFIED", "connectorState": "SYNCED_METADATA", "deploymentState": "NONE",
            "riskCategory": category, "hardwareSpec": ["osType": osType],
            "lastDnsTraffic": Int(traffic.timeIntervalSince1970 * 1_000),
        ]
        if let udid { object["externalId"] = udid.lowercased() }
        return object
    }
}
