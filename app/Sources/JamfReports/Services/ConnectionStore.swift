import Foundation
import Synchronization

/// JSON file of `Connection`s at `AppSupport.directory()/connections.json`: per Mac, never in a
/// workspace (which may be a shared folder), and never read in demo mode. Missing gives an empty
/// list; one that is there and cannot be read gives an empty list and says so (`read()`). Reading
/// changes nothing on disk; writes are atomic and 0o600. Every method re-reads the file, so the
/// GUI and the tick process never overwrite each other's edits with a stale copy.
///
/// The records hold scope IDs. Nothing here logs them, and the diagnostic bundle never reads
/// this file (it seeds its redactor from `scopeIDs(sharingConnectionWith:)`).
struct ConnectionStore: Sendable {
    static var defaultURL: URL { AppSupport.directory().appendingPathComponent("connections.json") }
    let url: URL

    init(url: URL = ConnectionStore.defaultURL) { self.url = url }

    enum WriteFailure: LocalizedError, Equatable {
        /// The file is there and could not be read, and no copy of it could be kept.
        case notReplaced

        var errorDescription: String? {
            L("""
                The list of connections on this Mac could not be read and a copy of it could not \
                be made, so it was not replaced. Check the free space and the folder \
                permissions, then try again.
                """)
        }
    }

    private enum Stored {
        case list([Connection])
        /// Read, and not a list of connections.
        case invalid(Data)
        /// There, and could not be read at all, so there is nothing to copy.
        case unread
    }

    private func stored() -> Stored {
        let data: Data
        do { data = try Data(contentsOf: url) } catch let error as CocoaError
            where error.code == .fileReadNoSuchFile { return .list([]) } catch { return .unread }
        do { return .list(try Self.decoder.decode([Connection].self, from: data)) } catch {
            return .invalid(data)
        }
    }

    /// The connections, and whether the file is there and could not be read: the list is then
    /// empty because nobody knows what it holds, and a screen that lists connections says so.
    func read() -> (connections: [Connection], unreadable: Bool) {
        if case .list(let connections) = stored() { return (connections, false) }
        // Every read, not once per launch: the names it holds are then missing from this redaction.
        LogRedactor.noteGap()
        if Self.loggedUnreadable.withLock({ $0.insert(url.path).inserted }) {
            // Said once per launch: every screen reload reads the file. The decode error is left
            // out: a type mismatch can quote the value.
            AppLogger.auth.error("connections.json is there and could not be read")
        }
        return ([], true)
    }

    func load() -> [Connection] { read().connections }

    private static let loggedUnreadable = Mutex<Set<String>>([])

    /// Replaces the whole file. One that could not be read is the only record of the connections
    /// it held, so it is first copied to `connections.json.broken-<stamp>`; when that cannot be
    /// done the save throws and the file stays as it is.
    func save(_ connections: [Connection]) throws {
        let data = try Self.encoder.encode(connections)
        let copy = try copyOfUnreadable()
        do { try data.write(to: url, options: .atomic) } catch {
            if let copy { AtomicInstall.discardCopy(copy, of: url) }
            throw error
        }
        if let copy {
            AppLogger.auth.error(
                """
                connections.json was replaced; the old file is \
                \(copy.lastPathComponent, privacy: .private)
                """)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func copyOfUnreadable() throws -> URL? {
        switch stored() {
        case .list: return nil
        case .unread: throw WriteFailure.notReplaced
        case .invalid(let bytes):
            do { return try AtomicInstall.copyAside(bytes, of: url) } catch {
                AppLogger.auth.error(
                    """
                    connections.json could not be copied aside: \
                    \(error.englishDescription, privacy: .private)
                    """)
                throw WriteFailure.notReplaced
            }
        }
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
