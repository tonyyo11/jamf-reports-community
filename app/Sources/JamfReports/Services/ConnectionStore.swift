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
        /// A change to a record the file may hold, while the file could not be read.
        case unreadable
        /// The list would be larger than the reader takes, so every later read would refuse it.
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .notReplaced:
                L("""
                    The list of connections on this Mac could not be read and a copy of it could \
                    not be made, so it was not replaced. Check the free space and the folder \
                    permissions, then try again.
                    """)
            case .unreadable:
                L("The list of connections on this Mac could not be read, so it was not changed.")
            case .tooLarge:
                L("""
                    The list of connections on this Mac would be larger than the app reads, so \
                    the change was not saved. The old list is kept.
                    """)
            }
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
        do { data = try BoundedFile.read(url, limit: ScheduleStore.readLimit) } catch
            BoundedFile.Failure.unreadable(ENOENT) {
            // A link to a file that is not there now (a volume not mounted) is not "none".
            return ConfigLoader.isPresent(url) ? .unread : .list([])
        } catch { return .unread }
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

    /// What a write starts from, read once: the list, and for a file that is no list its bytes,
    /// which the write keeps a copy of. A file that could not be read at all throws, since there
    /// is nothing to copy.
    private func readForUpdate() throws -> (all: [Connection], invalid: Data?) {
        switch stored() {
        case .list(let connections): return (connections, nil)
        case .invalid(let bytes): return ([], bytes)
        case .unread: throw WriteFailure.notReplaced
        }
    }

    /// Replaces the whole file. One that is no list is the only record of the connections it
    /// held, so it is first copied to `connections.json.broken-<stamp>-<id>`; when that cannot be
    /// done the save throws and the file stays as it is.
    func save(_ connections: [Connection]) throws {
        try commit(connections, replacing: readForUpdate().invalid)
    }

    private func commit(_ connections: [Connection], replacing invalid: Data?) throws {
        let data = try Self.encoder.encode(connections)
        guard data.count <= ScheduleStore.readLimit else { throw WriteFailure.tooLarge }
        let copy = try invalid.map { try copyAside($0) }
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
        // The list is saved: "could not save" would be untrue from here on.
        do {
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            AppLogger.auth.error(
                """
                connections.json was saved; its permissions could not be set: \
                \(error.englishDescription, privacy: .private)
                """)
        }
    }

    private func copyAside(_ invalid: Data) throws -> URL {
        do { return try AtomicInstall.copyAside(invalid, of: url) } catch {
            AppLogger.auth.error(
                """
                connections.json could not be copied aside: \
                \(error.englishDescription, privacy: .private)
                """)
            throw WriteFailure.notReplaced
        }
    }

    /// Changes records the file already holds; `change` returns false for nothing to write. With
    /// the file unreadable nobody knows whether it holds them, so this throws instead of
    /// reporting a change that was not made.
    @discardableResult
    private func update(_ change: (inout [Connection]) -> Bool) throws -> Bool {
        guard case .list(var all) = stored() else { throw WriteFailure.unreadable }
        guard change(&all) else { return false }
        try commit(all, replacing: nil)
        return true
    }

    func upsert(_ connection: Connection) throws {
        let start = try readForUpdate()
        var all = start.all.filter { $0.id != connection.id }
        // A profile belongs to one connection.
        let taken = Set(connection.members.map(\.profile))
        all = all.map { other in
            var copy = other
            copy.members.removeAll { taken.contains($0.profile) }
            return copy
        }.filter { !$0.members.isEmpty }
        all.append(connection)
        try commit(
            all.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) },
            replacing: start.invalid)
    }

    func remove(id: UUID) throws {
        try update { all in
            all.removeAll { $0.id == id }
            return true
        }
    }

    /// Drops one profile from its connection; a connection left with no member is removed.
    func removeMember(profile: String) throws {
        try update { all in
            guard all.contains(where: { $0.members.contains { $0.profile == profile } }) else {
                return false
            }
            all = all.compactMap { connection in
                var copy = connection
                copy.members.removeAll { $0.profile == profile }
                return copy.members.isEmpty ? nil : copy
            }
            return true
        }
    }

    /// Appends a registered, validated profile to a connection. A profile already in any
    /// connection is left where it is.
    func addMember(_ member: Connection.Member, toConnection id: UUID) throws {
        try update { all in
            guard let index = all.firstIndex(where: { $0.id == id }),
                  !all.contains(where: { $0.members.contains { $0.profile == member.profile } })
            else { return false }
            all[index].members.append(member)
            for slot in all.indices {
                all[slot].unconfirmedProfiles.removeAll { $0 == member.profile }
            }
            return true
        }
    }

    /// Records that this app registered `profile` for the connection and has not confirmed its
    /// ID, so a later Add environments may register it again. A profile already a member of any
    /// connection, or already recorded, is left as it is.
    func noteUnconfirmedProfile(_ profile: String, inConnection id: UUID) throws {
        try update { all in
            guard let index = all.firstIndex(where: { $0.id == id }),
                  !all.contains(where: {
                      $0.members.contains { $0.profile == profile }
                          || $0.unconfirmedProfiles.contains(profile)
                  })
            else { return false }
            all[index].unconfirmedProfiles.append(profile)
            return true
        }
    }

    /// Renames a connection and relabels members (by profile name). This changes display only:
    /// the jamf-cli profiles and workspaces keep their names. Blank names and labels are ignored.
    func rename(id: UUID, name: String, labels: [String: String]) throws {
        try update { all in
            guard let index = all.firstIndex(where: { $0.id == id }) else { return false }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { all[index].name = trimmed }
            for slot in all[index].members.indices {
                let label = labels[all[index].members[slot].profile]?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !label.isEmpty { all[index].members[slot].label = label }
            }
            return true
        }
    }

    /// Records a profile that registered and validated. A profile already in a connection keeps
    /// it and its label, with its scope ID and product refreshed; any other starts a connection
    /// named after the profile. `replacingInvalid` is for the one caller that offers to start a
    /// list (`ConnectionStarter`): without it a file that is no list is left as it is and this
    /// throws, since a refresh of one member would put a list of that member in its place.
    @discardableResult
    func recordMember(
        profile: String, scopeID: String, product: Connection.Member.Product,
        region: Connection.Region, level: Connection.Level, replacingInvalid: Bool = false,
        now: Date = Date()
    ) throws -> Connection {
        let start = try readForUpdate()
        guard replacingInvalid || start.invalid == nil else { throw WriteFailure.unreadable }
        var all = start.all
        if let index = all.firstIndex(where: { $0.members.contains { $0.profile == profile } }),
           let slot = all[index].members.firstIndex(where: { $0.profile == profile }) {
            all[index].members[slot].scopeID = scopeID
            all[index].members[slot].product = product
            try commit(all, replacing: start.invalid)
            return all[index]
        }
        let connection = Connection(
            name: profile, region: region, level: level,
            members: [.init(profile: profile, scopeID: scopeID, product: product)],
            createdAt: now)
        all.append(connection)
        try commit(all, replacing: start.invalid)
        return connection
    }

    /// Keeps the Jamf Pro URL learned for `profile` on its member. False, and nothing written,
    /// when the profile is in no connection.
    @discardableResult
    func recordJamfProURL(profile: String, url: String) throws -> Bool {
        try update { all in
            for index in all.indices {
                guard let slot = all[index].members.firstIndex(where: { $0.profile == profile })
                else { continue }
                all[index].members[slot].jamfProURL = url
                return true
            }
            return false
        }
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
