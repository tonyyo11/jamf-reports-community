import Foundation

/// Reads cached Platform API DDM and blueprint snapshots from the
/// workspace's `blueprint-status/` and `ddm-status/` directories and
/// prepares them for ``DDMBlueprintView``.
///
/// Same posture as ``ComplianceBenchmarksService``: this service only
/// reports on what is on disk — it never invokes jamf-cli. `ReportEngine.collect`
/// writes these snapshots when the profile's auth method is `platform`.
///
/// Rows decode through the private `RawBlueprint` and `RawDeclaration` structs below, field by
/// field.
struct DDMBlueprintService: Sendable {

    /// Everything the view needs to render. `.empty` when the workspace
    /// has no cached blueprint or DDM data — the view falls back to its
    /// locked or empty state in that case.
    struct Snapshot: Sendable, Equatable {
        let blueprints: [Blueprint]
        let declarations: [Declaration]
        let blueprintsSourceFile: URL?
        let declarationsSourceFile: URL?
        let snapshotDate: Date?
        /// Set when a read that should have happened did not: a data folder the path rules
        /// refuse, a linked kind folder, or a file that does not decode. Not the same fact as
        /// "no snapshots yet", which leaves this nil. Rows that did read are kept beside it.
        var loadError: PostureReadFailure?
        /// The kinds (`blueprint-status`, `ddm-status`) that did not read, so a screen tells a
        /// half that could not be read from one that is empty.
        var unreadableKinds: [String] = []

        struct Blueprint: Sendable, Equatable, Identifiable {
            let name: String
            let state: String
            /// Nil when jamf-cli left the figure out: `scope` and `steps` when its detail fetch
            /// failed, `succeeded`, `failed` and `pending` for a blueprint that is not
            /// deployed. Not the same fact as 0.
            let scope: Int?
            let steps: Int?
            let succeeded: Int?
            let failed: Int?
            let pending: Int?
            /// Position in the snapshot file. Two blueprints can share a name, or have none, so
            /// the name alone cannot identify a row.
            var rowIndex: Int = 0
            var id: String { "\(rowIndex)|\(name)" }
        }

        struct Declaration: Sendable, Equatable, Identifiable {
            let source: String
            let type: String
            let declarations: Int
            let devices: Int
            let successful: Int
            let unsuccessful: Int
            /// Position in the snapshot file: one source can list several types.
            var rowIndex: Int = 0
            var id: String { "\(rowIndex)|\(source)|\(type)" }
        }

        var totalBlueprints: Int { blueprints.count }
        var totalDeclarationSources: Int { declarations.count }

        /// Adoption is the fraction of blueprints whose `state` is
        /// `DEPLOYED`. Anything else (`NOT_DEPLOYED`, `OUT_OF_DATE`, …)
        /// counts as not deployed. Returns 0 when there are no
        /// blueprints to avoid divide-by-zero.
        var adoptionRate: Double {
            guard !blueprints.isEmpty else { return 0 }
            let deployed = blueprints.filter {
                $0.state.uppercased() == "DEPLOYED"
            }.count
            return Double(deployed) / Double(blueprints.count)
        }

        /// Deployed / Not deployed / With failures / With pending — the
        /// four counter cards on the blueprint summary. "With failures"
        /// and "with pending" are independent of state so a deployed
        /// blueprint can also show up in those buckets.
        var blueprintAggregate: (deployed: Int, notDeployed: Int, failing: Int, pending: Int) {
            var deployed = 0
            var notDeployed = 0
            var failing = 0
            var pending = 0
            for blueprint in blueprints {
                if blueprint.state.uppercased() == "DEPLOYED" {
                    deployed += 1
                } else {
                    notDeployed += 1
                }
                if (blueprint.failed ?? 0) > 0 { failing += 1 }
                if (blueprint.pending ?? 0) > 0 { pending += 1 }
            }
            return (deployed, notDeployed, failing, pending)
        }

        /// Per-source declaration aggregate: how many sources have any
        /// unsuccessful declarations, and the running total of
        /// unsuccessful declarations across all sources.
        var declarationAggregate: (sourcesWithIssues: Int, unsuccessfulTotal: Int) {
            var sourcesWithIssues = 0
            var unsuccessfulTotal = 0
            for entry in declarations {
                if entry.unsuccessful > 0 { sourcesWithIssues += 1 }
                unsuccessfulTotal += entry.unsuccessful
            }
            return (sourcesWithIssues, unsuccessfulTotal)
        }

        var cacheSource: CacheSource {
            CacheSource.from(snapshotDate: snapshotDate, kind: "ddm-status")
        }

        static let empty = Snapshot(
            blueprints: [],
            declarations: [],
            blueprintsSourceFile: nil,
            declarationsSourceFile: nil,
            snapshotDate: nil
        )

        static func failed(_ failure: PostureReadFailure) -> Snapshot {
            Snapshot(blueprints: [], declarations: [], blueprintsSourceFile: nil,
                     declarationsSourceFile: nil, snapshotDate: nil, loadError: failure)
        }
    }

    /// The sentence the error card and the partial-read banner show for `failure`.
    static func text(for failure: PostureReadFailure) -> String {
        switch failure {
        case .configUnreadable:
            L("Couldn't read the latest blueprint snapshot — config.yaml could not be read, so the data folder is not known (Config Doctor says why).")
        case .folderNotUsed:
            L("Couldn't read the latest blueprint snapshot — its folder is not used (check jamf_cli.data_dir, and that the folder is not a link).")
        case .damaged(let name):
            L("Couldn't read the latest blueprint snapshot — \(name) may be corrupt.")
        case .unreadable:
            L("Couldn't read the latest blueprint snapshot.")
        }
    }

    /// Returns the newest DDM and blueprint snapshot for `profile`.
    /// Returns `.empty` when neither dataset has been collected — the
    /// expected state pre-first-collect or on a tenant without Platform
    /// API access. The view renders its locked or empty state. A data folder the path rules
    /// refuse, a linked kind folder or a file that does not decode is a read that did not
    /// happen, so it comes back in `loadError`, not as `.empty`.
    static func load(profile: String) -> Snapshot {
        guard WorkspacePaths.hasWorkspace(for: profile) else { return .empty }
        switch WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui) {
        case .success(let dir)?: return load(dataDir: dir)
        case .failure(let refusal)?: return .failed(PostureReadFailure(refusal))
        case nil: return .failed(.folderNotUsed)
        }
    }

    /// `load(profile:)` over an explicit data directory, so tests need no workspace.
    static func load(dataDir dir: URL) -> Snapshot {
        let blueprintsDir = dir.appendingPathComponent("blueprint-status", isDirectory: true)
        let declarationsDir = dir.appendingPathComponent("ddm-status", isDirectory: true)
        // A kind folder the rules refuse is not read, and the other kind still is.
        let blueprintsRefused = FileManager.isUnreadableSnapshotFolder(blueprintsDir)
        let declarationsRefused = FileManager.isUnreadableSnapshotFolder(declarationsDir)
        var snapshot = load(
            blueprintsURL: blueprintsRefused ? nil : FileManager.newestJSONFile(in: blueprintsDir),
            declarationsURL: declarationsRefused
                ? nil : FileManager.newestJSONFile(in: declarationsDir))
        if blueprintsRefused || declarationsRefused {
            snapshot.loadError = .folderNotUsed
            snapshot.unreadableKinds += (blueprintsRefused ? ["blueprint-status"] : [])
                + (declarationsRefused ? ["ddm-status"] : [])
        }
        return snapshot
    }

    /// Test seam. A file that is there and does not decode names itself in `loadError`; the
    /// other file's rows are kept, so the screen shows what it has and says what it lacks.
    static func load(blueprintsURL: URL?, declarationsURL: URL?) -> Snapshot {
        var damaged: String?
        var unread: [String] = []
        func rows<Row>(_ url: URL?, kind: String, _ decode: (URL) -> [Row]?) -> [Row] {
            guard let url else { return [] }
            guard let decoded = decode(url) else {
                damaged = damaged ?? ConfigSchema.displayText(url.lastPathComponent)
                unread.append(kind)
                return []
            }
            return decoded
        }
        let blueprints = rows(blueprintsURL, kind: "blueprint-status", decodeBlueprints(at:))
        let declarations = rows(declarationsURL, kind: "ddm-status", decodeDeclarations(at:))
        // The filename stamp, not the mtime: a sync provider re-stamps mtimes when
        // it downloads, which made an old snapshot read as fresh.
        let dates = [(blueprintsURL, "blueprint-status"), (declarationsURL, "ddm-status")]
            .compactMap { FileManager.dateOfData(in: $0.0, read: !unread.contains($0.1)) }
        return Snapshot(
            blueprints: blueprints,
            declarations: declarations,
            blueprintsSourceFile: blueprintsURL,
            declarationsSourceFile: declarationsURL,
            snapshotDate: dates.max(),
            loadError: damaged.map { .damaged($0) },
            unreadableKinds: unread
        )
    }

    // MARK: - Internals

    private static func decodeBlueprints(at url: URL) -> [Snapshot.Blueprint]? {
        guard let items = LenientElement<RawBlueprint>.rows(
            at: url, logging: .platform, nullIsEmpty: true)
        else { return nil }
        return items.enumerated().map { index, raw in
            Snapshot.Blueprint(
                name: raw.name ?? "",
                state: raw.state ?? "",
                scope: raw.scope,
                steps: raw.steps,
                succeeded: raw.succeeded,
                failed: raw.failed,
                pending: raw.pending,
                rowIndex: index
            )
        }
    }

    private static func decodeDeclarations(at url: URL) -> [Snapshot.Declaration]? {
        guard let items = LenientElement<RawDeclaration>.rows(
            at: url, logging: .platform, nullIsEmpty: true)
        else { return nil }
        return items.enumerated().map { index, raw in
            Snapshot.Declaration(
                source: raw.source ?? "",
                type: raw.type ?? "",
                declarations: raw.declarations ?? 0,
                devices: raw.devices ?? 0,
                successful: raw.successful ?? 0,
                unsuccessful: raw.unsuccessful ?? 0,
                rowIndex: index
            )
        }
    }

    /// Field by field, so one value of another type costs that field, not the list.
    private struct RawBlueprint: Decodable {
        let name: String?
        let state: String?
        let scope: Int?
        let steps: Int?
        let succeeded: Int?
        let failed: Int?
        let pending: Int?

        enum CodingKeys: String, CodingKey {
            case name, state, scope, steps, succeeded, failed, pending
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = c.lenientText(forKey: .name)
            state = c.lenientText(forKey: .state)
            scope = c.lenientCount(forKey: .scope)
            steps = c.lenientCount(forKey: .steps)
            succeeded = c.lenientCount(forKey: .succeeded)
            failed = c.lenientCount(forKey: .failed)
            pending = c.lenientCount(forKey: .pending)
        }
    }

    private struct RawDeclaration: Decodable {
        let source: String?
        let type: String?
        let declarations: Int?
        let devices: Int?
        let successful: Int?
        let unsuccessful: Int?

        enum CodingKeys: String, CodingKey {
            case source, type, declarations, devices, successful, unsuccessful
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            source = c.lenientText(forKey: .source)
            type = c.lenientText(forKey: .type)
            declarations = c.lenientCount(forKey: .declarations)
            devices = c.lenientCount(forKey: .devices)
            successful = c.lenientCount(forKey: .successful)
            unsuccessful = c.lenientCount(forKey: .unsuccessful)
        }
    }
}
