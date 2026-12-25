import SwiftUI

/// What a host polls for the collecting line: another Mac's claim, whether a background run
/// holds the lock, and a clock that moves once a minute so the relative times stay current.
struct CollectingSignals: Equatable, Sendable {
    var peerText: String?
    var lockHeld = false
    var folderRefusal: WorkspacePaths.DataDirRefusal?
    var now = Date()
}

/// Reads `CollectingSignals` into the host's state once a minute, and schedule health once when
/// it has not been evaluated for this workspace. A modifier on the host's root, not on the line:
/// a line that draws nothing yet has no view to hang a task on.
private struct TracksCollecting: ViewModifier {
    @Binding var signals: CollectingSignals
    let enabled: Bool
    @Environment(WorkspaceStore.self) private var workspace

    func body(content: Content) -> some View {
        content.task(
            id: PeerActivityKey(profile: workspace.profile, demoMode: workspace.demoMode)
        ) {
            guard enabled else { return }
            await track(profile: workspace.profile, demoMode: workspace.demoMode)
        }
    }

    private func track(profile: String, demoMode: Bool) async {
        signals = CollectingSignals()
        // Before the health read, so the line never offers a collect and then takes it back.
        let first = await CollectingSignals.read(profile: profile, demoMode: demoMode)
        guard !Task.isCancelled else { return }
        signals = first
        if !demoMode, AutomationHealthModel.shared.evaluatedProfile != profile {
            await workspace.refreshAutomationHealth()
        }
        while !Task.isCancelled {
            let next = await CollectingSignals.read(profile: profile, demoMode: demoMode)
            guard !Task.isCancelled else { return }
            let wasHeld = signals.lockHeld
            signals = next
            if wasHeld, !next.lockHeld {
                // A run in another process ended: its summary and any schedule fault are new.
                workspace.noteBackgroundRunEnded(for: profile)
                await workspace.refreshAutomationHealth()
            }
            try? await Task.sleep(for: .seconds(60))
        }
    }
}

extension CollectingSignals {
    /// What the line reads from disk, off the main actor. Demo mode reads nothing.
    @MainActor
    static func read(profile: String, demoMode: Bool) async -> CollectingSignals {
        guard !demoMode else { return CollectingSignals() }
        let lock = CLIBridge.tickLock()
        async let peer = Task.detached {
            WorkspaceStore.peerActivityText(profile: profile, demoMode: false)
        }.value
        async let held = Task.detached { lock.isHeldByAnotherLiveProcess() }.value
        async let refusal = Task.detached { CollectingSignals.refusal(for: profile) }.value
        return await CollectingSignals(
            peerText: peer, lockHeld: held, folderRefusal: refusal, now: Date())
    }

    /// Why no collect can run: `jamf_cli.data_dir` is refused. Not logged, since it is polled;
    /// the screens' readers log it. A profile with no workspace is not a refusal.
    static func refusal(for profile: String) -> WorkspacePaths.DataDirRefusal? {
        do {
            _ = try WorkspacePaths.dataDir(for: profile)
            return nil
        } catch WorkspacePaths.PathError.invalidProfile {
            return nil
        } catch {
            return WorkspacePaths.dataDirRefusalKind(error)
        }
    }
}

extension View {
    /// `when` false polls nothing, for a host that draws the line only in one of its roles.
    func tracksCollecting(into signals: Binding<CollectingSignals>, when enabled: Bool = true)
        -> some View {
        modifier(TracksCollecting(signals: signals, enabled: enabled))
    }
}

/// The Overview's one line about collecting: what is happening or wrong first, then the facts
/// behind it. Draws nothing until what it would claim has been read.
struct CollectingLine: View {
    let health: OverviewHealth?
    let signals: CollectingSignals
    /// The host's own Collect now is running.
    var isCollecting = false
    let onCollect: () -> Void
    let navigate: (Tab) -> Void

    @Environment(WorkspaceStore.self) private var workspace
    @AppStorage("hiddenTabs") private var hiddenTabsRaw: String = ""

    var body: some View {
        if let status = CollectingStatus.build(inputs) {
            CollectingLineRow(
                status: status,
                help: health?.judgedDay == nil
                    ? nil : ProvenanceBadge.helpText(health?.summaries.last?.collectionSources),
                onCollect: onCollect, onOpenAutomation: { navigate(.schedules) })
        }
    }

    private var inputs: CollectingStatus.Inputs {
        let model = AutomationHealthModel.shared
        let visibility = workspace.tabVisibility(hiddenRaw: hiddenTabsRaw)
        return Self.inputs(
            health: health, signals: signals, profile: workspace.profile, demo: workspace.demoMode,
            collecting: workspace.isCollectInFlight(for: workspace.profile)
                || signals.lockHeld || isCollecting,
            evaluatedProfile: model.evaluatedProfile, issues: model.issues,
            scheduleCovered: model.scheduleCoveredIfKnown, nextDue: model.nextScheduledRun,
            canOpenAutomation: IssuesBlockText.reachable(
                .schedules, visibility: visibility, omit: []),
            doctorAvailable: visibility.isVisible(.audit))
    }

    /// Schedule health is another workspace's until it has been evaluated for this one; a
    /// positive claim ("on schedule") never rests on that, and nor does "no schedule" rest on a
    /// schedule list that could not be read (`scheduleCovered` nil).
    static func inputs(
        health: OverviewHealth?, signals: CollectingSignals, profile: String, demo: Bool,
        collecting: Bool, evaluatedProfile: String?, issues: [AutomationHealthIssue],
        scheduleCovered: Bool?, nextDue: Date?, canOpenAutomation: Bool,
        doctorAvailable: Bool = true
    ) -> CollectingStatus.Inputs {
        let own = evaluatedProfile == profile
        return CollectingStatus.Inputs(
            collecting: collecting, cacheSource: health?.cacheSource,
            issues: own ? issues : nil, scheduleCovered: own ? scheduleCovered : nil,
            summaryWrittenAt: health?.summaryWrittenAt,
            sources: health?.summaries.last?.collectionSources, nextDue: own ? nextDue : nil,
            peerText: signals.peerText, canOpenAutomation: canOpenAutomation, demo: demo,
            folderNotUsed: signals.folderRefusal.map {
                SourcesView.dataFolderNotUsedText($0, doctorAvailable: doctorAvailable)
            },
            now: signals.now)
    }
}

/// The line itself, from a finished status: text that wraps, and its actions beside it or, when
/// they would squeeze it, under it.
struct CollectingLineRow: View {
    let status: CollectingStatus
    var help: String?
    let onCollect: () -> Void
    let onOpenAutomation: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                leading
                Spacer(minLength: 8)
                actions
            }
            VStack(alignment: .leading, spacing: 6) {
                leading
                actions
            }
        }
        .onChange(of: status.changeKey) {
            AccessibilityNotification.Announcement(status.announcement).post()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
                .fill(tint.opacity(status.isWarning ? 0.08 : 0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
                        .strokeBorder(tint.opacity(status.isWarning ? 0.35 : 0.2), lineWidth: 0.5)))
    }

    private var tint: Color { status.isWarning ? Theme.Colors.warn : Theme.Colors.fgMuted }

    private var leading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(line)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(status.sentence)
                .detailPopover(help)
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            ForEach(status.actions, id: \.self) { action in
                switch action {
                case .collectNow:
                    PNPButton(title: L("Collect now"), icon: "arrow.down.circle", size: .sm, action: onCollect)
                        .help("Fetch live jamf-cli data for this profile now.")
                case .openAutomation:
                    PNPButton(title: L("Open Automation"), icon: "gearshape.2", size: .sm, action: onOpenAutomation)
                        .help("Review scheduled runs that are overdue or failing.")
                }
            }
        }
    }

    private var icon: String {
        switch status.lead {
        case .folderNotUsed: "folder.badge.questionmark"
        case .collectingNow: "arrow.triangle.2.circlepath"
        case .neverCollected: "tray"
        case .scheduleFault: "clock.badge.xmark"
        case .dataOld: "clock.badge.exclamationmark"
        case .noSchedule: "calendar"
        case .onSchedule: "checkmark.circle"
        }
    }

    /// The lead, a schedule fault behind it, then the facts in muted text, as one run of text.
    private var line: AttributedString {
        var text = styled(status.leadText, semibold: true, color: status.isWarning ? Theme.Colors.warn : Theme.Colors.fg)
        if let fault = status.fault {
            // The facts follow with their own separator, so a closing full stop is dropped.
            let shown = status.facts.isEmpty || !fault.hasSuffix(".") ? fault : String(fault.dropLast())
            text += styled(" · " + shown, color: Theme.Colors.warn)
        }
        if !status.facts.isEmpty {
            text += styled(" · " + status.facts.joined(separator: " · "), color: Theme.Text.tertiary(contrast))
        }
        return text
    }

    private func styled(_ string: String, semibold: Bool = false, color: Color) -> AttributedString {
        var text = AttributedString(string)
        text.font = semibold ? .footnote.weight(.semibold) : .footnote
        text.foregroundColor = color
        return text
    }
}

#if DEBUG
#Preview("Collecting line, worst case") {
    let issue = AutomationHealthIssue(
        label: "l", displayName: "Daily collect", kind: .overdue, isMulti: false,
        expectedFire: Date().addingTimeInterval(-86_400 * 2),
        lastRunFinishedAt: Date().addingTimeInterval(-86_400 * 5), lastRunExitCode: nil, reason: nil)
    let status = CollectingStatus.build(CollectingStatus.Inputs(
        collecting: true, cacheSource: .fresh, issues: [issue], scheduleCovered: true,
        summaryWrittenAt: Date().addingTimeInterval(-3600),
        sources: ["a": "cache", "b": "absent"], nextDue: Date().addingTimeInterval(86_400),
        peerText: "Another Mac is running collect in this shared workspace about 5 minutes from now.",
        now: Date()))
    return VStack(spacing: 12) {
        if let status { CollectingLineRow(status: status, help: nil, onCollect: {}, onOpenAutomation: {}) }
    }
    .padding(Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}

#Preview("Collecting line, refused data folder") {
    let fault = AutomationHealthIssue(
        label: "l", displayName: "Daily collect", kind: .overdue, isMulti: false,
        expectedFire: Date().addingTimeInterval(-86_400 * 2),
        lastRunFinishedAt: Date().addingTimeInterval(-86_400 * 5), lastRunExitCode: nil,
        reason: nil)
    let why = SourcesView.dataFolderNotUsedText(.folderNotUsed)
    let statuses = [[], [fault]].compactMap {
        CollectingStatus.build(CollectingStatus.Inputs(
            issues: $0, folderNotUsed: why, now: Date()))
    }
    return VStack(spacing: 12) {
        ForEach(Array(statuses.enumerated()), id: \.offset) {
            CollectingLineRow(status: $1, help: nil, onCollect: {}, onOpenAutomation: {})
        }
    }
    .padding(Theme.Metrics.pagePadH)
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
