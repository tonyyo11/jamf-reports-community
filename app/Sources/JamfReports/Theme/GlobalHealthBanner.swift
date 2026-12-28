import SwiftUI

/// App-wide health strip rendered above every screen in `ContentView.shell`.
///
/// The pre-2.8 signals were all local: the automation dead-man banner lived on
/// Overview, per-kind freshness chips lived on the screen that read that kind,
/// and a failed run was only visible on Run History. An operator working on
/// Patch Compliance had no way to learn that `security` had stopped landing 35
/// days ago. This strip is the one surface that follows them.
///
/// Ordering is worst-first: failing kinds (a known, reproducing error) above
/// what needs attention (a warning a run logged that the admin has to fix), above
/// stale kinds (a symptom), above schedule issues (which the existing Overview
/// banner and Automation card already cover in more detail).
struct GlobalHealthBanner: View {
    let freshnessIssues: [DataFreshnessIssue]
    let automationIssues: [AutomationHealthIssue]
    let isRemediating: Bool
    /// Shared-config keys waiting for a Confirm on this Mac (`SharedConfigPin`).
    var sharedConfigKeys: [String] = []
    /// Why config.yaml cannot be read, when that is why every key waits (nothing to confirm).
    var sharedConfigUnreadable: String?
    /// `sharedConfigUnreadable` is about the workspace's folder, not config.yaml, which reads.
    var sharedFolderUnlisted = false
    /// Shared-config keys this Mac took at first sight and uses now, waiting for one
    /// acknowledgement in Config Doctor.
    var firstSightReviewKeys: [String] = []
    /// The active workspace's `automation` folder is a link (`AutomationStateFile`).
    var automationFolderRefused = false
    /// Why schedules.json cannot be read, in the app's language; nil when it reads.
    var scheduleStoreUnreadable: String?
    /// Another copy of the app on this Mac, and whether it can start the scheduled runs.
    var otherCopy: RenameUpgrade.OtherCopyState?
    /// Opens the Automation screen, where the detail and the manual controls are.
    let onOpenAutomation: () -> Void
    /// Force-collects the tiers behind the freshness issues. Optional so a
    /// caller with no collect context keeps the informational banner.
    var onCollectNow: (() -> Void)?
    /// Opens Audit on its Config Doctor segment, where the Confirm button is.
    /// Given the workspace to open first, nil for the open one.
    var onOpenConfigDoctor: ((String?) -> Void)?
    /// Open attention items for the active profile, newest first (`AttentionLog`).
    var attentionItems: [AttentionItem] = []
    /// Opens Backups, where a Protect backup is run and its result shown.
    /// The workspace the item is about, nil for the open one.
    var onOpenBackups: ((String?) -> Void)?
    /// Opens Run History on the named log, or on the newest run for nil.
    var onOpenRunHistory: ((String?) -> Void)?
    /// Hides the attention items the banner names, which it is given, on this Mac until each is
    /// seen again.
    var onDismissAttention: (([AttentionItem]) -> Void)?

    var body: some View {
        if isRemediating {
            banner(
                icon: "arrow.triangle.2.circlepath",
                tone: .info,
                text: L("Re-collecting stale data…"),
                detail: nil,
                action: nil
            )
        } else if let headline = shownHeadline {
            banner(
                icon: headline.icon,
                tone: headline.tone,
                text: headline.text,
                detail: headline.detail,
                action: bannerAction(),
                onDismiss: Self.attentionLeads(
                    freshness: freshnessIssues, sharedConfig: sharedConfigKeys,
                    automationFolderRefused: automationFolderRefused,
                    scheduleStoreUnreadable: scheduleStoreUnreadable != nil,
                    attention: attentionItems, automation: automationIssues)
                    ? onDismissAttention.map { _ in dismissNamed } : nil
            )
        }
    }

    /// What the strip says now.
    var shownHeadline: Headline? {
        Self.headline(
            freshness: freshnessIssues, automation: automationIssues,
            sharedConfig: sharedConfigKeys, sharedConfigUnreadable: sharedConfigUnreadable,
            sharedFolderUnlisted: sharedFolderUnlisted,
            firstSightReview: firstSightReviewKeys,
            automationFolderRefused: automationFolderRefused,
            scheduleStoreUnreadable: scheduleStoreUnreadable, attention: attentionItems,
            otherCopy: otherCopy)
    }

    func dismissNamed() {
        onDismissAttention?(Array(attentionItems.prefix(Self.maxNamedKinds)))
    }

    /// `InlineBanner` renders one button, so the strip offers the action that
    /// resolves what it is complaining about rather than two competing ones.
    func bannerAction() -> InlineBannerAction {
        switch Self.primaryAction(
            freshness: freshnessIssues, canCollect: onCollectNow != nil,
            sharedConfig: sharedConfigKeys, firstSightReview: firstSightReviewKeys,
            automationFolderRefused: automationFolderRefused,
            scheduleStoreUnreadable: scheduleStoreUnreadable != nil, attention: attentionItems,
            automation: automationIssues
        ) {
        case .openBackups:
            return InlineBannerAction(
                label: PrimaryAction.openBackups.label,
                icon: "externaldrive",
                help: L("Run a backup and see what it kept"),
                handler: {
                    guard let onOpenBackups else { return onOpenAutomation() }
                    onOpenBackups(attentionItems.first?.profile)
                }
            )
        case .openRunHistory:
            let log = attentionItems.first?.runLog
            return InlineBannerAction(
                label: PrimaryAction.openRunHistory.label,
                icon: "list.bullet.rectangle",
                help: log == nil ? L("Open Run History") : L("Open the run that logged it"),
                handler: {
                    if let onOpenRunHistory { onOpenRunHistory(log) } else { onOpenAutomation() }
                }
            )
        case .openConfigDoctor:
            return InlineBannerAction(
                label: PrimaryAction.openConfigDoctor.label,
                icon: "stethoscope",
                help: L("Review what Config Doctor reports"),
                handler: {
                    guard let onOpenConfigDoctor else { return onOpenAutomation() }
                    onOpenConfigDoctor(Self.doctorWorkspace(
                        attention: attentionItems,
                        leads: Self.attentionLeads(
                            freshness: freshnessIssues, sharedConfig: sharedConfigKeys,
                            automationFolderRefused: automationFolderRefused,
                            scheduleStoreUnreadable: scheduleStoreUnreadable != nil,
                            attention: attentionItems, automation: automationIssues)))
                }
            )
        case .collectNow:
            return InlineBannerAction(
                label: PrimaryAction.collectNow.label,
                icon: "arrow.clockwise",
                help: L("Collect the data sources that are behind"),
                handler: onCollectNow ?? onOpenAutomation
            )
        case .openAutomation:
            return InlineBannerAction(
                label: PrimaryAction.openAutomation.label,
                icon: "gearshape.2",
                handler: onOpenAutomation
            )
        }
    }

    private func banner(
        icon: String,
        tone: InlineBannerTone,
        text: String,
        detail: String?,
        action: InlineBannerAction?,
        onDismiss: (() -> Void)? = nil
    ) -> some View {
        InlineBanner(icon: icon, tone: tone, action: action, onDismiss: onDismiss,
                     announcement: text) {
            VStack(alignment: .leading, spacing: 1) {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(tone.color)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Theme.Colors.fgMuted)
                }
            }
            // Combine the text only; the banner's action button stays its own element.
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    // MARK: - Pure action derivation

    enum PrimaryAction: Equatable {
        case collectNow
        case openAutomation
        case openConfigDoctor
        case openBackups
        case openRunHistory

        var label: String {
            switch self {
            case .openConfigDoctor: return L("Review")
            case .collectNow: return L("Collect now")
            case .openAutomation: return L("Open Automation")
            case .openBackups: return L("Open Backups")
            case .openRunHistory: return L("Open Run History")
            }
        }
    }

    /// A red strip whose only button opened a screen with no re-collect
    /// control was a dead end, so anything the operator can fix by collecting
    /// offers the collect. Schedule-only issues still route to Automation,
    /// which is where the fix for those lives.
    ///
    /// `nonisolated` for the same reason as `headline`.
    /// Whose Config Doctor the button opens, nil for the open workspace's: a "Needs attention" item
    /// can be another one's, and its rows are only there.
    nonisolated static func doctorWorkspace(attention: [AttentionItem], leads: Bool) -> String? {
        guard leads, let top = attention.first, top.code.destination == .configDoctor
        else { return nil }
        return top.profile
    }

    nonisolated static func primaryAction(
        freshness: [DataFreshnessIssue],
        canCollect: Bool,
        sharedConfig: [String] = [],
        firstSightReview: [String] = [],
        automationFolderRefused: Bool = false,
        scheduleStoreUnreadable: Bool = false,
        attention: [AttentionItem] = [],
        automation: [AutomationHealthIssue] = []
    ) -> PrimaryAction {
        // The Doctor-driven entries rank below failing kinds, so the button follows the headline.
        if !sharedConfig.isEmpty || automationFolderRefused,
           !freshness.contains(where: { $0.kind == .failing }) {
            return .openConfigDoctor
        }
        // Neither the schedule list nor a silent background item has a Doctor entry: Automation
        // is where schedules are seen.
        if scheduleStoreUnreadable || automation.contains(where: \.reportsSilentItem),
           sharedConfig.isEmpty, !automationFolderRefused,
           !freshness.contains(where: { $0.kind == .failing }) {
            return .openAutomation
        }
        if attentionLeads(
            freshness: freshness, sharedConfig: sharedConfig,
            automationFolderRefused: automationFolderRefused,
            scheduleStoreUnreadable: scheduleStoreUnreadable, attention: attention),
           let top = attention.first {
            switch top.code.destination {
            case .automation: return .openAutomation
            case .backups: return .openBackups
            case .configDoctor: return .openConfigDoctor
            case .runHistory: return .openRunHistory
            }
        }
        if reviewLeads(
            freshness: freshness, sharedConfig: sharedConfig, firstSightReview: firstSightReview,
            automationFolderRefused: automationFolderRefused,
            scheduleStoreUnreadable: scheduleStoreUnreadable, attention: attention,
            automation: automation) {
            return .openConfigDoctor
        }
        return (canCollect && !freshness.isEmpty) ? .collectNow : .openAutomation
    }

    /// Whether the "Needs attention" entry is the headline: below failing collects and the
    /// Doctor-driven entries, above stale data.
    nonisolated static func attentionLeads(
        freshness: [DataFreshnessIssue], sharedConfig: [String],
        automationFolderRefused: Bool, scheduleStoreUnreadable: Bool = false,
        attention: [AttentionItem], automation: [AutomationHealthIssue] = []
    ) -> Bool {
        !attention.isEmpty && sharedConfig.isEmpty && !automationFolderRefused
            && !scheduleStoreUnreadable && !freshness.contains { $0.kind == .failing }
            && !automation.contains(where: \.reportsSilentItem)
    }

    /// Whether the first-sight review is the headline: it ranks below every other entry, since
    /// the values it lists already work and a person answers it once. Any freshness issue (failing,
    /// stale or never collected), a held key, a linked automation folder, a "Needs attention"
    /// entry and any schedule issue outrank it.
    nonisolated static func reviewLeads(
        freshness: [DataFreshnessIssue], sharedConfig: [String], firstSightReview: [String],
        automationFolderRefused: Bool, scheduleStoreUnreadable: Bool = false,
        attention: [AttentionItem], automation: [AutomationHealthIssue] = []
    ) -> Bool {
        !firstSightReview.isEmpty && sharedConfig.isEmpty && !automationFolderRefused
            && !scheduleStoreUnreadable && attention.isEmpty && freshness.isEmpty
            // A linked-folder note is not in the headline, so it does not move the button.
            && automation.allSatisfy { $0.kind == .warning }
    }

    /// The held keys' detail line, with the values waiting for review counted beside them.
    nonisolated private static func heldDetail(named: String, reviews: Int) -> String {
        switch reviews {
        case 0: L("\(named) — background runs use safe values until you confirm")
        case 1: L("""
            \(named) — background runs use safe values until you confirm \
            · 1 value to review
            """)
        default: L("""
            \(named) — background runs use safe values until you confirm \
            · \(reviews) values to review
            """)
        }
    }

    // MARK: - Pure headline derivation

    struct Headline: Equatable {
        let icon: String
        let tone: InlineBannerTone
        let text: String
        let detail: String?
    }

    /// The names of up to three schedules; a lone failing one also says why: the reason it can
    /// never run, else the cause its run recorded (a rotated secret is a fix the admin can make).
    nonisolated private static func automationDetail(_ issues: [AutomationHealthIssue]) -> String {
        if issues.count == 1, let issue = issues.first, issue.kind == .failing,
           let why = issue.reason ?? issue.lastRunCause?.text(operation: L("Last run")) {
            return "\(issue.displayName) — \(why)"
        }
        return Localization.joinedNarrow(issues.prefix(3).map(\.displayName))
    }

    /// Once for both headlines.
    nonisolated private static var notAllowed: String {
        L("\(ProductName.display) is not allowed to run in the background")
    }

    /// One line summarising the worst thing currently wrong, plus a detail line
    /// naming the specific kinds. Returns nil when everything is healthy.
    ///
    /// Kinds never attempted on this workspace rank below genuinely stale ones
    /// and read as information, not alarm — but still above schedule issues,
    /// because any freshness issue is what makes the button "Collect now".
    ///
    /// `nonisolated` because `View` conformance MainActor-isolates statics on
    /// Swift 6.1, which would break nonisolated test callers.
    nonisolated static func headline(
        freshness: [DataFreshnessIssue],
        automation: [AutomationHealthIssue],
        sharedConfig: [String] = [],
        sharedConfigUnreadable: String? = nil,
        sharedFolderUnlisted: Bool = false,
        firstSightReview: [String] = [],
        automationFolderRefused: Bool = false,
        scheduleStoreUnreadable: String? = nil,
        attention: [AttentionItem] = [],
        otherCopy: RenameUpgrade.OtherCopyState? = nil
    ) -> Headline? {
        // A linked-folder note is neither a late run nor a failed one.
        let automation = automation.filter { $0.kind != .warning }
        let failing = freshness.filter { $0.kind == .failing }
        let stale = freshness.filter { $0.kind == .stale && !$0.neverCollected }
        let neverCollected = freshness.filter { $0.kind == .stale && $0.neverCollected }

        // A headline about something else must not hide that nothing is starting. Its own line:
        // not every detail above it ends with a full stop.
        let stopped = automation.first { $0.kind == .tickerDisabled || $0.kind == .tickerSilent }
        func andStopped(_ detail: String) -> String {
            stopped.map { "\(detail)\n\($0.rowDetail)" } ?? detail
        }
        if !failing.isEmpty {
            return Headline(
                icon: "exclamationmark.triangle.fill",
                tone: .danger,
                text: failing.count == 1
                    ? L("1 data source is failing to collect")
                    : L("\(failing.count) data sources are failing to collect"),
                detail: andStopped(L("\(kindList(failing)) — \(failingReason(failing))"))
            )
        }
        // Below failing collects, above everything else: a config.yaml that cannot be read stops
        // the runs that need it on this Mac (a scheduled run records the failure); the rest use
        // the safe value of each shared setting.
        if !sharedConfig.isEmpty, let sharedConfigUnreadable {
            return Headline(
                icon: "lock.trianglebadge.exclamationmark",
                tone: .warn,
                text: sharedFolderUnlisted
                    ? L("The workspace's folder cannot be listed")
                    : L("config.yaml could not be read"),
                detail: andStopped(sharedFolderUnlisted ? sharedConfigUnreadable : L("\(sharedConfigUnreadable) Until it reads, runs on this Mac that need it stop, and every shared setting uses its safe value."))
            )
        }
        if !sharedConfig.isEmpty {
            let named = withOverflow(
                Localization.joinedNarrow(Array(sharedConfig.prefix(maxNamedKinds))),
                extra: sharedConfig.count - min(sharedConfig.count, maxNamedKinds))
            return Headline(
                icon: "lock.trianglebadge.exclamationmark",
                tone: .warn,
                text: L("Shared config needs confirming on this Mac"),
                detail: andStopped(heldDetail(named: named, reviews: firstSightReview.count))
            )
        }
        if automationFolderRefused {
            return Headline(
                icon: "link",
                tone: .warn,
                text: L("The automation folder is a link"),
                detail: andStopped(L("Alert records are kept on this Mac; Run History is not written until the link is removed"))
            )
        }
        // Hand-built schedules do not run and the background item is left as it is until the
        // file reads: the same weight as a linked automation folder. It outranks "Automation is
        // off" (both open Automation), so that fact goes in the detail instead of waiting.
        if let scheduleStoreUnreadable {
            let off = stopped?.kind == .tickerDisabled
            let silent = stopped?.kind == .tickerSilent
            let notSetUp = stopped?.ticker == .notRegistered
            return Headline(
                icon: "calendar.badge.exclamationmark",
                tone: .warn,
                text: L("schedules.json could not be read"),
                detail: notSetUp ? andStopped(L("""
                    \(scheduleStoreUnreadable) Until it reads, hand-built schedules do not run.
                    """)) : off ? L("""
                    \(scheduleStoreUnreadable) Until it reads, hand-built schedules do not run, \
                    and \(ProductName.display) is not allowed to run in the background.
                    """) : silent ? L("""
                    \(scheduleStoreUnreadable) Until it reads, hand-built schedules do not run. \
                    Scheduled runs are not starting: restart this Mac, then open \
                    \(ProductName.display).
                    """) : L("""
                    \(scheduleStoreUnreadable) Until it reads, hand-built schedules do not run \
                    and the background item is left as it is.
                    """)
            )
        }
        // Nothing scheduled is starting: above what a past run logged.
        if let silent = automation.first(where: \.reportsSilentItem) {
            let verdict = silent.ticker ?? .silent
            let notSetUp = verdict == .notRegistered
            let uncheckable = silent.kind == .tickerUncheckable
            return Headline(
                icon: "calendar.badge.exclamationmark",
                tone: .warn,
                text: uncheckable ? L("Scheduled runs cannot be checked")
                    : notSetUp ? (verdict.detail ?? "") : L("Scheduled runs are not starting"),
                detail: uncheckable ? silent.rowDetail : (verdict.fix ?? "")
            )
        }
        // A warning a run logged that the admin has to fix: below what stops runs, above
        // stale data.
        if !attention.isEmpty {
            let named = withOverflow(
                oneLine(attention.prefix(maxNamedKinds).map { LShown($0.message) }),
                extra: attention.count - min(attention.count, maxNamedKinds))
            return Headline(
                icon: "exclamationmark.bubble",
                tone: .warn,
                text: attention.count == 1
                    ? L("1 thing needs attention") : L("\(attention.count) things need attention"),
                detail: named
            )
        }
        if !stale.isEmpty {
            return Headline(
                icon: "clock.badge.exclamationmark",
                tone: .warn,
                text: stale.count == 1
                    ? L("1 data source is far behind schedule")
                    : L("\(stale.count) data sources are far behind schedule"),
                detail: L("\(kindList(stale)) — a re-scan is needed")
            )
        }
        if !neverCollected.isEmpty {
            return Headline(
                icon: "clock",
                tone: .info,
                text: neverCollected.count == 1
                    ? L("1 data source is not collected yet")
                    : L("\(neverCollected.count) data sources are not collected yet"),
                detail: L("\(kindList(neverCollected)) — not attempted yet on this workspace")
            )
        }
        // A disabled background item is not a run that failed: nothing was allowed to run.
        if let off = automation.first(where: { $0.kind == .tickerDisabled }) {
            let notSetUp = off.ticker == .notRegistered ? off.ticker : nil
            return Headline(
                icon: "calendar.badge.exclamationmark",
                tone: .warn,
                text: notSetUp?.detail ?? L("Automation is off"),
                detail: notSetUp?.fix ?? notAllowed
            )
        }
        if !automation.isEmpty {
            let overdue = automation.filter { $0.kind == .overdue }.count
            let failed = automation.count - overdue
            let text: String
            if overdue > 0 {
                text = overdue == 1
                    ? L("1 scheduled run is overdue") : L("\(overdue) scheduled runs are overdue")
            } else {
                text = failed == 1
                    ? L("1 scheduled run is failing") : L("\(failed) scheduled runs are failing")
            }
            return Headline(
                icon: "calendar.badge.exclamationmark",
                tone: .warn,
                text: text,
                detail: automationDetail(automation)
            )
        }
        // Values this Mac took at first sight work now; the entry asks for one answer in Config
        // Doctor and ranks last: below everything that is failing, held, stale, logged, not
        // collected yet, or a schedule that is off, overdue or failing.
        if !firstSightReview.isEmpty {
            let named = withOverflow(
                Localization.joinedNarrow(Array(firstSightReview.prefix(maxNamedKinds))),
                extra: firstSightReview.count - min(firstSightReview.count, maxNamedKinds))
            return Headline(
                icon: "list.bullet.clipboard",
                tone: .info,
                text: L("Shared config values to review on this Mac"),
                detail: L("\(named) — in use now; review them in Config Doctor")
            )
        }
        // Ranks last: a copy this account cannot remove stays for good, so it never takes the
        // place of an entry that has something to do.
        if let otherCopy {
            return Headline(
                icon: "square.on.square",
                tone: .warn,
                text: L("Another copy of this app is on this Mac"),
                detail: otherCopy == .startsRuns
                    ? L("Scheduled runs can still be started by that copy")
                    : L("Both use one workspace and one background item")
            )
        }
        return nil
    }

    nonisolated private static func withOverflow(_ names: String, extra: Int) -> String {
        extra > 0 ? L("\(names) +\(extra) more") : names
    }

    /// The cause when every failing kind recorded the same one (spec §10.1), with the
    /// permission names for a missing permission; otherwise the general wording. `.other` is a
    /// shared cause only for a snapshot that could not be written; a plain "exit N" stays out.
    nonisolated static func failingReason(_ failing: [DataFreshnessIssue]) -> String {
        let causes = failing.compactMap(\.cause)
        guard causes.count == failing.count, let first = causes.first,
              first.kind != .other || first.isSnapshotNotWritten,
              causes.allSatisfy({
                  $0.kind == first.kind && $0.isSnapshotNotWritten == first.isSnapshotNotWritten
              }) else {
            return failing.count == 1
                ? L("data on screens using it is out of date")
                : L("data on screens using them is out of date")
        }
        guard first.kind == .missingPermission else { return first.label }
        var seen: Set<String> = []
        let names = causes.flatMap(\.names).filter { seen.insert($0).inserted }
        guard !names.isEmpty else { return first.label }
        let listed = withOverflow(
            names.prefix(maxNamedKinds).joined(separator: "; "),
            extra: names.count - min(names.count, maxNamedKinds))
        return L("missing permission: \(listed)")
    }

    /// How many kinds the detail line names before collapsing to "+N more".
    /// One constant, because the name list and the overflow count have to agree:
    /// duplicating the number let a mutation list every kind AND still claim
    /// "+2 more".
    nonisolated static let maxNamedKinds = 3

    /// The messages on one line. A sentence before another gives up its full stop to the ";".
    private nonisolated static func oneLine(_ messages: [String]) -> String {
        messages.joined(separator: "; ")
            .replacingOccurrences(of: ".; ", with: "; ").replacingOccurrences(of: "。; ", with: "; ")
    }

    /// Name at most `maxNamedKinds` kinds, then "+N more" — a fleet with twenty
    /// broken kinds must not push the banner into a wall of text.
    nonisolated private static func kindList(_ issues: [DataFreshnessIssue]) -> String {
        let named = issues.prefix(maxNamedKinds).map(\.snapshotKind)
        return withOverflow(
            Localization.joinedNarrow(Array(named)), extra: issues.count - named.count)
    }
}

#if DEBUG
#Preview("Another copy that starts nothing") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        otherCopy: .present, onOpenAutomation: {})
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Scheduled runs not starting, and a record that cannot be read") {
    VStack(spacing: 24) {
        ForEach([TickerWakeCheck.Verdict.silent, .notRegistered, .unreadable], id: \.self) {
            GlobalHealthBanner(
                freshnessIssues: [],
                automationIssues: AutomationHealth.silentTicker($0).map { [$0] } ?? [],
                isRemediating: false, onOpenAutomation: {})
        }
        // Another headline keeps the stopped item's sentence.
        GlobalHealthBanner(
            freshnessIssues: [],
            automationIssues: AutomationHealth.silentTicker(.silent).map { [$0] } ?? [],
            isRemediating: false, automationFolderRefused: true, onOpenAutomation: {})
    }
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("First-sight review waiting") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        firstSightReviewKeys: ["notify.url", "notify.detail", "branding.logo_path"],
        onOpenAutomation: {}, onOpenConfigDoctor: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// Five items name three and count two; after one Dismiss the two are named.
#Preview("Needs attention, five items, and the two after one Dismiss") {
    let five: [AttentionItem] = [
        .preview(
            .backupTimeUnread,
            BackupFreshness.timeUnreadMessage(profile: "meridian-prod", oldFile: false)),
        .preview(.webhookRejected, "webhook rejected (HTTP 404)"),
        .preview(.runLogNotWritten, "This run could not write its run log."),
        .preview(.schoolZeroDevices, "Jamf School returned 0 devices"),
        .preview(.jamfCLIProfileMissing, "jamf-cli has no profile for this workspace"),
    ]
    VStack(spacing: 24) {
        ForEach([five, Array(five.dropFirst(GlobalHealthBanner.maxNamedKinds))], id: \.count) {
            GlobalHealthBanner(
                freshnessIssues: [], automationIssues: [], isRemediating: false,
                onOpenAutomation: {}, attentionItems: $0, onDismissAttention: { _ in })
        }
    }
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Needs attention, Jamf Pro backup held back") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        onOpenAutomation: {},
        attentionItems: [.preview(.proBackupChoiceNeeded, ProBackup.unreadableChoiceMessage)])
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// A preview shows English, so the German catalog text stands in for its length.
#Preview("Needs attention, Jamf Pro backup held back, German text") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        onOpenAutomation: {},
        attentionItems: [.preview(
            .proBackupChoiceNeeded,
            "Jamf Pro-Backups werden zurückgehalten: config.yaml konnte nicht gelesen werden, "
                + "daher ist die Backup-Auswahl unbekannt. Datei reparieren oder Config Doctor "
                + "ausführen")])
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

private extension AttentionItem {
    static func preview(_ code: AttentionCode, _ message: String) -> AttentionItem {
        AttentionItem(
            code: code, message: message, firstSeen: Date(), lastSeen: Date(), count: 1,
            profile: "Acme", runLog: nil)
    }
}

#Preview("config.yaml could not be read") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        sharedConfigKeys: ["notify.url", "output.output_dir", "retention.mode"],
        sharedConfigUnreadable: ConfigLoader.screenText(
            for: ConfigLoader.LoadError.linked(
                URL(fileURLWithPath: "/workspace/config.yaml"), hard: false)),
        onOpenAutomation: {}, onOpenConfigDoctor: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// The longest reason, in German for its length (a preview shows English).
#Preview("config.yaml could not be read, German text") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        sharedConfigKeys: ["notify.url"],
        sharedConfigUnreadable: "config.yaml ist kein UTF-8-Text, oder dieser Mac durfte sie "
            + "nicht lesen; deshalb wurde sie nicht gelesen. Stellen Sie eine Kopie der Datei "
            + "wieder her, oder verwenden Sie in Konfiguration „Standardkonfiguration "
            + "wiederherstellen…“.",
        onOpenAutomation: {}, onOpenConfigDoctor: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

private extension AutomationHealthIssue {
    static func previewFailing(_ cause: RunFailureCause) -> AutomationHealthIssue {
        AutomationHealthIssue(
            label: "l", displayName: "Nightly collect", kind: .failing, expectedFire: nil,
            lastRunFinishedAt: Date().addingTimeInterval(-3600), lastRunExitCode: 1,
            lastRunCause: cause)
    }
}

/// A lone failing schedule names its cause: the rotated secret, and the longest sentence, which
/// wraps the way the other long detail lines do.
#Preview("One failing schedule, sign-in rejected") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [.previewFailing(.signInRejected)],
        isRemediating: false, onOpenAutomation: {})
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("One failing schedule, folder refused") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [.previewFailing(.folderRefused)],
        isRemediating: false, onOpenAutomation: {})
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("schedules.json could not be read") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        scheduleStoreUnreadable: ScheduleStore.ReadFailure(failure: nil).errorDescription,
        onOpenAutomation: {})
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("schedules.json could not be read, background item off") {
    GlobalHealthBanner(
        freshnessIssues: [],
        automationIssues: [
            AutomationHealthIssue(
                label: AutomationHealth.tickerLabel, displayName: "Background item disabled",
                kind: .tickerDisabled, isMulti: true, profile: "",
                expectedFire: nil, lastRunFinishedAt: nil)
        ],
        isRemediating: false,
        scheduleStoreUnreadable: ScheduleStore.ReadFailure(failure: nil).errorDescription,
        onOpenAutomation: {})
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// The longest reason, in German for its length (a preview shows English).
#Preview("schedules.json could not be read, German text") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        scheduleStoreUnreadable: "schedules.json ist größer, als die App liest, und wurde "
            + "deshalb nicht gelesen. Stellen Sie eine Kopie der Datei wieder her.",
        onOpenAutomation: {})
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Another copy that can start the runs") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        otherCopy: .startsRuns, onOpenAutomation: {})
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// Both at once: the stale data leads and keeps Collect now.
#Preview("A source far behind schedule, with another copy") {
    GlobalHealthBanner(
        freshnessIssues: [DataFreshnessIssue(
            snapshotKind: "patch-status", tier: .refresh, kind: .stale,
            lastSuccess: Date(timeIntervalSinceNow: -30 * 86_400), consecutiveFailures: 0,
            lastFailure: nil)],
        automationIssues: [], isRemediating: false,
        otherCopy: .startsRuns, onOpenAutomation: {}, onCollectNow: {})
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Held keys with a review waiting") {
    GlobalHealthBanner(
        freshnessIssues: [], automationIssues: [], isRemediating: false,
        sharedConfigKeys: ["notify.url"],
        firstSightReviewKeys: ["notify.detail", "branding.logo_path"],
        onOpenAutomation: {}, onOpenConfigDoctor: { _ in })
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
