import SwiftUI
import Synchronization
import Combine

// Thread-safe accumulator for streaming log lines from CLIBridge callbacks.
private final class LineBuffer: Sendable {
    private let stored = Mutex<[CLIBridge.LogLine]>([])
    func append(_ line: CLIBridge.LogLine) { stored.withLock { $0.append(line) } }
    var lines: [CLIBridge.LogLine] { stored.withLock { $0 } }
}

struct SchedulesView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var profileFilter: String = "All"
    @State private var isRunning = false
    /// How the last Run now ended, shown while the workspace it was started in is open.
    @State private var lastRun: ProfileSaveNote?
    private var lastRunMessage: String? { lastRun?.line(for: workspace.profile) }
    @State private var runLogLines: [CLIBridge.LogLine] = []
    @State private var showRunLog = false
    @State private var showNewSchedule = false
    @State private var newScheduleForm = ScheduleFormState()
    @State private var pendingDelete: Schedule? = nil
    @State private var showDeleteConfirm = false
    @State private var writeAlert = ScheduleWriteAlert()
    @State private var now = Date()
    // Empty until checked, so the note never promises a Run now the guard would refuse.
    @State private var runNowWorks: Set<Schedule.ID> = []
    /// What a wrapped cadence adds to its row. The table is sized from its rows, and
    /// `scheduleRowHeight` is a row whose cadence is one line.
    @State private var wrappedCadence: [Schedule.ID: CGFloat] = [:]
    private let countdownTick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    // Shared with AutomationView: flipping this on re-routes (via AutomationTab)
    // to the managed-policy editor, whose schedules the ticker derives from the
    // policy on its next wake.
    @AppStorage(AutomationPolicy.storageKey) private var automationPolicyRaw: String = ""
    /// The table's sort, kept per Mac as `<column>:asc|desc` (`TableSort`); "" is unsorted.
    @AppStorage("tableSort.schedules") private var sortRaw = ""

    @State private var query = ""
    @FocusState private var isSearchFocused: Bool

    private var filteredSchedules: [Schedule] {
        let scoped = profileFilter == "All"
            ? workspace.schedules
            : workspace.schedules.filter { $0.profile == profileFilter }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return scoped }
        return scoped.filter { Self.matches($0, trimmed) }
    }

    /// Accent- and case-blind, over the stored text and the line the screen shows.
    nonisolated static func matches(_ schedule: Schedule, _ query: String) -> Bool {
        [
            schedule.name, schedule.profile, schedule.schedule,
            schedule.plainLanguageSummary(), schedule.cadence, schedule.mode.rawValue,
        ].contains { $0.localizedStandardContains(query) }
    }

    private var sort: Binding<[TableSort<Schedule>]> {
        TableSort.binding(raw: $sortRaw, default: nil, columns: Self.sortColumns)
    }

    /// The table reads this copy. `filteredSchedules` keeps the stored order, which
    /// `nextUpSchedule` and the header counts read.
    private var sortedSchedules: [Schedule] {
        AppLogger.signpost("table-sort") {
            TableSort.sorted(
                filteredSchedules, by: sort.wrappedValue.first, value: Self.sortValue)
        }
    }

    /// The first click sorts in `order`: a run time opens soonest or latest first, as set here.
    private func token(_ column: Column, order: SortOrder = .forward) -> TableSort<Schedule> {
        TableSort(column: column.rawValue, order: order)
    }

    /// The header line over the rows shown: while a search or profile filter hides some, the
    /// enabled and profile counts are of those rows too.
    private var headerSubtitle: String {
        let shown = filteredSchedules
        return Self.subtitle(
            shown: shown.count, total: workspace.schedules.count,
            enabled: shown.filter(\.enabled).count, profiles: Set(shown.map(\.profile)).count,
            handBuiltUnreadable: workspace.handBuiltUnreadable != nil)
    }

    /// With `schedules.json` unreadable the managed schedules list and the hand-built ones are
    /// unknown: a count of what is listed would read as the whole list, so none is given.
    nonisolated static func subtitle(
        shown: Int, total: Int, enabled: Int, profiles: Int, handBuiltUnreadable: Bool
    ) -> String {
        if handBuiltUnreadable {
            return L("Hand-built schedules are not listed: schedules.json could not be read")
        }
        let across = profiles == 1
            ? L("across \(profiles) jamf-cli profile") : L("across \(profiles) jamf-cli profiles")
        return L("\(countPhrase(shown: shown, total: total)) · \(enabled) enabled · \(across)")
    }

    /// "2 of 6 schedules" while a search or profile filter hides some.
    nonisolated static func countPhrase(shown: Int, total: Int) -> String {
        if shown < total {
            return total == 1 ? L("\(shown) of 1 schedule") : L("\(shown) of \(total) schedules")
        }
        return total == 1 ? L("\(total) schedule") : L("\(total) schedules")
    }

    private struct TimeProblem: Identifiable {
        let id: Schedule.ID
        let line: String
    }

    /// Why nothing runs on its own, when the background item is off. Demo mode says nothing of
    /// this Mac.
    private var tickerOffNote: String? {
        guard !workspace.demoMode else { return nil }
        return tickerOffNoteText(
            policy: AutomationPolicy.parse(automationPolicyRaw),
            hasHandBuilt: !workspace.schedules.isEmpty,
            tickerStatus: workspace.tickerStatus, issues: workspace.automationHealthIssues)
    }

    private var unreadableTimes: [TimeProblem] {
        workspace.schedules.filter(\.enabled).compactMap { schedule in
            LaunchAgentService.unreadableTimeReason(
                schedule.schedule, label: schedule.launchAgentLabel,
                runNowWorks: runNowWorks.contains(schedule.id)
            ).map { reason in
                TimeProblem(id: schedule.id, line: "\(schedule.name): \(reason)")
            }
        }
    }

    /// Several warnings at once cut each other off, so the first banner says them all.
    private var spokenWarnings: String {
        ((tickerOffNote.map { [$0] } ?? []) + unreadableTimes.map(\.line))
            .joined(separator: " ")
    }

    var body: some View {
        PageScaffold(spacing: 14) {
            header
                .modifier(AppCopyNotices())
            // Demo mode leaves out what describes this Mac's automation: its
            // background item and its managed-automation policy.
            if let note = tickerOffNote {
                InlineBanner(
                    icon: "exclamationmark.triangle", tone: .danger,
                    action: .init(label: L("Open Login Items")) {
                        workspace.tickerRegistrar.openLoginItems()
                    },
                    announcement: spokenWarnings
                ) {
                    Text(note)
                        .font(.callout)
                }
            } else if !workspace.demoMode && workspace.tickerStatus == .unavailable,
                          !SMAppServiceRegistrar.isBundled() {
                InlineBanner(icon: "hammer", tone: .info) {
                    Text("Ticker unavailable in this build — schedules run only via `JamfReports --tick` until the app is installed.")
                        .font(.callout)
                }
            }
            if !workspace.demoMode {
                managedModeCard
            }
            profileFilterStrip
            // This is the Automation screen while Manage automation is off, so it says why.
            ForEach(unreadableTimes) { problem in
                InlineBanner(
                    icon: "exclamationmark.triangle", tone: .warn,
                    announcement: tickerOffNote == nil && problem.id == unreadableTimes.first?.id
                        ? spokenWarnings : nil
                ) {
                    Text(verbatim: problem.line).font(.callout)
                }
            }
            nextUpCallout
            SplitCollectCard()
            schedulesTable
            // Notifications apply to any scheduled run — hand-built or managed —
            // so unmanaged-mode operators get the same panel AutomationView shows,
            // rather than having to hand-edit config.yaml's `notify:` block.
            // Gated on !demoMode: unlike AutomationView (whose demo branch never
            // constructs this card at all), SchedulesView has no outer demo
            // wrapper, and the demo profile name is a syntactically valid
            // profile — an ungated card would write a real config.yaml to
            // ~/Jamf-Reports/<demo profile>/ on every toggle/keystroke.
            if !workspace.demoMode {
                NotificationsCard(profile: workspace.profile)
            }
            runModesExplainer
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Filter by name, profile, cadence, or mode")
        .searchFocused($isSearchFocused)
        .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in isSearchFocused = true }
        .sheet(isPresented: $showNewSchedule, onDismiss: { writeAlert.sheetClosed() }) {
            NewScheduleSheet(
                form: $newScheduleForm,
                profiles: workspace.profiles.map(\.name)
            ) { form in
                writeAlert.sheetBeginsClosing()
                showNewSchedule = false
                Task { await saveSchedule(form) }
            } onCancel: {
                showNewSchedule = false
            }
        }
        .confirmationDialog(
            "Delete \"\(pendingDelete?.name ?? "")\"?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Delete Schedule", role: .destructive) {
                if let s = pendingDelete { deleteSchedule(s) }
            }
        }
        .alert(
            writeAlert.shown?.title ?? "",
            isPresented: Binding(
                get: { writeAlert.shown != nil },
                set: { if !$0 { writeAlert.dismiss() } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(writeAlert.shown?.message ?? "")
        }
        .onReceive(countdownTick) { now = $0 }
        .task(id: workspace.schedules.map { "\($0.id) \($0.schedule) \($0.profile)" }) {
            let schedules = workspace.schedules
            let found = await Task.detached(priority: .utility) {
                LaunchAgentService.runNowStarts(schedules)
            }.value
            guard !Task.isCancelled else { return }
            runNowWorks = found
        }
    }

    // MARK: - Managed-mode switch

    /// The master "Manage automation" toggle, mirrored from AutomationView so the
    /// operator can switch from hand-built schedules to the managed policy without
    /// losing access to the switch. Flipping it on re-routes (AutomationTab); the
    /// managed schedules themselves are derived from the policy on every tick,
    /// so nothing is installed for them.
    private var managedModeCard: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Managed automation").font(.headline)
                    Text("Off — you manage these schedules yourself. Turn on to let the app keep every profile fresh and generate reports automatically, on one policy.")
                        .font(.footnote).foregroundStyle(Theme.Colors.fgMuted)
                }
                Spacer()
                Toggle(L("Managed automation"), isOn: managedModeBinding)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .disabled(workspace.demoMode)
            }
        }
    }

    // Re-parses AutomationPolicy per access; only read once (managedModeCard's
    // single Toggle) per body evaluation, so a @State hoist isn't warranted here.
    private var managedModeBinding: Binding<Bool> {
        Binding(
            get: { AutomationPolicy.parse(automationPolicyRaw).isManaged },
            set: { isOn in
                var policy = AutomationPolicy.parse(automationPolicyRaw)
                policy.isManaged = isOn
                automationPolicyRaw = policy.serialize()
            }
        )
    }

    // MARK: - Header

    private var header: some View {
        PageHeader(
            kicker: L("Background item · every 5 min"),
            title: L("Scheduled Runs"),
            subtitle: headerSubtitle,
            wrapsTrailing: true
        ) {
            WrappingRow {
                // A reload re-reads profiles and schedules, and in demo mode
                // put a chosen demo profile back to meridian-prod.
                PNPButton(title: L("Refresh"), icon: "arrow.clockwise") {
                    guard !workspace.demoMode else { return }
                    workspace.reloadFromDisk()
                }
                .disabled(workspace.demoMode)
                .help(workspace.demoMode
                      ? DemoData.liveOnlyHelp
                      : L("Re-read schedules from disk."))
                PNPButton(title: L("New schedule"), icon: "plus", style: .gold) {
                    newScheduleForm = ScheduleFormState(defaultProfile: workspace.profile)
                    showNewSchedule = true
                }
                .disabled(workspace.demoMode)
                .help(workspace.demoMode
                      ? DemoData.liveOnlyHelp
                      : L("Add a schedule the background item runs automatically."))
            }
        }
    }

    // MARK: - Profile filter strip

    /// "All · 3" and the per-profile pills count what is listed; with the hand-built schedules
    /// unknown they carry no count, since a 0 beside a profile would read as none scheduled.
    nonisolated static func allPillText(count: Int, handBuiltUnreadable: Bool) -> String {
        handBuiltUnreadable ? LShown("All") : L("All · \(count)")
    }

    nonisolated static func profilePillText(
        name: String, count: Int, handBuiltUnreadable: Bool
    ) -> String {
        handBuiltUnreadable ? name : "\(name) · \(count)"
    }

    nonisolated static func showAllLabel(count: Int, handBuiltUnreadable: Bool) -> String {
        if handBuiltUnreadable { return L("Show all profiles") }
        return count == 1
            ? L("Show all profiles, \(count) schedule") : L("Show all profiles, \(count) schedules")
    }

    nonisolated static func filterLabel(
        name: String, count: Int, handBuiltUnreadable: Bool
    ) -> String {
        if handBuiltUnreadable { return L("Filter by \(name)") }
        return count == 1
            ? L("Filter by \(name), \(count) schedule") : L("Filter by \(name), \(count) schedules")
    }

    private var profileFilterStrip: some View {
        let unreadable = workspace.handBuiltUnreadable != nil
        return HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Kicker(text: L("JAMF-CLI PROFILE"), isHeading: false).padding(.trailing, 4)
                    Button {
                        profileFilter = "All"
                    } label: {
                        Pill(
                            text: Self.allPillText(
                                count: workspace.schedules.count, handBuiltUnreadable: unreadable),
                            tone: profileFilter == "All" ? .gold : .muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.showAllLabel(
                        count: workspace.schedules.count, handBuiltUnreadable: unreadable))
                    ForEach(workspace.profiles) { p in
                        let count = workspace.schedules.filter { $0.profile == p.name }.count
                        Button {
                            profileFilter = p.name
                        } label: {
                            Pill(
                                text: Self.profilePillText(
                                    name: p.name, count: count, handBuiltUnreadable: unreadable),
                                tone: profileFilter == p.name ? .gold : .muted)
                                .opacity(count > 0 || unreadable ? 1 : 0.5)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Self.filterLabel(
                            name: p.name, count: count, handBuiltUnreadable: unreadable))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            PNPButton(title: L("Add profile"), icon: "plus", size: .sm) {
                NotificationCenter.default.post(
                    name: .navigateToTab,
                    object: nil,
                    userInfo: ["tab": Tab.settings.rawValue]
                )
            }
            .help("Add connections in Settings · Connections")
        }
    }

    // MARK: - Next-up callout

    /// "Now" for the countdown. Demo mode uses the demo's reference time: its
    /// fixed next runs ("Apr 27, 07:00") read against the real clock rolled
    /// into the following year.
    private var clockNow: Date { workspace.demoMode ? DemoData.referenceDate : now }

    /// The enabled schedule that runs soonest after now, or, with every date past (the health
    /// pass that sets them runs at launch, on foreground and after a change, so a date can pass
    /// before the next one), the earliest of those; else the first enabled one when no next run
    /// parses, as on a live Mac whose schedules list "—".
    private var nextUpSchedule: Schedule? { Self.nextUp(in: filteredSchedules, after: clockNow) }

    nonisolated static func nextUp(in schedules: [Schedule], after now: Date) -> Schedule? {
        let enabled = schedules.filter(\.enabled)
        let dated = enabled.compactMap { schedule in schedule.nextDate.map { (schedule, $0) } }
        let ahead = dated.filter { $0.1 > now }
        return (ahead.isEmpty ? dated : ahead).min { $0.1 < $1.1 }?.0
            ?? enabled.first ?? schedules.first
    }

    private var nextUpCallout: some View {
        let now = clockNow
        let next = nextUpSchedule
        let nextDate = next?.nextDate
        let progress = Self.intervalProgress(now: now, next: nextDate, last: next?.lastDate)
        return GlassPane(borderColor: Theme.Colors.gold.opacity(0.4)) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Theme.Colors.hairlineStrong, lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: CGFloat(progress))
                        .stroke(
                            LinearGradient(
                                colors: [Theme.Colors.gold, Theme.Colors.goldBright],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "clock")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Theme.Colors.goldBright)
                        .accessibilityHidden(true)
                }
                .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 2) {
                    Kicker(text: L("Next up"), tone: .gold, isHeading: false)
                    Text(next?.name ?? Self.noNextUpText(
                        handBuiltUnreadable: workspace.handBuiltUnreadable != nil))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    if let s = next {
                        Text(Self.nextUpLine(s)).font(Theme.Fonts.mono(11.5))
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Kicker(
                        text: nextDate == nil ? L("Awaiting schedule") : L("Runs in"),
                        tone: .gold, isHeading: false)
                    Text(Self.countdownString(now: now, next: nextDate))
                        .font(Theme.Fonts.mono(28, weight: .bold))
                        .foregroundStyle(Theme.Colors.goldBright)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }

                VStack(spacing: 6) {
                    PNPButton(
                        title: isRunning ? L("Running…") : L("Run now"),
                        icon: isRunning ? "hourglass" : "play.fill"
                    ) {
                        guard !isRunning else { return }
                        showRunLog = true
                        Task { await runNextScheduledNow() }
                    }
                    .disabled(workspace.demoMode || isRunning)
                    .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
                    if let msg = lastRunMessage {
                        Mono(text: msg, size: 10, color: Theme.Text.tertiary(contrast))
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                }
                .announces(lastRunMessage)
            }
        }
        .sheet(isPresented: $showRunLog) {
            runLogSheet
        }
    }

    /// "No schedules enabled" is a fact only when the list was read.
    nonisolated static func noNextUpText(handBuiltUnreadable: Bool) -> String {
        handBuiltUnreadable
            ? L("Hand-built schedules are not listed") : L("No schedules enabled")
    }

    nonisolated static func countdownString(
        now: Date, next: Date?, locale: Locale = Localization.languageLocale
    ) -> String {
        guard let next, next > now else { return "—" }
        return ScheduleCadenceText.remaining(
            seconds: Int(next.timeIntervalSince(now)), locale: locale)
    }

    nonisolated static func intervalProgress(now: Date, next: Date?, last: Date?) -> Double {
        guard let next else { return 0 }
        let start = last ?? next.addingTimeInterval(-86_400)
        let total = next.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        let elapsed = now.timeIntervalSince(start)
        return min(max(elapsed / total, 0), 1)
    }

    /// Live run-output console. Presented as a window-modal sheet (not a
    /// popover) so it does not light-dismiss on a stray click mid-run —
    /// `showRunLog` has no re-open path while `isRunning`, and the run is a
    /// detached task that keeps going regardless. Closed only via the ✕.
    private var runLogSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Mono(text: L("Live output"), size: 12, color: Theme.Colors.fg2)
                Spacer()
                if isRunning {
                    ProgressView().scaleEffect(0.6)
                        .accessibilityLabel("Schedule running")
                } else if let msg = lastRunMessage, let exitCode = Self.extractExitCode(from: msg) {
                    Pill(
                        text: L("EXIT \(exitCode)"),
                        tone: exitCode == 0 ? .teal : .danger,
                        icon: exitCode == 0 ? "checkmark" : "xmark"
                    )
                }
                Button {
                    let joined = runLogLines.map(\.text).joined(separator: "\n")
                    let profile = workspace.demoMode ? nil : workspace.profile
                    Task {
                        let (redacted, listed) = await Task.detached(priority: .userInitiated) {
                            LogRedactor.noticingGaps {
                                LogRedactor.redactedForSharing(joined, profile: profile)
                            }
                        }.value
                        SystemActions.copyToClipboard(redacted)
                        SystemActions.warnOfSharingGap(isListed: listed)
                    }
                } label: {
                    Image(systemName: "doc.on.doc").font(.system(size: 11))
                        .foregroundStyle(Theme.Colors.fgMuted)
                }
                .buttonStyle(.plain)
                .disabled(runLogLines.isEmpty)
                .accessibilityLabel("Copy all output")
                .help("Copy entire log to clipboard")
                Button { showRunLog = false } label: {
                    Image(systemName: "xmark").font(.system(size: 11))
                        .foregroundStyle(Theme.Colors.fgMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close run log")
                .help("Close live output")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            RunLogConsole(lines: runLogLines, isRunning: isRunning)
                .frame(minWidth: 520, idealWidth: 520, maxWidth: 520, minHeight: 200, maxHeight: 320)
        }
        .background(Theme.Colors.winBG2)
    }

    // MARK: - Schedules table

    private var schedulesTable: some View {
        let lastRun = Self.lastRunWidth()
        // Headers keep room for the sort chevron beside their title.
        let nextRun = Self.nextRunWidth()
        let outputs = Self.outputsWidth()
        let wrapped = filteredSchedules.reduce(0) { $0 + (wrappedCadence[$1.id] ?? 0) }
        let rowHeight = PageTableMetrics.scheduleRowHeight
            + wrapped / CGFloat(max(filteredSchedules.count, 1))
        return Card(padding: 0) {
            Table(sortedSchedules, sortOrder: sort) {
                TableColumn("") { s in
                    Button { Task { await toggleSchedule(s) } } label: {
                        PNPToggle(isOn: .constant(s.enabled), label: s.name)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .buttonStyle(.plain)
                    .disabled(workspace.demoMode)
                    .accessibilityLabel(s.enabled ? L("Disable \(s.name)") : L("Enable \(s.name)"))
                }
                .width(44)

                TableColumn("Schedule", sortUsing: token(.schedule)) { s in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.name).font(.callout.weight(.semibold))
                        // The cadence alone: the mode is the pill beside it, the rest is in
                        // the help. Two lines, since the sentence is wider than the column at
                        // the minimum width; past that, cut in the middle to keep the time.
                        Text(ScheduleCadenceText.shown(s.schedule))
                            .font(.caption)
                            .foregroundStyle(Theme.Text.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
                                wrappedCadence[s.id] = max(0, $0 - Self.cadenceLineHeight)
                            }
                        if s.needsMigrationNudge {
                            HStack(spacing: 4) {
                                Image(systemName: "info.circle")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.Colors.info)
                                Text("Re-save to migrate")
                                    .font(.caption2)
                                    .foregroundStyle(Theme.Colors.info)
                            }
                        }
                        Mono(text: labelText(for: s), size: 10.5)
                    }
                    .help(Text(verbatim: "\(s.name) · \(s.plainLanguageSummary())"))
                }
                .width(min: Self.scheduleColumn, ideal: Self.scheduleColumn)

                // Ten columns ran past the card and put the row's menu out of reach. The cadence
                // is in the schedule's summary line; mode sits under the profile and the last
                // status under its time, so the table fits the default window.
                TableColumn("Profile", sortUsing: token(.profile)) { s in
                    VStack(alignment: .leading, spacing: 4) {
                        Pill(text: s.profileDisplayLabel, tone: s.isMulti ? .teal : .gold)
                            .truncatingWithHelp()
                        Pill(text: s.mode.rawValue, tone: .muted).truncatingWithHelp()
                    }
                }
                .width(min: Self.profileColumn, ideal: Self.profileColumn)
                TableColumn("Next Run", sortUsing: token(.nextRun)) { s in
                    Mono(text: s.next, color: s.enabled ? Theme.Colors.goldBright : Theme.Text.tertiary(contrast))
                        .spokenDash(s.next)
                }
                .width(min: nextRun.min, ideal: nextRun.ideal)
                TableColumn("Last Run", sortUsing: token(.lastRun, order: .reverse)) { s in
                    VStack(alignment: .leading, spacing: 4) {
                        Mono(text: s.last).spokenDash(s.last)
                        if let status = Self.shownStatus(of: s) { statusPill(for: status) }
                    }
                }
                .width(min: lastRun, ideal: lastRun)
                TableColumn("Outputs", sortUsing: token(.outputs, order: .reverse)) { s in
                    // Three output pills are wider than the column; they wrap under each other.
                    WrappingRow(spacing: 4, lineSpacing: 4) {
                        if s.artifacts.isEmpty {
                            Text("—").foregroundStyle(Theme.Text.tertiary(contrast))
                                .spokenDash("—", nothing: true)
                        } else {
                            ForEach(s.artifacts, id: \.self) { Pill(text: $0, tone: .muted) }
                        }
                    }
                }
                .width(min: outputs.min, ideal: outputs.ideal)
                TableColumn("") { s in
                    Menu {
                        Button {
                            guard !isRunning, !workspace.demoMode else { return }
                            showRunLog = true
                            Task { await runScheduleNow(s) }
                        } label: {
                            Label("Run now", systemImage: "play.fill")
                        }
                        .disabled(isRunning || workspace.demoMode)
                        Divider()
                        Button(role: .destructive) {
                            guard !workspace.demoMode else { return }
                            pendingDelete = s
                            showDeleteConfirm = true
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .disabled(workspace.demoMode)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(Theme.Colors.fgMuted)
                            .font(.system(size: 14))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .accessibilityLabel("Actions for \(s.name)")
                    .help("Run now or delete \(s.name)")
                }
                .width(28)
            }
            .pageTableHeight(
                rows: filteredSchedules.count, rowHeight: rowHeight,
                columns: Self.columnIdeals())
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: - Run modes explainer

    private var runModesExplainer: some View {
        let iconMap: [Schedule.RunMode: (String, Color)] = [
            .snapshotOnly: ("icloud.and.arrow.up", Theme.Colors.info),
            .jamfCLIOnly: ("bolt.fill", Theme.Colors.gold),
            .jamfCLIFull: ("shield.lefthalf.filled", Theme.Colors.ok),
        ]
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Kicker(text: L("RUN MODES"))
                Spacer()
                Menu {
                    ForEach(Schedule.RunMode.allCases, id: \.id) { mode in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(mode.displayTitle)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.Colors.fg)
                            Text(mode.displayDescription)
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                                .lineLimit(3)
                        }
                    }
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.Colors.fgMuted)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .help("Run mode explanations")
            }
            HStack(spacing: 10) {
                ForEach(Schedule.RunMode.allCases, id: \.id) { mode in
                    let (icon, color) = iconMap[mode] ?? ("questionmark.circle", Theme.Colors.fgMuted)
                    Card(padding: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: icon)
                                    .font(.system(size: 14))
                                    .foregroundStyle(color)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mode.displayTitle)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Theme.Colors.fg)
                                    Mono(text: mode.rawValue, size: 10, color: Theme.Text.tertiary(contrast))
                                }
                            }
                            Divider().background(Theme.Colors.hairline)
                            Text(mode.displayDescription)
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                                .lineLimit(4)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func runNextScheduledNow() async {
        guard let target = nextUpSchedule else { return }
        await runScheduleNow(target)
    }

    private func runScheduleNow(_ schedule: Schedule) async {
        guard !workspace.demoMode,
              let label = LaunchAgentWriter.label(for: schedule) else { return }
        let started = workspace.profile
        isRunning = true
        lastRun = nil
        runLogLines = []
        let buf = LineBuffer()
        let exit = await TickRunner.spawnNow(label: label, wait: true) { line in
            buf.append(line)
            Task { @MainActor in runLogLines = buf.lines }
        }
        runLogLines = buf.lines
        isRunning = false
        // A queued run has not happened yet — reporting "exit 75" would read as
        // a failure, and reporting "exit 0" would claim a run that never ran.
        lastRun = ProfileSaveNote(
            profile: started,
            line: exit == TickRunner.queuedExitCode
                ? L("\(schedule.name) · queued — another run is in progress")
                : L("\(schedule.name) · exit \(exit)"))
        workspace.reloadFromDisk()
    }

    private func toggleSchedule(_ schedule: Schedule) async {
        guard !workspace.demoMode else { return }
        guard var record = ScheduleRecord(schedule: schedule) else {
            writeAlert.raise(ScheduleWriteAlert.failure(L("This schedule cannot be edited here.")))
            return
        }
        record.enabled.toggle()
        do { noteSetAside(try ScheduleStore().upsert(record)) } catch {
            writeAlert.raise(ScheduleWriteAlert.failure(error.localizedDescription)); return
        }
        workspace.reloadFromDisk()
    }

    private func deleteSchedule(_ schedule: Schedule) {
        guard !workspace.demoMode,
              let label = LaunchAgentWriter.label(for: schedule) else { return }
        guard !ManagedAutomation.owns(label) else {
            writeAlert.raise(ScheduleWriteAlert.failure(
                L("\(schedule.name) is a managed automation agent — turn off Manage automation to remove it.")))
            return
        }
        do { noteSetAside(try ScheduleStore().remove(label: label)) } catch {
            writeAlert.raise(ScheduleWriteAlert.failure(error.localizedDescription)); return
        }
        Task { await workspace.applyAutomationPolicy() }
    }

    private func saveSchedule(_ form: ScheduleFormState) async {
        guard !workspace.demoMode else { return }
        guard let record = ScheduleRecord(schedule: form.toSchedule()) else {
            writeAlert.raise(ScheduleWriteAlert.failure(
                L("Schedule name or profile produces an invalid label.")))
            return
        }
        do { noteSetAside(try ScheduleStore().upsert(record)) } catch {
            writeAlert.raise(ScheduleWriteAlert.failure(
                L("Could not save schedule · \(error.localizedDescription)")))
            return
        }
        await workspace.applyAutomationPolicy()
    }

    /// A write that copied an invalid `schedules.json` aside says so, once it has saved. A save
    /// from the New schedule sheet finishes while the sheet is closing: the alert waits for it.
    private func noteSetAside(_ aside: URL?) {
        guard let aside else { return }
        writeAlert.raise(ScheduleWriteAlert.setAside(aside))
    }

    // MARK: - Helpers

    private func statusPill(for s: Schedule.LastStatus) -> some View {
        Self.statusPill(s).accessibilityLabel(s.accessibilityLabel)
    }

    /// Nil before a run: a row built from the schedule file or the policy holds "ok" only as a
    /// placeholder.
    nonisolated static func shownStatus(of schedule: Schedule) -> Schedule.LastStatus? {
        schedule.lastDate == nil && schedule.lastStatus != .inProgress ? nil : schedule.lastStatus
    }

    static func statusPill(_ s: Schedule.LastStatus) -> Pill {
        switch s {
        case .ok:      Pill(text: L("OK"),      tone: .teal,   icon: "checkmark")
        case .warn:    Pill(text: L("WARN"),    tone: .warn,   icon: "exclamationmark")
        case .fail:    Pill(text: L("FAIL"),    tone: .danger, icon: "xmark")
        case .partial: Pill(text: L("PARTIAL"), tone: .warn,   icon: "exclamationmark.triangle.fill")
        case .inProgress:
            Pill(text: L("IN PROGRESS"), tone: .muted, icon: "arrow.triangle.2.circlepath")
        }
    }

    /// Cadence, mode and profile as one paragraph, so a long cadence wraps as a sentence does.
    static func nextUpLine(_ schedule: Schedule) -> AttributedString {
        let cadence = ScheduleCadenceText.shown(schedule.schedule)
        var line = AttributedString("\(cadence) · \(schedule.mode.rawValue) · ")
        line.foregroundColor = Theme.Colors.fgMuted
        var profile = AttributedString(schedule.profile)
        profile.foregroundColor = Theme.Colors.goldBright
        return line + profile
    }

    /// One line of the cadence's caption text.
    static let cadenceLineHeight: CGFloat = 13

    /// The two columns that gave up width to the run dates: long names cut with a tooltip.
    static let scheduleColumn: CGFloat = 136
    static let profileColumn: CGFloat = 112

    /// What each column asks for, in table order.
    static func columnIdeals(
        nextRun: String = L("Next Run"), lastRun: String = L("Last Run"),
        outputs: String = L("Outputs")
    ) -> [CGFloat] {
        [
            44, scheduleColumn, profileColumn, nextRunWidth(title: nextRun).ideal,
            lastRunWidth(title: lastRun), outputsWidth(title: outputs).ideal, 28,
        ]
    }

    static func outputsWidth(
        title: String = L("Outputs")
    ) -> (min: CGFloat, ideal: CGFloat, max: CGFloat?) {
        PageTableMetrics.headerFit(title, min: 74, ideal: 74, sortable: true)
    }

    /// The Next Run column: its date in every region, or its title.
    static func nextRunWidth(
        title: String = L("Next Run")
    ) -> (min: CGFloat, ideal: CGFloat, max: CGFloat?) {
        PageTableMetrics.headerFit(
            title, min: FileDisplay.shortDateColumnWidth,
            ideal: FileDisplay.shortDateColumnWidth, sortable: true)
    }

    /// The Last Run column: its date in every region, its widest status pill (Brazilian
    /// "EM ANDAMENTO") or its title, so the header is never cut (German and Spanish titles were).
    static func lastRunWidth(title: String = L("Last Run")) -> CGFloat {
        let pills = [Schedule.LastStatus.ok, .warn, .fail, .partial, .inProgress].map(statusPill)
        return PageTableMetrics.pillColumn(
            pills.map(\.text), floor: FileDisplay.shortDateColumnWidth, title: title, glyph: true,
            icons: pills.compactMap(\.icon), sortable: true)
    }

    private func labelText(for schedule: Schedule) -> String {
        LaunchAgentWriter.label(for: schedule) ?? L("(invalid label)")
    }

    /// Extracts the exit code from a run-completion message. The producer is
    /// `runSchedule` which emits `"\(name) · exit \(code)"`. Older log
    /// formats may omit the leading separator. Returns nil when the message
    /// does not carry a parseable exit code — callers should suppress the
    /// EXIT pill rather than rendering a bogus "EXIT -1" sentinel.
    /// `nonisolated` so unit tests can call it without inheriting the
    /// implicit `@MainActor` View isolation under Swift 6 strict concurrency.
    nonisolated static func extractExitCode(from message: String) -> Int? {
        // Anchor on the literal " exit " (or "exit " at start of string)
        // followed by an optional sign and digits to end-of-string. The
        // trailing-only match avoids picking up "Exit Code in" or similar
        // mid-sentence occurrences if the format ever changes.
        guard let range = message.range(
            of: #"(?:^|\s)exit\s+(-?\d+)\s*$"#,
            options: .regularExpression
        ) else {
            return nil
        }
        // Extract the captured digit run from the matched substring.
        let matched = message[range]
        guard let digits = matched.range(of: #"-?\d+"#, options: .regularExpression) else {
            return nil
        }
        return Int(matched[digits])
    }
}

// MARK: - Run log console (terminal-styled live output)

/// Terminal-styled console for streaming `CLIBridge.LogLine` output. Color-codes lines by
/// keyword (error/warn/success), shows a blinking cursor on the trailing line, and
/// auto-scrolls to the bottom only while the user has not manually scrolled up.
private struct RunLogConsole: View {
    let lines: [CLIBridge.LogLine]
    let isRunning: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isScrolledToBottom = true
    @State private var cursorVisible = true
    private let cursorTick = Timer.publish(every: 0.55, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if lines.isEmpty {
                        HStack(spacing: 0) {
                            Text(isRunning ? L("Starting") : L("No output"))
                                .font(Theme.Fonts.mono(12))
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                            cursor
                        }
                    } else {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                            HStack(spacing: 0) {
                                Text(line.text)
                                    .font(Theme.Fonts.mono(12))
                                    .foregroundStyle(color(for: line))
                                    .textSelection(.enabled)
                                if idx == lines.count - 1 { cursor }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                        }
                    }
                    Color.clear.frame(height: 1).id(Self.bottomAnchor)
                }
                .padding(14)
                .background(scrollOffsetReader)
            }
            .coordinateSpace(name: Self.coordSpace)
            .background(Theme.Colors.codeBG)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
                    .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 1)
            )
            .onChange(of: lines.count) { _, _ in
                guard isScrolledToBottom else { return }
                withMotionSafeAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(Self.bottomAnchor, anchor: .bottom)
                }
            }
            .onPreferenceChange(BottomVisibilityKey.self) { reachedBottom in
                isScrolledToBottom = reachedBottom
            }
        }
        .onReceive(cursorTick) { _ in cursorVisible.toggle() }
    }

    private var cursor: some View {
        Rectangle()
            .fill(Theme.Colors.goldBright)
            .frame(width: 7, height: 13)
            .opacity(cursorVisible && isRunning ? 1 : 0)
            .padding(.leading, 2)
    }

    private var scrollOffsetReader: some View {
        GeometryReader { geo in
            // True when the bottom of the content is within ~24pt of the viewport bottom.
            let frame = geo.frame(in: .named(Self.coordSpace))
            let nearBottom = frame.maxY <= geo.size.height + 32
            Color.clear.preference(key: BottomVisibilityKey.self, value: nearBottom)
        }
    }

    private func color(for line: CLIBridge.LogLine) -> Color {
        if line.level == .fail || line.isBareError { return Theme.Colors.dangerSoft }
        if line.level == .warn || line.isPartialMarker { return Theme.Colors.warnSoft }
        if line.level == .ok { return Theme.Colors.ok }
        return Theme.Colors.fg2
    }

    private static let bottomAnchor = "run-log-bottom"
    private static let coordSpace = "run-log-scroll"
}

private struct BottomVisibilityKey: PreferenceKey {
    static let defaultValue = true
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() }
}

// MARK: - New schedule form state

struct ScheduleFormState {
    var name = ""
    var profile = ""
    var cadenceType = CadenceType.daily
    var weekday = 1     // 1 = Monday
    var monthDay = 1
    var scheduledTime = Calendar.current.date(from: DateComponents(hour: 6, minute: 0)) ?? Date()
    var mode = Schedule.RunMode.snapshotOnly
    var enabled = true

    /// Which `CollectionTier`s the collect step fetches (PR-23 T-17).
    /// Initialized to the default mode's tier set; kept in sync with the
    /// mode picker until the user manually edits it (`userTouchedTiers`).
    var tiers: Set<CollectionTier> = Schedule.RunMode.snapshotOnly.defaultTiers

    /// True once the user manually toggled a tier checkbox. Once set, a
    /// mode change no longer overwrites `tiers` with the new mode's
    /// default — the operator's explicit choice wins.
    var userTouchedTiers = false

    /// Re-sync `tiers` to `mode`'s default unless the user has overridden.
    /// Called from the form's mode-picker `.onChange`.
    mutating func syncTiersToMode() {
        guard !userTouchedTiers else { return }
        tiers = mode.defaultTiers
    }

    // Multi-profile targeting. The native runner only ever honours
    // `--all-profiles` + exclusions (`ScheduleRecord.allWorkspaces` is a Bool),
    // so this stays a two-way choice rather than modeling scopes the store
    // cannot persist.
    enum ProfileMode: String, CaseIterable, Identifiable {
        case single = "Single profile"
        case all = "All profiles"
        var id: String { rawValue }
    }
    var profileMode: ProfileMode = .single
    var multiSequential = false

    var resolvedMultiTarget: MultiTarget? {
        switch profileMode {
        case .single: return nil
        case .all:    return MultiTarget(scope: .all, sequential: multiSequential)
        }
    }

    init(defaultProfile: String = "") { profile = defaultProfile }

    enum CadenceType: String, CaseIterable, Identifiable {
        case daily = "Daily"
        case weekly = "Weekly"
        case weekdays = "Weekdays"
        case monthly = "Monthly"
        var id: String { rawValue }
    }

    var scheduleString: String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: scheduledTime)
        let h = comps.hour ?? 6
        let m = comps.minute ?? 0
        let t = String(format: "%02d:%02d", h, m)
        switch cadenceType {
        case .daily:    return "Daily \(t)"
        case .weekly:
            let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            return "\(names[min(weekday, 6)]) \(t)"
        case .weekdays: return "Weekdays \(t)"
        case .monthly:
            let suffixes = ["th", "st", "nd", "rd"]
            let s = monthDay <= 3 ? suffixes[monthDay] : "th"
            return "\(monthDay)\(s) \(t)"
        }
    }

    /// The line under the form: what Add Schedule will store, as the list will say it.
    func cadencePreview(locale: Locale = .autoupdatingCurrent) -> String {
        L("Cadence preview: \(ScheduleCadenceText.shown(scheduleString, locale: locale))")
    }

    var isValid: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        switch profileMode {
        case .single:  return !profile.isEmpty
        case .all:     return true
        }
    }

    func toSchedule() -> Schedule {
        let target = resolvedMultiTarget
        return Schedule(
            name: name.trimmingCharacters(in: .whitespaces),
            profile: profile,
            schedule: scheduleString,
            cadence: cadenceType.rawValue.lowercased(),
            mode: mode,
            next: "—",
            last: "—",
            lastStatus: .ok,
            artifacts: [],
            enabled: enabled,
            multiTarget: target,
            tiers: tiers
        )
    }
}

// MARK: - New schedule sheet

private struct NewScheduleSheet: View {
    @Binding var form: ScheduleFormState
    let profiles: [String]
    let onSave: (ScheduleFormState) -> Void
    let onCancel: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast

    @FocusState private var nameFieldFocused: Bool
    @State private var nameWasTouched = false

    private let weekdayNames = [L("Sunday"), L("Monday"), L("Tuesday"), L("Wednesday"), L("Thursday"), L("Friday"), L("Saturday")]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Title bar
            HStack {
                Text("New Schedule")
                    .font(.headline)
                    .foregroundStyle(Theme.Colors.fg)
                Spacer()
                Button(action: onCancel) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.Colors.fgMuted)
                        .font(.system(size: 16))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close new schedule")
                .help("Close new schedule")
            }
            .padding(18)
            Divider()

            // Form body
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    formRow(label: L("Name")) {
                        VStack(alignment: .leading, spacing: 4) {
                            PNPTextField(
                                value: $form.name, label: L("Name"),
                                placeholder: L("e.g. Daily Snapshot Collection"))
                                .focused($nameFieldFocused)
                                .onChange(of: nameFieldFocused) { _, focused in
                                    if !focused { nameWasTouched = true }
                                }
                            if nameWasTouched && form.name.trimmingCharacters(in: .whitespaces).isEmpty {
                                Text("Schedule name is required")
                                    .font(.caption)
                                    .foregroundStyle(Theme.Colors.warn)
                            }
                        }
                    }

                    formRow(label: L("Profile target")) {
                        Picker(L("Profile target"), selection: $form.profileMode) {
                            ForEach(ScheduleFormState.ProfileMode.allCases) {
                                Text(LShown($0.rawValue)).tag($0)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                    }

                    if form.profileMode == .single {
                        formRow(label: L("Profile")) {
                            Picker(L("Profile"), selection: $form.profile) {
                                ForEach(profiles, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                        }
                    }

                    if form.profileMode != .single {
                        formRow(label: L("Sequential")) {
                            Toggle("Run profiles one at a time", isOn: $form.multiSequential)
                                .labelsHidden()
                            Text("Run profiles one at a time")
                                .font(.caption)
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                        }
                    }

                    formRow(label: L("Cadence")) {
                        Picker(L("Cadence"), selection: $form.cadenceType) {
                            ForEach(ScheduleFormState.CadenceType.allCases) {
                                Text(LShown($0.rawValue)).tag($0)
                            }
                        }
                        .labelsHidden()

                        if form.cadenceType == .weekly {
                            Picker("Day", selection: $form.weekday) {
                                ForEach(0..<7) { Text(weekdayNames[$0]).tag($0) }
                            }
                            .labelsHidden()
                        }

                        if form.cadenceType == .monthly {
                            Picker("Day", selection: $form.monthDay) {
                                ForEach(1...28, id: \.self) { Text("Day \($0)").tag($0) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 120)
                        }
                    }

                    formRow(label: L("Time")) {
                        DatePicker(L("Time"), selection: $form.scheduledTime,
                                   displayedComponents: [.hourAndMinute])
                            .labelsHidden()
                            .datePickerStyle(.compact)
                    }

                    formRow(label: L("Mode")) {
                        Picker(L("Mode"), selection: $form.mode) {
                            ForEach(Schedule.RunMode.allCases) {
                                Text(LShown($0.rawValue)).tag($0)
                            }
                        }
                        .labelsHidden()
                        .onChange(of: form.mode) { _, _ in
                            // Re-sync the tier default to the new mode unless
                            // the operator has already picked tiers manually.
                            form.syncTiersToMode()
                        }
                    }

                    // jamf-cli-only never collects — the tier set is moot,
                    // so the picker is hidden for that mode.
                    if form.mode != .jamfCLIOnly {
                        formRow(label: L("Tiers")) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 14) {
                                    ForEach(CollectionTier.allCases, id: \.self) { tier in
                                        Toggle(tier.shownName, isOn: tierBinding(tier))
                                            .toggleStyle(.checkbox)
                                    }
                                }
                                Text("Which collection tiers this schedule fetches.")
                                    .font(.caption)
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                            }
                        }
                    }

                    formRow(label: L("Enabled")) {
                        Toggle(L("Enabled"), isOn: $form.enabled).labelsHidden()
                    }

                    FieldHelp(text: form.cadencePreview())
                }
                .padding(18)
            }

            Divider()
            HStack {
                Spacer()
                PNPButton(title: L("Cancel"), action: onCancel)
                PNPButton(title: L("Add Schedule"), icon: "checkmark", style: .gold) {
                    onSave(form)
                }
                .disabled(!form.isValid)
            }
            .padding(14)
        }
        .frame(width: 420)
        .background(Theme.Colors.winBG2)
    }

    @ViewBuilder
    private func formRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(label: label)
            HStack(spacing: 8) { content() }
        }
    }

    /// Two-way binding for one tier's checkbox. Editing any tier marks
    /// `userTouchedTiers` so a later mode change won't clobber the choice.
    private func tierBinding(_ tier: CollectionTier) -> Binding<Bool> {
        Binding(
            get: { form.tiers.contains(tier) },
            set: { isOn in
                if isOn {
                    form.tiers.insert(tier)
                } else {
                    form.tiers.remove(tier)
                }
                form.userTouchedTiers = true
            }
        )
    }
}

/// The sortable columns of the schedules table and the value each sorts by. Column ids are fixed
/// English ids: they are also stored (`TableSort.stored`), so a title never stands in.
extension SchedulesView {
    enum Column: String, CaseIterable { case schedule, profile, nextRun, lastRun, outputs }

    static let sortColumns = Column.allCases.map(\.rawValue)

    /// Next Run and Last Run sort by their time, never their text. A schedule that is not
    /// enabled or has never run has none (a dash in the cell), so it goes last.
    nonisolated static func sortValue(_ schedule: Schedule, _ column: String) -> SortValue? {
        switch Column(rawValue: column) {
        case .schedule: SortValue.nonEmpty(schedule.name)
        case .profile: SortValue.nonEmpty(schedule.profileDisplayLabel)
        case .nextRun: schedule.nextDate.map { .date($0) }
        case .lastRun: schedule.lastDate.map { .date($0) }
        case .outputs: schedule.artifacts.isEmpty ? nil : .number(Double(schedule.artifacts.count))
        case nil: nil
        }
    }
}

#if DEBUG
private func longestPreviewForm() -> ScheduleFormState {
    var form = ScheduleFormState()
    form.name = "Monthly compliance report"
    form.profile = "meridianedu"
    form.cadenceType = .monthly
    form.monthDay = 28
    return form
}

/// The demo list with its first schedule not yet run: a dash for the date and no status.
@MainActor
private func neverRunPreviewWorkspace() -> WorkspaceStore {
    let workspace = WorkspaceStore(demoMode: true)
    if !workspace.schedules.isEmpty {
        workspace.schedules[0].last = "—"
        workspace.schedules[0].lastDate = nil
    }
    return workspace
}

@MainActor
private func unreadableTimePreviewWorkspace() -> WorkspaceStore {
    let workspace = WorkspaceStore(demoMode: true)
    if !workspace.schedules.isEmpty {
        workspace.schedules[0].schedule = "Fortnightly 06:00"
        // A stored row with such a time has no next run.
        workspace.schedules[0].next = "—"
        workspace.schedules[0].nextDate = nil
    }
    return workspace
}

#Preview("Automation schedules, one time unreadable") {
    sortedPagePreview(SchedulesView(), sorts: [:], workspace: unreadableTimePreviewWorkspace())
}
#Preview("Automation schedules") { sortedPagePreview(SchedulesView(), sorts: [:]) }
#Preview("New schedule sheet, longest preview line") {
    NewScheduleSheet(
        form: .constant(longestPreviewForm()), profiles: ["meridianedu"],
        onSave: { _ in }, onCancel: {}
    )
    .frame(height: 900)
    .preferredColorScheme(.dark)
}
#Preview("Automation schedules, Jamf School") {
    sortedPagePreview(SchedulesView(), sorts: [:], workspace: schoolPreviewWorkspace())
}
#Preview("Automation schedules, hand-built list unreadable") {
    sortedPagePreview(
        SchedulesView(), sorts: [:], workspace: unreadableScheduleListPreviewWorkspace())
}
#Preview("Automation schedules, one not yet run") {
    sortedPagePreview(SchedulesView(), sorts: [:], workspace: neverRunPreviewWorkspace())
}
#Preview("Automation schedules, sorted by next run") {
    sortedPagePreview(SchedulesView(), sorts: ["tableSort.schedules": "nextRun:asc"])
}
#endif
