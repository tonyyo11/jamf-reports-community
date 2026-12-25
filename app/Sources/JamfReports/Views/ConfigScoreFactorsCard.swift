import SwiftUI

/// What the Scoring tab shows beside each factor: the agents and baselines the workspace
/// configures, and what every factor the tab can list measured in the newest snapshots, so a
/// factor shows its share as soon as it is added.
struct ScoreFactorsSnapshot: Sendable, Equatable {
    var agents: [String] = []
    var baselines: [String] = []
    var staleDays = 30
    var staleBasis: [StaleBasis] = StaleBasis.default
    var measures: [String: SecurityScoreMeasure] = [:]
    /// What the saved fleet scope left out of the shares, or that config.yaml could not be read
    /// for it; nil with the switch off.
    var scopeNote: FleetScopeNote?
    /// Why there is no share to show, when a file was there and could not be read; nil when
    /// nothing failed (a workspace with no config.yaml yet is not a failure).
    var unread: Unread?

    enum Unread: Sendable, Equatable {
        /// config.yaml: the agents, baselines and saved setting are unknown, so a first edit
        /// would write a list built without them.
        case config
        /// The collected data: the file reads, so the list is right and only the shares are not.
        case data
        /// The `security` snapshot alone: the shares that need it (`readsSecuritySnapshot`) are
        /// unknown, and every factor read from another snapshot keeps its share.
        case security
    }

    /// Whether the row for `factor` takes its share from the source `unread` names.
    func isUnread(_ factor: SecurityScoreFactor) -> Bool {
        switch unread {
        case nil: false
        case .config?, .data?: true
        case .security?: factor.kind.readsSecuritySnapshot
        }
    }

    /// Whether a stale rule was applied to the shares: only an unread config.yaml or data
    /// folder leaves none.
    var staleRuleApplied: Bool { unread == nil || unread == .security }

    /// Off the main actor: it reads config.yaml and the snapshots.
    static func load(profile: String) -> ScoreFactorsSnapshot {
        // One read and one decode: the fleet scope and the rows come from the same bytes, so a
        // config.yaml swapped between two reads cannot give the card a scope from one file and
        // agents from another. A file that is there and does not load (a link included) says so
        // on the card and decodes nothing; one that reads but whose shares cannot (a refused
        // data folder) leaves no share to show, and says that instead.
        guard let workspace = ProfileService.workspaceURL(for: profile) else {
            return ScoreFactorsSnapshot()
        }
        let config: ReportConfig?
        do {
            config = try ConfigLoader.loadIfPresent(
                from: workspace.appendingPathComponent("config.yaml"))
        } catch {
            // The detail names the key or the link, never the path.
            AppLogger.event(
                .platform, .error,
                "devices.exclude_unmanaged: config.yaml could not be read, so the fleet scope is "
                    + "unknown: \(ConfigLoader.displayDetail(of: error) ?? "the file may be corrupt")")
            return ScoreFactorsSnapshot(scopeNote: FleetScopeNote(macsLeftOut: nil), unread: .config)
        }
        let scope = FleetScope(config: config)
        let unreadScope = scope.excludesUnmanaged ? FleetScopeNote(macsLeftOut: nil) : nil
        guard let config else {
            return ScoreFactorsSnapshot(scopeNote: unreadScope)
        }
        var snapshot = ScoreFactorsSnapshot()
        snapshot.agents = SecurityScoreInputs.namedAgents(in: config).map(\.name)
        snapshot.baselines = (config.compliance?.resolvedBaselines ?? []).map(\.name)
        snapshot.staleDays = config.thresholds?.resolvedStaleDays ?? 30
        // No data folder, no applied rule: `staleBasis` stays the default and `label` names none.
        guard let dataDir = try? WorkspacePaths.dataDir(for: profile) else {
            snapshot.scopeNote = unreadScope
            snapshot.unread = .data
            return snapshot
        }
        // A row beside its measured share names the dates that share counted (`applied`), not
        // the saved setting, which a missing `computers` snapshot cannot honour; both read the
        // one `computers` read.
        let dates = SecurityScoreInputs.computerDates(for: config.staleRule, dataDir: dataDir)
        snapshot.staleBasis = config.staleRule.applied(computers: dates).basis
        var candidates: [SecurityScoreFactor] = config.resolvedSecurityPolicy.scoreFactors ?? []
        candidates += SecurityScoreFactor.nativeDefaults
        candidates += snapshot.agents.map { SecurityScoreFactor(.agent, weight: 1, target: $0) }
        candidates.append(SecurityScoreFactor(.mscp, weight: 1))
        candidates += snapshot.baselines.map {
            SecurityScoreFactor(.mscp, weight: 1, target: $0)
        }
        // The Security Posture screen's own read, over the candidates, so a factor shows the
        // share the score will count under the saved fleet scope.
        let posture = SecurityPostureService.load(profile: profile, scope: scope)
        snapshot.measures = SecurityPostureService.measures(
            for: candidates, snapshot: posture, scope: scope, dataDir: dataDir, config: config,
            computerDates: dates)
        // A failed security read leaves the other sources' shares counted over every Mac (the
        // recount needs the security rows); the card says so when the scope is on.
        snapshot.scopeNote = posture.loadError == nil ? posture.scopeNote : unreadScope
        // A file that was there and did not read leaves no share to show for the factors that
        // need it; "No data yet" is for a folder with nothing in it. The data folder itself
        // read (the guard above), so only the security snapshot is unread. The agent share is
        // dropped: without the snapshot's Mac count it would divide by the Macs that report.
        if posture.loadError != nil {
            snapshot.unread = .security
            let needsSecurity = Set(
                candidates.filter { $0.kind.readsSecuritySnapshot }.map(\.key))
            snapshot.measures = snapshot.measures.filter { !needsSecurity.contains($0.key) }
        } else if posture.wholeFleetMacs == nil, posture.fleetCounts.totalDevices == 0 {
            // No security snapshot collected: the agent share would divide by the Macs that
            // report it, so the row says "No data yet" like the controls beside it.
            let agents = Set(candidates.filter { $0.kind == .agent }.map(\.key))
            snapshot.measures = snapshot.measures.filter { !agents.contains($0.key) }
        }
        return snapshot
    }
}

/// Config › Scoring: the factors the Security Score counts, each with its weight, today's share
/// and its part of the score, saved to `security_policy.score_factors` through
/// `WorkspaceStore.saveScoreFactors`, so the summary, the workbook and the Security Posture
/// screen score the same list. A workspace with no list shows the defaults; the first edit
/// writes the whole list.
struct ScoreFactorsCard: View {
    @Environment(\.percentFormat) private var percentFormat
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    /// A snapshot drawn in place of the one read from disk, so a preview can reach the states a
    /// failed read leaves (`SecurityPostureView(pinned:)` does the same).
    private let pinned: ScoreFactorsSnapshot?
    @State private var read = ScoreFactorsSnapshot()
    /// The profile `read` was read for.
    @State private var loadedProfile: String?
    /// A failed save, shown while the profile it was made for is live.
    @State private var saveFailure: ProfileSaveNote?
    /// What a save did not keep (a backup was made), shown while its profile is live.
    @State private var saveNote: ProfileSaveNote?

    /// What was read, only while it is this profile's: the default list below is built from
    /// it, and an edit writes that whole list.
    private var snapshot: ScoreFactorsSnapshot {
        pinned ?? Self.visible(read, loadedProfile: loadedProfile, for: workspace.profile)
    }

    init(pinned: ScoreFactorsSnapshot? = nil) { self.pinned = pinned }

    static func visible(
        _ read: ScoreFactorsSnapshot, loadedProfile: String?, for profile: String
    ) -> ScoreFactorsSnapshot {
        loadedProfile == profile ? read : ScoreFactorsSnapshot()
    }

    private var agentNames: [String] {
        workspace.configState.securityAgents.map(\.name)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private var listed: [SecurityScoreFactor] {
        workspace.securityPolicy.scoreFactors ?? SecurityScoreFactor.defaults(
            agents: agentNames, hasBaseline: !snapshot.baselines.isEmpty)
    }

    var body: some View {
        let factors = listed
        let options = addOptions(factors)
        // One numbering for the rows, the menu and the picker below: from the configured lists, so
        // an agent is not "X" in one and "X (2)" in another.
        let targets = SecurityScoreFactor.targetLabels(
            factors + options,
            configured: ConfiguredNames(agents: agentNames, baselines: snapshot.baselines))
        return Card(padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                ScoreFactorsHeader(
                    count: factors.count, isDefault: workspace.securityPolicy.scoreFactors == nil,
                    listKnown: Self.listIsKnown(snapshot),
                    demo: workspace.demoMode, onDefaults: { save(nil) })
                Text(Self.intro)
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                statusLines
                rows(factors, targets: targets)
                ScoreFactorAddMenu(
                    options: options, targets: targets, onAdd: { save(factors + [$0]) })
                EDRAgentPickerRow(
                    names: agentNames,
                    onFailure: { Self.failed($0, in: workspace, failure: $saveFailure) },
                    onSaved: {
                        Self.saved($0, in: workspace, failure: $saveFailure, note: $saveNote)
                    })
            }
            .disabled(!Self.editsEnabled(
                snapshot: snapshot, demo: workspace.demoMode,
                loaded: pinned != nil || loadedProfile == workspace.profile))
            .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Security score factors")
        .task(id: reloadKey(factors)) { await reload() }
    }

    private func rows(
        _ factors: [SecurityScoreFactor], targets: [String: String]
    ) -> some View {
        let scoring = Self.scoringWeight(
            factors, snapshot: snapshot, policy: workspace.securityPolicy)
        return VStack(spacing: 6) {
            ForEach(factors, id: \.key) { factor in
                ScoreFactorRow(
                    label: Self.label(of: factor, snapshot: snapshot, targetLabels: targets),
                    status: Self.status(of: factor, snapshot: snapshot,
                                        policy: workspace.securityPolicy,
                                        format: percentFormat),
                    part: Self.part(factor, of: scoring),
                    weight: Binding(
                        get: { Int(factor.weight) },
                        set: { save(Self.replacing(factor, weight: $0, in: factors)) }),
                    onRemove: { save(factors.filter { $0.key != factor.key }) })
            }
        }
    }

    @ViewBuilder
    private var statusLines: some View {
        if let unread = snapshot.unread {
            caption(Self.unreadSentence(unread))
        }
        // The note's "this run" wording is for a page of a run; this card has none, so with the
        // security snapshot unread it says what the shares count in its own words.
        if let line = Self.wholeFleetSharesSentence(snapshot) {
            caption(line)
        } else if snapshot.unread == nil {
            ScopeFootnote(note: snapshot.scopeNote)
        }
        if let line = saveFailure?.line(for: workspace.profile) {
            Text(line)
                .font(.caption)
                .foregroundStyle(Theme.Colors.danger)
                .announces(line, event: saveFailure?.id)
        }
        if let line = saveNote?.line(for: workspace.profile) {
            Text(line)
                .font(.caption)
                .foregroundStyle(Theme.Colors.warn)
                .fixedSize(horizontal: false, vertical: true)
                .announces(line, event: saveNote?.id)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Actions

    /// Nil removes the list, so the workspace scores the defaults again.
    private func save(_ factors: [SecurityScoreFactor]?) {
        Self.save(factors, in: workspace, failure: $saveFailure, note: $saveNote)
    }

    static func save(
        _ factors: [SecurityScoreFactor]?, in workspace: WorkspaceStore,
        failure: Binding<ProfileSaveNote?>, note: Binding<ProfileSaveNote?>
    ) {
        guard !workspace.demoMode else { return }
        do {
            let report = try workspace.saveScoreFactors(factors)
            saved(report, in: workspace, failure: failure, note: note)
        } catch {
            failed(
                L("Couldn't save the score factors: \(error.localizedDescription)"),
                in: workspace, failure: failure)
        }
    }

    /// A save that landed clears the failure and keeps what it did not keep as the note. The
    /// list's save and the EDR picker's save both end here.
    static func saved(
        _ report: ConfigSaveReport, in workspace: WorkspaceStore,
        failure: Binding<ProfileSaveNote?>, note: Binding<ProfileSaveNote?>
    ) {
        failure.wrappedValue = nil
        if let line = report.note(for: workspace.profile) { note.wrappedValue = line }
    }

    /// A failure belongs to the workspace it was made for.
    static func failed(
        _ line: String, in workspace: WorkspaceStore, failure: Binding<ProfileSaveNote?>
    ) {
        failure.wrappedValue = ProfileSaveNote(profile: workspace.profile, line: line)
    }

    private func reload() async {
        guard !workspace.demoMode, pinned == nil else { return }
        let profile = workspace.profile
        if loadedProfile != profile { loadedProfile = nil; read = ScoreFactorsSnapshot() }
        guard let loaded = await ScreenLoad.paint(
            stillCurrent: { profile == workspace.profile && !workspace.demoMode },
            read: { ScoreFactorsSnapshot.load(profile: profile) }
        ) else { return }
        read = loaded
        loadedProfile = profile
    }

    /// Shares do not depend on weights, so only a changed list or profile reloads them, or a save
    /// or collect that may have moved the saved scope (`savedScopeLoadKey`).
    private func reloadKey(_ factors: [SecurityScoreFactor]) -> String {
        ([workspace.savedScopeLoadKey()] + factors.map(\.key)).joined(separator: "\u{1F}")
    }

    // MARK: Pure helpers

    /// With config.yaml unread the list the workspace saved is not known, so the header does not
    /// say it is the defaults or how many factors it holds.
    static func listIsKnown(_ snapshot: ScoreFactorsSnapshot) -> Bool {
        snapshot.unread != .config
    }

    /// Whether the factor list and the EDR picker take edits. An edit writes the whole list,
    /// built from what the card read: before this profile's read lands, or when config.yaml
    /// could not be read (the agents, baselines and saved list are unknown), it would be built
    /// without them. `WorkspaceStore.saveScoreFactors` refuses the second case too, for a file
    /// that stopped loading after this read.
    static func editsEnabled(snapshot: ScoreFactorsSnapshot, demo: Bool, loaded: Bool) -> Bool {
        !demo && loaded && snapshot.unread != .config
    }

    static func unreadSentence(_ unread: ScoreFactorsSnapshot.Unread) -> String {
        switch unread {
        case .config:
            L("config.yaml could not be read, so the shares and the Unmanaged devices setting are not shown and the factors cannot be edited until it can.")
        case .data:
            L("The collected data could not be read, so the shares are not shown.")
        case .security:
            L("The security snapshot could not be read, so the shares that need it (FileVault, SIP, Firewall, Gatekeeper and each security agent) are not shown.")
        }
    }

    /// With Leave unmanaged devices out on and the security snapshot unread, the other shares
    /// were counted over every Mac (the recount needs the security rows); nil otherwise.
    static func wholeFleetSharesSentence(_ snapshot: ScoreFactorsSnapshot) -> String? {
        guard snapshot.unread == .security, snapshot.scopeNote != nil else { return nil }
        return L("Leave unmanaged devices out is on, but the other shares count every Mac, unmanaged ones included, because the security snapshot that applies it could not be read.")
    }

    static var intro: String {
        L("The Security Score is the weighted share of Macs that pass each factor, on Security Posture, the Overview, Trends, alerts and reports. Weights need not add up to 100: a factor with no data drops out and the rest are rescaled. The list is saved to this workspace's config.yaml (security_policy.score_factors).")
    }

    /// The factors that score today: counted, with data and a weight above 0.
    static func scoringWeight(
        _ factors: [SecurityScoreFactor], snapshot: ScoreFactorsSnapshot,
        policy: SecurityControlPolicy
    ) -> [String: Double] {
        let counted = Set(policy.resolvedScoreFactors(
            agents: snapshot.agents, baselines: snapshot.baselines).map(\.key))
        let weighted = factors.filter { counted.contains($0.key) && $0.weight > 0 }
        // A factor that would score but did not read leaves the others' parts as shares of a
        // smaller whole than the score's, so no row shows one.
        guard !weighted.contains(where: snapshot.isUnread) else { return [:] }
        var weights: [String: Double] = [:]
        for factor in weighted where snapshot.measures[factor.key]?.share != nil {
            weights[factor.key] = factor.weight
        }
        return weights
    }

    /// The factor's part of the score in percent; nil when it does not score today.
    static func part(_ factor: SecurityScoreFactor, of scoring: [String: Double]) -> Double? {
        let total = scoring.values.reduce(0, +)
        guard total > 0, let weight = scoring[factor.key] else { return nil }
        return weight / total * 100
    }

    /// The factor's name. With config.yaml or the data folder unread no stale rule was applied,
    /// so the checked-in row names none ("Checked in recently") rather than the default's. An
    /// unread `security` snapshot leaves the rule applied: the check-in share does not read it.
    static func label(
        of factor: SecurityScoreFactor, snapshot: ScoreFactorsSnapshot,
        targetLabels: [String: String] = [:]
    ) -> String {
        factor.label(
            staleDays: snapshot.staleRuleApplied ? snapshot.staleDays : nil,
            staleBasis: snapshot.staleBasis, targetLabels: targetLabels)
    }

    /// Today's share, or why the factor does not score.
    static func status(
        of factor: SecurityScoreFactor, snapshot: ScoreFactorsSnapshot,
        policy: SecurityControlPolicy, format: PercentFormat
    ) -> String {
        if let control = factor.kind.control, policy.level(for: control) == .ignore {
            return L("Not counted: \(control.displayName) is set to Ignore above")
        }
        // The agent and baseline names live in config.yaml: unread, they are unknown, not absent.
        if snapshot.unread == .config {
            switch factor.kind {
            case .agent, .mscp: return L("Could not be read")
            default: break
            }
        }
        switch factor.kind {
        case .agent where SecurityControlPolicy.configuredName(
            factor.target, in: snapshot.agents) == nil:
            return L("Not counted: no security agent has this name")
        case .mscp where snapshot.baselines.isEmpty:
            return L("Not counted: no mSCP baseline is configured")
        case .mscp where factor.target != nil && SecurityControlPolicy.configuredName(
            factor.target, in: snapshot.baselines) == nil:
            return L("Not counted: no mSCP baseline has this name")
        default:
            break
        }
        // Data that is there and could not be read is not "no data yet", but only for the
        // factors that read it: a Secure Boot row beside an unread security snapshot has none.
        guard let measure = snapshot.measures[factor.key], let share = measure.share else {
            return snapshot.isUnread(factor) ? L("Could not be read") : L("No data yet")
        }
        // Over half the Macs left out: the share is of the few that reported, and a row that
        // said "100% of Macs pass" over a fleet that mostly said nothing would read as a pass.
        if measure.mostlyUnreported {
            let (shown, left, macs) = (format.text(share), measure.notReported, measure.macs)
            if factor.kind.judgesEachMac {
                return L("\(shown) of judged Macs pass; \(left) of \(macs) Macs could not be judged")
            }
            return L("\(shown) of reporting Macs pass; \(left) of \(macs) Macs did not report")
        }
        return L("\(format.text(share)) of Macs pass")
    }

    static func replacing(
        _ factor: SecurityScoreFactor, weight: Int, in factors: [SecurityScoreFactor]
    ) -> [SecurityScoreFactor] {
        factors.map { listed in
            guard listed.key == factor.key else { return listed }
            var changed = listed
            changed.weight = Double(min(max(weight, 0), 100))
            return changed
        }
    }

    /// Factors the list does not hold yet, in the tab's order: the native ones, the first
    /// baseline (when one is configured and no mSCP factor is listed), each named baseline and
    /// each agent.
    func addOptions(_ factors: [SecurityScoreFactor]) -> [SecurityScoreFactor] {
        Self.addOptions(factors, agents: agentNames, baselines: snapshot.baselines)
    }

    static func addOptions(
        _ factors: [SecurityScoreFactor], agents: [String], baselines: [String]
    ) -> [SecurityScoreFactor] {
        let listed = Set(factors.map(\.key))
        var options = SecurityScoreFactor.nativeDefaults.filter { !listed.contains($0.key) }
        let anyMSCP = factors.contains { $0.kind == .mscp }
        if !baselines.isEmpty, !anyMSCP {
            options.append(.init(.mscp, weight: SecurityScoreFactor.defaultMSCPWeight))
        }
        if baselines.count > 1 {
            let weight = SecurityScoreFactor.defaultMSCPWeight
            options += baselines.map { SecurityScoreFactor(.mscp, weight: weight, target: $0) }
                .filter { !listed.contains($0.key) }
        }
        options += agents.map {
            SecurityScoreFactor(.agent, weight: SecurityScoreFactor.defaultAgentWeight, target: $0)
        }.filter { $0.target != nil && !listed.contains($0.key) }
        return options
    }
}

private struct ScoreFactorsHeader: View {
    let count: Int
    let isDefault: Bool
    let listKnown: Bool
    let demo: Bool
    let onDefaults: () -> Void

    var body: some View {
        HStack {
            SectionHeader(title: L("Security Score Factors"))
            Spacer()
            if listKnown {
                Pill(text: isDefault ? L("Defaults")
                        : count == 1 ? L("\(count) factor") : L("\(count) factors"), tone: .teal,
                     icon: isDefault ? "checkmark" : "slider.horizontal.3")
            }
            PNPButton(title: L("Use defaults"), size: .sm, action: onDefaults)
                .disabled(demo || isDefault)
                .help(demo ? DemoData.liveOnlyHelp
                      : L("Remove the list from config.yaml and score the default factors."))
        }
    }
}

private struct ScoreFactorRow: View {
    let label: String
    let status: String
    let part: Double?
    @Binding var weight: Int
    let onRemove: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
            Spacer(minLength: 8)
            Text(part.map { L("\(PercentFormat.whole.text($0)) of score") } ?? "—")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.Text.secondary)
                .frame(minWidth: 84, alignment: .trailing)
            EditableNumberStepper(value: $weight, range: 0...100, suffix: "pts")
                .accessibilityLabel("\(label) weight")
            Button(action: onRemove) {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Remove \(label) from the score")
            .accessibilityLabel("Remove \(label)")
        }
    }
}

private struct ScoreFactorAddMenu: View {
    let options: [SecurityScoreFactor]
    let targets: [String: String]
    let onAdd: (SecurityScoreFactor) -> Void

    var body: some View {
        Menu {
            ForEach(options, id: \.key) { option in
                Button(option.label(targetLabels: targets)) { onAdd(option) }
            }
        } label: {
            Label("Add factor", systemImage: "plus.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(options.isEmpty)
        .help(options.isEmpty ? L("Every factor is already listed.") : L("Add a factor to the score."))
    }
}

/// Which `security_agents` entry the Overview's EDR card, its trend and `crowdstrikePct`
/// describe. Offered with two or more agents; the score counts agents through the factors.
private struct EDRAgentPickerRow: View {
    let names: [String]
    let onFailure: (String) -> Void
    let onSaved: (ConfigSaveReport) -> Void

    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    /// Each agent once, as the Overview and Trends count them: an entry that is another spelling
    /// of an agent listed before it (a space around it, another case) is not a second agent.
    private var agents: [String] { MetricLabelInputs.distinctAgents(names) }

    var body: some View {
        if agents.count > 1 {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Agent the EDR card shows")
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.fg)
                    Text("The Overview's EDR card and trend. The score counts agents above.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                Spacer()
                let labels = MetricLabelInputs.agentLabels(agentNames: names)
                Picker("Agent the EDR card shows", selection: binding) {
                    ForEach(agents, id: \.self) {
                        Text(labels[$0] ?? ConfigSchema.displayText($0)).tag(Optional($0))
                    }
                }
                .labelsHidden()
                .frame(width: 260)
            }
            .padding(.top, 6)
        }
    }

    /// The picker shows the agent the card follows, so the default reads as the first agent's
    /// name and choosing it writes that name.
    private var binding: Binding<String?> {
        Binding(
            get: { workspace.edrAgentName },
            set: { name in
                do {
                    onSaved(try workspace.saveEDRAgent(name))
                } catch {
                    onFailure(L("Couldn't save the EDR agent: \(error.localizedDescription)"))
                }
            })
    }
}

#if DEBUG
@MainActor
private func unwritableStore(
    factors: [SecurityScoreFactor]? = nil
) -> WorkspaceStore {
    let store = WorkspaceStore(demoMode: false)
    store.profile = ""
    store.securityPolicy.scoreFactors = factors
    return store
}

/// The card with a snapshot a failed read leaves, dark, at the minimum page width.
@MainActor
func scoreFactorsPreview(
    _ pin: ScoreFactorsSnapshot, factors: [SecurityScoreFactor]? = nil
) -> some View {
    // A pinned card is editable unless the state turns it off, and a canvas click must not write
    // a real file: an empty profile name is one the writers refuse (a demo store would dim the
    // card and hide the state under review).
    ScoreFactorsCard(pinned: pin)
        .environment(unwritableStore(factors: factors))
        .padding(20)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Scoring: config.yaml unread") {
    scoreFactorsPreview(ScoreFactorsSnapshot(unread: .config))
}
/// The list names an agent and an mSCP factor, whose names live in the file that was not read.
#Preview("Scoring: config.yaml unread, agent and baseline factors") {
    scoreFactorsPreview(
        ScoreFactorsSnapshot(unread: .config),
        factors: [
            SecurityScoreFactor(.fileVault, weight: 15),
            SecurityScoreFactor(.agent, weight: 10, target: "Falcon"),
            SecurityScoreFactor(.mscp, weight: 10),
        ])
}
/// SIP read on 1 of 101 Macs, FileVault on 98: the first row says its share is of the few that
/// reported, the second reads as it always did.
#Preview("Scoring: most Macs did not report one control") {
    scoreFactorsPreview(
        ScoreFactorsSnapshot(measures: [
            "sip": SecurityScoreMeasure(passing: 1, evaluated: 1, notReported: 100, macs: 101),
            "filevault": SecurityScoreMeasure(
                passing: 95, evaluated: 98, notReported: 3, macs: 101),
        ]),
        factors: [
            SecurityScoreFactor(.sip, weight: 10),
            SecurityScoreFactor(.fileVault, weight: 15),
        ])
}
/// macOS current read on 20 of 101 Macs, the other 81 could not be judged: the row says "of
/// judged Macs pass; 81 of 101 Macs could not be judged" instead of blaming the Macs.
#Preview("Scoring: most Macs could not be judged for one control") {
    let osCurrent = SecurityScoreFactor(.osCurrent, weight: 10)
    return scoreFactorsPreview(
        ScoreFactorsSnapshot(measures: [
            osCurrent.key: SecurityScoreMeasure(
                passing: 18, evaluated: 20, notReported: 81, macs: 101),
        ]),
        factors: [osCurrent, SecurityScoreFactor(.fileVault, weight: 15)])
}
/// The security snapshot is damaged: the four rows that read it and the agent row say so, the
/// patch and check-in shares stand, Secure Boot says no data yet (no computers snapshot), and
/// the card says the other shares count every Mac when Leave unmanaged devices out is on.
#Preview("Scoring: security snapshot unread, other shares stand") {
    let patch = SecurityScoreFactor(.patchCompliance, weight: 10)
    let checkedIn = SecurityScoreFactor(.checkedIn, weight: 5)
    return scoreFactorsPreview(
        ScoreFactorsSnapshot(
            agents: ["Falcon"], staleDays: 30,
            measures: [
                patch.key: SecurityScoreMeasure(passing: 41, evaluated: 50),
                checkedIn.key: SecurityScoreMeasure(
                    passing: 90, evaluated: 100, notReported: 4, macs: 104),
            ],
            scopeNote: FleetScopeNote(macsLeftOut: nil), unread: .security),
        factors: [
            SecurityScoreFactor(.fileVault, weight: 15), SecurityScoreFactor(.sip, weight: 10),
            SecurityScoreFactor(.secureBoot, weight: 5), patch, checkedIn,
            SecurityScoreFactor(.agent, weight: 5, target: "Falcon"),
        ])
}
#Preview("Scoring: collected data unread") {
    scoreFactorsPreview(ScoreFactorsSnapshot(
        baselines: ["cis_lvl1"], scopeNote: FleetScopeNote(macsLeftOut: nil), unread: .data))
}
#endif
