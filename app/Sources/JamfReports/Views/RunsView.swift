import SwiftUI
import AppKit

struct RunsView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var runs: [RunHistoryService.RunSummary] = []
    /// The profile's task and the health banner's request both reload the list; the later paints.
    @State private var reloads = ReadSequence()
    @State private var selectedRun: RunHistoryService.RunSummary? = nil
    @State private var logLines: [CLIBridge.LogLine] = []
    @State private var logLoad: Task<Void, Never>? = nil
    @State private var isLoadingLog = false
    /// Demo mode's log lines by run id: its runs have no file to read.
    @State private var demoLogs: [String: [CLIBridge.LogLine]] = [:]
    @State private var showExportError = false
    @State private var exportError: String? = nil
    @State private var aiConfig = AIConfig()
    @State private var explanation: RunFailureExplanation? = nil
    @State private var isExplaining = false
    @State private var explainError: String? = nil

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d HH:mm"
        return f
    }()

    var body: some View {
        PageScaffold(spacing: 14) {
            header
            if runs.isEmpty {
                emptyState
            } else {
                HStack(alignment: .top, spacing: 14) {
                    runsList.frame(width: 260)
                    logViewer
                }
            }
        }
        .task(id: "\(workspace.demoMode)|\(workspace.profile)") {
            await reload()
            // A config.yaml under a demo profile's name is not the demo's.
            aiConfig = workspace.demoMode
                ? AIConfig() : AIConfigLoader.load(profile: workspace.profile)
        }
        .onChange(of: AutomationHealthModel.shared.openRunLogRequested) { _, requested in
            // The health banner asks for the run that logged what needs attention.
            if requested != nil { Task { await reload() } }
        }
        .alert("Export Failed", isPresented: $showExportError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? L("Unknown error"))
        }
    }

    // MARK: - Header

    private var header: some View {
        let kickerText: String
        if let r = selectedRun {
            kickerText = L("Run · \(Self.dateFmt.string(from: r.date)) · \(r.name)")
        } else {
            kickerText = L("Run History · \(workspace.profile)")
        }
        return PageHeader(
            kicker: kickerText,
            title: L("Run History"),
            subtitle: (runs.count == 1 ? L("\(runs.count) log · \(workspace.profile)") : L("\(runs.count) logs · \(workspace.profile)"))
        ) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    PNPButton(title: L("Refresh"), icon: "arrow.clockwise") { Task { await reload() } }
                        .help("Reload run logs from disk")
                    PNPButton(title: L("Reveal"), icon: "folder") { revealLog() }
                        .disabled(workspace.demoMode)
                        .help(revealHelp)
                    PNPButton(title: L("Copy log"), icon: "doc.on.doc") { copyLog() }
                        .disabled(selectedRun == nil)
                        .help(selectedRun == nil ? "Select a run to copy its log" : "Copy full log text to clipboard")
                    PNPButton(title: L("Export"), icon: "arrow.down.circle") { exportLog() }
                        .disabled(selectedRun == nil || workspace.demoMode)
                        .help(exportHelp)
                }
            }
        }
    }

    /// Demo runs have no log file, so there is nothing to reveal or export.
    private var revealHelp: String {
        workspace.demoMode
            ? DemoData.liveOnlyHelp
            : L("Reveal the selected log in Finder, or open the run history folder")
    }

    private var exportHelp: String {
        if workspace.demoMode { return DemoData.liveOnlyHelp }
        return selectedRun == nil
            ? L("Select a run to export its log") : L("Save log file to a chosen location")
    }

    // MARK: - Empty state

    private var emptyState: some View {
        Card(padding: 24) {
            EmptyStateView(
                systemImage: "terminal",
                title: L("No run logs yet"),
                message: L("Logs appear here after a scheduled run or a manual \"Run now\".")
            )
        }
    }

    // MARK: - Runs list

    private var runsList: some View {
        Card(padding: 8) {
            LazyVStack(spacing: 2) {
                ForEach(runs) { run in
                    runListItem(run)
                }
            }
        }
    }

    private func runListItem(_ run: RunHistoryService.RunSummary) -> some View {
        let selected = selectedRun?.id == run.id
        return Button { selectRun(run) } label: {
            runListItemContent(run, selected: selected)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(runListItemBackground(selected: selected))
                .overlay(runListItemBorder(selected: selected))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { runListItemContextMenu(run) }
        .accessibilityLabel(runListItemAccessibilityLabel(run))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func runListItemContent(
        _ run: RunHistoryService.RunSummary,
        selected: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Mono(text: Self.dateFmt.string(from: run.date), size: 10.5)
                Spacer()
                statusPill(for: run)
            }
            Text(run.name).font(.footnote.weight(.medium))
                .foregroundStyle(selected ? Theme.Colors.fg : Theme.Colors.fg2)
            if let dur = run.duration {
                Mono(text: dur, size: 10)
            }
        }
    }

    private func runListItemBackground(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(selected ? Theme.Colors.gold.opacity(0.12) : .clear)
    }

    private func runListItemBorder(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(
                selected ? Theme.Colors.gold.opacity(0.3) : .clear,
                lineWidth: 0.5
            )
    }

    @ViewBuilder
    private func runListItemContextMenu(_ run: RunHistoryService.RunSummary) -> some View {
        Button {
            copyLog(of: run)
        } label: {
            Label("Copy log", systemImage: "doc.on.doc")
        }
        Button {
            exportLogFile(run.logURL)
        } label: {
            Label("Export log…", systemImage: "arrow.down.circle")
        }
        .disabled(workspace.demoMode)
        Divider()
        Button {
            guard !workspace.demoMode else { return }
            SystemActions.reveal(run.logURL, runLogsOf: workspace.profile)
        } label: {
            Label("Reveal in Finder", systemImage: "folder")
        }
        .disabled(workspace.demoMode)
    }

    private func runListItemAccessibilityLabel(
        _ run: RunHistoryService.RunSummary
    ) -> String {
        var label = "\(run.name), \(Self.dateFmt.string(from: run.date)), "
        label += Self.spokenStatus(run)
        if let duration = run.duration {
            label += L(", duration \(duration)")
        }
        return label
    }

    /// One whole translated phrase per state, the ones the row's status pill speaks.
    nonisolated static func spokenStatus(_ run: RunHistoryService.RunSummary) -> String {
        if run.isRunning { return L("Status: Running") }
        switch run.status {
        case .ok: return L("Status: OK")
        case .warn: return L("Status: Warning")
        case .fail: return L("Status: Failed")
        case .partial: return L("Status: Partial")
        case .inProgress: return L("Status: In progress")
        }
    }

    /// A run that has not ended says "Running"; an ended one shows its outcome.
    @ViewBuilder
    private func statusPill(for run: RunHistoryService.RunSummary) -> some View {
        if run.isRunning {
            // Muted: gold reads as a warning beside WARN, and a run still going has no outcome.
            Pill(text: L("RUNNING"), tone: .muted, icon: "hourglass")
                .accessibilityLabel("Status: Running")
        } else {
            statusPill(for: run.status)
        }
    }

    private func statusPill(for s: Schedule.LastStatus) -> some View {
        switch s {
        case .ok:      Pill(text: L("OK"),      tone: .teal,   icon: "checkmark")
            .accessibilityLabel("Status: OK")
        case .warn:    Pill(text: L("WARN"),    tone: .warn,   icon: "exclamationmark")
            .accessibilityLabel("Status: Warning")
        case .fail:    Pill(text: L("FAIL"),    tone: .danger, icon: "xmark")
            .accessibilityLabel("Status: Failed")
        case .partial: Pill(text: L("PARTIAL"), tone: .warn,   icon: "exclamationmark.triangle.fill")
            .accessibilityLabel("Status: Partial")
        case .inProgress:
            Pill(text: L("IN PROGRESS"), tone: .muted, icon: "arrow.triangle.2.circlepath")
                .accessibilityLabel("Status: In progress")
        }
    }

    // MARK: - Log viewer

    private var logViewer: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "terminal").foregroundStyle(Theme.Colors.gold).font(.system(size: 13))
                        .accessibilityHidden(true)
                    if let run = selectedRun {
                        Mono(text: Self.displayPath(run.logURL.path),
                             size: 12, color: Theme.Colors.fg2)
                    } else {
                        Mono(text: L("Select a run to view its log"), size: 12, color: Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                    if let run = selectedRun, let code = run.exitCode {
                        Pill(text: L("EXIT \(code)"), tone: code == 0 ? .teal : .danger)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                Divider().background(Theme.Colors.hairlineStrong)

                if canExplainSelectedRun {
                    explainSection
                    Divider().background(Theme.Colors.hairlineStrong)
                }

                ScrollView {
                    if logLines.isEmpty {
                        Mono(text: logPlaceholder, size: 11.5)
                            .padding(14)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 4, pinnedViews: []) {
                            ForEach(logLines) { line in
                                Text(line.text)
                                    .font(Theme.Fonts.mono(11.5))
                                    .foregroundStyle(logColor(for: line.level))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(14)
                    }
                }
                .background(Theme.Colors.codeBG)
            }
            .background(Theme.Colors.codeBG)
        }
    }

    // MARK: - Explain this run (AI, on-device only)

    /// Only on a FAILED run whose log is already loaded, and only when the AI
    /// block is enabled and the on-device model is ready.
    // Read on every draw: `modelNotReady` clears by itself, so a stored value would hide the
    // button until the profile changed.
    private var aiAvailability: ModelAvailability { ModelAvailability.current(for: aiConfig) }

    private var canExplainSelectedRun: Bool {
        selectedRun?.status == .fail && !logLines.isEmpty
            && aiConfig.isUsable && aiAvailability.isReady
    }

    @ViewBuilder
    private var explainSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let explanation {
                Text(explanation.summary)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg)
                    .fixedSize(horizontal: false, vertical: true)
                if !explanation.likelyCause.isEmpty {
                    explainDetailRow(label: L("Likely cause"), text: explanation.likelyCause)
                }
                if !explanation.firstStep.isEmpty {
                    explainDetailRow(label: L("First step"), text: explanation.firstStep)
                }
                // Same provenance-cue pattern as AIInsightCard.
                Text("AI-generated — verify against the log.")
                    .font(.caption2)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                PNPButton(title: L("Explain again"), icon: "sparkles", size: .sm) { explainRun() }
            } else if isExplaining {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                        .accessibilityLabel("Explaining run")
                    Text("Explaining run…")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            } else if let explainError {
                Text(explainError)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.warn)
                    .fixedSize(horizontal: false, vertical: true)
                PNPButton(title: L("Try again"), icon: "sparkles", size: .sm) { explainRun() }
            } else {
                PNPButton(title: L("Explain this run"), icon: "sparkles", size: .sm) { explainRun() }
                    .help("Summarize why this run failed using on-device intelligence")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func explainDetailRow(label: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(label):")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg2)
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.fg2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func explainRun() {
        guard let run = selectedRun, !isExplaining, !logLines.isEmpty else { return }
        isExplaining = true
        explanation = nil
        explainError = nil
        let label = run.label, exitCode = run.exitCode, runDate = run.date
        let rawLog = logLines.map(\.text).joined(separator: "\n")
        let profile = sharingProfile
        let explainer = makeRunFailureExplainer(config: aiConfig, availability: aiAvailability)
        let runID = run.id
        Task { @MainActor in
            defer { isExplaining = false }
            do {
                // Redaction + tail-truncation happen INSIDE build — raw log text never
                // enters the input struct (RunFailureInput's init is private). Off the main
                // actor, as the copy and export paths are: the seeds read the workspace's files.
                let input = await Task.detached(priority: .userInitiated) {
                    RunFailureInput.build(
                        label: label, exitCode: exitCode, runDate: runDate, rawLog: rawLog,
                        profile: profile)
                }.value
                let result = try await explainer.explain(input)
                if selectedRun?.id == runID { explanation = result }
            } catch let error as FleetInsightError {
                guard selectedRun?.id == runID else { return }
                switch error {
                case .unavailable(let reason): explainError = reason.message
                case .generationFailed(let message): explainError = message
                }
            } catch {
                AppLogger.platform.error(
                    "Run explanation failed: \(error.englishDescription, privacy: .private)")
                if selectedRun?.id == runID { explainError = L("Explanation failed.") }
            }
        }
    }

    // MARK: - Actions

    private func reload() async {
        let ticket = reloads.begin()
        if workspace.demoMode {
            // The demo's runs carry their logs; nothing is read from disk.
            let history = DemoData.runHistory(for: workspace.profile)
            demoLogs = Dictionary(
                history.map { ($0.summary.id, $0.lines) }, uniquingKeysWith: { first, _ in first })
            runs = history.map(\.summary)
        } else {
            demoLogs = [:]
            let profile = workspace.profile
            guard let listed = await ScreenLoad.paint(
                stillCurrent: { profile == workspace.profile && reloads.isLatest(ticket) },
                read: { RunHistoryService.list(profile: profile) }
            ) else { return }
            runs = listed
        }
        if selectRequestedRun() { return }
        if let first = runs.first { selectRun(first) } else { selectedRun = nil; logLines = [] }
    }

    /// Takes the health banner's request and selects that run when it is listed.
    private func selectRequestedRun() -> Bool {
        guard let wanted = AutomationHealthModel.shared.openRunLogRequested else { return false }
        AutomationHealthModel.shared.openRunLogRequested = nil
        guard let run = runs.first(where: { $0.id == wanted }) else { return false }
        selectRun(run)
        return true
    }

    private func selectRun(_ run: RunHistoryService.RunSummary) {
        // A refresh of the same run keeps its lines on screen until the new read lands.
        if selectedRun?.id != run.id { logLines = [] }
        selectedRun = run
        explanation = nil
        explainError = nil
        logLoad?.cancel()
        if workspace.demoMode {
            logLines = demoLogs[run.id] ?? []
            isLoadingLog = false
            return
        }
        // Up to 5 MB, then a redaction pass over all of it.
        let url = run.logURL
        isLoadingLog = true
        logLoad = Task {
            let lines = await ScreenLoad.paint(
                stillCurrent: { selectedRun?.id == run.id },
                read: { RunHistoryService.loadLog(url) }
            )
            guard let lines else { return }
            logLines = lines
            isLoadingLog = false
        }
    }

    private func copyLog() {
        let text = logLines.map(\.text).joined(separator: "\n")
        let profile = sharingProfile
        Task {
            let (redacted, listed) = await Task.detached(priority: .userInitiated) {
                LogRedactor.noticingGaps {
                    LogRedactor.redactedForSharing(text, profile: profile)
                }
            }.value
            SystemActions.copyToClipboard(redacted)
            SystemActions.warnOfSharingGap(isListed: listed)
        }
    }

    /// A run other than the shown one: its file, or in demo mode the lines the history holds.
    private func copyLog(of run: RunHistoryService.RunSummary) {
        let demoLines = workspace.demoMode ? (demoLogs[run.id] ?? []) : nil
        let url = run.logURL
        let profile = sharingProfile
        Task {
            let (redacted, listed) = await Task.detached(priority: .userInitiated) {
                let lines = demoLines ?? RunHistoryService.loadLog(url)
                let text = lines.map(\.text).joined(separator: "\n")
                return LogRedactor.noticingGaps {
                    LogRedactor.redactedForSharing(text, profile: profile)
                }
            }.value
            SystemActions.copyToClipboard(redacted)
            SystemActions.warnOfSharingGap(isListed: listed)
        }
    }

    private var logPlaceholder: String {
        if selectedRun == nil { return "—" }
        return isLoadingLog ? L("Loading log…") : L("Empty log")
    }

    /// The profile whose tenant and environment IDs a copy or export removes; none in demo mode.
    private var sharingProfile: String? { workspace.demoMode ? nil : workspace.profile }

    private func revealLog() {
        guard !workspace.demoMode else { return }
        if let run = selectedRun {
            SystemActions.reveal(run.logURL, runLogsOf: workspace.profile)
        } else if let logsDir = try? WorkspacePaths.runHistoryDir(for: workspace.profile) {
            SystemActions.openFolder(logsDir, runLogsOf: workspace.profile)
        }
    }

    @MainActor
    private func exportLog() {
        guard let run = selectedRun else { return }
        exportLogFile(run.logURL)
    }

    @MainActor
    private func exportLogFile(_ url: URL) {
        guard !workspace.demoMode else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        panel.allowedContentTypes = [.plainText]
        panel.begin { response in
            guard response == .OK, let dest = panel.url else { return }
            // Redact secrets, the Jamf host and tenant IDs before writing the export. The
            // raw .log file at `url` is intentionally left untouched on disk — that's
            // the audit trail. Only the exported copy is sanitized so a
            // misbehaving subprocess or future debug-mode flag cannot
            // exfiltrate Bearer tokens / OAuth secrets via accidental
            // shared file. Matches the clipboard path (copyLog).
            let profile = sharingProfile
            Task {
                do {
                    let listed = try await Task.detached(priority: .userInitiated) {
                        try LogRedactor.noticingGaps {
                            let text = RunsView.renderExport(from: url, profile: profile)
                            try text.write(to: dest, atomically: true, encoding: .utf8)
                        }.listed
                    }.value
                    SystemActions.warnOfSharingGap(isListed: listed)
                } catch {
                    exportError = L("Could not export \(url.lastPathComponent): \(error.localizedDescription)")
                    showExportError = true
                }
            }
        }
    }

    /// `path` with a leading home folder (this Mac's, or the demo's placeholder) written as `~`.
    /// Anchored: only a whole leading component counts, so `/Volumes/x/Users/demonstrator`
    /// is left alone.
    nonisolated static func displayPath(
        _ path: String,
        homes: [String] = [FileManager.default.homeDirectoryForCurrentUser.path,
                           DemoData.placeholderHome.path]
    ) -> String {
        for home in homes where path == home || path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    /// Render a log file URL as the redacted plain-text payload an export
    /// should produce. Same shape as `copyLog` (one line per text). Extracted
    /// to a static helper so tests can drive the redaction path without
    /// having to instantiate a SwiftUI view or call the NSSavePanel.
    nonisolated static func renderExport(from url: URL, profile: String?) -> String {
        let text = RunHistoryService.loadLog(url).map(\.text).joined(separator: "\n")
        return LogRedactor.redactedForSharing(text, profile: profile)
    }

    // MARK: - Helpers

    private func logColor(for level: CLIBridge.LogLevel) -> Color {
        switch level {
        case .info: Theme.Colors.fg2
        case .ok:   Theme.Colors.ok
        case .warn: Theme.Colors.warnSoft
        case .fail: Theme.Colors.dangerSoft
        }
    }
}
