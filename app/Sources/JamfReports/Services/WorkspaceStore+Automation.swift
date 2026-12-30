import Foundation
import Synchronization

// MARK: - Automation health (dead-man switch, 2.6 trust trio #2)

/// What the health pass read about the background item's wakes (`TickerWakeCheck.verdict`).
private struct TickerEvidence: Sendable {
    let state: TickState?
    let storeModified: Date?
    let blocked: Date?
    let registered: Date?
    let bundled: Bool
    let unwritable: String?
}

/// One thing wrong with a scheduled agent. Absence of a run becomes signal:
/// a schedule that SHOULD have fired but produced no artifact is `.overdue`,
/// and a schedule whose latest artifact reports failure is `.failing`.
struct AutomationHealthIssue: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable {
        case overdue
        case failing
        /// The bundled tick isn't running (Login Items "Allow in the
        /// Background" was turned off or never approved) — every schedule
        /// is affected the same way, so this collapses to ONE issue rather
        /// than one per schedule.
        case tickerDisabled
        /// The schedule runs, and something about its workspaces folder is worth saying.
        case warning
        /// The item may be allowed and yet nothing starts: one issue for every schedule, as
        /// `.tickerDisabled` is.
        case tickerSilent
        /// The tick's record cannot be read or written, so whether it runs cannot be told.
        case tickerUncheckable
    }

    /// Stable per-agent id (the LaunchAgent label) so SwiftUI keeps row identity.
    var id: String { label }
    let label: String
    let displayName: String
    let kind: Kind
    /// True for the global all-profiles managed agents — the banner labels these
    /// as fleet-wide so a fresh per-profile operator doesn't read a managed
    /// backup/collect as their own workspace's. Defaults false for callers that
    /// don't distinguish (e.g. the overdue-digest fact builder).
    let isMulti: Bool
    /// Owning profile slug for a per-profile (non-multi) agent; "" for a
    /// multi (fleet-wide) agent, which belongs to no single profile. Threaded
    /// from `LaunchAgentService.ScheduleHealthInput.profile` so a fleet-wide
    /// digest (e.g. the headless overdue digest, which spans every profile)
    /// can attribute each listed schedule correctly instead of borrowing
    /// whichever profile happened to send the card.
    let profile: String
    /// When the schedule should have last fired (`.overdue`) — nil is not
    /// expected for a produced issue but kept optional for the model's purity.
    let expectedFire: Date?
    /// When the last recorded run finished, if any (`.failing`, or last success).
    let lastRunFinishedAt: Date?
    /// The failing run's process exit code, when its status record carried a
    /// numeric one. Lets the row explain WHY (401 / 403 / 429 / network) via
    /// `CLIBridge.explainExit` instead of only "reported failure". nil for
    /// `.overdue` (nothing ran, so there is no code) and for older status
    /// records written without one.
    let lastRunExitCode: Int32?
    /// Why the failing run failed, when it recorded a cause; nil for an older record, for a
    /// failure with no cause the app can name, and for `.overdue`.
    let lastRunCause: RunFailureCause?
    /// Why the schedule can never run (the product guard's refusal), for a `.failing` issue that
    /// has no run record to explain it.
    let reason: String?
    /// The linked-folder warning of a `.failing` run, whose row already says why it failed;
    /// `.overdue` and `.warning` carry theirs in `reason`.
    let folderNote: String?
    /// `reason` is an unreadable time: the schedule never comes due, but Run now works.
    let unreadableTime: Bool
    /// Run History has a log for a row with a `reason`.
    let hasRunRecord: Bool
    /// The background item's verdict, for one of the three ticker kinds.
    let ticker: TickerWakeCheck.Verdict?

    /// Something about the item itself that ranks above what past runs logged.
    var reportsSilentItem: Bool { kind == .tickerSilent || kind == .tickerUncheckable }

    init(
        label: String,
        displayName: String,
        kind: Kind,
        isMulti: Bool = false,
        profile: String = "",
        expectedFire: Date?,
        lastRunFinishedAt: Date?,
        lastRunExitCode: Int32? = nil,
        lastRunCause: RunFailureCause? = nil,
        reason: String? = nil,
        folderNote: String? = nil,
        unreadableTime: Bool = false,
        hasRunRecord: Bool = false,
        ticker: TickerWakeCheck.Verdict? = nil
    ) {
        self.label = label
        self.displayName = displayName
        self.kind = kind
        self.isMulti = isMulti
        self.profile = profile
        self.expectedFire = expectedFire
        self.lastRunFinishedAt = lastRunFinishedAt
        self.lastRunExitCode = lastRunExitCode
        self.lastRunCause = lastRunCause
        self.reason = reason
        self.folderNote = folderNote
        self.unreadableTime = unreadableTime
        self.hasRunRecord = hasRunRecord
        self.ticker = ticker
    }

    /// A row with a reason is a schedule that did not run: it has a log only when a status
    /// record is there (a refused start writes one).
    var offersRunHistory: Bool { kind == .failing && (reason == nil || hasRunRecord) }

    /// The failing run's cause in plain words: the recorded cause, else the exit code's, else
    /// nil (a record that carried neither).
    func failureCauseText(operation: String) -> String? {
        lastRunCause?.text(operation: operation)
            ?? lastRunExitCode.map { CLIBridge.explainExit($0, operation: operation) }
    }

    /// The sentence under a schedule's row on the Automation screen.
    var rowDetail: String {
        let last = lastRunFinishedAt.map {
            L("last run \(Localization.relative($0))")
        } ?? L("no run recorded")
        switch kind {
        case .overdue:
            let when = expectedFire.map {
                Localization.relative($0)
            } ?? L("on schedule")
            let overdue = L("Should have run \(when) — \(last).")
            return reason.map { "\(overdue) \(LShown($0))" } ?? overdue
        case .failing:
            // Name the CAUSE when the run recorded one, else what its exit code says (#213: the
            // row could previously only ever say "reported failure", leaving the operator with
            // nowhere to go). Falls back to the original wording for status records written
            // with neither.
            if let reason { return withRerunHint(reason) }
            let cause = failureCauseText(operation: L("Last run")).map { "\($0) (\(last))." }
                ?? L("Last run reported failure — \(last).")
            return withRerunHint(folderNote.map { "\(cause) \(LShown($0))" } ?? cause)
        case .warning:
            return reason.map(LShown) ?? ""
        case .tickerSilent, .tickerUncheckable:
            return (ticker ?? .silent).sentence
        case .tickerDisabled:
            if ticker == .notRegistered { return TickerWakeCheck.Verdict.notRegistered.sentence }
            return L("Scheduled runs are paused until \"Allow in the Background\" is turned on in Login Items for \(ProductName.display) (Login Items may list it as \(ProductName.listedName)).")
        }
    }

    /// One sentence for a MANAGED failing row: a manual backup/report run from
    /// another screen writes no status artifact under this schedule's label, so
    /// it deliberately does not clear the failing state (that anti-masking
    /// behavior is correct). Users try it anyway — point them at "Run now".
    /// Omitted for hand-built agents, whose "Run now" lives on Schedules.
    private func withRerunHint(_ text: String) -> String {
        guard isManagedAgent else { return text }
        return L("\(text) Use Run now here — a manual run from another screen won't clear this.")
    }

    /// True when `label` belongs to the reserved managed-automation label set
    /// (`ManagedAutomation.owns`). Only managed rows get the health card's
    /// one-click "Run now" — a hand-built schedule's label was never reserved
    /// by the managed policy, so running it from here would be surprising;
    /// that schedule's own "Run now" lives on the Schedules screen instead.
    var isManagedAgent: Bool {
        ManagedAutomation.owns(label)
    }
}

/// Pure evaluator for the scheduled-run dead-man switch. Given the raw
/// per-schedule inputs, returns the issues an operator needs to see. No I/O,
/// no launchctl, no real LaunchAgents dir — unit-tested directly.
enum AutomationHealth {

    /// Grace after the expected fire before a run is called overdue. Scheduled
    /// runs take a few minutes; 60 min absorbs launchd jitter, a slow collect,
    /// and clock skew without hiding a genuinely-missed run.
    static let graceSeconds: TimeInterval = 60 * 60

    /// Synthetic label for the collapsed `.tickerDisabled` issue — the ticker
    /// is one bundled agent, not one of the schedules it evaluates.
    static let tickerLabel = "\(LaunchAgentWriter.labelPrefix).tick"

    /// The issue a window adds for a verdict it acts on (`TickerSilenceWatch`); nil for the
    /// rest. A turned-off item is `.tickerDisabled`, which `evaluate` says, and an unreadable
    /// `schedules.json` has its own banner.
    static func silentTicker(_ verdict: TickerWakeCheck.Verdict) -> AutomationHealthIssue? {
        let kind: AutomationHealthIssue.Kind
        var said = verdict
        switch verdict {
        case .quiet, .notAllowed, .schedulesUnreadable, .noAnswer: return nil
        case .noEvidence:
            kind = .tickerSilent
            said = .silent
        case .silent, .notRegistered: kind = .tickerSilent
        case .unreadable, .notWritable: kind = .tickerUncheckable
        }
        return AutomationHealthIssue(
            label: tickerLabel, displayName: L("Background item"), kind: kind,
            isMulti: true, profile: "", expectedFire: nil, lastRunFinishedAt: nil, ticker: said)
    }

    /// Evaluate one probe pass. `now` is injected for deterministic tests.
    ///
    /// When the ticker requires Login Items approval or was never registered,
    /// no per-schedule state can be trusted (nothing is firing), so this
    /// short-circuits to ONE `.tickerDisabled` issue instead of every
    /// schedule reading `.overdue` — but only while `wantsTicker`: with
    /// nothing scheduled an unregistered ticker is the correct state, not a
    /// fault. `.unavailable` (a dev build with no bundled plist) is NOT
    /// treated as disabled — registration simply doesn't apply there, and
    /// the per-schedule evaluation still runs.
    ///
    /// - `.overdue`: the schedule is enabled, has an expected past fire, that
    ///   fire plus the grace window has elapsed, the fire is not before the
    ///   workspace existed (`activeSince` — it never had a chance to run),
    ///   and there is no run artifact finishing at or after the expected fire.
    /// - `.failing` with a `reason`: the product guard refuses the schedule's profile.
    /// - `.failing`: a run artifact exists and its success flag is `false`
    ///   (independent of overdue — a run that fired but failed still needs
    ///   attention). A schedule can be both; overdue takes precedence so the
    ///   operator sees the more urgent "nothing ran" state first.
    ///
    /// Disabled schedules never produce an issue.
    static func evaluate(
        inputs: [LaunchAgentService.ScheduleHealthInput],
        tickerStatus: TickerStatus = .enabled,
        wantsTicker: Bool = true,
        lockHeld: Bool = false,
        now: Date = Date()
    ) -> [AutomationHealthIssue] {
        // A registration under way holds the lock and reads as not registered for a moment.
        let unregistered = tickerStatus == .notRegistered && !lockHeld
        if wantsTicker, tickerStatus == .requiresApproval || unregistered {
            return [AutomationHealthIssue(
                label: tickerLabel,
                displayName: unregistered ? L("Background item") : L("Background item disabled"),
                kind: .tickerDisabled,
                isMulti: true,
                profile: "",
                expectedFire: nil,
                lastRunFinishedAt: nil,
                ticker: unregistered ? .notRegistered : .notAllowed
            )]
        }
        var said: Set<String> = []
        let issues: [AutomationHealthIssue] = inputs.compactMap { input in
            guard input.enabled else { return nil }

            // Nothing will ever run, so the missing status file is not an overdue run.
            if let refusal = input.refusal {
                return AutomationHealthIssue(
                    label: input.label, displayName: input.displayName, kind: .failing,
                    isMulti: input.isMulti, profile: input.profile,
                    expectedFire: input.expectedFire, lastRunFinishedAt: nil, reason: refusal,
                    unreadableTime: input.unreadableTime, hasRunRecord: input.hasRunRecord)
            }

            if let expected = input.expectedFire,
               now.timeIntervalSince(expected) >= graceSeconds,
               case let answeredFrom = input.answeredFrom ?? expected,
               !ranAtOrAfter(input.lastRunFinishedAt, answeredFrom, now: now),
               !predatesWorkspace(answeredFrom, input.activeSince) {
                return AutomationHealthIssue(
                    label: input.label,
                    displayName: input.displayName,
                    kind: .overdue,
                    isMulti: input.isMulti,
                    profile: input.profile,
                    expectedFire: expected,
                    lastRunFinishedAt: input.lastRunFinishedAt,
                    // A late row through a linked folder says where the runs write.
                    reason: input.warning
                )
            }

            if input.lastRunSuccess == false {
                return AutomationHealthIssue(
                    label: input.label,
                    displayName: input.displayName,
                    kind: .failing,
                    isMulti: input.isMulti,
                    profile: input.profile,
                    expectedFire: input.expectedFire,
                    lastRunFinishedAt: input.lastRunFinishedAt,
                    lastRunExitCode: input.lastRunExitCode,
                    lastRunCause: input.lastRunCause,
                    folderNote: input.warning
                )
            }

            if let warning = input.warning {
                return AutomationHealthIssue(
                    label: input.label, displayName: input.displayName, kind: .warning,
                    isMulti: input.isMulti, profile: input.profile,
                    expectedFire: input.expectedFire,
                    lastRunFinishedAt: input.lastRunFinishedAt, reason: warning)
            }

            return nil
        }
        // One row per warning: every schedule under one linked folder has the same one.
        return issues.filter { $0.kind != .warning || said.insert($0.reason ?? "").inserted }
    }

    /// True when a run artifact finished at or after the expected fire — i.e.
    /// the scheduled run for this cycle is accounted for.
    private static func ranAtOrAfter(_ finished: Date?, _ expected: Date, now: Date) -> Bool {
        // A status file is peer-writable: a finish far in the future would silence the check
        // forever, so it counts as no finish (the rule `TickScheduler.startStamp` uses).
        guard let finished,
              finished.timeIntervalSince(now) <= SharedWorkspace.clockSkewTolerance
        else { return false }
        return finished >= expected
    }

    /// True when the fire came before the workspace existed: nothing could
    /// have run for it, so the silence is not a missed run.
    private static func predatesWorkspace(_ expected: Date, _ activeSince: Date?) -> Bool {
        guard let activeSince else { return false }
        return expected < activeSince
    }
}

/// Observable holder for the current automation-health issues. Kept as a shared
/// `@Observable` model (read in a view body → Observation tracks it) because the
/// primary `WorkspaceStore` declaration cannot gain a stored property from this
/// extension. Recomputed at app launch via the reconcile chain.
@MainActor
@Observable
final class AutomationHealthModel {
    static let shared = AutomationHealthModel()
    private init() {}

    var issues: [AutomationHealthIssue] = []

    /// The window's watch over a silent background item, and the one pass queued for its end.
    var tickerWatch = TickerSilenceWatch()
    var tickerLook: Task<Void, Never>?

    /// Queues one look, in place of the one still waiting. `pass` runs in a task of its own: it
    /// may queue the next look, and cancelling this one must not cancel the pass it is running.
    func queueTickerLook(after delay: Duration, _ pass: @escaping @MainActor () async -> Void) {
        tickerLook?.cancel()
        tickerLook = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            Task { await pass() }
        }
    }

    /// The workspace `issues`, `nextScheduledRun` and `scheduleCovered` were last evaluated for;
    /// nil before the first pass and in demo mode. A reader for another workspace knows nothing yet.
    var evaluatedProfile: String?

    /// The earliest next date over this workspace's enabled schedules that may run.
    var nextScheduledRun: Date?

    /// An enabled schedule of its own, or managed automation that does not exclude it.
    var scheduleCovered = false

    /// Per-kind data-freshness issues for the ACTIVE profile. Separate from
    /// `issues` because they answer a different question (did the data land?
    /// vs did the schedule fire?) and because they are profile-scoped where a
    /// managed schedule may be fleet-wide.
    var freshnessIssues: [DataFreshnessIssue] = []

    /// True while an automatic re-collect is in flight, so the banner can say
    /// so instead of repeating the problem the app is already fixing.
    var isRemediating = false

    /// Shared-config keys (`SharedConfigPin.Key.rawValue`) that differ from, or have not yet
    /// been confirmed against, this Mac's pin for the ACTIVE profile.
    var sharedConfigKeys: [String] = []

    /// Why config.yaml cannot be read, when that is what `sharedConfigKeys` stands for (every key
    /// reads as changed). In the app's language; nil when the file reads.
    var sharedConfigUnreadable: String?

    /// `sharedConfigUnreadable` is about the workspace's folder, not config.yaml, which reads.
    var sharedFolderUnlisted = false

    /// Shared-config keys this Mac took from config.yaml at first sight and still uses, waiting
    /// for one acknowledgement in Config Doctor, for the ACTIVE profile.
    var firstSightReviewKeys: [String] = []

    /// The active profile's `automation` folder is a link, so its state lives on this Mac.
    var automationFolderRefused = false

    /// Why the active profile's `jamf_cli.data_dir` is not used: no screen offers a collect.
    var dataFolderRefusal: WorkspacePaths.DataDirRefusal?

    /// Why schedules.json cannot be read, in the app's language; nil when it reads. The file is
    /// per Mac, not per workspace, so a switch keeps it until the next pass reads again.
    var scheduleStoreUnreadable: String?

    /// `scheduleCovered` where it is known: nil while the list of hand-built schedules cannot be
    /// read and the policy does not cover the workspace, since "not scheduled" is then not a
    /// fact. A workspace the policy covers is covered whatever that list holds.
    var scheduleCoveredIfKnown: Bool? {
        scheduleStoreUnreadable == nil || scheduleCovered ? scheduleCovered : nil
    }

    /// Set by the banner's button; Audit opens its Config Doctor segment and clears it.
    var openConfigDoctorRequested = false

    /// The ACTIVE profile's open attention items (`AttentionLog`), newest first, less those
    /// dismissed on this Mac.
    var attentionItems: [AttentionItem] = []

    /// Set by the banner's Open Run History: the log Run History selects, then clears.
    var openRunLogRequested: String?

    /// Empties what describes one workspace, so a switch never shows the last one's failing
    /// sources, schedules or attention items until the new evaluation lands. Left alone:
    /// `isRemediating` (a collect in flight ends on its own) and the one-shot open requests.
    func clearWorkspaceState() {
        issues = []
        evaluatedProfile = nil
        nextScheduledRun = nil
        scheduleCovered = false
        freshnessIssues = []
        sharedConfigKeys = []
        sharedConfigUnreadable = nil
        firstSightReviewKeys = []
        automationFolderRefused = false
        dataFolderRefusal = nil
        attentionItems = []
    }
}

// MARK: - Managed automation wiring

extension WorkspaceStore {

    /// Current automation-health issues (overdue / failing schedules). Reads
    /// the shared observable so any view that references it re-renders on change.
    var automationHealthIssues: [AutomationHealthIssue] {
        AutomationHealthModel.shared.issues
    }

    /// Whether the ticker should be registered: managed automation is on, or
    /// there's at least one hand-built schedule to fire.
    nonisolated static func wantsTicker(policy: AutomationPolicy, hasHandBuilt: Bool) -> Bool {
        policy.isManaged || hasHandBuilt
    }

    /// `wantsTicker` for the policy and the schedule store as they are now. Reads files: call it
    /// off the main actor. A registration step reads it next to the Login Items call, so a
    /// policy turned off while the step waited in the queue is what the step acts on. Nil when
    /// the store cannot be read and the policy alone does not decide: whether a hand-built
    /// schedule wants the item is unknown, and no step may act as if none does.
    nonisolated static func currentWantsTicker() -> Bool? {
        let policy = AutomationPolicy.current()
        if policy.isManaged { return true }
        guard let stored = ScheduleStore().readLogged() else { return nil }
        return wantsTicker(policy: policy, hasHandBuilt: !stored.isEmpty)
    }

    /// The one-time legacy-plist import, plus the unasked-for removal of the
    /// managed plists the policy now owns. Shared by the GUI's
    /// `applyAutomationPolicy` and the CLI's `bootstrapTickerHeadless` so a
    /// host that only ever runs `jamf-reports` still migrates. What it removed and kept is one
    /// line in `legacy-cleanup.log` (L51); a managed plist it kept is retired by the tick later.
    nonisolated static func importLegacySchedulesIfNeeded(
        installed: () -> (schedules: [Schedule], unparseable: [String])
            = { LaunchAgentService.installedLegacy() },
        remove: ([String]) -> LaunchAgentService.ConsolidationRemovalResult = {
            LaunchAgentService.archiveAndRemove(labels: $0, includingManaged: true)
        },
        log: (String) -> Void = { LegacyResidueCleanup.Dependencies.live.log($0) }
    ) {
        guard let result = ScheduleImport.runIfNeeded(installed: installed) else { return }
        // No screen says it at launch, so the log an operator can open names the copy.
        if let copy = result.invalidStoreCopy {
            log("[warn] import of pre-2.8 schedules: schedules.json was not valid schedule data; "
                + "it was kept as \(copy.lastPathComponent) and a new list was started")
        }
        guard !result.managedLabels.isEmpty else { return }
        let removal = remove(result.managedLabels)
        let notify = removal.notifyLabels.isEmpty ? ""
            : "; --notify webhook not carried over for "
                + removal.notifyLabels.joined(separator: ", ")
        log("import of pre-2.8 schedules: \(result.written) of \(result.imported.count) "
            + "imported; managed plists removed \(removal.removed.count), "
            + "kept \(removal.rejected.count)\(notify)")
    }

    /// Ticker bootstrap for the included CLI, which has no `WorkspaceStore`
    /// and no root view: without this, a host driven only by `jamf-reports`
    /// would never import its legacy plists and never register the background
    /// item, so its schedules would sit in the store and never fire.
    nonisolated static func bootstrapTickerHeadless(
        registrar: any TickerRegistrar = SMAppServiceRegistrar(),
        waitingUpTo seconds: TimeInterval = LoginItemsCall.limit
    ) {
        importLegacySchedulesIfNeeded()
        guard let wants = currentWantsTicker() else {
            fputs("[warn] schedules.json cannot be read; leaving the background item as it is\n",
                stderr)
            return
        }
        guard wants else { return }
        // Runs before most commands, so a Login Items call that never answers must not hold
        // them all: stop waiting and let the command go on.
        let answered: Void? = LoginItemsCall.run(within: seconds) {
            // requiresApproval means the operator already made a Login Items
            // choice — the GUI banner is where that gets surfaced, not here.
            guard registrar.status != .requiresApproval else { return }
            do {
                try registrar.registerNoting()
            } catch {
                fputs(
                    "[warn] could not register the background item: "
                        + "\(error.englishDescription)\n",
                    stderr)
            }
        }
        if answered == nil {
            fputs("[warn] the background item did not answer in \(Int(seconds)) s; "
                + "going on without it\n", stderr)
        }
    }

    /// The user just opted into automation — a ticker Login Items won't run must not be silently
    /// absorbed into "setup complete". Only the two states an operator can act on:
    /// `.unavailable` is a dev build with no bundled agent, which the Login Items pane can't fix.
    func warnIfTickerNeedsApproval() {
        // A registration step still running (the apply stopped waiting for it) has not answered:
        // the status read now is not its result and the step may enable the item. The health
        // pass it ends with publishes where it lands, as the banner.
        guard policyOperationsInFlight == 0 else { return }
        guard tickerStatus == .requiresApproval || tickerStatus == .notRegistered else { return }
        toast = Toast(
            message: L("""
                Setup finished — to start automation, open Login Items and turn on Allow in the \
                Background for \(ProductName.display) (Login Items may list it as \
                \(ProductName.listedName)).
                """),
            style: .warning
        )
    }

    /// The policy changed, or the app launched: make Login Items agree with
    /// it. Registered when anything is scheduled; unregistered when nothing
    /// is. Called from the root view's `.task` at launch AND from the
    /// Automation screen whenever the policy changes, so enabling "Manage
    /// automation" (or adding a hand-built schedule) takes effect immediately
    /// instead of waiting for the next app launch.
    func applyAutomationPolicy() async {
        guard !demoMode else { return }
        // Until the registration answers below, a health pass reads Login Items mid-change.
        beginTickerOperation()
        // Off the main actor (L50), and awaited: a store read before the import fills it would
        // unregister the background item on the first launch after an upgrade.
        let importLegacy = importLegacySchedules
        let importing = legacyImportTask ?? Task.detached(priority: .utility) { importLegacy() }
        legacyImportTask = importing
        await importing.value
        if legacyImportTask == importing { legacyImportTask = nil }
        // The hold on the "Automation is off" card is for the registration: a slow import must
        // not use its limit up. Restarted only while this call is the one operation counted,
        // so a step that is stuck cannot be held longer by the applies that follow it.
        if policyOperationsInFlight == 1 { policyOperationsSince = Date() }
        let step = queueRegistration(.apply)
        if await Self.finished(step, within: policyOperationHoldLimit) {
            endTickerOperation()
        } else {
            // A registration that does not answer, or a caller that was cancelled (the settings
            // screen cancels an apply when the policy is edited again), stops holding this
            // call. The step stays queued and counted, so nothing that follows it overlaps it
            // and the pass below hands nothing over; its follower reports what it leaves.
            AppLogger.schedule.notice("apply stopped waiting for its ticker step")
            Task { @MainActor [self] in
                await step.value
                endTickerOperation()
                await refreshAutomationHealth()
            }
        }
        // The policy/store change above can change what schedules exist and
        // what "should have fired" means — recompute on the same chain so
        // both the schedule list and the dead-man banner reflect it at once. The reload leaves
        // the pass to this call, which awaits it: its own would be overtaken by this one.
        reloadFromDisk(refreshesHealth: false)
        await refreshAutomationHealth()
    }

    /// Counted from the start of a registration step to its answer: a health pass in that
    /// window reads Login Items mid-change, so `maybeNotifyOverdue` holds its card.
    private func beginTickerOperation() {
        if policyOperationsInFlight == 0 { policyOperationsSince = Date() }
        policyOperationsInFlight += 1
    }

    private func endTickerOperation() {
        policyOperationsInFlight -= 1
        if policyOperationsInFlight == 0 { policyOperationsSince = nil }
    }

    /// What a registration step does when the policy no longer wants the item.
    private enum RegistrationMode {
        /// Registers or unregisters, as the policy says when the step runs.
        case apply
        /// A health pass's hand-over: registers when still wanted, otherwise does nothing. The
        /// item read as unregistered, so removal is the apply a policy change queues.
        case registerIfWanted
    }

    /// Every registration step is queued here and runs after the one before it, never beside
    /// it: register and unregister are calls into one Login Items service, and an apply that
    /// overlapped a hand-over could leave the item registered after automation was turned off.
    /// Returns the queued step; the caller awaits it or lets it run.
    private func queueRegistration(_ mode: RegistrationMode) -> Task<Void, Never> {
        // shortcut: a registration call that never returns holds later steps until relaunch;
        // callers stop waiting for it (`applyAutomationPolicy`), the queue does not skip it.
        let previous = tickerQueue
        let step = Task { @MainActor [self] in
            await previous?.value
            await alignTicker(mode)
        }
        tickerQueue = step
        return step
    }

    /// True when `step` finished within `seconds`; false when the limit ran out or the caller
    /// was cancelled first. The step keeps running either way: the wait is what is bounded.
    nonisolated static func finished(
        _ step: Task<Void, Never>, within seconds: TimeInterval
    ) async -> Bool {
        let (outcomes, feed) = AsyncStream.makeStream(
            of: Bool.self, bufferingPolicy: .bufferingOldest(1))
        Task {
            await step.value
            feed.yield(true)
        }
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            feed.yield(false)
        }
        defer { timer.cancel() }
        // The first outcome wins; a cancelled caller ends the loop with none.
        for await outcome in outcomes { return outcome }
        return false
    }

    /// The registration step: registers the background item when the policy and the schedule
    /// store want it (read here, next to the call, not when the step was queued: it may have
    /// waited behind a slow one) and the user has not turned it off in Login Items, unregisters
    /// it otherwise, and publishes the status read after. Reached only through
    /// `queueRegistration`, which `applyAutomationPolicy` and the health pass's hand-over
    /// share, so neither has its own copy. A throw is logged, not rethrown: the status read
    /// says what is left, and either way the step has acted on what it was asked. It does not
    /// look at demo mode: a step queued while live is the live apply's, and skipping its
    /// unregister would leave an item nothing removes later.
    private func alignTicker(_ mode: RegistrationMode) async {
        let registrar = tickerRegistrar
        let moves = otherCopyMoves
        // register/unregister and the status read are blocking XPC calls into
        // the Login Items service — never on the main actor.
        let outcome = await Task.detached(priority: .utility) {
            () -> (status: TickerStatus, wants: Bool, acted: Bool, settled: Bool) in
            // Unknown (the store cannot be read): leave the item as it is, and report no step
            // taken, so the hand-over still registers once the file reads again.
            guard let wants = Self.currentWantsTicker() else {
                return (registrar.status, false, false, false)
            }
            // Read here, next to the call: the user's choice in Login Items is never registered
            // over, whoever asks (as `bootstrapTickerHeadless`).
            let before = registrar.status
            do {
                if wants {
                    if before != .requiresApproval { try registrar.registerNoting() }
                } else if mode == .apply {
                    // First: the call throws for an item that is not registered. Left set, a
                    // later command-line run would take it for an unfinished move and register
                    // the item again.
                    AppSupport.defaults.removeObject(forKey: RenameUpgrade.pendingKey)
                    try registrar.unregister()
                }
            } catch {
                AppLogger.schedule.error(
                    """
                    ticker \(wants ? "register" : "unregister", privacy: .public) failed: \
                    \(error.englishDescription, privacy: .private)
                    """
                )
            }
            let after = registrar.status
            // Nothing is owed for a removed copy once the item is made anew from this app:
            // `register()` alone does not move one already registered. With automation off,
            // once the item reads as not registered, there is nothing to move; `.unavailable`
            // is not that reading (outside its bundle the app does not ask).
            let settled = wants
                ? before == .notRegistered && after == .enabled
                : mode == .apply && after == .notRegistered
            return (after, wants, wants || mode == .apply, settled)
        }.value
        tickerStatus = outcome.status
        if outcome.acted { appliedWantsTicker = outcome.wants }
        // A copy removed while this ran is newer than what it read.
        if outcome.settled, moves == otherCopyMoves { copyAwaitingTickerMove = nil }
    }

    /// A pass that finds the item unregistered, wanted, and not acted on by any registration
    /// since this process started has read a state nothing has had the chance to change yet:
    /// a launch whose apply is still queued behind slower work, a policy written whose apply
    /// was cancelled, leaving demo mode (which never applies). It queues the registration and
    /// returns at once, without waiting for it, so a registration that never answers cannot
    /// stop the periodic re-check that awaits this pass; the caller stops, and the pass that
    /// follows the registration clears the banner or reports an item that is still off,
    /// publishes, notifies and reads the freshness once. Only an unregistered item:
    /// `requiresApproval` is the user's choice in Login Items, a real "off" that is reported
    /// at once and never registered over (as `bootstrapTickerHeadless`). Returns whether it
    /// handed over.
    private func registerTickerIfNothingHasActed(wanted: Bool, status: TickerStatus) -> Bool {
        guard wanted, status == .notRegistered, !appliedWantsTicker,
              policyOperationsInFlight == 0, !demoMode else { return false }
        beginTickerOperation()
        let registration = queueRegistration(.registerIfWanted)
        Task { @MainActor [self] in
            await registration.value
            endTickerOperation()
            // The clock is read again, and the freshness was read by the pass that handed over.
            await refreshAutomationHealth(readsFreshness: false)
        }
        return true
    }

    // MARK: - Dead-man switch compute

    /// Scan the JRC LaunchAgents, evaluate the overdue/failing model, publish the
    /// issues to the shared health model, and (once per day) post an overdue
    /// webhook digest when `notify:` is usable. No-op in demo mode. Cheap enough
    /// to call on every reconcile / launch. `readsFreshness: false` is for the pass that
    /// follows a hand-over, whose first pass already read it.
    func refreshAutomationHealth(now: Date = Date(), readsFreshness: Bool = true) async {
        // Counted before the demo check, so a request made in demo mode also overtakes a read
        // still running for the live profile.
        healthRequests += 1
        let request = healthRequests
        guard !demoMode else {
            AutomationHealthModel.shared.issues = []
            // Demo mode starts the watch over, as a sleep does.
            AutomationHealthModel.shared.tickerWatch = TickerSilenceWatch()
            AutomationHealthModel.shared.tickerLook?.cancel()
            AutomationHealthModel.shared.tickerLook = nil
            AutomationHealthModel.shared.evaluatedProfile = nil
            AutomationHealthModel.shared.nextScheduledRun = nil
            splitCollectRows = []
            return
        }
        let profile = self.profile
        let schedules = self.schedules
        let registrar = tickerRegistrar
        // Scan + evaluate off the main actor; the schedule reads are file I/O
        // and the registrar's status is a blocking XPC call. The status is read
        // HERE rather than reused from the stored property: this runs at launch,
        // on foreground, and after every policy change, so re-approving the
        // background item under Login Items clears the banner on the next
        // foreground pass instead of only after a relaunch. Scope to THIS
        // profile's agents plus the global managed (isMulti) agents so a
        // DIFFERENT profile's hand-built schedule can't bleed onto this Overview.
        typealias HealthPass = (
            status: TickerStatus, issues: [AutomationHealthIssue],
            lastRuns: [String: RunHistoryService.RunSummary], tickState: TickState,
            nextRun: Date?, nextFires: [String: Date?], covered: Bool, wantsTicker: Bool,
            storeUnreadable: String?, ticker: TickerEvidence)
        let readLimit = loginItemsReadLimit
        let evaluated = await Task.detached(priority: .utility) { () -> HealthPass? in
            // The Login Items service has no timeout: a read that never answers must not hold
            // this pass, the apply that awaits it or the launch catch-up. A pass that did not
            // read the status publishes nothing, so an item it could not read is not reported
            // as off; the next pass reads it again.
            guard let status = LoginItemsCall.run(within: readLimit, { registrar.status }) else {
                return nil
            }
            // With nothing scheduled an unregistered ticker is not a fault.
            let policy = AutomationPolicy.current()
            // An unreadable store lists nothing here and wants nothing: no `.tickerDisabled`
            // and no hand-over registration come from a file nobody could read. The banner
            // says so, and `scheduleCoveredIfKnown` keeps the screens from reading it as empty.
            let stored: [ScheduleRecord]
            let storeUnreadable: String?
            switch Result(catching: { try ScheduleStore().read() }) {
            case .success(let records):
                stored = records
                storeUnreadable = nil
            case .failure(let error):
                AppLogger.schedule.error("\(error.englishDescription, privacy: .private)")
                stored = []
                storeUnreadable = error.localizedDescription
            }
            let wantsTicker = Self.wantsTicker(policy: policy, hasHandBuilt: !stored.isEmpty)
            let tickState = TickState.load()
            let evidence = TickerEvidence(
                state: TickerWakeCheck.readState(),
                storeModified: (try? FileManager.default.attributesOfItem(
                    atPath: ScheduleStore.defaultURL.path))?[.modificationDate] as? Date,
                blocked: TickLock.latestBlocked(), registered: TickerWakeCheck.registeredAt(),
                bundled: SMAppServiceRegistrar.isBundled(),
                unwritable: TickerWakeCheck.unwritableFile())
            let every = LaunchAgentService.healthInputs(
                schedules: schedules, statusProfile: profile, now: now, tickState: tickState)
            let inputs = LaunchAgentService.filterHealthInputs(every, forProfile: profile)
            return (status: status,
                    issues: AutomationHealth.evaluate(
                        inputs: inputs, tickerStatus: status, wantsTicker: wantsTicker,
                        lockHeld: TickLock(url: TickLock.defaultURL).isHeldByAnotherLiveProcess(),
                        now: now),
                    lastRuns: RunHistoryService.newestFinishedRuns(profile: profile),
                    tickState: tickState,
                    nextRun: Self.nextScheduledRun(inputs),
                    nextFires: Self.nextFires(every),
                    covered: scheduleCovered(
                        hasAgent: hasRunnableSchedule(stored, profile: profile),
                        policyIsManaged: policy.isManaged,
                        excluded: policy.excludedWorkspaces.contains(profile)),
                    wantsTicker: wantsTicker, storeUnreadable: storeUnreadable, ticker: evidence)
        }.value
        guard let evaluated else {
            AppLogger.schedule.notice("health pass stopped waiting for the Login Items status")
            if readsFreshness { await refreshDataFreshness() }
            return
        }
        // A later request or a profile switch overtook this read: what it found is for
        // something else, and the newer request publishes its own. The foreground and periodic
        // checks remediate on what is published once this returns, and the newer pass has not
        // published its freshness yet, so this call reads it for them.
        guard request == healthRequests, profile == self.profile else {
            if readsFreshness { await refreshDataFreshness() }
            return
        }
        tickerStatus = evaluated.status
        self.schedules = Self.withLastRuns(
            self.schedules, evaluated.lastRuns, splitDay: evaluated.tickState.splitDay,
            workspace: profile, now: now, nextFires: evaluated.nextFires)
        splitCollectRows = SplitCollectRow.rows(
            state: evaluated.tickState, schedules: self.schedules, workspace: profile, now: now)
        // While this process holds the tick lock, and until the wake it turned away has had
        // its turn, a schedule that came due is waiting, not missed; while a tick holds it,
        // the schedule is running. Neither the banner nor the digest calls it overdue.
        let waiting = CLIBridge.tickLockHeldRecently(now: now) || CLIBridge.tickLockHeldElsewhere()
        var issues = waiting
            ? evaluated.issues.filter { $0.kind != .overdue }
            : evaluated.issues
        issues += watchedTickerIssue(
            evaluated.ticker, status: evaluated.status, wanted: evaluated.wantsTicker, now: now)
        AutomationHealthModel.shared.issues = issues
        AutomationHealthModel.shared.nextScheduledRun = evaluated.nextRun
        AutomationHealthModel.shared.scheduleCovered = evaluated.covered
        AutomationHealthModel.shared.scheduleStoreUnreadable = evaluated.storeUnreadable
        AutomationHealthModel.shared.evaluatedProfile = profile

        // No await between the overtaken guard above and the hold in `maybeNotifyOverdue`: a
        // registration that answered in between would leave this pass holding a reading of
        // "off" that the apply has just corrected, and the card it sends cannot be withdrawn.
        if registerTickerIfNothingHasActed(
            wanted: evaluated.wantsTicker, status: evaluated.status) {
            // The foreground and periodic checks remediate on what a pass leaves published, and
            // this one hands the rest to the pass that follows the registration.
            await refreshDataFreshness()
            return
        }
        await maybeNotifyOverdue(issues: issues, profile: profile)
        if readsFreshness { await refreshDataFreshness() }
    }

    /// The silent-item issue, once the window has watched the silence long enough, and one more
    /// pass queued for the end of a watch: the next timed pass can be half an hour off.
    private func watchedTickerIssue(
        _ evidence: TickerEvidence, status: TickerStatus, wanted: Bool, now: Date
    ) -> [AutomationHealthIssue] {
        // A harness run registers nothing, so it has nothing to say about this Mac's item.
        if tickerRegistrar is SMAppServiceRegistrar, WorkspaceRootStore.isIsolatedTestRun() {
            return []
        }
        let model = AutomationHealthModel.shared
        let verdict = TickerWakeCheck.verdict(
            status: status, state: evidence.state, storeModified: evidence.storeModified,
            now: now, blocked: evidence.blocked, wantsTicker: wanted,
            registered: evidence.registered, lockHeld: CLIBridge.tickLockHeldElsewhere(),
            bundled: evidence.bundled, unwritable: evidence.unwritable)
        let watched = model.tickerWatch.observe(
            verdict,
            newest: TickerWakeCheck.newest(
                state: evidence.state, blocked: evidence.blocked,
                registered: evidence.registered, now: now))
        AppLogger.schedule.notice(
            "health pass: ticker \(status.rawValue, privacy: .public)")
        // One look a little after the first pass, and one at the end of each watch: the timed
        // passes are half an hour apart, and a fresh registration reads quiet.
        if watched.began || model.tickerLook == nil {
            let delay = Duration.seconds(TickerWakeCheck.staleAfter + 5)
            model.queueTickerLook(after: delay) { [weak self] in
                await self?.refreshAutomationHealth()
            }
        }
        // A turned-off item has its own issue, whatever its record says.
        guard status == .enabled || status == .unavailable else { return [] }
        return AutomationHealth.silentTicker(watched.verdict).map { [$0] } ?? []
    }

    /// Every schedule's next fire by label, over all workspaces' rows: the earliest of an
    /// enabled one the product guard lets run, as `nextScheduledRun` takes it, and nil for a
    /// disabled or refused one, so a row that stops qualifying loses its date. An enabled row
    /// with no fire that parses is left out, so it keeps the date its own plist gave it.
    nonisolated static func nextFires(
        _ inputs: [LaunchAgentService.ScheduleHealthInput]
    ) -> [String: Date?] {
        var fires: [String: Date?] = [:]
        for input in inputs {
            guard input.runs else {
                if fires[input.label] == nil { fires[input.label] = .some(nil) }
                continue
            }
            if let fire = input.nextFire {
                fires[input.label] = [fires[input.label] ?? nil, fire].compactMap { $0 }.min()
            }
        }
        return fires
    }

    /// The earliest next date over the enabled schedules the product guard lets run.
    nonisolated static func nextScheduledRun(
        _ inputs: [LaunchAgentService.ScheduleHealthInput]
    ) -> Date? {
        inputs.filter(\.runs).compactMap(\.nextFire).min()
    }

    /// Another Mac's live claim on a shared workspace, phrased for the operator; nil with none.
    nonisolated static func peerActivityText(
        profile: String, demoMode: Bool, now: Date = Date()
    ) -> String? {
        guard !demoMode,
              let claim = SharedWorkspace.readClaim(profile: profile),
              claim.host.id != SharedWorkspace.currentHost.id,
              !claim.isExpired(at: now) else { return nil }
        return L("\(claim.host.display) is running \(claim.operation) in this shared workspace \(Localization.approximateAge(until: claim.expiresAt)). Scheduled runs here wait for it; Refresh still works.")
    }

    /// Each schedule's placeholder last run and status replaced with its newest finished run in
    /// the active workspace's Run History, or In progress while `workspace` has an open split day
    /// on it that a failure does not stand behind. A schedule in `nextFires` also gets its next
    /// run, which a row built from the policy or the schedule file does not know, or a dash when
    /// the pass found none.
    nonisolated static func withLastRuns(
        _ schedules: [Schedule], _ runs: [String: RunHistoryService.RunSummary],
        splitDay: [String: SplitDay] = [:], workspace: String = "", now: Date = Date(),
        nextFires: [String: Date?] = [:]
    ) -> [Schedule] {
        schedules.map { schedule in
            guard let label = schedule.launchAgentLabel else { return schedule }
            var updated = schedule
            if let fire = nextFires[label] {
                updated.next = fire.map(FileDisplay.shortDate) ?? "—"
                updated.nextDate = fire
            }
            if let run = runs[label] {
                updated.last = FileDisplay.shortDate(run.date)
                updated.lastDate = run.date
                updated.lastStatus = run.status
            }
            let key = schedule.isMulti ? workspace : ""
            if let split = splitDay[label], split.isOpen(on: now), !split.failed,
               split.profiles[key] != nil, ![.fail, .partial].contains(updated.lastStatus) {
                updated.lastStatus = .inProgress
            }
            return updated
        }
    }

    // MARK: - Data freshness (per-kind)

    /// Current per-kind freshness issues. Reads the shared observable so any
    /// view referencing it re-renders on change.
    var dataFreshnessIssues: [DataFreshnessIssue] {
        AutomationHealthModel.shared.freshnessIssues
    }

    var isRemediatingFreshness: Bool {
        AutomationHealthModel.shared.isRemediating
    }

    /// Re-evaluate per-kind freshness for the active profile from the state
    /// files `ReportEngine.collect` writes, then publish to the shared model.
    ///
    /// Runs on the same chain as `refreshAutomationHealth` (launch, reconcile,
    /// foreground) so a kind that quietly stopped landing surfaces without the
    /// operator visiting the screen that reads it.
    func refreshDataFreshness() async {
        // Counted before the demo check, as in `refreshAutomationHealth`.
        freshnessRequests += 1
        let request = freshnessRequests
        guard !demoMode else {
            AutomationHealthModel.shared.freshnessIssues = []
            AutomationHealthModel.shared.sharedConfigKeys = []
            AutomationHealthModel.shared.sharedConfigUnreadable = nil
            AutomationHealthModel.shared.firstSightReviewKeys = []
            AutomationHealthModel.shared.automationFolderRefused = false
            AutomationHealthModel.shared.dataFolderRefusal = nil
            AutomationHealthModel.shared.attentionItems = []
            return
        }
        let profile = self.profile
        let sharedConfig = await Task.detached(priority: .utility) {
            Self.sharedConfigBanner(check: SharedConfigPin.check(profile: profile))
        }.value
        let folderRefused = await Task.detached(priority: .utility) {
            ProfileService.workspaceURL(for: profile).map(AutomationStateFile.isRefused) ?? false
        }.value
        let dataFolder = await Task.detached(priority: .utility) {
            CollectingSignals.refusal(for: profile)
        }.value
        // A workspace with no jamf-cli profile is skipped by every scheduled run, so its item is
        // shown whichever workspace is open, named, since nothing else would point at it.
        let listed = profiles
        let others = listed.map(\.name).filter { $0 != profile }
        let (attention, there) = await Task.detached(priority: .utility) {
            // Read from the backups kept, at each refresh: no run raises this item.
            let stale = BackupFreshness.items(open: profile, profiles: listed)
            let cannotRun = EnvironmentAttention.items(profiles: [profile] + others)
            let there = ([profile] + others).filter(EnvironmentAttention.folderIsThere)
            let open = AttentionLog.openItems(profile: profile) + stale + cannotRun
                + others.flatMap { other in
                AttentionLog.openItems(profile: other, code: .jamfCLIProfileMissing)
                    .map { item in
                        var named = item
                        named.message = "\(other): \(LShown(item.message))"
                        return named
                    }
            }
            return (open, there)
        }.value
        let jamfCLIVersion = self.jamfCLIVersion
        let resolveAuth = resolveAuthMethod
        let issues = await Task.detached(priority: .utility) {
            Self.evaluateFreshness(
                profile: profile, jamfCLIVersion: jamfCLIVersion, resolveAuth: resolveAuth)
        }.value
        // The banner's Collect now re-collects the tiers behind these issues, so an answer
        // for another profile, or one a newer request has replaced, must not land.
        guard request == freshnessRequests, profile == self.profile else { return }
        AutomationHealthModel.shared.freshnessIssues = issues
        AutomationHealthModel.shared.sharedConfigKeys = sharedConfig.held
        AutomationHealthModel.shared.sharedConfigUnreadable = sharedConfig.unreadable
        AutomationHealthModel.shared.sharedFolderUnlisted = sharedConfig.folderUnlisted
        AutomationHealthModel.shared.firstSightReviewKeys = sharedConfig.review
        AutomationHealthModel.shared.automationFolderRefused = folderRefused
        AutomationHealthModel.shared.dataFolderRefusal = dataFolder
        // With no list of logins, what an all-workspaces schedule covers is not known.
        if !listed.isEmpty {
            AttentionDismissals.forgetCleared(attention, profiles: there)
        }
        AutomationHealthModel.shared.attentionItems = AttentionItem.ordered(
            attention.filter { !AttentionDismissals.isDismissed($0) })
    }

    /// What the strip says about the shared config: the keys that wait for a Confirm, the keys
    /// waiting for a review and, when config.yaml cannot be read (every key then reads as
    /// changed), the reason in the app's language.
    nonisolated static func sharedConfigBanner(
        check: SharedConfigPin.Check
    ) -> (held: [String], review: [String], unreadable: String?, folderUnlisted: Bool) {
        let folderUnlisted = SharedConfigPin.folderUnlisted(check)
        let reason = folderUnlisted ? .folderNotListed : check.unreadableConfig
        let held = SharedConfigPin.Key.allCases.filter {
            check.isDrifted($0)
                || (folderUnlisted && SharedConfigPin.PathOverrides.keys.contains($0))
        }
        return (held: held.map(\.rawValue), review: check.review.map(\.key.rawValue),
                unreadable: reason.map { ConfigLoader.screenText(for: $0) },
                folderUnlisted: folderUnlisted)
    }

    /// The banner's Dismiss: hides `named`, the items it names, on this Mac until each is seen
    /// again. The "+N more" were not shown, so they stay and are named next.
    func dismissAttention(_ named: [AttentionItem]) {
        AttentionDismissals.dismiss(named)
        AutomationHealthModel.shared.attentionItems.removeAll {
            AttentionDismissals.isDismissed($0)
        }
    }

    /// Pure-ish freshness read: state dir → states → issues. `nonisolated` so
    /// the file reads happen off the main actor.
    nonisolated static func evaluateFreshness(
        profile: String,
        jamfCLIVersion: String? = nil,
        resolveAuth: (String) -> ProfileAuthMethod.Resolved? = {
            ProfileAuthMethod.resolve(profile: $0)
        },
        now: Date = Date()
    ) -> [DataFreshnessIssue] {
        guard ProfileService.isValid(profile),
              let stateDir = try? WorkspacePaths.stateDir(for: profile) else { return [] }
        let store = StateFileStore(directory: stateDir)
        // The Overview's heavy-tier prompt reads the same list.
        let kinds = expectedKinds(
            profile: profile, jamfCLIVersion: jamfCLIVersion, auth: resolveAuth(profile))
        // patch-release-dates walks the patch-status snapshot. With none it never runs and
        // records nothing, so it would read as never collected and keep the refresh tier in
        // hourly self-repair; patch-status itself is the source that reports.
        let patchStatusLanded = store.lastRun(report: "patch-status") != nil
        // An open scan round fills the two scan kinds over several days; they land when it ends.
        let scanInProgress = DeviceScanPasses.scanInProgress(store, now: now)
        let scanKinds: Set<String> = [ReportEngine.ddmDeviceStatusKind,
                                      ReportEngine.mdmCommandHealthKind]
        // The ADE walk reads today's instances snapshot the same way.
        let instancesLanded = store.lastRun(report: ReportEngine.enrollmentInstancesKind) != nil
        let states = store.collectionStates(for: kinds).filter {
            ($0.kind != ReportEngine.patchReleaseDatesKind || patchStatusLanded
                || $0.lastSuccess != nil || $0.consecutiveFailures > 0)
                && ($0.kind != ReportEngine.adeDevicesKind || instancesLanded
                    || $0.lastSuccess != nil || $0.consecutiveFailures > 0)
                && !(scanInProgress && scanKinds.contains($0.kind))
        }
        // "Has this workspace ever collected?" — without it every kind on a
        // brand-new workspace reports as never-landed.
        let hasCollectedBefore = states.contains { $0.lastSuccess != nil }
        return DataFreshnessHealth.evaluate(
            states: states, hasCollectedBefore: hasCollectedBefore, now: now
        )
    }

    /// Which kinds this profile is expected to collect, and so which may be
    /// reported as failing or stale.
    ///
    /// Five exclusions, all about not alarming on an absence that is intended:
    /// the Settings toggle makes the four per-device kinds deliberately absent
    /// (the false-alarm class `FreshnessChipRow` already guards), a Jamf Pro
    /// instance profile can never serve the Platform-only kinds, a
    /// tenant-level integration can never be granted `environmentLevelKinds`,
    /// `collect` never runs a kind listed in `jamf_cli.collect_skip`
    /// (`collectSkip` takes `ReportEngine.collectSkipKinds`' normalized set),
    /// and it skips a source the installed jamf-cli is too old for (`ReportEngine.minimumJamfCLI`:
    /// the dashboard, two Protect sources, the server-health and deployment sources; an
    /// unknown version counts as too old, as `collect` reads it).
    /// A workspace with Protect connected (`EnvironmentProfiles.protect`) also expects the
    /// `protect-*` kinds, and one with Jamf Security Cloud connected the `security-risk` kind.
    /// The Platform, tenant and skip-list rules apply regardless of the `.fail`
    /// counters on disk: a workspace that ran for months before the collect-side
    /// skip has a standing pile of them, and reading those back is exactly what
    /// kept the banner red.
    nonisolated static func expectedKinds(
        skipExpensive: Bool,
        authMethod: String?,
        tenantLevel: Bool = false,
        collectSkip: Set<String> = [],
        jamfCLIVersion: String? = nil,
        protectConnected: Bool = false,
        securityCloudConnected: Bool = false,
        platformUnavailable: Bool = false,
        skippedSides: Set<FleetSide> = [],
        workspaceAuthIsPlatform: Bool = false,
        advisory: Set<String> = [],
        optIn: Set<String> = [],
        platformRunsSeparately: Bool = false
    ) -> [String] {
        let skipsPlatform = ReportEngine.nonPlatformAuthMethod(authMethod) != nil
        let allows = { ReportEngine.jamfCLIAllows($0, installed: jamfCLIVersion) }
        let protect = (protectConnected
                ? DataFreshnessHealth.protectKinds.filter {
                    !collectSkip.contains($0) && allows($0)
                } : [])
            + (securityCloudConnected
                ? DataFreshnessHealth.securityCloudKinds.filter { !collectSkip.contains($0) } : [])
        return ReportEngine.knownCollectKinds.filter { kind in
            if skipExpensive, ReportEngine.expensivePerDeviceKinds.contains(kind) {
                return false
            }
            if !allows(kind) { return false }
            if tenantLevel, ReportEngine.environmentLevelKinds.contains(kind) {
                return false
            }
            if collectSkip.contains(kind) { return false }
            if kind == ReportEngine.platformAuditKind, !platformRunsSeparately { return false }
            if ReportEngine.serverHealthOptInKinds.contains(kind), !optIn.contains(kind) {
                return false
            }
            if ReportEngine.serverHealthKinds.contains(kind), workspaceAuthIsPlatform {
                return false
            }
            if advisory.contains(kind) { return false }
            if ReportEngine.skippedSide(of: kind, skipped: skippedSides) != nil { return false }
            let platformOut = platformUnavailable || skipsPlatform
            return !(platformOut && ReportEngine.platformOnlyKinds.contains(kind))
        } + protect
    }

    // MARK: - Manual collect

    /// The health strip's "Collect now". Force-collects the tiers behind the
    /// current freshness issues and re-evaluates, so the strip answers for the
    /// run that just happened instead of holding yesterday's verdict.
    ///
    /// Unlike `remediateStaleDataIfNeeded` this applies no hourly rate limit
    /// and no exit-2/exit-3/exit-8 exclusion: a person clicking has usually just
    /// fixed the credentials or the profile that made an automatic retry
    /// pointless, and the click must not be a silent no-op.
    func collectFailingNow() async {
        guard !demoMode else { return }
        guard canRefresh(profileSlug: profile) else {
            // Practically unreachable — freshness only evaluates for a valid
            // profile — but a button click must never be a silent no-op.
            toast = Toast(message: L("Collect is unavailable for this profile."), style: .info)
            return
        }
        let tiers = Self.manualCollectTiers(AutomationHealthModel.shared.freshnessIssues)
        AutomationHealthModel.shared.isRemediating = true
        defer { AutomationHealthModel.shared.isRemediating = false }
        // runTierRefresh owns the force-collect, the globalStatus line, the
        // completion toast, and (since 2.7.0) the freshness re-evaluation.
        await runTierRefresh(tiers)
    }

    /// Tiers for the manual collect: those behind the current issues, or every
    /// tier when there are none — the button is then a plain "collect
    /// everything", which is what a person clicking a health strip expects.
    nonisolated static func manualCollectTiers(
        _ issues: [DataFreshnessIssue]
    ) -> Set<CollectionTier> {
        let tiers = DataFreshnessHealth.tiersToRemediate(issues)
        return tiers.isEmpty ? Set(CollectionTier.allCases) : tiers
    }

    // MARK: - Self-remediation

    /// Marker for the automatic re-collect. `DayMarker` is a one-line string
    /// marker; stamping an HOUR key (`2026-08-25T14`) rather than a day key
    /// gives once-per-hour rate limiting with no new persistence code, and it
    /// survives relaunch — so quitting and reopening cannot be used (by an
    /// impatient operator or a crash loop) to hammer an on-prem server.
    private static let remediationMarker = DayMarker(name: "freshness-remediation")

    nonisolated static let hourKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH"
        return f
    }()

    /// Attempt one automatic re-collect of the tiers that have failing or
    /// stale kinds, then re-evaluate.
    ///
    /// Deliberately narrow:
    /// - only when the app is open and the operator can see the banner,
    /// - never alongside another collect (this process's or the tick's),
    /// - at most once an hour per profile,
    /// - only the tiers that actually have issues,
    /// - `force: false`, so the per-kind cadence filter collects exactly the
    ///   kinds that are behind and skips the healthy ones in the same tier.
    ///
    /// Returns true when a collect was attempted (not whether it fixed
    /// anything — the re-evaluation that follows is the real answer).
    @discardableResult
    func remediateStaleDataIfNeeded(
        collect: RemediationCollector = defaultRemediationCollector
    ) async -> Bool {
        guard !demoMode else { return false }
        let issues = AutomationHealthModel.shared.freshnessIssues
        guard !issues.isEmpty else { return false }
        let profile = self.profile
        guard ProfileService.isValid(profile), ProfileService.hasWorkspace(profile),
              let workspace = ProfileService.workspaceURL(for: profile) else { return false }
        // Stand down WITHOUT claiming the hour, so the next pass retries once
        // the running collect is done rather than an hour later.
        guard !automaticCollectMustWait(for: [profile]) else { return false }

        let hourKey = Self.hourKeyFormatter.string(from: Date())
        guard !Self.remediationMarker.isStamped(hourKey, in: workspace) else { return false }
        // Claim the hour BEFORE the await so a second foreground event during a
        // slow collect cannot start a parallel one.
        Self.remediationMarker.stamp(day: hourKey, in: workspace)

        // Kinds whose last failure cannot be fixed by retrying — a usage or credentials gate
        // (exit 2), rejected credentials (exit 3), a policy refusal (exit 8), or a permanent
        // recorded cause — are filtered before tier targeting, but left in `issues`/the banner
        // so the operator still sees them.
        let remediable = Self.excludingPermanentUsageFailures(issues, profile: profile)
        let tiers = DataFreshnessHealth.tiersToRemediate(remediable)
        AutomationHealthModel.shared.isRemediating = true
        defer { AutomationHealthModel.shared.isRemediating = false }
        beginCollect(for: profile, status: "re-collecting stale data · \(profile)")
        defer { endCollect(for: profile) }

        AppLogger.collect.notice(
            """
            Auto-remediating \(remediable.count, privacy: .public) stale/failing kind(s) \
            for \(profile, privacy: .private) — tiers \
            \(tiers.map(\.rawValue).sorted().joined(separator: ","), privacy: .public)
            """
        )
        if await Self.remediateOne(profile: profile, tiers: tiers, collect: collect) {
            // A collect or tick got in after the check above: nothing ran, so the hour stays
            // unclaimed and the next pass retries.
            Self.remediationMarker.clear(in: workspace)
            return false
        }
        await refreshDataFreshness()
        return true
    }

    /// The overlaps an automatic collect must yield to: (a) a collect or generate run already
    /// in progress in this process for one of `profiles`, (b) any other collect running in
    /// this process, since the bridge runs one at a time and would refuse this one after the
    /// hour or day was claimed, (c) a `--tick` process mid-run, which holds the tick lock.
    /// Logged, because a deferred pass otherwise looks identical to one that never fired.
    func automaticCollectMustWait(for profiles: [String]) -> Bool {
        if let busy = profiles.first(where: { isCollectInFlight(for: $0) }) {
            AppLogger.collect.info(
                """
                Automatic collect deferred: a collect is already running for \
                \(busy, privacy: .private)
                """
            )
            return true
        }
        if isAnyCollectInFlight {
            AppLogger.collect.info(
                "Automatic collect deferred: a collect is already running for another profile")
            return true
        }
        if CLIBridge.tickLockHeldElsewhere() {
            AppLogger.collect.info("Automatic collect deferred: the background tick holds the lock")
            return true
        }
        return false
    }

    /// Consecutive timed-out attempts after which self-remediation leaves a kind alone.
    nonisolated static let repeatedTimeoutsBeforeBackoff = 2

    /// Drop issues whose last failure makes retry pointless until someone changes the
    /// credential: `exitCodeUsage` (2, a usage or credentials gate), `exitCodeUnauthorized`
    /// (3, credentials the server rejected — an hourly retry only repeats the 401 until someone
    /// re-authenticates; not when its cause is an unreachable server), `exitCodeRefusedByPolicy` (8, outside the profile's API), or a
    /// permanent `FailureCause` — a rejected scope ID or unknown environment ID, an endpoint
    /// this connection does not serve, or a missing permission (spec §9.5). Only
    /// `tiersToRemediate`'s input narrows; the banner still shows every issue, and Collect now
    /// and the tick's same-day retries still reach an exit-3 kind after a re-authentication.
    nonisolated static func excludingPermanentUsageFailures(
        _ issues: [DataFreshnessIssue], profile: String
    ) -> [DataFreshnessIssue] {
        guard ProfileService.isValid(profile),
              let stateDir = try? WorkspacePaths.stateDir(for: profile) else { return issues }
        let store = StateFileStore(directory: stateDir)
        let permanent = issues.filter {
            lastFailureRepeatsOnRetry($0.snapshotKind, in: store, countingRepeatedTimeouts: true)
        }
        guard !permanent.isEmpty else { return issues }
        AppLogger.collect.notice(
            """
            Skipping remediation for \(permanent.count, privacy: .public) kind(s) whose last \
            failure cannot succeed on retry (usage gate, rejected credentials, policy refusal, \
            scope or permission): \
            \(permanent.map(\.snapshotKind).sorted().joined(separator: ","), privacy: .private)
            """
        )
        let skip = Set(permanent.map(\.snapshotKind))
        return issues.filter { !skip.contains($0.snapshotKind) }
    }

    /// The rule above for one kind: its last failure was exit 2, 3 or 8, or carries a
    /// permanent cause. The background item's same-day retry shares it with
    /// `countingUnauthorized: false`, so it still reaches an exit-3 kind once someone
    /// re-authenticates. Both also pass `countingRepeatedTimeouts`: a kind whose last
    /// `repeatedTimeoutsBeforeBackoff` failures all timed out would otherwise hold the tick
    /// lock for its whole limit on every retry. Collect now and the next day's run still try it.
    nonisolated static func lastFailureRepeatsOnRetry(
        _ kind: String, in store: StateFileStore, countingUnauthorized: Bool = true,
        countingRepeatedTimeouts: Bool = false
    ) -> Bool {
        let code = store.lastFailureExitCode(for: kind)
        if countingRepeatedTimeouts,
           store.consecutiveTimeouts(for: kind) >= repeatedTimeoutsBeforeBackoff {
            return true
        }
        return code == CLIBridge.exitCodeUsage
            || (countingUnauthorized && FailureCause.isRejectedSignIn(
                exitCode: code, cause: store.cause(for: kind)?.kind))
            || code == CLIBridge.exitCodeRefusedByPolicy
            || store.cause(for: kind)?.isPermanent == true
    }

    /// Per-tier collect closure used by `remediateOne`. Matches a one-tier
    /// slice of `CollectRouter.run`'s signature; tests inject a spy.
    typealias RemediationCollector = @Sendable (
        _ profile: String,
        _ tiers: Set<CollectionTier>,
        _ config: ReportConfig?
    ) async throws -> Void

    /// True when the collect was refused (`CLIBridgeError.isCollectRefusal`): another collect or
    /// the tick holds the lock. That is standing down, not a failure, and it stops the loop.
    @discardableResult
    nonisolated static func remediateOne(
        profile: String,
        tiers: Set<CollectionTier>,
        collect: RemediationCollector = defaultRemediationCollector
    ) async -> Bool {
        // An undecodable config.yaml would route a School profile as Jamf Pro: no collect.
        let config: ReportConfig?
        do { config = try routingConfig(profile: profile) } catch {
            AppLogger.collect.warning(
                "Auto-remediation skipped for \(profile, privacy: .private): config.yaml does not decode")
            return false
        }
        // One collect call PER TIER, never the full set at once: passing all
        // three tiers together equals CollectionTier.allCases, which trips
        // ReportEngine.collect's once-per-day FULL-collect guard and silently
        // no-ops the remediation.
        for tier in tiers.sorted(by: { $0.rawValue < $1.rawValue }) {
            do {
                try await collect(profile, [tier], config)
            } catch {
                if CLIBridgeError.isCollectRefusal(error) {
                    AppLogger.collect.info(
                        """
                        Auto-remediation stood down for \(profile, privacy: .private): \
                        \(error.englishDescription, privacy: .private)
                        """
                    )
                    return true
                }
                // A failed remediation is not silent: the failure counters advanced
                // inside collect, so the next evaluation reports a HIGHER count and
                // the banner escalates rather than resetting.
                AppLogger.collect.warning(
                    """
                    Auto-remediation collect failed for \(profile, privacy: .private) \
                    tier \(tier.rawValue, privacy: .public): \
                    \(error.englishDescription, privacy: .private)
                    """
                )
            }
        }
        return false
    }

    /// A refused profile (an unconfirmed Protect-only edit, another product's login) fails the
    /// same way every hour, so it stands down before a Run History record opens.
    nonisolated static func refusedBeforeAutomaticCollect(
        profile: String, config: ReportConfig?
    ) -> Bool {
        // Scheduled runs skip a workspace whose jamf-cli profile is gone; so does every
        // automatic collect, which would otherwise fail on the auth probe every hour.
        if ProfileAuthMethod.isAbsent(profile: profile) {
            AppLogger.collect.info(
                "Automatic collect stood down for \(profile, privacy: .private): no jamf-cli profile")
            return true
        }
        guard let refusal = CollectRouter.runRefusal(
            profile: profile, operation: "Automatic collect", config: config) else { return false }
        AppLogger.collect.info(
            "Automatic collect stood down for \(profile, privacy: .private): \(refusal, privacy: .private)")
        CollectRouter.sayUnreadablePin(ofRefused: profile, config: config)
        return true
    }

    /// Held like a GUI collect, so a tick cannot start beside this one.
    nonisolated static let defaultRemediationCollector: RemediationCollector = {
        profile, tiers, config in
        guard !WorkspaceStore.refusedBeforeAutomaticCollect(profile: profile, config: config) else { return }
        try await recordingAutomaticCollect(profile: profile) { onLine in
            _ = try await CLIBridge.holdingTickLock {
                try await CollectRouter.run(
                    workspace: try WorkspaceID(validating: profile),
                    tiers: tiers,
                    skipExpensive: false,
                    force: false,
                    config: config,
                    onLine: onLine
                )
            }
            return 0
        }
    }

    /// Records an automatic collect under the background refresh's Run History name. A collect
    /// that returns has exited 0; a failure is thrown.
    nonisolated private static func recordingAutomaticCollect(
        profile: String,
        _ run: @escaping @Sendable (@escaping @Sendable (CLIBridge.LogLine) -> Void)
            async throws -> Int32
    ) async throws {
        // Stops between sources like a scheduled run, so a manual refresh can take over.
        automaticCollectsRunning.withLock { $0 += 1 }
        defer { automaticCollectsRunning.withLock { $0 -= 1 } }
        _ = try await recordingCollect(
            profile: profile, label: appRefreshRunLabel, keep: keptAppRefreshRuns,
            honesty: CollectHonestyWatcher()
        ) { onLine in
            try await ReportEngine.stoppingBetweenSources(profile: profile) { try await run(onLine) }
        }
    }

    /// Self-repair, catch-up and background refresh collects running in this app now.
    nonisolated static let automaticCollectsRunning = Mutex(0)

    /// One-click "Run now" for a failing/overdue managed row on the
    /// Automation Health card. Spawns `Junco --tick --now <label>`
    /// (`TickRunner.spawnNow`) so the run records under its real label, under
    /// the same lock and recorder as a scheduled wake.
    /// Returns whether the spawn itself was accepted — NOT whether the
    /// collect/generate it triggers ultimately succeeds, since that
    /// finishes asynchronously.
    ///
    /// No dedicated re-eval timer here: `refreshAutomationHealth` already
    /// runs on the next reconcile, app-foreground (`willBecomeActive`), and
    /// manual reconcile, any of which will pick up the kicked-off job's
    /// status file once it finishes and clear the row.
    func runNowFromHealthRow(label: String) async -> Bool {
        // Queued counts as accepted: the marker is written and the next wake
        // consumes it, so the click did what the operator asked.
        let code = await TickRunner.spawnNow(label: label, wait: false)
        return code == 0 || code == TickRunner.queuedExitCode
    }

    /// Post ONE overdue digest per day (and one "Automation is off" card, on its own stamp)
    /// when any schedule is overdue AND the workspace's `notify:` webhook is usable. Reuses
    /// the attention-styled `sendFailed` path (an overdue run is a run-health failure). Skips
    /// entirely when the config can't be loaded or the webhook is off.
    private func maybeNotifyOverdue(issues: [AutomationHealthIssue], profile: String) async {
        let overdue = issues.filter { $0.kind == .overdue || $0.kind == .tickerDisabled }
        guard !overdue.isEmpty else { return }
        // The one place the app claims the day's card, so the one place to hold it back: a card
        // cannot be withdrawn, and its day stamp keeps a later, real one from going out. Only
        // the "Automation is off" card is held: a registration under way reads as "not
        // registered", and the pass that call (or the pass's own hand-over,
        // `registerTickerIfNothingHasActed`) ends with reports whatever it leaves; one still
        // silent after `policyOperationHoldLimit` is reported too. An overdue digest does not
        // read the item and goes out at once. (The tick's own digest, `HeadlessRun`, filters to
        // `.overdue` and never reads the ticker, so it cannot send the held card.)
        if overdue.contains(where: { $0.kind == .tickerDisabled }),
           policyOperationsInFlight > 0, let since = policyOperationsSince,
           Date().timeIntervalSince(since) < policyOperationHoldLimit {
            return
        }
        // A case variant is never active, but its webhook and stamp would be another spelling's.
        guard ProfileService.caseVariantWorkspace(of: profile) == nil,
              let notify = SharedConfigPin.effectiveNotify(
                Self.loadNotifyConfig(profile: profile), profile: profile),
              notify.isUsable,
              let workspace = ProfileService.workspaceURL(for: profile) else { return }
        // Persisted day marker (not an in-memory static): survives relaunch and
        // is visible to a headless process, so the digest fires at most once per
        // calendar day across both. The "Automation is off" card claims its own day: the tick
        // never sends it, and an overdue digest earlier in the day must not keep it back.
        let today = Self.dayKeyFormatter.string(from: Date())
        let tickerDisabled = overdue.contains { $0.kind == .tickerDisabled }
        let marker = DayMarker(name: tickerDisabled ? "ticker-off-notify" : "overdue-notify")
        guard !marker.isStamped(today, in: workspace) else { return }

        let facts = Self.overdueFacts(
            detail: notify.resolvedDetail, profile: profile, overdue: overdue
        )
        let title = tickerDisabled
            ? "Automation is off — background item disabled"
            : "Scheduled run overdue — \(overdue.count) schedule"
                + (overdue.count == 1 ? "" : "s")
        // The claim keeps a tick that wakes mid-send from posting the same card; the day is
        // stamped only after a confirmed send, so a failed post retries on the next pass.
        let failure = WebhookNotifier.DeliveryFailure()
        let outcome = await AttentionLog.recording(profile: profile) {
            let outcome = await marker.sendOnce(day: today, in: [workspace]) {
                await WebhookNotifier.sendFailed(
                    config: notify, title: title, facts: facts,
                    organization: WebhookNotifier.organization(profile: profile),
                    failure: failure)
            }
            ScheduledRunSignals.noteWebhook(outcome, failure: failure)
            return outcome
        }
        if outcome == .failed {
            let reason = failure.reason ?? "unknown"
            AppLogger.webhook.warning(
                "Overdue dead-man digest failed to send for \(profile, privacy: .private): \(reason, privacy: .private) — day not claimed, will retry (distinct from a routine run digest failure)"
            )
        }
    }

    /// Facts for the overdue dead-man digest. `full` mode lists each overdue
    /// schedule (owning profile + display name → expected-fire date) — the
    /// evaluation is fleet-wide, so each entry names its own profile rather
    /// than the one that happened to send the card; an `isMulti` entry is
    /// fleet-wide by construction and is labeled as such instead of
    /// attributed to any single profile. `minimal` collapses to a Profile
    /// fact plus a single count with no schedule names or dates — the
    /// digest becomes a doorbell for headless high-security deployments.
    nonisolated static func overdueFacts(
        detail: NotifyConfig.Detail,
        profile: String,
        overdue: [AutomationHealthIssue]
    ) -> [WebhookNotifier.Fact] {
        guard detail == .full else {
            let tickerFact: WebhookNotifier.Fact
            if overdue.contains(where: { $0.kind == .tickerDisabled }) {
                tickerFact = .init(label: "Automation", value: "background item disabled")
            } else {
                let word = overdue.count == 1 ? "schedule" : "schedules"
                tickerFact = .init(
                    label: "Overdue", value: "\(overdue.count) \(word) missed their run"
                )
            }
            return [
                .init(label: "Profile", value: profile),
                tickerFact,
            ]
        }
        return overdue.prefix(10).map { issue in
            if issue.kind == .tickerDisabled {
                return WebhookNotifier.Fact(
                    label: "Automation",
                    value: """
                        \(ProductName.display) is not allowed to run in the background — enable it \
                        under Login Items › Allow in the Background (Login Items may list it as \
                        \(ProductName.listedName))
                        """
                )
            }
            let name: String
            if issue.isMulti {
                // Fleet-wide by construction — same framing OverviewView uses
                // for its banner, so the two never disagree on wording.
                name = "Managed automation (all profiles) — \(fleetWideDisplayName(issue.displayName))"
            } else if !issue.profile.isEmpty {
                name = "\(issue.profile) — \(issue.displayName)"
            } else {
                name = issue.displayName
            }
            return WebhookNotifier.Fact(
                label: name,
                value: issue.expectedFire.map {
                    "expected \(ISO8601Time.string($0)); no run recorded"
                } ?? "no run recorded"
            )
        }
    }

    /// Strip a leading "Managed " from a managed agent's display name so the
    /// fleet-wide framing reads "Managed automation … — Backup …" rather than
    /// the redundant "… — Managed Backup …". Shared with `OverviewView`'s
    /// banner so the two surfaces can't drift on wording.
    nonisolated static func fleetWideDisplayName(_ displayName: String) -> String {
        displayName.hasPrefix("Managed ")
            ? String(displayName.dropFirst("Managed ".count))
            : displayName
    }

    /// The `notify:` block of a profile's config.yaml, for the webhook the overdue digest goes
    /// to. A display read, best-effort: nil when the workspace has no config or no block; a file
    /// the full decode rejects still gives its block (`NotifyConfigLoader.effective`), so the
    /// digest does not go silent on a typo elsewhere. Routing reads use `routingConfig`, which
    /// throws.
    nonisolated static func loadNotifyConfig(profile: String) -> NotifyConfig? {
        guard ProfileService.isValid(profile),
              let url = ProfileService.workspaceURL(for: profile)?
                .appendingPathComponent("config.yaml") else {
            return nil
        }
        return NotifyConfigLoader.effective(at: url)
    }

    // MARK: - Catch-up-on-wake

    /// One in-memory guard so the catch-up sweep runs at most once per calendar
    /// day per app run, no matter how often the app is focused. Across app
    /// relaunches the per-kind cadence filter in `ReportEngine.collect` is the
    /// real dedupe (this call's tiers are never the full set, so the
    /// once-per-day FULL-collect guard never applies here); this flag just
    /// avoids re-statting every profile on each `willBecomeActive`.
    @MainActor private static var lastCatchUpDay: String?

    private static let dayKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Per-profile catch-up collect closure. Tests inject a spy; production
    /// routes through `CollectRouter.run` with the daily-freshness tiers.
    typealias CatchUpCollector = @Sendable (
        _ profile: String,
        _ config: ReportConfig?
    ) async throws -> Void

    /// Backstop for laptops that slept through the scheduled freshness run:
    /// when managed freshness is on, collect today's daily-freshness snapshot
    /// (tiers refresh+inventory) for every non-excluded profile if it hasn't
    /// happened yet. Passes `force: false`, so the per-kind cadence filter in
    /// `ReportEngine.collect` no-ops a kind that already ran today.
    ///
    /// Called from app launch, `willBecomeActive` (Mac wake / app focus) and
    /// the periodic re-check. Runs off the main actor, sequentially per
    /// profile (mirroring `--multi-sequential`) so launch doesn't jank and
    /// on-prem isn't hit in parallel. Stands down — leaving the day unclaimed
    /// — while a collect is already running for a target or the tick holds
    /// its lock. Returns true when a catch-up was attempted.
    @discardableResult
    func catchUpCollectIfNeeded(
        policy: AutomationPolicy = AutomationPolicy.current(),
        now: Date = Date(),
        collect: CatchUpCollector = defaultCatchUpCollector
    ) async -> Bool {
        guard !demoMode else { return false }
        // Bail before any filesystem scan in the common unmanaged case, and on
        // repeat focuses once today's sweep has been claimed.
        guard policy.isManaged, policy.freshnessEnabled else { return false }
        let today = Self.dayKeyFormatter.string(from: now)
        guard Self.lastCatchUpDay != today else { return false }

        let discovered = ProfileService.discoverLocal()
        let runnable = ProfileService.runnableWorkspaces(discovered, excluding: [])
        let targets = Self.catchUpTargets(policy: policy, discovered: runnable.map(\.name))
        guard !targets.isEmpty, !automaticCollectMustWait(for: targets) else { return false }
        Self.lastCatchUpDay = today  // claim the day (no await before this) to prevent re-entry

        let status = "catching up daily data · \(targets.joined(separator: ", "))"
        // Every target is marked up front, so nothing else gets in between two of them, and
        // each mark ends as its own collect does: the open workspace's screens do not wait
        // for the rest.
        targets.forEach { beginCollect(for: $0, status: status) }
        var waiting = targets[...]
        defer { waiting.forEach { endCollect(for: $0) } }
        // Read once: a switch mid-pass does not change which workspace was open for it.
        let openProfile = profile
        for target in targets {
            let refused = await Self.catchUpOne(
                target, openProfile: openProfile, collect: collect)
            // A refusal (another collect or the tick got in after the check above) or a
            // cancel leaves the day unclaimed, so the next pass retries; profiles already
            // collected no-op on their cadence filter.
            if refused || Task.isCancelled {
                Self.lastCatchUpDay = nil
                return false
            }
            endCollect(for: waiting.removeFirst())
        }
        return true
    }

    /// Held like a GUI collect, so a tick cannot start beside this one.
    nonisolated static let defaultCatchUpCollector: CatchUpCollector = { profile, config in
        guard !WorkspaceStore.refusedBeforeAutomaticCollect(profile: profile, config: config) else { return }
        try await recordingAutomaticCollect(profile: profile) { onLine in
            _ = try await CLIBridge.holdingTickLock {
                try await CollectRouter.run(
                    workspace: try WorkspaceID(validating: profile),
                    tiers: [.refresh, .inventory],
                    skipExpensive: false,
                    force: false,  // per-kind cadence filter: no-op if this kind already ran today
                    config: config,
                    onLine: onLine
                )
            }
            return 0
        }
    }

    /// Profiles eligible for a catch-up collect: only when the policy manages
    /// freshness, minus excluded and invalid slugs. Pure — unit-tested.
    nonisolated static func catchUpTargets(
        policy: AutomationPolicy,
        discovered: [String]
    ) -> [String] {
        guard policy.isManaged, policy.freshnessEnabled else { return [] }
        let excluded = Set(policy.excludedWorkspaces)
        return discovered.filter { ProfileService.isValid($0) && !excluded.contains($0) }
    }

    nonisolated private static let catchUpHeldMarker = DayMarker(name: "catch-up-first-pin")

    /// Run History's record of a catch-up that did not run because no first pin is held, so the
    /// skip is not only a log line: one failed "Background refresh" record per workspace per
    /// local day (the catch-up claims its day in memory only, so a relaunch would repeat it).
    /// Fixed words, no path: the log is kept in the workspace folder, which can be shared
    /// storage. The day stamp stays on this Mac, as the failure cards' does: in the workspace it
    /// would be one stamp for every Mac that shares it, and a peer could plant one to silence
    /// this Mac's only visible notice. The stamp waits for the record's line to be written, so a
    /// record that could not be opened or written leaves no stamp and the next pass tries again.
    nonisolated private static func recordSkippedCatchUp(
        profile: String, cause: SharedConfigPin.AutomaticRunPin.NotHeld, now: Date
    ) {
        let day = SummaryJSONParser.dateFormatter.string(from: now)
        let stamps = AppSupport.directory()
            .appendingPathComponent("catch-up-held", isDirectory: true)
            .appendingPathComponent(ProfileName.labelComponent(profile), isDirectory: true)
        guard !catchUpHeldMarker.isStamped(day, in: stamps),
              let workspace = ProfileService.workspaceURL(for: profile),
              let recorder = ScheduledRunRecorder(
                workspace: workspace, label: appRefreshRunLabel, now: now) else { return }
        // After the record is open, sparing it: a workspace the recorder refused loses no log.
        if let logs = try? WorkspacePaths.runHistoryDir(for: profile) {
            ScheduledRunRecorder.pruneRunLogs(
                in: logs, keep: keptAppRefreshRuns - 1, label: appRefreshRunLabel,
                sparing: recorder.logURL)
        }
        let written = recorder.recordWritten(
            """
            [error] catch-up: not collected today: \(cause.summary). A shared workspace's \
            webhook and Protect login wait for a first look at its settings, so the daily \
            catch-up leaves it alone until that look is saved; it is tried again at the next \
            day's catch-up.
            """)
        recorder.finish(outcome: .failed, exitCode: 1)
        // Not the status file's existence: an earlier day's refresh left one, and nothing clears
        // it, so after the first day it would stamp a day whose record was never written.
        guard written else { return }
        catchUpHeldMarker.stamp(day: day, in: stamps)
    }

    /// True when the collect was refused, which is standing down rather than a failure.
    /// Internal for tests.
    nonisolated static func catchUpOne(
        _ profile: String, openProfile: String? = nil,
        appSupport: URL = AppSupport.directory(), now: Date = Date(),
        collect: CatchUpCollector
    ) async -> Bool {
        // The app picked this workspace, not a person: a first pin it writes is unattended. The
        // one the person has open keeps their own first sight, which the screen's check or this
        // collect writes, whichever comes first.
        if profile != openProfile,
           case .notHeld(let cause) = SharedConfigPin.pinForAutomaticRun(
               profile: profile, appSupport: appSupport) {
            AppLogger.collect.warning(
                """
                Catch-up skipped for \(profile, privacy: .private): no first pin is held \
                (\(cause.detail, privacy: .private)); the day's pass does not come back to it
                """
            )
            recordSkippedCatchUp(profile: profile, cause: cause, now: now)
            return false
        }
        // An undecodable config.yaml would route a School profile as Jamf Pro: no collect.
        let config: ReportConfig?
        do { config = try routingConfig(profile: profile) } catch {
            AppLogger.collect.warning(
                "Catch-up skipped for \(profile, privacy: .private): config.yaml does not decode")
            return false
        }
        do {
            try await collect(profile, config)
        } catch {
            if CLIBridgeError.isCollectRefusal(error) {
                AppLogger.collect.info(
                    """
                    Catch-up stood down for \(profile, privacy: .private): \
                    \(error.englishDescription, privacy: .private)
                    """
                )
                return true
            }
            AppLogger.cli.warning(
                "Catch-up collect failed for \(profile, privacy: .private): \(error.englishDescription, privacy: .private)"
            )
        }
        return false
    }
}
