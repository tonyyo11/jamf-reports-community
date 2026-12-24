import Foundation

/// Reads the latest snapshots from three jamf-cli commands introduced in v1.18
/// and prepares typed summaries for the group inventory view slice:
///
/// - `advanced-mobile-device-searches list` — saved mobile searches with criteria counts
/// - `classic-computer-groups list`          — Classic API computer groups (smart + static)
/// - `classic-mobile-device-groups list`     — Classic API mobile device groups (smart + static)
///
/// Three more snapshots the app already holds enrich the Classic groups: `groups` (member
/// counts and descriptions), `group-tools-analyze` (groups no policy or profile references,
/// written only by the Health Audit's Analyze Groups) and `policy-status` (policies with no
/// scope). Returns `.empty` when no snapshots exist — that is normal pre-first-collect.
struct GroupInventoryService: Sendable {

    // MARK: - Snapshot

    enum Platform: Sendable { case computer, mobile }

    /// What the `groups` and `group-tools-analyze` snapshots add to one Classic group.
    /// Every field is nil when its source has no answer, so the view shows a dash, never 0.
    struct GroupDetail: Sendable, Equatable {
        var memberCount: Int?
        var description: String?
        /// True when the newest analysis found no policy or profile using the group; nil when
        /// never analysed (mobile groups are not analysed).
        var unused: Bool?

        var isEmpty: Bool { memberCount == 0 }
    }

    /// Summary of all group-inventory snapshot sources for one profile.
    struct Snapshot: Sendable, Equatable {
        let advancedMobileSearches: [AdvancedMobileSearchRow]
        let classicComputerGroups: [ClassicGroupRow]
        let classicMobileGroups: [ClassicGroupRow]
        /// True when at least one source file decoded successfully, even to an empty array.
        /// Mirrors `ProtectDashboardService.Snapshot.isDetected` semantics: distinguishes
        /// "collect ran but found nothing" from "collect has never run."
        let decodedAnySource: Bool
        let sourceFile: URL?
        let snapshotDate: Date?
        /// Keyed by Classic id. Empty when no `groups` snapshot decoded.
        var computerDetails: [Int: GroupDetail] = [:]
        var mobileDetails: [Int: GroupDetail] = [:]
        /// When the newest Analyze Groups run was saved; nil when none decoded.
        var analysisDate: Date?
        /// Policies the newest policy-status snapshot flags `no_scope`; nil without one.
        var unscopedPolicyCount: Int?
        /// Set when a read that should have happened did not: a data folder the path rules
        /// refuse, a linked inventory folder, or an inventory file that does not decode. Not
        /// the same fact as "no snapshots yet", which leaves this nil. What did read is kept.
        var loadError: PostureReadFailure?
        /// The kinds that did not read (`classic-computer-groups`, `groups`, `policy-status`
        /// and the others), so a screen tells a half that could not be read from one that is
        /// empty, and leaves out a figure that needs a half it lacks.
        var unreadableKinds: [String] = []

        // MARK: - Computed aggregates

        var advancedSearchCount: Int { advancedMobileSearches.count }

        var classicComputerGroupCount: Int { classicComputerGroups.count }
        var classicComputerSmartGroupCount: Int { classicComputerGroups.filter(\.isSmart).count }
        var classicComputerStaticGroupCount: Int { classicComputerGroups.filter { !$0.isSmart }.count }

        var classicMobileGroupCount: Int { classicMobileGroups.count }
        var classicMobileSmartGroupCount: Int { classicMobileGroups.filter(\.isSmart).count }
        var classicMobileStaticGroupCount: Int { classicMobileGroups.filter { !$0.isSmart }.count }

        func detail(for group: ClassicGroupRow, _ platform: Platform) -> GroupDetail {
            guard let id = group.id else { return GroupDetail() }
            let table = platform == .computer ? computerDetails : mobileDetails
            return table[id] ?? GroupDetail()
        }

        /// Groups with a known member count of zero; nil when no `groups` snapshot decoded, and
        /// when a group list did not read, since the count would leave that half out.
        var emptyGroupCount: Int? {
            guard !unreadableKinds.contains(where: Self.groupListKinds.contains) else { return nil }
            let known = computerDetails.values.contains { $0.memberCount != nil }
                || mobileDetails.values.contains { $0.memberCount != nil }
            guard known else { return nil }
            return computerDetails.values.filter(\.isEmpty).count
                + mobileDetails.values.filter(\.isEmpty).count
        }

        static let groupListKinds: Set<String> = [
            "classic-computer-groups", "classic-mobile-device-groups", "groups",
        ]

        /// Computer groups the newest analysis found unused; nil when never analysed, and when
        /// the computer group list did not read.
        var unusedGroupCount: Int? {
            guard analysisDate != nil, !unreadableKinds.contains("classic-computer-groups")
            else { return nil }
            return computerDetails.values.filter { $0.unused == true }.count
        }

        /// Freshness signal for `StaleDataBanner` consumers.
        var cacheSource: CacheSource {
            CacheSource.from(
                snapshotDate: snapshotDate, kind: "classic-computer-groups",
                unread: !unreadableKinds.isEmpty)
        }

        /// True when at least one source decoded successfully (even to an empty array).
        /// False only when no snapshots exist (collect has never run for this profile).
        var isDetected: Bool { decodedAnySource }

        static let empty = Snapshot(
            advancedMobileSearches: [],
            classicComputerGroups: [],
            classicMobileGroups: [],
            decodedAnySource: false,
            sourceFile: nil,
            snapshotDate: nil
        )

        static func failed(_ failure: PostureReadFailure) -> Snapshot {
            var snapshot = Snapshot.empty
            snapshot.loadError = failure
            return snapshot
        }
    }

    /// The sentence the error card and the partial-read banner show for `failure`.
    static func text(for failure: PostureReadFailure) -> String {
        switch failure {
        case .configUnreadable:
            L("Couldn't read the latest group snapshot — config.yaml could not be read, so the data folder is not known (Config Doctor says why).")
        case .folderNotUsed:
            L("Couldn't read the latest group snapshot — its folder is not used (check jamf_cli.data_dir, and that the folder is not a link).")
        case .damaged(let name):
            L("Couldn't read the latest group snapshot — \(name) may be corrupt.")
        case .unreadable:
            L("Couldn't read the latest group snapshot.")
        }
    }

    // MARK: - Load

    /// Returns the newest group-inventory snapshot for `profile`.
    /// Returns `.empty` when no snapshots exist. A data folder the path rules refuse, a linked
    /// inventory folder or a file that does not decode is a read that did not happen, so it
    /// comes back in `loadError`, not as `.empty`.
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
        var refused: [String] = []
        // An inventory folder the rules refuse is not read; the other kinds still are.
        func newest(_ kind: String, inventory: Bool = false) -> URL? {
            let folder = dir.appendingPathComponent(kind, isDirectory: true)
            if inventory, FileManager.isUnreadableSnapshotFolder(folder) {
                refused.append(kind)
                return nil
            }
            return FileManager.newestJSONFile(in: folder)
        }

        var snapshot = load(
            searchesURL: newest("advanced-mobile-device-searches", inventory: true),
            computerGroupsURL: newest("classic-computer-groups", inventory: true),
            mobileGroupsURL: newest("classic-mobile-device-groups", inventory: true),
            groupsURL: newest("groups"),
            analysisURL: newest("group-tools-analyze"),
            policyStatusURL: newest("policy-status")
        )
        if !refused.isEmpty {
            snapshot.loadError = .folderNotUsed
            snapshot.unreadableKinds += refused
        }
        return snapshot
    }

    /// Test seam: load directly from arbitrary file URLs.
    static func load(
        searchesURL: URL?,
        computerGroupsURL: URL?,
        mobileGroupsURL: URL?,
        groupsURL: URL? = nil,
        analysisURL: URL? = nil,
        policyStatusURL: URL? = nil
    ) -> Snapshot {
        var readSomething = false
        var damage = Damage()
        let searches = loadSearches(
            from: searchesURL, success: &readSomething, damage: &damage)
        let computerGroups = loadClassicGroups(
            from: computerGroupsURL, kind: "classic-computer-groups",
            success: &readSomething, damage: &damage)
        let mobileGroups = loadClassicGroups(
            from: mobileGroupsURL, kind: "classic-mobile-device-groups",
            success: &readSomething, damage: &damage)

        guard readSomething else {
            guard let first = damage.first else { return .empty }
            var failed = Snapshot.failed(.damaged(first))
            failed.unreadableKinds = damage.kinds
            return failed
        }

        // The filename stamp, not mtime, which a sync provider restamps on download.
        // A file that did not read is in `damage` and dates nothing.
        let dated: [(url: URL, date: Date)] = [
            (searchesURL, "advanced-mobile-device-searches"),
            (computerGroupsURL, "classic-computer-groups"),
            (mobileGroupsURL, "classic-mobile-device-groups"),
        ].compactMap { url, kind in
            guard let url, let date = FileManager.dateOfData(
                in: url, read: !damage.kinds.contains(kind)) else { return nil }
            return (url, date)
        }
        let newest = dated.max { $0.date < $1.date }

        let analysis = loadAnalysis(from: analysisURL)
        let membership = loadMembership(from: groupsURL, damage: &damage)
        let unscoped = loadUnscopedPolicyCount(from: policyStatusURL, damage: &damage)
        return Snapshot(
            advancedMobileSearches: searches,
            classicComputerGroups: computerGroups,
            classicMobileGroups: mobileGroups,
            decodedAnySource: readSomething,
            sourceFile: newest?.url,
            snapshotDate: newest?.date,
            computerDetails: details(
                for: computerGroups, membership.computer, unusedIDs: analysis),
            mobileDetails: details(for: mobileGroups, membership.mobile, unusedIDs: nil),
            analysisDate: FileManager.dateOfData(in: analysisURL, read: analysis != nil),
            unscopedPolicyCount: unscoped,
            loadError: damage.first.map { .damaged($0) },
            unreadableKinds: damage.kinds
        )
    }

    // MARK: - Joins

    /// Member counts and descriptions first, so a group the `groups` list lacks keeps nil.
    private static func details(
        for groups: [ClassicGroupRow], _ membership: [String: GroupsListRow],
        unusedIDs: Set<String>?
    ) -> [Int: GroupDetail] {
        var result: [Int: GroupDetail] = [:]
        for group in groups {
            guard let id = group.id else { continue }
            let row = membership[String(id)]
            let text = row?.description?.trimmingCharacters(in: .whitespacesAndNewlines)
            result[id] = GroupDetail(
                memberCount: row?.membershipCount,
                description: text?.isEmpty == false ? text : nil,
                unused: unusedIDs.map { $0.contains(String(id)) })
        }
        return result
    }

    // MARK: - Private loaders

    /// The files that are there and do not read or decode: the first names itself, as display
    /// text, and every one names its kind.
    private struct Damage {
        var first: String?
        var kinds: [String] = []

        mutating func note(_ url: URL, kind: String) {
            first = first ?? ConfigSchema.displayText(url.lastPathComponent)
            kinds.append(kind)
        }
    }

    private static func loadSearches(
        from url: URL?, success: inout Bool, damage: inout Damage
    ) -> [AdvancedMobileSearchRow] {
        guard let url else { return [] }
        guard let data = BoundedFile.readSnapshotLogged(url) else {
            damage.note(url, kind: "advanced-mobile-device-searches")
            return []
        }
        if let searches = try? JSONDecoder().decode(
            [AdvancedMobileSearchRow].self, from: data.unwrappingResults) {
            success = true
            return searches
        }
        AppLogger.collect.warning(
            "GroupInventoryService: failed to decode advanced-mobile-device-searches at \(url.lastPathComponent, privacy: .private)"
        )
        damage.note(url, kind: "advanced-mobile-device-searches")
        return []
    }

    private static func loadClassicGroups(
        from url: URL?, kind: String, success: inout Bool, damage: inout Damage
    ) -> [ClassicGroupRow] {
        guard let url else { return [] }
        guard let data = BoundedFile.readSnapshotLogged(url) else {
            damage.note(url, kind: kind)
            return []
        }
        if let groups = try? JSONDecoder().decode(
            [ClassicGroupRow].self, from: data.nullAsEmptyList) {
            success = true
            return groups
        }
        AppLogger.collect.warning(
            "GroupInventoryService: failed to decode \(kind, privacy: .public) at \(url.lastPathComponent, privacy: .private)"
        )
        damage.note(url, kind: kind)
        return []
    }

    /// `groups` rows by Classic id, split by group type. A row with no id or an unknown type
    /// cannot be joined, since a computer and a mobile group can share an id.
    private static func loadMembership(
        from url: URL?, damage: inout Damage
    ) -> (computer: [String: GroupsListRow], mobile: [String: GroupsListRow]) {
        guard let url else { return ([:], [:]) }
        guard let rows = LenientElement<GroupsListRow>.rows(
            at: url, logging: .collect, nullIsEmpty: true)
        else {
            damage.note(url, kind: "groups")
            return ([:], [:])
        }
        var computer: [String: GroupsListRow] = [:]
        var mobile: [String: GroupsListRow] = [:]
        for row in rows {
            guard let id = row.jamfProID, let type = row.type?.uppercased() else { continue }
            if type == "COMPUTER" {
                computer[id] = row
            } else if type.hasPrefix("MOBILE") {
                mobile[id] = row
            }
        }
        return (computer, mobile)
    }

    private struct AnalyzedGroup: Decodable {
        let id: String?
        init(from decoder: Decoder) throws {
            id = try decoder.container(keyedBy: CodingKeys.self).lenientText(forKey: .id)
        }
        private enum CodingKeys: String, CodingKey { case id }
    }

    /// Ids in the newest Analyze Groups result, which lists the unused computer groups. Nil
    /// when there is no result or it is not a list: an unreadable file is not "nothing unused".
    /// `[]` is an analysis that found none; a `null` file is not read, never "nothing unused".
    private static func loadAnalysis(from url: URL?) -> Set<String>? {
        guard let url, let rows = LenientElement<AnalyzedGroup>.rows(
            at: url, logging: .collect, nullIsEmpty: false)
        else { return nil }
        return Set(rows.compactMap(\.id))
    }

    /// The policies the newest policy-status snapshot flags `no_scope`. Nil when there is no
    /// figure, and a file that is there and gave none names itself in `damage`.
    private static func loadUnscopedPolicyCount(from url: URL?, damage: inout Damage) -> Int? {
        guard let url else { return nil }
        let read = PolicyHealthService.read(policyURL: url, profileURL: nil)
        guard read.hasData else {
            if read.loadError != nil { damage.note(url, kind: "policy-status") }
            return nil
        }
        return read.findings.filter { $0.check == "no_scope" }.count
    }
}

// MARK: - Search criteria text

extension AdvancedMobileSearchRow {
    static var noCriteriaText: String { L("No criteria (matches every device)") }

    /// The search as a sentence: `(Model like iPad OR Model like iPhone) AND Last Inventory
    /// Update more than x days ago 7`. A criterion's connector joins it to the one before.
    var criteriaSummary: String {
        let all = criteria ?? []
        guard !all.isEmpty else { return Self.noCriteriaText }
        let ordered = all.allSatisfy({ $0.priority != nil })
            ? all.enumerated().sorted {
                ($0.element.priority ?? 0, $0.offset) < ($1.element.priority ?? 0, $1.offset)
            }.map(\.element)
            : all
        var text = ""
        for (index, criterion) in ordered.enumerated() {
            if index > 0 {
                let joiner = criterion.andOr?.trimmingCharacters(in: .whitespaces).uppercased()
                text += " \(joiner.flatMap { $0.isEmpty ? nil : $0 } ?? L("AND")) "
            }
            text += criterion.sentence
        }
        return text
    }
}

private extension AdvancedMobileSearchCriterion {
    var sentence: String {
        let parts = [name, searchType, value]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let body = parts.isEmpty ? L("Unnamed criterion") : parts.joined(separator: " ")
        return (openingParen == true ? "(" : "") + body + (closingParen == true ? ")" : "")
    }
}
