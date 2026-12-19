import Foundation
@testable import JamfReports

/// The Jamf School fleet the fleet-scope tests share: row shapes from `SchoolRows` (the captured
/// jamf-cli shapes), with only the managed flag chosen per device. Macs 3 and 4 and iPad 3 and the
/// device with no platform word are unmanaged, Mac 5 and iPad 4 report no flag, and a trashed Mac
/// is unmanaged too, so the trash rule is seen to come first.
enum SchoolScopeFleet {
    static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    static var devices: [[String: Any]] {
        func mac(_ n: Int, _ managed: Bool?, checkin: String) -> [String: Any] {
            var overrides: [String: Any] = [
                "name": "Lab Mac \(n)", "model": "MacBook Air", "os": "macOS 26.6.2",
                "isSupervised": false, "lastCheckin": checkin,
            ]
            if let managed { overrides["isManaged"] = managed }
            return SchoolRows.device(n, overrides, omitting: managed == nil ? ["isManaged"] : [])
        }
        func mobile(
            _ n: Int, _ managed: Bool?, os: String = "iPadOS 18.1", checkin: String
        ) -> [String: Any] {
            var overrides: [String: Any] = [
                "name": "Cart \(os.prefix(4)) \(n)", "os": os, "lastCheckin": checkin,
            ]
            if let managed { overrides["isManaged"] = managed }
            return SchoolRows.device(n, overrides, omitting: managed == nil ? ["isManaged"] : [])
        }
        let fresh = "2026-12-16 09:00:00", old = "2026-10-01 09:00:00"
        return [
            mac(1, true, checkin: fresh), mac(2, true, checkin: old), mac(3, false, checkin: old),
            mac(4, false, checkin: fresh), mac(5, nil, checkin: fresh),
            mac(6, true, checkin: fresh),
            SchoolRows.device(7, [
                "name": "Retired Mac", "os": "macOS 14.0", "isManaged": false, "inTrash": true,
            ]),
            mobile(8, true, checkin: fresh), mobile(9, true, checkin: old),
            mobile(10, false, checkin: fresh), mobile(11, true, os: "iOS 27.0", checkin: old),
            mobile(12, nil, checkin: fresh), mobile(13, true, os: "tvOS 18.0", checkin: fresh),
            SchoolRows.device(14, ["name": "No platform", "os": "", "isManaged": false]),
        ]
    }

    static var users: [[String: Any]] {
        (1...5).map { SchoolRows.row("school-users", $0, ["inTrash": $0 == 5]) }
    }

    /// A data folder holding the fleet's `school-devices` and `school-users` snapshots.
    static func write(into dataDir: URL, stamp: String = "20261217T080000") throws {
        try SchoolRows.write(devices, kind: SchoolFleetService.devicesKind, into: dataDir, stamp: stamp)
        try SchoolRows.write(users, kind: SchoolFleetService.usersKind, into: dataDir, stamp: stamp)
    }
}
