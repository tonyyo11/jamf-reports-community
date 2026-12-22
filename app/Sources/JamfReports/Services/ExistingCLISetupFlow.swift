import Foundation

/// State machine for the secondary onboarding (issue #181 follow-on): first
/// launch where jamf-cli is already installed and configured — profiles exist,
/// so `OnboardingView` never runs — but no profile has an app workspace yet.
///
/// The standard `OnboardingFlow` assumes a brand-new connection (creates the
/// profile, authenticates via PTY). This flow skips straight to what an
/// existing jamf-cli user is missing: per-profile workspaces with fresh
/// `jamf-cli-data`, automated scans (the managed `AutomationPolicy` layer),
/// and a first collection so Trends has a starting data point.
///
/// `ExistingCLISetupView` owns an instance; `ContentView` routes to it via
/// the pure `shouldOffer` predicate.
@MainActor
@Observable
final class ExistingCLISetupFlow {

    enum ProfileStatus: Equatable {
        case pending
        case initializing
        case collecting
        case done
        case failed(String)
    }

    /// Where a selected profile's setup stopped. Decides which cause the completion
    /// summary names, so a workspace that could not be created is not reported as a
    /// sign-in problem.
    enum FailureStage: Equatable, Sendable {
        /// Workspace initialization failed; the profile has no workspace.
        case workspace
        /// The collect was refused for credentials (exit 3).
        case credentials
        /// The collect ran or launched and failed for another reason.
        case collect
        /// The connection check refused the profile before its workspace was created.
        case connection
    }

    /// Live tally of the collect stream, parsed from the engine's per-kind
    /// log lines so the user sees motion during a multi-minute first collect
    /// instead of an opaque spinner.
    struct CollectProgress: Equatable {
        var currentKind: String?
        var collected = 0
        var failed = 0
        var skipped = 0

        var summary: String {
            var parts = [L("\(collected) collected")]
            if failed > 0 { parts.append(L("\(failed) failed")) }
            if skipped > 0 { parts.append(L("\(skipped) skipped")) }
            return parts.joined(separator: ", ")
        }
    }

    /// One entry in the per-kind status list accumulated during a collect run.
    /// `id` is the kind string; a later outcome for the same kind replaces the
    /// earlier one (last-wins), preserving first-seen insertion order.
    struct CollectKindStatus: Identifiable, Sendable, Equatable {
        enum Outcome: String, Sendable, Equatable { case ok, warn, skip }
        let kind: String
        let outcome: Outcome
        /// Stable identity keyed on kind so `ForEach` updates in place.
        var id: String { kind }
    }

    /// How the setup screen was dismissed. The distinction matters for
    /// re-offering: a COMPLETED setup created workspaces, so if the user later
    /// wipes ~/Jamf-Reports the on-disk state is first-launch again and the
    /// screen re-offers (state derives from real artifacts, not progress
    /// flags). An explicit SKIP is a choice — never nag again; everything the
    /// screen does stays reachable (Overview Collect now, Automation tab).
    enum SetupOutcome: String {
        case completed
        case skipped
    }

    /// UserDefaults key holding the `SetupOutcome` raw value ("" = never seen).
    nonisolated static let outcomeKey = "existingCLISetupOutcome"

    /// Pre-2.2.1 builds stored a Bool under this key; treated as `.completed`
    /// when the new key is unset so field-test installs keep their semantics.
    nonisolated static let legacyDismissedKey = "existingCLISetupDismissed"

    /// Resolve the stored outcome, honoring the legacy Bool.
    nonisolated static func storedOutcome(
        defaults: UserDefaults = AppSupport.defaults
    ) -> SetupOutcome? {
        if let raw = defaults.string(forKey: outcomeKey),
           let outcome = SetupOutcome(rawValue: raw) {
            return outcome
        }
        return defaults.bool(forKey: legacyDismissedKey) ? .completed : nil
    }

    /// jamf-cli profiles discovered at launch, in discovery order; `resolveProposal` replaces
    /// them with jamf-cli's whole listing.
    private(set) var profileNames: [String] = []

    private var profiles: [JamfCLIProfile] = []

    /// Profiles that are never a workspace here, with the reason the screen shows. A Protect or
    /// Security Cloud login holds no Jamf Pro data (Protect is added from the Jamf Pro workspace
    /// that uses it), and an organization-level Platform integration reaches only Jamf Account.
    private(set) var refusals: [String: String] = [:]

    /// Profiles the app can't set up, with the reason the screen shows. They are
    /// never selected or run: initializing one used to fail as "Workspace not found".
    private(set) var unusable: [String: ProfileService.UnusableReason] = [:]

    /// The environments adoption proposes, one workspace each (D17). First paint lists every
    /// environment; `resolveProposal` re-proposes once the Platform profiles' Jamf Pro URLs are
    /// known.
    private(set) var proposal = EnvironmentProposal(
        environments: [], extensions: [], protectChoices: [], unassigned: [:])
    /// The first `resolveProposal` has returned, so the cards show what a run will create.
    private(set) var proposalResolved = false
    /// Platform slots the user removed from their card (D26); the profile then stays unassigned.
    private(set) var removedPlatform: Set<String> = []
    /// Each Protect login's chosen environment; starts at its suggestion (R7). nil leaves it out.
    var protectAssignment: [String: String?] = [:]
    /// The user ticked or unticked a workspace by hand; `resolveProposal` then keeps the choice.
    private var selectionTouched = false

    /// Workspaces the user wants created; defaults to every proposed environment.
    var selected: Set<String> = []

    /// Whether completing the setup also turns on managed automation.
    var enableAutomation = true
    var scanWeekday: Int
    var reportsCadence: AutomationPolicy.ReportsCadence
    var runTime: String

    private(set) var statuses: [String: ProfileStatus] = [:]
    /// What the connection check said about a Platform profile it did not refuse (a missing
    /// permission, or no answer), shown beside its row.
    private(set) var connectionNotes: [String: String] = [:]
    /// Why each failed profile failed, beside the row text in `statuses`.
    private(set) var failureStages: [String: FailureStage] = [:]
    /// Profiles whose workspace initialized this run, whatever the collect then did.
    private(set) var initializedWorkspaces: Set<String> = []
    private(set) var isRunning = false
    private(set) var didComplete = false
    /// Progress of the profile currently collecting (sequential, so one at a time).
    private(set) var progress = CollectProgress()
    /// Final per-profile tallies, rendered next to the finished status rows.
    private(set) var kindSummaries: [String: CollectProgress] = [:]
    /// Ordered per-kind outcomes for the currently-collecting profile; last
    /// outcome for a repeated kind wins. Cleared at the start of each profile.
    private(set) var kindStatuses: [CollectKindStatus] = []
    /// Lookup used to implement last-wins without a linear scan.
    private var kindStatusIndex: [String: Int] = [:]

    convenience init(profileNames: [String]) {
        self.init(profiles: profileNames.map {
            JamfCLIProfile(name: $0, url: "", schedules: 0, status: .idle)
        })
    }

    init(profiles: [JamfCLIProfile]) {
        let defaults = AutomationPolicy()
        self.scanWeekday = defaults.scanWeekday
        self.reportsCadence = defaults.reportsCadence
        self.runTime = defaults.runTime
        use(profiles)
    }

    /// Takes `profiles` as the ones to propose from, keeping a hand-made selection and the Protect
    /// assignments that still apply.
    private func use(_ profiles: [JamfCLIProfile]) {
        self.profiles = profiles
        profileNames = profiles.map(\.name)
        var refusals: [String: String] = [:]
        for profile in profiles {
            if let reason = Self.refusal(for: profile) { refusals[profile.name] = reason }
        }
        self.refusals = refusals
        unusable = ProfileService.unusableProfiles(in: profileNames)
        for name in profileNames where statuses[name] == nil { statuses[name] = .pending }
        apply(EnvironmentProposal.propose(
            profiles: profiles, learnedJamfProURLs: [:], existingWorkspaces: [:],
            unusable: unusable.mapValues(\.explanation)))
    }

    /// Shows `next`; the selection and the Protect assignments the user made carry over.
    private func apply(_ next: EnvironmentProposal) {
        let workspaces = Set(next.environments.map(\.workspace))
        selected = selectionTouched ? selected.intersection(workspaces) : workspaces
        var assignments = Self.suggestedAssignments(next)
        for (login, target) in protectAssignment where assignments[login] != nil {
            if let target, !workspaces.contains(target) { continue }
            assignments[login] = .some(target)
        }
        // A merged-in suggestion can name an environment a kept assignment holds: the first
        // login by name keeps it.
        var held = Set<String>()
        for login in assignments.keys.sorted() {
            guard let target = assignments[login] ?? nil else { continue }
            if !held.insert(target).inserted { assignments[login] = .some(nil) }
        }
        protectAssignment = assignments
        proposal = next
    }

    nonisolated static var securityCloudReason: String {
        L("A Jamf Security Cloud login holds no device inventory, so it is not a workspace. Add it from the Jamf Pro or Jamf School workspace's Data Sources.")
    }

    /// Why a profile cannot be adopted whatever its product, or nil: the retired gateway and an
    /// organization-level integration, which choosing a different product does not fix.
    nonisolated static func scopeRefusal(for profile: JamfCLIProfile) -> String? {
        if GatewayRegion.check(profile.url) == .retired { return GatewayRegion.retiredRefusal }
        if profile.isOrganizationLevel { return PlatformScopeLevel.organizationLevelReason }
        return nil
    }

    /// Why a profile is never a workspace, or nil: the one decision behind the adoption
    /// screen's refused rows and the Add sheet's unavailable ones.
    nonisolated static func refusal(for profile: JamfCLIProfile) -> String? {
        if let scope = scopeRefusal(for: profile) { return scope }
        switch profile.product {
        case .protect:
            return L("A \(profile.product.displayName) login holds no Jamf Pro data, so it is not a workspace. Add Jamf Protect from the Jamf Pro workspace that uses it.")
        case .securityCloud: return securityCloudReason
        case .pro, .school, .unknown: return nil
        }
    }

    // MARK: - Trigger

    /// True when the secondary setup should replace the main shell: real
    /// (non-demo) launch, jamf-cli profiles exist, and none of them has an
    /// initialized workspace. A prior `.completed` outcome does NOT block —
    /// reaching zero initialized workspaces again means the user wiped
    /// ~/Jamf-Reports, and the on-disk state IS first launch. Only an
    /// explicit `.skipped` suppresses the screen permanently.
    nonisolated static func shouldOffer(
        profileCount: Int,
        initializedProfileCount: Int,
        demoMode: Bool,
        outcome: SetupOutcome?
    ) -> Bool {
        !demoMode && outcome != .skipped && profileCount > 0 && initializedProfileCount == 0
    }

    /// Copy shown when the operator pointed the app at a folder holding no
    /// workspace for any configured profile — names the exact path the app
    /// looked for, since "nothing found" alone leaves them guessing whether
    /// they picked the parent folder or the profile folder.
    nonisolated static func missingWorkspaceMessage(root: String, profiles: [String]) -> String {
        let folder = profiles.first.map(ProfileName.pathComponent) ?? L("<profile>")
        let example = "\(root)/\(folder)/config.yaml"
        return L("No workspace for \(Localization.joined(profiles)) under \(root) — expected \(example). Pick the folder that contains the profile folders, or initialize a new workspace below.")
    }

    // MARK: - Proposal

    /// A Protect login starts on the environment its name suggests, when that is a workspace
    /// this run creates. An environment takes one Protect login, so the first by name gets it.
    private static func suggestedAssignments(_ proposal: EnvironmentProposal) -> [String: String?] {
        let workspaces = Set(proposal.environments.map(\.workspace))
        var held = Set<String>()
        var assignments: [String: String?] = [:]
        for choice in proposal.protectChoices.sorted(by: { $0.profile < $1.profile }) {
            let target = choice.suggested.flatMap { workspaces.contains($0) ? $0 : nil }
                .flatMap { held.insert($0).inserted ? $0 : nil }
            assignments[choice.profile] = .some(target)
        }
        return assignments
    }

    /// Ticks or unticks a workspace as the user did, so `resolveProposal` keeps the choice.
    func setSelected(_ name: String, _ on: Bool) {
        selectionTouched = true
        if on { selected.insert(name) } else { selected.remove(name) }
    }

    /// Takes a Platform profile off its environment's card (D26); it is not written as a slot.
    func removePlatform(from workspace: String) {
        guard let platform = proposal.environments.first(where: { $0.workspace == workspace })?
            .platform else { return }
        removedPlatform.insert(platform)
    }

    /// Reads jamf-cli's whole listing, learns each Platform profile's Jamf Pro URL and proposes
    /// again, so a Platform profile that reaches the same Jamf Pro as an oauth2 one folds into
    /// that workspace. The app's own profile list has dropped every Protect and Security Cloud
    /// login, which adoption still offers or explains: `list` reads `config list` off the main
    /// actor, and nil (could not read) keeps the profiles the flow was made with. `learn` asks one
    /// profile for its URL (default: the read-only `pro jamf-pro-server-url get` through the
    /// bounded probe, off the main actor); a failed ask learns nothing.
    func resolveProposal(
        list: @escaping @Sendable () async -> [JamfCLIProfile]? = {
            await Task.detached { ProfileService.listJamfCLIProfiles(scheduleCounts: [:]) }.value
        },
        learn: @escaping @Sendable (String) async -> String? = { profile in
            await Task.detached { PlatformTwin.learnJamfProURL(profile: profile) }.value
        }
    ) async {
        defer { proposalResolved = true }
        if let listed = await list(), !listed.isEmpty, !isRunning, !didComplete { use(listed) }
        let platforms = profiles.filter {
            unusable[$0.name] == nil && refusals[$0.name] == nil && $0.auth?.isPlatform == true
        }
        // Jamf Pro is asked only when an oauth2 profile could be the twin, and every Platform
        // profile at once, so a hung gateway costs one 60 s limit, not one per profile.
        guard !platforms.isEmpty, profiles.contains(where: PlatformTwin.isCandidate) else { return }
        let learned = await withTaskGroup(of: (String, String?).self) { group in
            for platform in platforms {
                let name = platform.name
                group.addTask { (name, await learn(name)) }
            }
            var found: [String: String] = [:]
            for await (name, url) in group { if let url { found[name] = url } }
            return found
        }
        guard !isRunning, !didComplete, !learned.isEmpty else { return }
        apply(EnvironmentProposal.propose(
            profiles: profiles, learnedJamfProURLs: learned, existingWorkspaces: [:],
            unusable: unusable.mapValues(\.explanation)))
    }

    /// Keeps each learned Jamf Pro URL on its profile's connection, where one exists.
    func recordLearnedURLs(in store: ConnectionStore = ConnectionStore()) {
        let learned = proposal.environments.compactMap { env in
            env.learnedJamfProURL.map { (env.platform ?? env.workspace, $0) }
        }
        for (profile, url) in learned.sorted(by: { $0.0 < $1.0 }) {
            do {
                try store.recordJamfProURL(profile: profile, url: url)
            } catch {
                let reason = error.englishDescription
                AppLogger.auth.warning(
                    "could not keep a learned Jamf Pro URL: \(reason, privacy: .private)")
            }
        }
    }

    // MARK: - Automation policy

    /// The policy completing the setup writes. Starts from the currently
    /// stored policy (all defaults on a fresh install) so a future field is
    /// never clobbered, then applies the user's choices. `isManaged` flips on
    /// only when the user kept automation enabled.
    func configuredPolicy(basedOn base: AutomationPolicy = .current()) -> AutomationPolicy {
        var policy = base
        return AutomationSetupChoice(
            enabled: enableAutomation, scanWeekday: scanWeekday,
            reportsCadence: reportsCadence, runTime: runTime
        ).applied(to: policy)
    }

    // MARK: - Run

    var selectionSummary: (succeeded: Int, failed: Int) {
        var succeeded = 0, failed = 0
        for name in profileNames where selected.contains(name) {
            switch statuses[name] {
            case .done: succeeded += 1
            case .failed: failed += 1
            default: break
            }
        }
        return (succeeded, failed)
    }

    /// Initialize a workspace and run the first collection for every selected
    /// profile, sequentially (parallel collects would stampede an on-prem Jamf
    /// Pro). One profile's failure never blocks the others; failures carry an
    /// actionable message into the status row.
    ///
    /// A Jamf School profile gets a Jamf School workspace: `configureSchool` records
    /// `school_cli` in it, which is what routes its collect to Jamf School.
    ///
    /// `initialize` / `collect` default to the real `CLIBridge` calls; tests
    /// inject spies. The collect closure receives an onLine sink — the engine's
    /// per-kind log stream — which feeds `progress` for the live UI.
    ///
    /// `connectionRunner` runs the Platform connection check for each Platform profile before
    /// its workspace is created (nil when jamf-cli is absent: nothing is checked).
    ///
    /// A run creates one workspace per selected environment, then records its Platform and
    /// Protect slots before the first collect. A slot that cannot be written is a note on the
    /// row, never a failed workspace: the workspace exists and collects its MDM.
    func run(
        connectionRunner: ConnectionCheck.Runner? = ConnectionCheck.liveRunner(),
        // A background refresh or scheduled run may hold the one collect slot; the GUI passes
        // `WorkspaceStore.manualCollectMayStart`, which asks it to stop and waits.
        mayCollect: @escaping () async -> Bool = { true },
        initialize: @escaping (String, ProfilesConfigWriter.NewWorkspace?) async throws -> Int32 = {
            profile, kind in
            try await CLIBridge().initializeWorkspace(
                profile: profile, kind: kind, onLine: CLIBridge.noOpOnLine)
        },
        configureSchool: @escaping (String) throws -> Void = { profile in
            try OnboardingFlow.writeProductBlock("school_cli", profile: profile, for: profile)
        },
        writePlatform: @escaping (_ workspace: String, _ platform: String) async throws -> Void = {
            workspace, platform in
            // Seeding a `profiles:` block can run `config list`, so it runs off the main actor.
            _ = try await Task.detached {
                try ProfilesConfigWriter.save(.platform, to: platform, workspace: workspace)
            }.value
        },
        writeProtect: @escaping (_ workspace: String, _ protect: String) throws -> Void = {
            _ = try OnboardingFlow.writeProtectConfig(profileSlug: $0, protectProfileName: $1)
        },
        collect: @escaping (String, @escaping @Sendable (CLIBridge.LogLine) -> Void) async throws -> Int32 = {
            profile, onLine in
            // A refusal is not a run: say so before a Run History record exists.
            if let refusal = CLIBridge.collectRefusal() { throw refusal }
            // Recorded so `collectFailureReason`'s "see Run History" points at
            // a log that actually exists for this run.
            let recorder: ScheduledRunRecorder?
            if let workspace = ProfileService.workspaceURL(for: profile) {
                recorder = await ScheduledRunRecorder.opened(
                    workspace: workspace, label: WorkspaceStore.appCollectRunLabel)
            } else {
                recorder = nil
            }
            if recorder == nil {
                AppLogger.cli.warning(
                    "First-collect run recorder unavailable — this run will not appear in Run History"
                )
            }
            let honesty = CollectHonestyWatcher()
            do {
                let exit = try await CLIBridge().collect(profile: profile, force: true) { line in
                    honesty.observe(line.text)
                    recorder?.record(line.text)
                    onLine(line)
                }
                recorder?.finish(
                    outcome: honesty.reportOutcome(exitCode: exit),
                    exitCode: exit)
                return exit
            } catch {
                recorder?.record("[error] \(ConfigLoader.unreadableText(for: error))")
                recorder?.finish(outcome: .failed, exitCode: 1)
                throw error
            }
        }
    ) async {
        guard !isRunning else { return }
        isRunning = true
        didComplete = false
        defer { isRunning = false }

        for env in proposal.environments where selected.contains(env.workspace) {
            let name = env.workspace
            statuses[name] = .initializing
            failureStages[name] = nil
            initializedWorkspaces.remove(name)
            var stage = FailureStage.workspace
            connectionNotes[name] = nil
            if let refusal = await connectionRefusal(for: name, runner: connectionRunner) {
                fail(name, refusal, at: .connection)
                continue
            }
            let platform = await platformSlot(of: env, runner: connectionRunner)
            do {
                // School is known here; a Jamf Pro profile's Platform slot is asked of jamf-cli.
                let initExit = try await initialize(name, env.isSchool ? .init(school: true) : nil)
                guard initExit == 0 else {
                    fail(name, L("workspace init exited \(initExit)"), at: stage)
                    continue
                }
                if env.isSchool { try configureSchool(name) }
                initializedWorkspaces.insert(name)
                if let platform {
                    do { try await writePlatform(name, platform) } catch {
                        let reason = error.localizedDescription
                        addNote(L("Platform API profile \(platform) was not recorded: \(reason)"),
                                to: name)
                    }
                }
                for login in profileNames where (protectAssignment[login] ?? nil) == name {
                    record(name, { L("Jamf Protect profile \(login) was not recorded: \($0)") }) {
                        try writeProtect(name, login)
                    }
                }
                stage = .collect
                guard await mayCollect() else {
                    fail(name, L("Another collect is still running. Try again when it finishes."),
                         at: .collect)
                    continue
                }
                statuses[name] = .collecting
                progress = CollectProgress()
                kindStatuses = []
                kindStatusIndex = [:]
                let collectExit = try await collect(name) { [weak self] line in
                    Task { @MainActor in self?.ingest(line.text) }
                }
                // Let queued ingest hops land before snapshotting the tally —
                // the last few [ok] lines arrive as unstructured MainActor
                // tasks and would otherwise be cut off the final summary.
                await Task.yield()
                kindSummaries[name] = progress
                if collectExit == 0 {
                    statuses[name] = .done
                } else {
                    let unauthorized = collectExit == CLIBridge.exitCodeUnauthorized
                    fail(name, Self.collectFailureReason(exit: collectExit),
                         at: unauthorized ? .credentials : .collect)
                }
            } catch {
                fail(name, error.localizedDescription, at: stage)
            }
        }
        didComplete = true
    }

    /// The check's reason to refuse a Platform profile (a rejected ID, or a tenant with no Jamf
    /// Pro); a missing permission or no answer lets it proceed with a note on its row.
    private func connectionRefusal(
        for name: String, runner: ConnectionCheck.Runner?, noteOn row: String? = nil
    ) async -> String? {
        guard let runner, let profile = profiles.first(where: { $0.name == name }),
              profile.auth?.isPlatform == true else { return nil }
        let verdict = await ConnectionCheck.run(profile: name, runner: runner)
        let text = verdict.message(tenantLevel: profile.platformLevel == .tenant)
        switch verdict {
        case .rejectedID, .noJamfPro: return text
        case .missingPermission, .undecided: addNote(text, to: row ?? name)
        case .accepted: break
        }
        return nil
    }

    /// The environment's Platform slot after the connection check: nil when it has none, the user
    /// removed it, or the check refused it (the row says so and the workspace goes on).
    private func platformSlot(
        of env: EnvironmentProposal.Environment, runner: ConnectionCheck.Runner?
    ) async -> String? {
        guard let platform = env.platform, !removedPlatform.contains(platform) else { return nil }
        let row = env.workspace
        if let refusal = await connectionRefusal(for: platform, runner: runner, noteOn: row) {
            addNote(L("Platform API profile \(platform) was not added: \(refusal)"), to: row)
            return nil
        }
        return platform
    }

    /// Runs one slot write; a failure becomes a note on the workspace's row.
    private func record(
        _ workspace: String, _ failure: (String) -> String, _ write: () throws -> Void
    ) {
        do { try write() } catch {
            addNote(failure(error.localizedDescription), to: workspace)
        }
    }

    private func addNote(_ text: String, to row: String) {
        connectionNotes[row] = [connectionNotes[row], text].compactMap { $0 }.joined(separator: " ")
    }

    private func fail(_ name: String, _ reason: String, at stage: FailureStage) {
        statuses[name] = .failed(reason)
        failureStages[name] = stage
    }

    /// True once the run finished with at least one workspace created. With none,
    /// `ContentView` finds nothing and shows this screen again with its state reset,
    /// so completion must not be recorded.
    var canContinue: Bool { didComplete && !initializedWorkspaces.isEmpty }

    /// A finished run that created no workspace: the screen offers another attempt (the
    /// likely fix, such as a different workspace folder, is made on this same screen).
    var canRetry: Bool { didComplete && initializedWorkspaces.isEmpty }

    /// The text under the status rows once the run has finished.
    var completionText: String {
        let summary = Self.summaryText(
            succeeded: selectionSummary.succeeded,
            failures: profileNames.filter(selected.contains).compactMap { failureStages[$0] }
        )
        guard !canContinue else { return summary }
        return L("\(summary) No workspace exists yet, so there is no dashboard to open. Fix the cause above and try again, or skip for now.")
    }

    /// Names the cause each failure had. Sign-in is blamed only for a collect that
    /// failed on credentials; a profile with no workspace never got as far as signing in.
    nonisolated static func summaryText(succeeded: Int, failures: [FailureStage]) -> String {
        if failures.isEmpty {
            return succeeded == 1
                ? L("All \(succeeded) profile collected — dashboards are populated and the first trend point is saved.")
                : L("All \(succeeded) profiles collected — dashboards are populated and the first trend point is saved.")
        }
        var parts = [L("\(succeeded) succeeded, \(failures.count) failed.")]
        let noWorkspace = failures.filter { $0 == .workspace }.count
        if noWorkspace == 1 {
            parts.append(L("A workspace could not be created, so nothing was collected for that profile; its row above names the cause."))
        } else if noWorkspace > 1 {
            parts.append(L("\(noWorkspace) workspaces could not be created, so nothing was collected for those profiles; each row above names the cause."))
        }
        if failures.contains(.connection) {
            parts.append(L("A profile's connection check refused it; its row above names the cause."))
        }
        if failures.contains(.credentials) {
            parts.append(L("A collect failed on jamf-cli sign-in. Once jamf-cli auth is fixed, re-collect from the Overview banner (Sources page shows connection status)."))
        }
        if failures.contains(.collect) {
            parts.append(L("A collect reported failures; Run History lists the failing commands, and the Overview banner can re-collect."))
        }
        return parts.joined(separator: " ")
    }

    /// Parse one engine log line into the live tally and per-kind list.
    ///
    /// Line shapes (from `ReportEngine.collect`):
    /// `[info] collecting <kind> for <profile>` — marks the kind in-progress.
    /// `[ok] <kind>: N bytes` — kind succeeded.
    /// `[warn] <kind>: …` — kind failed/partial.
    /// `[skip] <kind>: …` — kind was skipped (tier or collect_skip list).
    /// Anything else (subprocess output, SOFA notes) is ignored.
    func ingest(_ text: String) {
        if text.hasPrefix("[info] collecting ") {
            let rest = text.dropFirst("[info] collecting ".count)
            progress.currentKind = rest.split(separator: " ").first.map(String.init)
        } else if text.hasPrefix("[ok] ") {
            let kind = kindFromResultLine(text, prefix: "[ok] ")
            progress.collected += 1
            progress.currentKind = nil
            record(kind: kind, outcome: .ok)
        } else if text.hasPrefix("[warn] ") {
            let kind = kindFromResultLine(text, prefix: "[warn] ")
            progress.failed += 1
            progress.currentKind = nil
            record(kind: kind, outcome: .warn)
        } else if text.hasPrefix("[skip] ") {
            let kind = kindFromResultLine(text, prefix: "[skip] ")
            progress.skipped += 1
            record(kind: kind, outcome: .skip)
        }
    }

    /// Extract the kind token from a result line: `[ok] <kind>: …` → `<kind>`.
    private func kindFromResultLine(_ text: String, prefix: String) -> String {
        let rest = text.dropFirst(prefix.count)
        return rest.split(separator: ":").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// Upsert a `CollectKindStatus`; last-wins for repeated kinds, insertion
    /// order preserved for new ones.
    private func record(kind: String, outcome: CollectKindStatus.Outcome) {
        guard !kind.isEmpty else { return }
        let entry = CollectKindStatus(kind: kind, outcome: outcome)
        if let idx = kindStatusIndex[kind] {
            kindStatuses[idx] = entry
        } else {
            kindStatusIndex[kind] = kindStatuses.count
            kindStatuses.append(entry)
        }
    }

    /// Only exit 3 means dead credentials; exit 1 is usually partial per-kind
    /// failures, and blaming auth for it sends the user to the wrong page.
    nonisolated static func collectFailureReason(exit: Int32) -> String {
        exit == CLIBridge.exitCodeUnauthorized
            ? L("jamf-cli credentials expired — re-authenticate this profile")
            : L("collect exited \(exit) — see Run History for the failing commands")
    }
}
