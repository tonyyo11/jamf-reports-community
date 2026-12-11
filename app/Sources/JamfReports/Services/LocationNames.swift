import Foundation

/// Department, building and site names for the IDs a collected row carries. `computers list`
/// and the mobile rows carry IDs; the names live in the `departments`, `buildings` and `sites`
/// snapshots (`{id, name}`). The one match, for the HTML report and the device record.
enum LocationNames {
    struct Maps: Sendable, Equatable {
        var departments: [String: String] = [:]
        var buildings: [String: String] = [:]
        var sites: [String: String] = [:]

        static let empty = Maps()
    }

    /// ID to name from the newest snapshot of each kind; a missing or unreadable snapshot gives
    /// an empty map.
    static func load(dataDir: URL?, root: URL) -> Maps {
        func map(_ names: [String]) -> [String: String] {
            idToName(DeviceInventoryService.cachedRows(dataDir: dataDir, names: names, root: root))
        }
        return Maps(
            departments: map(["departments"]), buildings: map(["buildings"]), sites: map(["sites"]))
    }

    /// `{id, name}` rows as ID to name; a row with no ID or an empty name is skipped.
    static func idToName(_ rows: [[String: Any]]) -> [String: String] {
        rows.reduce(into: [:]) { acc, row in
            guard let id = row["id"].map({ "\($0)" }),
                  let name = row["name"] as? String, !name.isEmpty else { return }
            acc[id] = name
        }
    }

    /// The names of a department and a building ID; an ID no snapshot lists stays nil.
    static func resolve(
        departmentID: String?, buildingID: String?,
        departments: [String: String], buildings: [String: String]
    ) -> (department: String?, building: String?) {
        (departmentID.flatMap { departments[$0] }, buildingID.flatMap { buildings[$0] })
    }

    static func siteName(id: String?, sites: [String: String]) -> String? {
        id.flatMap { sites[$0] }
    }
}
