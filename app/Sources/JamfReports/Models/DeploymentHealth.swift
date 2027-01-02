import Foundation

/// The one judge of App Installers deployments and patch policies (wave C): every surface (the
/// Health Audit card, the workbook tab, the HTML report, the daily summary) reads it.
enum DeploymentHealth {

    enum Source: String, CaseIterable, Sendable {
        case appInstallers = "app-installers-deployments"
        case patchPolicy = "patch-policies"

        var kind: String { rawValue }

        /// The section name on every surface.
        var displayName: String {
            switch self {
            case .appInstallers: L("App Installers deployments")
            case .patchPolicy: L("Patch policies")
            }
        }
    }

    /// The organization's two levels, whole percentages (`thresholds.deployment_failure_*`).
    struct Levels: Equatable, Sendable {
        var warning: Int
        var critical: Int
        static let defaults = Levels(warning: 10, critical: 25)
    }

    /// A row needs this many Macs in scope to be judged, so 1 failed of 2 never reads critical.
    static let minimumInScope = 10

    struct Row: Equatable, Sendable {
        let source: Source
        let id: String
        let name: String?
        let enabled: Bool?
        let failed: Int?
        /// Macs the row itself serves; nil when a count it is built from is missing.
        let inScope: Int?
        // App Installers
        let assignedElsewhere: Int?
        let deployedVersion: String?
        let latestVersion: String?
        let updateBehavior: String?
        // Patch policies
        let completed: Int?
        let deferred: Int?
        let pending: Int?
        let targetVersion: String?
        let softwareTitle: String?
        /// The patch title configuration the policy belongs to (patch policies only).
        var titleConfigurationId: String? = nil
        /// Whether the target version has a package in its title; outside `judge`, so the
        /// levels and the Trends basis never move with it.
        var targetPackage: TargetPackageState = .notJudged(.notPatchPolicy)

        /// "(no name)" for a row with none, through `ConfigSchema.displayText` (peer data).
        var displayName: String {
            name.map(ConfigSchema.displayText).flatMap { $0.isEmpty ? nil : $0 }
                ?? L("(no name)")
        }
    }

    enum Judgement: Equatable, Sendable {
        case notJudged, unmeasured, nothingInScope, belowMinimumScope
        case belowLevels, warning, critical

        var isAtLevel: Bool { self == .warning || self == .critical }
    }

    enum VersionState: Equatable, Sendable { case same, pinned, lagging, unknown }

    /// Whether an enabled patch policy's target version has a package in its title.
    enum TargetPackageState: Equatable, Sendable {
        case hasPackage
        /// The policy can never install: Jamf Pro also refuses every edit to it.
        case noPackage
        case notJudged(NotJudgedReason)

        enum NotJudgedReason: Equatable, Sendable {
            case notPatchPolicy, enabledNotReported, disabled
            case titlesNotCollected, titlesCollectFailed, titlesNotRead, titlesNotSameDay
            case noTitleConfiguration, titleNotFound, ambiguousTitle, packagesNotReported
            case noTargetVersion, notAVersion
        }
    }

    /// Titles whose patch source is turned off, from a current snapshot; nil when there is
    /// none. Names pass `ConfigSchema.displayText` (peer data).
    struct PatchTitleFacts: Equatable, Sendable {
        let sourceOff: [String]
    }

    enum SourceState: Equatable, Sendable {
        case notCollected
        /// Exit 4 recorded and the kind never landed: not on this server.
        case notSetUp
        case unreadable
        /// The kind failed and has no snapshot: the cause's label (a missing privilege, a
        /// timeout), never "not collected yet".
        case failed(String)
        /// `asOf` is set only when the snapshot is no longer current (failed since, or older
        /// than `max_cache_age_hours`). `leftOut` counts rows with no id.
        case rows([Row], asOf: Date?, leftOut: Int)

        var rows: [Row] {
            if case .rows(let rows, _, _) = self { return rows }
            return []
        }
    }

    struct Figures: Equatable, Sendable {
        var judged = 0
        var atWarning = 0
        var atCritical = 0
    }

    // MARK: - Judging

    /// The ordered rules: the first that applies decides; shares compare in integers, so exactly
    /// a level is at that level.
    static func judge(_ row: Row, levels: Levels) -> Judgement {
        // An absent flag is not "off": only an explicit false is not enabled.
        guard let enabled = row.enabled else { return .unmeasured }
        guard enabled else { return .notJudged }
        guard let failed = row.failed, let inScope = row.inScope else { return .unmeasured }
        if inScope == 0 { return .nothingInScope }
        if inScope < minimumInScope { return .belowMinimumScope }
        if failed * 100 >= levels.critical * inScope { return .critical }
        if failed * 100 >= levels.warning * inScope { return .warning }
        return .belowLevels
    }

    /// Both counts, with at least one Mac in scope; nil otherwise.
    static func measured(_ row: Row) -> (failed: Int, inScope: Int)? {
        guard let failed = row.failed, let inScope = row.inScope, inScope > 0 else { return nil }
        return (failed, inScope)
    }

    /// The failed share as a fraction, for display only; nil with nothing in scope.
    static func share(_ row: Row) -> Double? {
        measured(row).map { Double($0.failed) / Double($0.inScope) }
    }

    /// The share as printed beside the level it is judged against, so rounding never puts it
    /// on the other side of that level ("24.6%", not "25%", at warning with critical 25).
    static func shareText(_ row: Row, levels: Levels, format: PercentFormat) -> String {
        guard let share = share(row) else { return "" }
        // A row at a level can only round up onto the next one (warning onto critical); a row
        // below the levels can only round up onto warning.
        let level = judge(row, levels: levels).isAtLevel ? levels.critical : levels.warning
        return format.text(share * 100, beside: Double(level))
    }

    /// The rows at a level, critical first, then by share descending (integer cross-multiplied),
    /// then name, then id: the one order every surface shows.
    static func atLevel(_ rows: [Row], levels: Levels)
        -> [(row: Row, judgement: Judgement, failed: Int, inScope: Int)] {
        rows.compactMap { row in
            let judgement = judge(row, levels: levels)
            // A row at a level always has both counts; `measured` carries them unwrapped.
            guard judgement.isAtLevel, let counts = measured(row) else { return nil }
            return (row, judgement, counts.failed, counts.inScope)
        }
        .sorted { lhs, rhs in
            if lhs.judgement != rhs.judgement { return lhs.judgement == .critical }
            return ordered(lhs.row, rhs.row)
        }
    }

    /// Every row in the tab's order: enabled rows by level then share, disabled ones last.
    static func tabOrder(_ rows: [Row], levels: Levels) -> [Row] {
        func rank(_ judgement: Judgement) -> Int {
            switch judgement {
            case .critical: 0
            case .warning: 1
            case .belowLevels: 2
            case .belowMinimumScope: 3
            case .nothingInScope: 4
            case .unmeasured: 5
            case .notJudged: 6
            }
        }
        return rows.sorted { lhs, rhs in
            let (l, r) = (rank(judge(lhs, levels: levels)), rank(judge(rhs, levels: levels)))
            return l != r ? l < r : ordered(lhs, rhs)
        }
    }

    /// Rows with a share first, by share descending (failed × other scope, no division), then
    /// rows without one; then the name as Jamf gives it, then id. A strict weak order, and
    /// locale-free, so the card matches the English workbook and HTML.
    private static func ordered(_ lhs: Row, _ rhs: Row) -> Bool {
        switch (measured(lhs), measured(rhs)) {
        case let (left?, right?):
            let (l, r) = (left.failed * right.inScope, right.failed * left.inScope)
            if l != r { return l > r }
        case (.some, nil): return true
        case (nil, .some): return false
        case (nil, nil): break
        }
        let names = (lhs.name ?? "").compare(rhs.name ?? "", options: [.caseInsensitive, .numeric])
        return names != .orderedSame ? names == .orderedAscending : lhs.id < rhs.id
    }

    static func figures(_ rows: [Row], levels: Levels) -> Figures {
        rows.reduce(into: Figures()) { figures, row in
            switch judge(row, levels: levels) {
            case .critical: figures.judged += 1; figures.atCritical += 1
            case .warning: figures.judged += 1; figures.atWarning += 1
            case .belowLevels: figures.judged += 1
            default: break
            }
        }
    }

    /// Counts of the rows not judged, by reason, for the card's "not judged" line.
    static func notJudgedCounts(_ rows: [Row], levels: Levels) -> [Judgement: Int] {
        rows.reduce(into: [:]) { counts, row in
            let judgement = judge(row, levels: levels)
            switch judgement {
            case .notJudged, .unmeasured, .nothingInScope, .belowMinimumScope:
                counts[judgement, default: 0] += 1
            default: break
            }
        }
    }

    /// App Installers only: pinned when the admin chose the version (`MANUAL`), else lagging.
    static func versionState(_ row: Row) -> VersionState {
        let deployed = row.deployedVersion?.trimmingCharacters(in: .whitespaces) ?? ""
        let latest = row.latestVersion?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !deployed.isEmpty, !latest.isEmpty else { return .unknown }
        if deployed == latest { return .same }
        return row.updateBehavior == "MANUAL" ? .pinned : .lagging
    }
}

extension DeploymentHealth.Judgement: Hashable {}

// MARK: - Loading

extension DeploymentHealth {

    /// Each source's state from its newest snapshot and its state files, read as wave A's
    /// `ServerHealth` reads its kinds: "not set up" wins over an older snapshot.
    static func load(
        dataDir: URL, now: Date = Date(), maxAgeHours: Int? = nil
    ) -> [Source: SourceState] {
        loadWithTitles(dataDir: dataDir, now: now, maxAgeHours: maxAgeHours).states
    }

    /// The sources and the patch-title facts from one read of the title snapshot. `files` has the
    /// file picked for each source: its date is the rows' own, where a second pick could name one
    /// another Mac has published since.
    static func loadWithTitles(
        dataDir: URL, now: Date = Date(), maxAgeHours: Int? = nil
    ) -> (states: [Source: SourceState], titles: PatchTitleFacts?, files: [Source: URL]) {
        let store = StateFileStore(directory: dataDir.appendingPathComponent("state"))
        let titles = patchTitles(dataDir: dataDir, store: store, now: now)
        var files: [Source: URL] = [:]
        let states = Dictionary(uniqueKeysWithValues: Source.allCases.map { source in
            (source, state(of: source, dataDir: dataDir, store: store, titles: titles, now: now,
                           maxAgeHours: maxAgeHours, picked: &files[source]))
        })
        return (states, patchTitleFacts(titles, now: now, maxAgeHours: maxAgeHours), files)
    }

    private static func state(
        of source: Source, dataDir: URL, store: StateFileStore, titles: PatchTitlesState,
        now: Date, maxAgeHours: Int?, picked: inout URL?
    ) -> SourceState {
        let failed = store.failures(report: source.kind) != nil
        let cause = failed ? store.cause(for: source.kind) : nil
        if cause?.kind == .notConfiguredOnServer, store.isAdvisory(kind: source.kind) {
            return .notSetUp
        }
        let kindDir = dataDir.appendingPathComponent(source.kind, isDirectory: true)
        if ServerHealth.newestIsPlanted(dataDir: dataDir, kind: source.kind) {
            return .unreadable
        }
        guard let url = FileManager.newestJSONFile(in: kindDir) else {
            AttentionLog.noteNone([source.kind], in: dataDir)
            return failed ? .failed(cause?.label ?? L("unknown cause")) : .notCollected
        }
        picked = url
        guard let data = BoundedFile.readNewestSnapshotLogged(
            url, kind: [source.kind], inside: dataDir)
        else { return .unreadable }
        func unread() -> SourceState {
            BoundedFile.noteOtherRefusal(
                kind: source.kind, reason: BoundedFile.unexpectedShapeReason)
            return .unreadable
        }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let list = object as? [Any] else { return unread() }
        var rows: [Row] = []
        var leftOut = 0
        for item in list {
            guard let dict = item as? [String: Any] else { return unread() }
            if let row = row(source, dict) { rows.append(row) } else { leftOut += 1 }
        }
        AttentionLog.noteReadable([source.kind])
        let stamp = FileManager.snapshotDate(of: url, now: now)
        if source == .patchPolicy {
            let lookup = titleLookup(titles, policiesStamp: stamp)
            rows = rows.map { row in
                var row = row
                row.targetPackage = targetPackage(row, titles: lookup)
                return row
            }
        }
        return .rows(rows, asOf: staleDate(failed: failed, stamp: stamp, now: now,
                                           maxAgeHours: maxAgeHours),
                     leftOut: leftOut)
    }

    /// The snapshot's date when it is no longer current: the kind failed since, or it is older
    /// than `max_cache_age_hours`, 0 or less meaning forever (`ServerHealth.staleDate`'s rule).
    private static func staleDate(failed: Bool, stamp: Date?, now: Date, maxAgeHours: Int?)
        -> Date? {
        guard let stamp else { return nil }
        if failed { return stamp }
        guard let hours = maxAgeHours else { return nil }
        return TrendStore.within(hours, from: stamp, to: now) ? nil : stamp
    }

    /// A reduced row, each field read on its own; nil for a row with no id.
    static func row(_ source: Source, _ dict: [String: Any]) -> Row? {
        func text(_ value: Any?) -> String? { value as? String }
        func count(_ value: Any?) -> Int? {
            // 0...`maxSummaryNumber`, the snapshot-count seam: in scope then stays under 4e9,
            // so `failed * 100` and the sort's cross-multiplication cannot overflow.
            let double = (value as? NSNumber).flatMap {
                CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.doubleValue
            }
            guard let double, double.isFinite, double == double.rounded(), double >= 0,
                  double <= Double(SummaryJSONParser.maxSummaryNumber) else { return nil }
            return Int(double)
        }
        func flag(_ value: Any?) -> Bool? {
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
            else { return nil }
            return number.boolValue
        }
        guard let id = text(dict["id"]), !id.isEmpty else { return nil }
        switch source {
        case .appInstallers:
            let statuses = dict["computerStatuses"] as? [String: Any] ?? [:]
            let app = dict["app"] as? [String: Any] ?? [:]
            let parts = ["installed", "available", "inProgress", "failed"].map {
                count(statuses[$0])
            }
            let inScope = parts.contains(where: { $0 == nil }) ? nil : parts.compactMap { $0 }
                .reduce(0, +)
            return Row(
                source: source, id: id, name: text(dict["name"]), enabled: flag(dict["enabled"]),
                failed: count(statuses["failed"]), inScope: inScope,
                assignedElsewhere: count(statuses["unqualified"]),
                deployedVersion: text(app["deployedVersion"]),
                latestVersion: text(app["latestVersion"]),
                updateBehavior: text(dict["updateBehavior"]),
                completed: nil, deferred: nil, pending: nil, targetVersion: nil,
                softwareTitle: nil)
        case .patchPolicy:
            let parts = ["completed", "deferred", "failed", "pending"].map { count(dict[$0]) }
            let inScope = parts.contains(where: { $0 == nil }) ? nil : parts.compactMap { $0 }
                .reduce(0, +)
            return Row(
                source: source, id: id, name: text(dict["policyName"]),
                enabled: flag(dict["policyEnabled"]), failed: count(dict["failed"]),
                inScope: inScope, assignedElsewhere: nil, deployedVersion: nil,
                latestVersion: nil, updateBehavior: nil,
                completed: count(dict["completed"]), deferred: count(dict["deferred"]),
                pending: count(dict["pending"]), targetVersion: text(dict["policyTargetVersion"]),
                softwareTitle: text(dict["softwareTitle"]),
                titleConfigurationId: text(dict["softwareTitleConfigurationId"]))
        }
    }
}

// MARK: - Target packages and patch titles

extension DeploymentHealth {

    /// One title configuration as the reduction saved it.
    struct PatchTitle: Equatable, Sendable {
        let name: String?
        let sourceEnabled: Bool?
        /// Package versions, trimmed; nil when the row carries no package list (not "none").
        let versions: Set<String>?
    }

    /// The newest title-configuration snapshot, read once per load.
    enum PatchTitlesState: Equatable, Sendable {
        case notCollected
        /// The kind failed with no snapshot (refused included).
        case collectFailed
        /// Planted, unreadable, or with no usable date.
        case unreadable
        /// `byId` maps an id that appears more than once to nil (ambiguous).
        case rows(byId: [String: PatchTitle?], all: [PatchTitle], stamp: Date, failed: Bool)
    }

    /// Either a title map from the patch policies' day, or why there is none.
    enum TitleLookup: Equatable, Sendable {
        case titles([String: PatchTitle?])
        case unavailable(TargetPackageState.NotJudgedReason)
    }

    static func patchTitles(dataDir: URL, store: StateFileStore, now: Date) -> PatchTitlesState {
        let kind = ReportEngine.patchTitleConfigurationsKind
        let failed = store.failures(report: kind) != nil
        let kindDir = dataDir.appendingPathComponent(kind, isDirectory: true)
        if ServerHealth.newestIsPlanted(dataDir: dataDir, kind: kind) {
            return .unreadable
        }
        guard let url = FileManager.newestJSONFile(in: kindDir) else {
            AttentionLog.noteNone([kind], in: dataDir)
            return failed ? .collectFailed : .notCollected
        }
        guard let stamp = FileManager.snapshotDate(of: url, now: now) else {
            BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.undatedReason)
            return .unreadable
        }
        guard let data = BoundedFile.readNewestSnapshotLogged(
                  url, kind: [kind], inside: dataDir)
        else { return .unreadable }
        let object = try? JSONSerialization.jsonObject(with: data)
        guard let list = object as? [[String: Any]] else {
            BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.unexpectedShapeReason)
            return .unreadable
        }
        AttentionLog.noteReadable([kind])
        var byId: [String: PatchTitle?] = [:]
        var all: [PatchTitle] = []
        for row in list {
            let title = PatchTitle(
                name: row["softwareTitleName"] as? String,
                sourceEnabled: flag(row["patchSourceEnabled"]),
                versions: packageVersions(row["packages"]))
            all.append(title)
            guard let id = row["id"] as? String else { continue }
            byId[id] = byId.keys.contains(id) ? .some(nil) : .some(title)
        }
        return .rows(byId: byId, all: all, stamp: stamp, failed: failed)
    }

    /// The trimmed versions; nil when there is no list or any entry has no string version, so
    /// a package the reduction could not read never reads as "no package".
    private static func packageVersions(_ value: Any?) -> Set<String>? {
        guard let packages = value as? [Any] else { return nil }
        var versions: Set<String> = []
        for package in packages {
            guard let version = (package as? [String: Any])?["version"] as? String else {
                return nil
            }
            versions.insert(version.trimmingCharacters(in: .whitespaces))
        }
        return versions
    }

    private static func flag(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    static func titleLookup(_ titles: PatchTitlesState, policiesStamp: Date?) -> TitleLookup {
        switch titles {
        case .notCollected: return .unavailable(.titlesNotCollected)
        case .unreadable: return .unavailable(.titlesNotRead)
        // Older titles could call a policy broken that an admin has since repaired.
        case .collectFailed, .rows(_, _, _, failed: true):
            return .unavailable(.titlesCollectFailed)
        case .rows(let byId, _, let stamp, _):
            guard let policiesStamp, Calendar.current.isDate(policiesStamp, inSameDayAs: stamp)
            else { return .unavailable(.titlesNotSameDay) }
            return .titles(byId)
        }
    }

    static func targetPackage(_ row: Row, titles: TitleLookup) -> TargetPackageState {
        guard row.source == .patchPolicy else { return .notJudged(.notPatchPolicy) }
        guard let enabled = row.enabled else { return .notJudged(.enabledNotReported) }
        guard enabled else { return .notJudged(.disabled) }
        let map: [String: PatchTitle?]
        switch titles {
        case .unavailable(let reason): return .notJudged(reason)
        case .titles(let byId): map = byId
        }
        guard let id = row.titleConfigurationId, !id.isEmpty else {
            return .notJudged(.noTitleConfiguration)
        }
        guard let entry = map[id] else { return .notJudged(.titleNotFound) }
        guard let title = entry else { return .notJudged(.ambiguousTitle) }
        guard let versions = title.versions else { return .notJudged(.packagesNotReported) }
        let target = row.targetVersion?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !target.isEmpty else { return .notJudged(.noTargetVersion) }
        // "Latest" and other words are no version to look for.
        guard target.first?.isNumber == true else { return .notJudged(.notAVersion) }
        return versions.contains(target) ? .hasPackage : .noPackage
    }

    /// The titles with their patch source off (an absent key is not off), only from a current
    /// snapshot: one that failed since or is past `max_cache_age_hours` is left out.
    static func patchTitleFacts(
        _ titles: PatchTitlesState, now: Date, maxAgeHours: Int?
    ) -> PatchTitleFacts? {
        guard case .rows(_, let all, let stamp, let failed) = titles,
              staleDate(failed: failed, stamp: stamp, now: now, maxAgeHours: maxAgeHours) == nil
        else { return nil }
        return PatchTitleFacts(sourceOff: all.filter { $0.sourceEnabled == false }
            .map { $0.name.map(ConfigSchema.displayText) ?? "(no name)" }
            .sorted())
    }

    /// The enabled policies whose target has no package, in the card's order.
    static func cannotPatch(_ rows: [Row]) -> [Row] {
        rows.filter { $0.targetPackage == .noPackage }
            .sorted { lhs, rhs in
                let names = (lhs.name ?? "").localizedStandardCompare(rhs.name ?? "")
                return names != .orderedSame ? names == .orderedAscending : lhs.id < rhs.id
            }
    }

    /// The tab's "Target package" cell: English, as the workbook is.
    static func targetPackageText(_ state: TargetPackageState) -> String {
        switch state {
        case .hasPackage: return "Has package"
        case .noPackage: return "No package"
        case .notJudged(let reason):
            let why: String
            switch reason {
            case .notPatchPolicy: why = "not a patch policy"
            case .enabledNotReported: why = "enabled not reported"
            case .disabled: why = "policy not enabled"
            case .titlesNotCollected: why = "title configurations not collected"
            case .titlesCollectFailed: why = "title configurations could not be collected"
            case .titlesNotRead: why = "title configurations could not be read"
            case .titlesNotSameDay: why = "title configurations not from the same day"
            case .noTitleConfiguration: why = "no title configuration"
            case .titleNotFound: why = "title not found"
            case .ambiguousTitle: why = "title ID listed more than once"
            case .packagesNotReported: why = "packages not reported"
            case .noTargetVersion: why = "no target version"
            case .notAVersion: why = "target is not a version"
            }
            return "Not judged: \(why)"
        }
    }
}

// MARK: - Words shared by the card, the tab and the HTML report

extension DeploymentHealth {

    /// The line for a source with no rows to list; nil for `rows`.
    static func stateText(_ state: SourceState) -> String? {
        switch state {
        case .notCollected: L("Not collected yet")
        case .notSetUp: L("Not set up on this Jamf Pro server")
        case .unreadable: L("Could not be read")
        case .failed(let cause): L("Could not be collected: \(cause)")
        // Rows left out for having no ID are not "none": the left-out note says so instead.
        case .rows(let rows, _, let leftOut):
            rows.isEmpty && leftOut == 0 ? L("None on this server") : nil
        }
    }

    /// "N rows with no ID left out", English for the workbook and HTML report.
    static func leftOutText(_ count: Int) -> String {
        count == 1 ? "1 row with no ID left out" : "\(count) rows with no ID left out"
    }

    /// How many patch policies had no target package check, whatever the reason; nil when none.
    /// One that is not enabled is left out: it is not expected to install anything. With titles
    /// never collected, that reason is given in place of the count.
    static func targetNotCheckedText(_ rows: [Row]) -> String? {
        let reasons = rows.compactMap { row -> TargetPackageState.NotJudgedReason? in
            guard case .notJudged(let reason) = row.targetPackage,
                  reason != .disabled, reason != .notPatchPolicy else { return nil }
            return reason
        }
        guard !reasons.isEmpty else { return nil }
        if reasons.contains(.titlesNotCollected) {
            return L("Target package not checked: patch titles are not collected")
        }
        return reasons.count == 1 ? L("Target package not checked: 1 policy")
            : L("Target package not checked: \(reasons.count) policies")
    }

    static func judgementText(_ judgement: Judgement) -> String {
        switch judgement {
        case .critical: L("At critical")
        case .warning: L("At warning")
        case .belowLevels: L("Below the levels")
        case .belowMinimumScope: L("Under \(minimumInScope) Macs")
        case .nothingInScope: L("Nothing in scope")
        case .unmeasured: L("Unmeasured")
        case .notJudged: L("Not enabled")
        }
    }

    static func versionText(_ state: VersionState) -> String {
        switch state {
        case .same: L("Latest")
        case .pinned: L("Pinned")
        case .lagging: L("Lagging")
        case .unknown: ""
        }
    }
}

/// One source's figures in a daily summary, with the levels and floor they were judged at, so a
/// later change of either never rewrites the day (`TrendStore.comparablePoints`).
struct DeploymentSummaryGroup: Codable, Equatable, Sendable {
    var judged: Int
    var atWarning: Int
    var atCritical: Int
    var warningPercent: Int
    var criticalPercent: Int
    var minimumInScope: Int

    /// Rows at warning or critical: the Trends point.
    var atLevel: Int { atWarning + atCritical }

    /// The basis `TrendStore` compares days on.
    var basis: String { "\(warningPercent)/\(criticalPercent)/\(minimumInScope)" }

    /// The range rules the reader enforces (counts are checked non-negative and bounded with
    /// the summary's other counts); the writer never produces a group that fails them.
    var isConsistent: Bool {
        atWarning + atCritical <= judged
            && (1...100).contains(warningPercent) && (1...100).contains(criticalPercent)
            && warningPercent <= criticalPercent && minimumInScope >= 1
    }

    init(figures: DeploymentHealth.Figures, levels: DeploymentHealth.Levels) {
        judged = figures.judged
        atWarning = figures.atWarning
        atCritical = figures.atCritical
        warningPercent = levels.warning
        criticalPercent = levels.critical
        minimumInScope = DeploymentHealth.minimumInScope
    }
}
