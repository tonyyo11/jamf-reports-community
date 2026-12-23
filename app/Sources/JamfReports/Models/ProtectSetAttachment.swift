import Foundation

/// How many analytic sets, removable storage control sets and prevent list sets no Protect plan
/// uses, from the reduced `protect-analytic-sets`, `protect-storage-control-sets` and
/// `protect-prevent-list-sets` snapshots (one `{attached}` row per set). Neutral counts: a set
/// kept for later is the organization's call.
struct ProtectSetAttachment: Sendable, Equatable {

    enum Kind: CaseIterable, Sendable {
        case analytic, storageControl, preventList

        var snapshotKind: String {
            switch self {
            case .analytic: ReportEngine.protectAnalyticSetsKind
            case .storageControl: ReportEngine.protectStorageControlSetsKind
            case .preventList: ReportEngine.protectPreventListSetsKind
            }
        }

        /// English, like the report rows; the Protect screen wraps it for its own language.
        var label: String {
            switch self {
            case .analytic: "Analytic sets used by no plan"
            case .storageControl: "Removable storage control sets used by no plan"
            case .preventList: "Prevent list sets used by no plan"
            }
        }
    }

    enum Reading: Sendable, Equatable {
        /// No snapshot (not collected, or turned off, or jamf-cli below 1.38.0).
        case notCollected
        /// A snapshot is there but could not be read or decoded.
        case unreadable
        /// `met` sets of `of` are attached to no plan; `of == 0` is a tenant with no sets.
        case counts(met: Int, of: Int)
    }

    let analytic: Reading
    let storageControl: Reading
    let preventList: Reading

    func reading(_ kind: Kind) -> Reading {
        switch kind {
        case .analytic: analytic
        case .storageControl: storageControl
        case .preventList: preventList
        }
    }

    /// False when no list was collected: the screen and the tabs then show nothing, as for a
    /// workspace that never ran the sources.
    var hasAnyCollected: Bool { Kind.allCases.contains { reading($0) != .notCollected } }

    /// The count of one reduced snapshot. Nil for anything but an array of `{attached: Bool}`
    /// rows, so an unexpected file reads as unreadable, never as "all attached".
    static func counts(_ data: Data) -> Reading? {
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            return nil
        }
        var unattached = 0
        for row in rows {
            guard let attached = (row as? [String: Any])?["attached"] as? Bool else { return nil }
            if !attached { unattached += 1 }
        }
        return .counts(met: unattached, of: rows.count)
    }

    static func load(dataDir: URL) -> ProtectSetAttachment {
        func read(_ kind: Kind) -> Reading {
            let name = kind.snapshotKind
            if ServerHealth.newestIsPlanted(dataDir: dataDir, kind: name) { return .unreadable }
            guard let url = FileManager.newestJSONFile(
                in: dataDir.appendingPathComponent(name, isDirectory: true))
            else {
                AttentionLog.noteNone([name], in: dataDir)
                return .notCollected
            }
            guard let data = BoundedFile.readNewestSnapshotLogged(
                url, kind: [name], inside: dataDir)
            else { return .unreadable }
            guard let reading = counts(data) else {
                BoundedFile.noteOtherRefusal(kind: name, reason: BoundedFile.unexpectedShapeReason)
                return .unreadable
            }
            AttentionLog.noteReadable([name])
            return reading
        }
        return ProtectSetAttachment(
            analytic: read(.analytic), storageControl: read(.storageControl),
            preventList: read(.preventList))
    }

    /// Label and "N of M" or why there is no figure, for every list that was collected.
    var reportRows: [(String, String)] {
        Kind.allCases.compactMap { kind in
            switch reading(kind) {
            case .notCollected: nil
            case .unreadable: (kind.label, ProtectConfiguration.unreadableNote)
            case .counts(let met, let of): (kind.label, "\(met) of \(of)")
            }
        }
    }
}
