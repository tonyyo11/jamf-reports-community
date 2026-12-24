import Foundation

/// Reads the latest `pro report policy-status` and `pro report profile-status`
/// snapshots from the workspace's jamf-cli data directory and prepares them for
/// the `PolicyProfileView`. Decoupled from the SwiftUI view so it stays unit-testable.
///
/// The view consumes a single `Snapshot` value containing both policy status
/// (for KPIs and findings table) and profile assignment failures.
struct PolicyHealthService: Sendable {

    /// One per-profile failure row, with identity assigned at load time —
    /// stable and unique by construction (#185: a per-access computed id
    /// aborts SwiftUI Table on macOS 26).
    struct ProfileFailure: Identifiable, Sendable, Equatable {
        let id: String
        let name: String
        let deviceType: String
        /// Nil when the count was not reported or does not read.
        let errors: Int?
        let devices: Int?
        let lastError: String
        let topError: String

        var failed: Bool { (errors ?? 0) > 0 }
    }

    /// Everything the PolicyProfileView needs from both policy and profile snapshots.
    /// `nil` sourceFile and snapshotDate mean "data not present" — the view should
    /// render an empty state rather than error.
    struct Snapshot: Sendable, Equatable {
        let summary: PolicyStatusSummary?
        let findings: [PolicyFinding]
        let profiles: [ProfileFailure]
        let profileSummary: ProfileFailureSummary?
        let sourceFile: URL?
        let snapshotDate: Date?
        /// Per-kind newest-file dates for the freshness chip row. Keys are the
        /// on-disk kind names (`policy-status`, `profile-status`); a kind
        /// absent from disk is absent from the map.
        var sourceDates: [String: Date] = [:]
        /// Set when a read that should have happened did not: a data folder the path rules
        /// refuse, a linked kind folder, or a file that does not decode. Not the same fact as
        /// "no snapshots yet", which leaves this nil. Rows that did read are kept beside it.
        var loadError: PostureReadFailure?
        /// The kind folders (`policy-status`, `profile-status`) that did not read, so a screen
        /// tells a half that could not be read from one that is empty.
        var unreadableKinds: [String] = []

        // MARK: - Computed aggregates

        /// Any decoded policy or profile figure; what `load(policyURL:profileURL:)` needs to
        /// return a snapshot at all.
        var hasData: Bool { summary != nil || profileSummary != nil || !profiles.isEmpty }

        /// True when a profile-status snapshot decoded — distinguishes "no
        /// data collected" (empty state) from "zero failures" (healthy state).
        var hasProfileData: Bool {
            profileSummary != nil || !profiles.isEmpty
        }

        /// Nil when the summary has no total and a profile's count is not known.
        var profileTotalErrors: Int? {
            profileSummary?.totalErrors ?? profiles.reduce(Int?(0)) { sum, profile in
                sum.flatMap { known in profile.errors.map { known + $0 } }
            }
        }

        var profilesWithFailures: Int {
            profileSummary?.uniqueProfiles ?? profiles.count
        }

        var profileDevicesAffected: Int? {
            profileSummary?.uniqueDevices
        }

        var profileLookbackDays: Int? {
            profileSummary?.days
        }

        /// Freshness signal for `StaleDataBanner`, judged by the collection tier of the kind
        /// it reads (`CacheSource.from(snapshotDate:kind:)`).
        var cacheSource: CacheSource {
            // The date is policy-status's when it was read, else profile-status's.
            CacheSource.from(
                snapshotDate: snapshotDate, kind: summary != nil ? "policy-status" : "profile-status")
        }

        static let empty = Snapshot(
            summary: nil,
            findings: [],
            profiles: [],
            profileSummary: nil,
            sourceFile: nil,
            snapshotDate: nil
        )

        static func failed(_ failure: PostureReadFailure) -> Snapshot {
            var snapshot = Snapshot.empty
            snapshot.loadError = failure
            return snapshot
        }

        static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
            lhs.summary?.totalPolicies == rhs.summary?.totalPolicies &&
            lhs.summary?.enabled == rhs.summary?.enabled &&
            lhs.summary?.disabled == rhs.summary?.disabled &&
            lhs.summary?.configFindings == rhs.summary?.configFindings &&
            lhs.findings.count == rhs.findings.count &&
            lhs.profiles == rhs.profiles &&
            lhs.profileSummary == rhs.profileSummary &&
            lhs.sourceFile == rhs.sourceFile &&
            lhs.snapshotDate == rhs.snapshotDate &&
            lhs.sourceDates == rhs.sourceDates &&
            lhs.loadError == rhs.loadError &&
            lhs.unreadableKinds == rhs.unreadableKinds
        }
    }

    /// The sentence the error card and the partial-read banner show for `failure`.
    static func text(for failure: PostureReadFailure) -> String {
        switch failure {
        case .configUnreadable:
            L("Couldn't read the latest policy or profile snapshot — config.yaml could not be read, so the data folder is not known (Config Doctor says why).")
        case .folderNotUsed:
            L("Couldn't read the latest policy or profile snapshot — its folder is not used (check jamf_cli.data_dir, and that the folder is not a link).")
        case .damaged(let name):
            L("Couldn't read the latest policy or profile snapshot — \(name) may be corrupt.")
        case .unreadable:
            L("Couldn't read the latest policy or profile snapshot.")
        }
    }

    /// Returns the newest snapshot for `profile`. Returns `.empty` when no
    /// snapshot exists — that's a normal state pre-first-collect and the view
    /// should render a "Run Collect" prompt rather than an error. A data folder the path rules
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
        let policyDir = dir.appendingPathComponent("policy-status", isDirectory: true)
        let profileDir = dir.appendingPathComponent("profile-status", isDirectory: true)
        // A kind folder the rules refuse is not read, and the other kind still is.
        let policyRefused = FileManager.isUnreadableSnapshotFolder(policyDir)
        let profileRefused = FileManager.isUnreadableSnapshotFolder(profileDir)
        var snapshot = read(
            policyURL: policyRefused ? nil : FileManager.newestJSONFile(in: policyDir),
            profileURL: profileRefused ? nil : FileManager.newestJSONFile(in: profileDir))
        if policyRefused || profileRefused {
            snapshot.loadError = .folderNotUsed
            snapshot.unreadableKinds += (policyRefused ? ["policy-status"] : [])
                + (profileRefused ? ["profile-status"] : [])
        }
        return snapshot
    }

    /// Test seam: load directly from arbitrary file URLs. Nil when neither file gave a figure,
    /// a damaged one included: a caller that needs the figure (the Groups screen's unscoped
    /// count) must not read a damaged file as zero.
    static func load(policyURL: URL?, profileURL: URL?) -> Snapshot? {
        let snapshot = read(policyURL: policyURL, profileURL: profileURL)
        return snapshot.hasData ? snapshot : nil
    }

    /// Both files read as far as they can be. A file that is there and does not read or decode
    /// names itself in `loadError`; the other file's rows are kept.
    static func read(policyURL: URL?, profileURL: URL?) -> Snapshot {
        var summary: PolicyStatusSummary?
        var findings: [PolicyFinding] = []
        var profiles: [ProfileFailure] = []
        var profileSummary: ProfileFailureSummary?
        var sourceFile: URL?
        var snapshotDate: Date?
        var damaged: String?
        var unread: [String] = []
        func damage(_ url: URL, kind: String) {
            damaged = damaged ?? ConfigSchema.displayText(url.lastPathComponent)
            unread.append(kind)
        }

        // Load policy data
        if let policyURL, FileManager.default.fileExists(atPath: policyURL.path) {
            if let policyData = BoundedFile.readSnapshotLogged(policyURL) {
                if let policyReports = try? JSONDecoder().decode(
                    [PolicyStatusReport].self, from: policyData.nullAsEmptyList
                ) {
                    if let firstReport = policyReports.first {
                        summary = firstReport.summary
                        findings = firstReport.configFindings
                        sourceFile = policyURL
                        snapshotDate = FileManager.snapshotDate(of: policyURL)
                    }
                } else {
                    AppLogger.collect.info(
                        "PolicyHealthService: failed to decode policy-status file \(policyURL.lastPathComponent, privacy: .private)"
                    )
                    damage(policyURL, kind: "policy-status")
                }
            } else {
                damage(policyURL, kind: "policy-status")
            }
        }

        // Load profile data
        if let profileURL, FileManager.default.fileExists(atPath: profileURL.path) {
            if let profileData = BoundedFile.readSnapshotLogged(profileURL) {
                if let envelopes = try? JSONDecoder().decode(
                    [ProfileStatusEnvelope].self, from: profileData.nullAsEmptyList
                ) {
                    if let envelope = envelopes.first {
                        profileSummary = envelope.summary
                        profiles = failureRows(from: envelope.failures ?? [])

                        // Use profile timestamp if we don't have a policy timestamp
                        if sourceFile == nil {
                            sourceFile = profileURL
                            snapshotDate = FileManager.snapshotDate(of: profileURL)
                        }
                    } else {
                        AppLogger.collect.info(
                            "PolicyHealthService: profile-status snapshot decoded but contains no envelope — treating as no data"
                        )
                    }
                } else {
                    AppLogger.collect.warning(
                        "PolicyHealthService: failed to decode profile-status file \(profileURL.lastPathComponent, privacy: .private)"
                    )
                    damage(profileURL, kind: "profile-status")
                }
            } else {
                damage(profileURL, kind: "profile-status")
            }
        }

        let loadError = damaged.map { PostureReadFailure.damaged($0) }
        // No figure at all: nothing collected, or nothing readable.
        guard summary != nil || profileSummary != nil || !profiles.isEmpty else {
            guard let loadError else { return .empty }
            var failed = Snapshot.failed(loadError)
            failed.unreadableKinds = unread
            return failed
        }

        // Per-kind freshness for the chip row, based on file presence — honest
        // even when a kind's own decode failed (see PatchStatusService).
        var sourceDates: [String: Date] = [:]
        if let policyURL, FileManager.default.fileExists(atPath: policyURL.path),
           let d = FileManager.snapshotDate(of: policyURL) {
            sourceDates["policy-status"] = d
        }
        if let profileURL, FileManager.default.fileExists(atPath: profileURL.path),
           let d = FileManager.snapshotDate(of: profileURL) {
            sourceDates["profile-status"] = d
        }

        return Snapshot(
            summary: summary,
            findings: findings,
            profiles: profiles,
            profileSummary: profileSummary,
            sourceFile: sourceFile,
            snapshotDate: snapshotDate,
            sourceDates: sourceDates,
            loadError: loadError,
            unreadableKinds: unread
        )
    }

    // MARK: - Internals

    /// Map decoded failure rows to view rows. Rows with neither an id nor a
    /// name are dropped (a shape mismatch decodes all-Optional structs as
    /// all-nil — the #185 phantom row); the index prefix makes ids unique
    /// even when two profiles share a name.
    static func failureRows(from rows: [ProfileFailureRow]) -> [ProfileFailure] {
        rows.enumerated().compactMap { index, row in
            let rawId = row.profileId?.stringValue
            guard row.name != nil || rawId != nil else { return nil }
            return ProfileFailure(
                id: "\(index)-\(rawId ?? row.name ?? "")",
                // jamf-cli repeats the id as the name for a profile it could not resolve.
                name: (row.name == rawId ? nil : row.name) ?? L("Profile \(rawId ?? "?")"),
                deviceType: row.deviceType ?? "—",
                errors: asCountToAdd(row.errors?.intValue),
                devices: asCountToAdd(row.devices?.intValue),
                lastError: row.lastError ?? "",
                topError: row.topError ?? ""
            )
        }
    }
}
