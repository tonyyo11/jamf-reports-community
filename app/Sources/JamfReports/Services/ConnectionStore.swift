import Foundation

/// JSON file of `Connection`s at `AppSupport.directory()/connections.json`: per Mac, never in a
/// workspace (which may be a shared folder), and never read in demo mode. Missing or corrupt
/// gives an empty list; writes are atomic and 0o600. Every method re-reads the file, so the GUI
/// and the tick process never overwrite each other's edits with a stale copy.
///
/// The records hold scope IDs. Nothing here logs them, and the diagnostic bundle never reads
/// this file (it seeds its redactor from `scopeIDs(sharingConnectionWith:)`).
struct ConnectionStore: Sendable {
    static var defaultURL: URL { AppSupport.directory().appendingPathComponent("connections.json") }
    let url: URL

    init(url: URL = ConnectionStore.defaultURL) { self.url = url }

    /// The file's records; nil when it is there and cannot be read or decoded.
    private func stored() -> [Connection]? {
        guard let data = try? Data(contentsOf: url) else {
            return ConfigLoader.isPresent(url) ? nil : []
        }
        // The decode error is dropped: a type mismatch can quote the value.
        return try? Self.decoder.decode([Connection].self, from: data)
    }

    func load() -> [Connection] {
        guard let connections = stored() else {
            // Left where it is, so every later read says so too; `save` sets it aside.
            LogRedactor.noteGap()
            AppLogger.auth.error("connections.json could not be read")
            return []
        }
        return connections
    }

    /// A save replaces the whole file, so one that does not read is moved to
    /// `connections.json.broken-<stamp>` first rather than overwritten.
    private func setAsideCorruptFile() {
        guard stored() == nil else { return }
        let stamp = ScheduledRunRecorder.timestamp(from: Date())
        let aside = url.appendingPathExtension("broken-\(stamp)")
        let moved = (try? FileManager.default.moveItem(at: url, to: aside)) != nil
        AppLogger.auth.error(
            """
            connections.json could not be read — moved to \
            \(moved ? aside.lastPathComponent : "(move failed)", privacy: .private)
            """
        )
    }

    func save(_ connections: [Connection]) throws {
        setAsideCorruptFile()
        let data = try Self.encoder.encode(connections)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func upsert(_ connection: Connection) throws {
        var all = load().filter { $0.id != connection.id }
        // A profile belongs to one connection.
        let taken = Set(connection.members.map(\.profile))
        all = all.map { other in
            var copy = other
            copy.members.removeAll { taken.contains($0.profile) }
            return copy
        }.filter { !$0.members.isEmpty }
        all.append(connection)
        try save(all.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) })
    }

    func remove(id: UUID) throws {
        try save(load().filter { $0.id != id })
    }

    /// Drops one profile from its connection; a connection left with no member is removed.
    func removeMember(profile: String) throws {
        let all = load()
        guard all.contains(where: { $0.members.contains { $0.profile == profile } }) else { return }
        try save(all.compactMap { connection in
            var copy = connection
            copy.members.removeAll { $0.profile == profile }
            return copy.members.isEmpty ? nil : copy
        })
    }

    /// Appends a registered, validated profile to a connection. A profile already in any
    /// connection is left where it is.
    func addMember(_ member: Connection.Member, toConnection id: UUID) throws {
        var all = load()
        guard let index = all.firstIndex(where: { $0.id == id }),
              !all.contains(where: { $0.members.contains { $0.profile == member.profile } })
        else { return }
        all[index].members.append(member)
        for slot in all.indices { all[slot].unconfirmedProfiles.removeAll { $0 == member.profile } }
        try save(all)
    }

    /// Records that this app registered `profile` for the connection and has not confirmed its
    /// ID, so a later Add environments may register it again. A profile already a member of any
    /// connection, or already recorded, is left as it is.
    func noteUnconfirmedProfile(_ profile: String, inConnection id: UUID) throws {
        var all = load()
        guard let index = all.firstIndex(where: { $0.id == id }),
              !all.contains(where: {
                  $0.members.contains { $0.profile == profile }
                      || $0.unconfirmedProfiles.contains(profile)
              })
        else { return }
        all[index].unconfirmedProfiles.append(profile)
        try save(all)
    }

    /// Renames a connection and relabels members (by profile name). This changes display only:
    /// the jamf-cli profiles and workspaces keep their names. Blank names and labels are ignored.
    func rename(id: UUID, name: String, labels: [String: String]) throws {
        var all = load()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { all[index].name = trimmed }
        for slot in all[index].members.indices {
            let label = labels[all[index].members[slot].profile]?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !label.isEmpty { all[index].members[slot].label = label }
        }
        try save(all)
    }

    /// Records a profile that registered and validated. A profile already in a connection keeps
    /// it and its label, with its scope ID and product refreshed; any other starts a connection
    /// named after the profile.
    @discardableResult
    func recordMember(
        profile: String, scopeID: String, product: Connection.Member.Product,
        region: Connection.Region, level: Connection.Level, now: Date = Date()
    ) throws -> Connection {
        var all = load()
        if let index = all.firstIndex(where: { $0.members.contains { $0.profile == profile } }),
           let slot = all[index].members.firstIndex(where: { $0.profile == profile }) {
            all[index].members[slot].scopeID = scopeID
            all[index].members[slot].product = product
            try save(all)
            return all[index]
        }
        let connection = Connection(
            name: profile, region: region, level: level,
            members: [.init(profile: profile, scopeID: scopeID, product: product)],
            createdAt: now)
        all.append(connection)
        try save(all)
        return connection
    }

    /// Keeps the Jamf Pro URL learned for `profile` on its member. False, and nothing written,
    /// when the profile is in no connection.
    @discardableResult
    func recordJamfProURL(profile: String, url: String) throws -> Bool {
        var all = load()
        for index in all.indices {
            guard let slot = all[index].members.firstIndex(where: { $0.profile == profile })
            else { continue }
            all[index].members[slot].jamfProURL = url
            try save(all)
            return true
        }
        return false
    }

    /// The Jamf Pro URL learned for `profile`, if any.
    func jamfProURL(profile: String) -> String? {
        load().lazy.flatMap(\.members).first { $0.profile == profile }?.jamfProURL
    }

    /// The scope IDs of every profile in the same connection as `profile`, `profile` included,
    /// for seeding a redactor. Empty when the profile is in no connection.
    func scopeIDs(sharingConnectionWith profile: String) -> [String] {
        let found = load().first { $0.members.contains { $0.profile == profile } }
        guard let connection = found else { return [] }
        return connection.members.map(\.scopeID).filter { !$0.isEmpty }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
