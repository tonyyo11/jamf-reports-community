import Foundation

/// Reads the snapshots `ProtectAgentHealth` compares the computers with. Every consumer measures
/// against the collection time of the `protect-computers` snapshot it read, so a report opened a
/// week later shows what that collect saw.
enum ProtectAgentHealthLoader {

    struct Result: Sendable, Equatable {
        let health: ProtectAgentHealth
        /// The wave E kinds whose newest file is there but could not be read.
        let unreadableKinds: [String]
    }

    /// The newest file of each baseline kind, for a caller that dates what the loader reads. A
    /// planted newest is none.
    static func baselineFiles(dataDir: URL) -> [String: URL] {
        var files: [String: URL] = [:]
        for kind in [ReportEngine.protectSignatureVersionsKind, ReportEngine.protectInstallerKind]
        where !ServerHealth.newestIsPlanted(dataDir: dataDir, kind: kind) {
            files[kind] = FileManager.newestJSONFile(in: folder(dataDir, kind))
        }
        return files
    }

    /// Nil with no computers. `computersFile` is the `protect-computers` file the rows came from;
    /// `baselines` are the caller's `baselineFiles`, else they are picked here.
    static func load(
        dataDir: URL, computers: [ProtectComputerRow], computersFile: URL?, clock: Date = Date(),
        baselines: [String: URL]? = nil
    ) -> Result? {
        guard !computers.isEmpty else { return nil }
        // A peer's fast clock cannot move the 24-hour cutoff past this Mac's own time.
        guard let now = computersFile
            .flatMap({ CloudStorage.trustedSnapshotTimestamp(of: $0, now: clock) })
            .map({ min($0, clock) }) else {
            return Result(
                health: .notEvaluated(computerCount: computers.count, reason: .noCollectionTime),
                unreadableKinds: [])
        }
        var unreadable: [String] = []
        let picked = baselines ?? baselineFiles(dataDir: dataDir)
        let published = loadPublished(dataDir: dataDir, picked: picked, unreadable: &unreadable)
        let installer = loadInstaller(
            dataDir: dataDir, now: now, picked: picked, unreadable: &unreadable)
        return Result(
            health: ProtectAgentHealth.evaluate(
                computers: computers, published: published, installer: installer, now: now),
            unreadableKinds: unreadable)
    }

    private static func folder(_ dataDir: URL, _ kind: String) -> URL {
        dataDir.appendingPathComponent(kind, isDirectory: true)
    }

    static func loadPublished(
        dataDir: URL, picked: [String: URL]? = nil, unreadable: inout [String]
    ) -> ProtectAgentHealth.Input<[ProtectAgentHealth.PublishedSignature]> {
        let kind = ReportEngine.protectSignatureVersionsKind
        // A link at the newest stamp is dropped by the picker; it must not read as not collected.
        if ServerHealth.newestIsPlanted(dataDir: dataDir, kind: kind) {
            unreadable.append(kind)
            return .unavailable(.unreadable(kind: kind))
        }
        guard let file = (picked ?? baselineFiles(dataDir: dataDir))[kind] else {
            AttentionLog.noteNone([kind], in: dataDir)
            return .unavailable(.notCollected(kind: kind))
        }
        guard let data = BoundedFile.readNewestSnapshotLogged(
            file, kind: [kind], inside: dataDir)
        else {
            unreadable.append(kind)
            return .unavailable(.unreadable(kind: kind))
        }
        guard let list = decodePublished(data) else {
            BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.unexpectedShapeReason)
            unreadable.append(kind)
            return .unavailable(.unreadable(kind: kind))
        }
        AttentionLog.noteReadable([kind])
        return .value(list)
    }

    /// The saved rows: `id` a digit string or a whole number, `created` an ISO 8601 time; a row
    /// missing either is skipped. Nil for anything but an array, and for one with no row read:
    /// that is a file not understood, not a tenant that published nothing.
    static func decodePublished(_ data: Data) -> [ProtectAgentHealth.PublishedSignature]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            return nil
        }
        let published = rows.compactMap { item -> ProtectAgentHealth.PublishedSignature? in
            guard let row = item as? [String: Any],
                  let created = (row["created"] as? String).flatMap(ISO8601Time.parse)
            else { return nil }
            let id: Int?
            if let text = row["id"] as? String {
                id = text.allSatisfy(\.isASCII) && text.allSatisfy(\.isNumber) ? Int(text) : nil
            } else if let number = row["id"] as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue == number.doubleValue.rounded() {
                id = Int(exactly: number.doubleValue)
            } else {
                id = nil
            }
            return id.map { ProtectAgentHealth.PublishedSignature(id: $0, created: created) }
        }
        return published.isEmpty && !rows.isEmpty ? nil : published
    }

    static func loadInstaller(
        dataDir: URL, now: Date, picked: [String: URL]? = nil, unreadable: inout [String]
    ) -> ProtectAgentHealth.Input<ProtectAgentHealth.InstallerBaseline> {
        let kind = ReportEngine.protectInstallerKind
        let dir = folder(dataDir, kind)
        if ServerHealth.newestIsPlanted(dataDir: dataDir, kind: kind) {
            unreadable.append(kind)
            return .unavailable(.unreadable(kind: kind))
        }
        guard let newest = (picked ?? baselineFiles(dataDir: dataDir))[kind] else {
            AttentionLog.noteNone([kind], in: dataDir)
            return .unavailable(.notCollected(kind: kind))
        }
        guard let data = BoundedFile.readNewestSnapshotLogged(
            newest, kind: [kind], inside: dataDir)
        else {
            unreadable.append(kind)
            return .unavailable(.unreadable(kind: kind))
        }
        guard let versions = installerVersions(data) else {
            BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.unexpectedShapeReason)
            unreadable.append(kind)
            return .unavailable(.unreadable(kind: kind))
        }
        AttentionLog.noteReadable([kind])
        guard let version = versions.first else { return .unavailable(.noInstallerVersion) }
        guard let parts = ProtectAgentHealth.dottedVersion(version) else {
            return .unavailable(.installerNotAVersion(version))
        }
        guard let firstSeen = firstSeen(parts, in: dir, now: now) else {
            return .unavailable(.firstSeenUnknown(version))
        }
        return .value(.init(version: version, firstSeen: firstSeen))
    }

    /// The `installerVersion` of each saved row; nil for anything but an array of objects, and
    /// for rows of which none holds one.
    static func installerVersions(_ data: Data) -> [String]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data.unwrappingResults))
            as? [[String: Any]] else {
            return nil
        }
        let versions = rows.compactMap { $0["installerVersion"] as? String }
        return versions.isEmpty && !rows.isEmpty ? nil : versions
    }

    /// The filename stamp of the oldest snapshot holding `version`, a stamp later than `now`
    /// read as `now`. Files with no stamp are skipped (a sync provider rewrites modification
    /// times), and so is one that cannot be read. Only the newest `maxInstallerFiles` are read,
    /// oldest first; nil when none of them holds the version, never a guessed date.
    static func firstSeen(_ version: [Int], in dir: URL, now: Date) -> Date? {
        let stamped = FileManager.sortedBySnapshotAge(
            (FileManager.snapshotFolderEntries(in: dir) ?? [])
                .filter { FileManager.isSelectableSnapshot($0)
                    && $0.pathExtension.lowercased() == "json" }
                .compactMap { url in
                    CloudStorage.trustedSnapshotTimestamp(of: url, now: now).map { (url, $0) }
                },
            now: now) { $0.0 }
        for (url, stamp) in stamped.suffix(ProtectAgentHealth.maxInstallerFiles) {
            guard let data = BoundedFile.readSnapshotLogged(url, record: url == stamped.last?.0),
                  let versions = installerVersions(data) else { continue }
            let matches = versions.contains {
                ProtectAgentHealth.dottedVersion($0).map {
                    !ProtectAgentHealth.isLower($0, than: version)
                        && !ProtectAgentHealth.isLower(version, than: $0)
                } ?? false
            }
            if matches { return min(stamp, now) }
        }
        return nil
    }
}
