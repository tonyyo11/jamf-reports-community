import SwiftUI

/// What the Source timing card says about a record, apart from the view so a test can pin it.
/// Every measured value is Optional in the record, so an absent one reads as a dash, never 0.
enum SourceTimingText {
    static let dash = "—"

    static func versionNeeded(installed: String?) -> String {
        let minimum = SourceTiming.minimumJamfCLI
        guard let installed else {
            return L("Needs jamf-cli \(minimum) or later; jamf-cli was not found")
        }
        return L("Needs jamf-cli \(minimum) or later; this Mac has \(installed)")
    }

    /// The message for a run that did not start.
    static func message(for error: Error) -> String {
        guard let refusal = error as? SourceTimingService.Refusal else {
            return error.localizedDescription
        }
        switch refusal {
        case .needsNewerJamfCLI(let installed): return versionNeeded(installed: installed)
        case .blocked(let reason): return reason
        case .nothingToTime: return L("None of the ticked commands can be timed now")
        case .tooManyCommands: return L("Pick at most \(SourceTiming.commandCap) commands")
        }
    }

    static func outcome(_ outcome: SourceTiming.Outcome) -> String {
        switch outcome {
        case .finished: L("Finished")
        case .stoppedAtLimit: L("Stopped at the limit")
        case .cancelled: L("Stopped")
        case .launchFailed: L("Did not start")
        case .skipped: L("Not run")
        }
    }

    /// The result pill: a command that exited non-zero, or read no call from its log lines, is
    /// not a plain "Finished" (its tone differs, and a colour alone is not a word).
    static func outcome(_ command: SourceTiming.Command) -> String {
        if command.outcome == .finished {
            if let code = command.exitCode, code != 0 { return L("Finished with an error") }
            if readNoCalls(command) { return L("Finished, no calls read") }
        }
        return outcome(command.outcome)
    }

    /// Log lines and none of them a call: what a jamf-cli log format change would look like.
    private static func readNoCalls(_ command: SourceTiming.Command) -> Bool {
        command.callsSeen == 0 && command.droppedLines > 0
    }

    /// The run button: what it will do for the commands ticked.
    static func timeButton(ticked: Int) -> String {
        switch ticked {
        case 0: L("Time selected")
        case 1: L("Time 1 command")
        default: L("Time \(ticked) commands")
        }
    }

    /// Amber for a finished command that exited non-zero, or that exited 0 with log lines but
    /// none of them a call (what a jamf-cli log format change would look like).
    static func tone(_ command: SourceTiming.Command) -> Pill.Tone {
        if command.outcome == .finished {
            if let code = command.exitCode, code != 0 { return .warn }
            if readNoCalls(command) { return .warn }
        }
        return tone(command.outcome)
    }

    static func tone(_ outcome: SourceTiming.Outcome) -> Pill.Tone {
        switch outcome {
        case .finished: .teal
        case .stoppedAtLimit: .warn
        case .launchFailed: .danger
        case .cancelled, .skipped: .muted
        }
    }

    /// `412 ms`, `2.3 s`, `1 min 5 s`; the units are symbols, not words.
    static func duration(milliseconds: Int) -> String {
        if milliseconds < 1_000 { return "\(milliseconds) ms" }
        let seconds = Double(milliseconds) / 1_000
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        let whole = Int(seconds.rounded())
        return "\(whole / 60) min \(whole % 60) s"
    }

    static func duration(seconds: Double?) -> String {
        // The bound keeps `Int(...)` from trapping on a value no run could have measured.
        guard let seconds, seconds.isFinite, (0...SourceTiming.maxSeconds).contains(seconds)
        else { return dash }
        return duration(milliseconds: Int((seconds * 1_000).rounded()))
    }

    static func size(bytes: Int?) -> String {
        guard let bytes else { return dash }
        // The parser and jamf-cli's own sizes are base 1024.
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
    }

    /// "N calls" or, when the cap kept fewer than were seen, "the M slowest of N calls".
    static func calls(_ command: SourceTiming.Command) -> String {
        let kept = command.calls.count
        // Fitting the record to its file cap can leave a command none of its calls.
        if kept == 0, command.callsSeen > 0 {
            return command.callsSeen == 1 ? L("1 call, none kept")
                : L("\(command.callsSeen) calls, none kept")
        }
        if command.callsSeen > kept {
            return kept == 1 ? L("the slowest of \(command.callsSeen) calls")
                : L("the \(kept) slowest of \(command.callsSeen) calls")
        }
        return command.callsSeen == 1 ? L("1 call") : L("\(command.callsSeen) calls")
    }

    /// The slowest kept call with its path; a call whose request line was lost to parallel calls
    /// has no path, and the text says so.
    static func slowest(_ command: SourceTiming.Command) -> String {
        let timed = command.calls.filter { $0.leastElapsedMs != nil }
        guard let call = timed.max(by: { ($0.leastElapsedMs ?? 0) < ($1.leastElapsedMs ?? 0) }),
              let milliseconds = call.leastElapsedMs else { return L("slowest response \(dash)") }
        let time = duration(milliseconds: milliseconds)
        // With one call's wait unknown, the longest known time is only a floor, and the path is
        // the request that sets it, not necessarily the slowest.
        if command.calls.contains(where: { $0.retryWaitUnknown == true }) {
            guard let path = call.path else { return L("slowest response at least \(time)") }
            return L("a response took at least \(time): \(LShown(path))")
        }
        guard let path = call.path else {
            return L("slowest response \(time), path unknown (parallel calls)")
        }
        return L("slowest response \(time) on \(LShown(path))")
    }

    /// One line for a result row: the facts, each its own phrase, joined by a dot.
    static func summary(_ command: SourceTiming.Command, skipReason: String?) -> String {
        guard command.wallSeconds != nil else {
            switch command.outcome {
            case .skipped: return skipReason ?? L("Not offered for this workspace any more")
            case .launchFailed: return L("jamf-cli could not be started")
            default: return L("Stopped before it began")
            }
        }
        var pieces: [String] = []
        // Each piece is a figure with its unit and stays on one line; the slowest call's path
        // may be long, so that piece breaks at its own spaces.
        func figure(_ text: String) { pieces.append(keptTogether(text)) }
        if let code = command.exitCode, code != 0 { figure(L("exit code \(code)")) }
        figure(L("took \(duration(seconds: command.wallSeconds))"))
        figure(calls(command))
        pieces.append(slowest(command))
        figure(L("about \(size(bytes: command.approxBytesTotal))"))
        // Nothing read is not "none failed": a dash, so a format change is not read as a clean run.
        let seen = command.callsSeen > 0
        let failed = seen ? command.nonSuccessCalls.map(String.init) ?? dash : dash
        let retried = seen ? command.retriedCalls.map(String.init) ?? dash : dash
        figure(L("calls with an error response: \(failed)"))
        figure(L("calls retried: \(retried)"))
        if let unanswered = command.callsWithoutResponse, unanswered > 0 {
            figure(unanswered == 1 ? L("1 call without a response")
                   : L("\(unanswered) calls without a response"))
        }
        if command.droppedLines > 0 {
            figure(command.droppedLines == 1 ? L("1 jamf-cli log line not read")
                   : L("\(command.droppedLines) jamf-cli log lines not read"))
        }
        if let waited = command.throttleWaitSeconds, waited > 0 {
            figure(L("rate-limit wait \(duration(seconds: waited))"))
        }
        return pieces.joined(separator: "  ·  ")
    }

    /// Spaces that do not break, so "about 3.2 MB" or "3 jamf-cli log lines not read" never splits
    /// across two lines of a narrow card.
    private static func keptTogether(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "\u{00A0}")
    }
}

/// The card's state: what is ticked, the run in flight and the result on show. One per card, so
/// a profile switch or the demo toggle (a new card) starts clean.
@MainActor @Observable
final class SourceTimingCardModel {
    /// A result on show: from this run, or the saved file read at open.
    struct Shown: Equatable {
        var record: SourceTiming
        var saved: SourceTimingService.Saved
        var skipReasons: [String: String]
    }

    var selected: Set<String> = []
    private(set) var running = false
    private(set) var progress: SourceTimingService.Progress?
    private(set) var shown: Shown?
    /// A saved file is there and was not read; never shown as "no result".
    private(set) var savedUnreadable = false
    private(set) var failure: String?
    /// Why a run cannot start now (a collect or another timing run holds the lock), or nil.
    private(set) var holdRefusal: String?
    private var task: Task<Void, Never>?
    private let executor: any CLIExecutor
    private let dependencies: SourceTimingService.Dependencies
    /// Who holds the lock now, read off the main actor; a test supplies its own.
    private let holdReader: @Sendable () async -> String?

    init(
        executor: any CLIExecutor = DefaultCLIExecutor(bridge: CLIBridge()),
        dependencies: SourceTimingService.Dependencies = .live,
        holdReader: @escaping @Sendable () async -> String? = {
            await CLIBridge.collectRefusalOffMain()?.errorDescription
        }
    ) {
        self.executor = executor
        self.dependencies = dependencies
        self.holdReader = holdReader
    }

#if DEBUG
    /// A model showing a state, for previews.
    convenience init(
        shown: Shown?, running: Bool = false, progress: SourceTimingService.Progress? = nil,
        failure: String? = nil, savedUnreadable: Bool = false, selected: Set<String> = []
    ) {
        self.init()
        self.shown = shown
        self.running = running
        self.progress = progress
        self.failure = failure
        self.savedUnreadable = savedUnreadable
        self.selected = selected
    }
#endif

    func loadSaved(profile: String) async {
        let dependencies = dependencies
        let loaded = await Task.detached {
            SourceTimingService.load(profile: profile, dependencies: dependencies)
        }.value
        // A run that ended while the file was being read is newer than the file.
        guard !running, shown == nil else { return }
        switch loaded {
        case .none: break
        case .unreadable: savedUnreadable = true
        case .result(let record):
            guard let url = try? SourceTimingService.fileURL(
                profile: profile, dependencies: dependencies) else {
                savedUnreadable = true
                return
            }
            shown = Shown(record: record, saved: .file(url), skipReasons: [:])
        }
    }

    func refreshHold() async {
        holdRefusal = await holdReader()
    }

    /// Asks again every `interval` while a hold shows, until it clears. A tick in another
    /// process holds the lock without changing anything the card watches, so the note and the
    /// disabled button would otherwise stay until the screen is reopened. Ends when the task is
    /// cancelled (the card going away).
    func watchHold(every interval: Duration = .seconds(5)) async {
        await refreshHold()
        while holdRefusal != nil, !running {
            do { try await Task.sleep(for: interval) } catch { return }
            await refreshHold()
        }
    }

    func start(profile: String, kinds: [String]) {
        guard !running, !kinds.isEmpty else { return }
        running = true
        failure = nil
        progress = nil
        let executor = executor
        let dependencies = dependencies
        task = Task { [weak self] in
            let result: Result<SourceTimingService.Result, Error>
            do {
                result = .success(try await SourceTimingService.run(
                    profile: profile, kinds: kinds, executor: executor,
                    dependencies: dependencies,
                    onProgress: { update in
                        Task { @MainActor in
                            if self?.running == true { self?.progress = update }
                        }
                    }))
            } catch {
                result = .failure(error)
            }
            self?.finish(result)
        }
    }

    /// Stops the command running and records the rest as stopped; the partial result is kept.
    func stop() { task?.cancel() }

    private func finish(_ result: Result<SourceTimingService.Result, Error>) {
        running = false
        progress = nil
        task = nil
        switch result {
        case .success(let done):
            shown = Shown(record: done.record, saved: done.saved, skipReasons: done.skipReasons)
            // Only a new file replaces an unreadable one; a run that was not kept leaves it.
            if case .file = done.saved { savedUnreadable = false }
        case .failure(let error):
            failure = SourceTimingText.message(for: error)
        }
        Task { await refreshHold() }
    }
}

/// Data Sources: tick up to five commands, time them once with jamf-cli's `-v` request log, and
/// read how long each call took. The result stays on this Mac for the next diagnostic bundle.
/// Hidden when no row can be timed.
struct SourceTimingCard: View {
    let plan: CollectSourcesPlan?
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var model: SourceTimingCardModel
    @State private var commandsOpen: Bool

    init(
        plan: CollectSourcesPlan?, model: SourceTimingCardModel = SourceTimingCardModel(),
        commandsOpen: Bool = false
    ) {
        self.plan = plan
        _model = State(initialValue: model)
        _commandsOpen = State(initialValue: commandsOpen)
    }

    private var rows: [CollectSourcesPlan.Source] { plan?.timeableSources ?? [] }

    /// A command stops at the limit a collect gives its kind (an hour at most).
    private var lockMinutes: Int { Int(ReportEngine.collectKindTimeout / 60) }

    private var chosen: [String] {
        rows.filter { model.selected.contains($0.kind) }.map(\.kind)
    }

    /// Why Time selected is off, in words the card shows; demo has its own hover text.
    private var blockedReason: String? {
        let installed = workspace.jamfCLIVersion
        if !JamfCLIInstaller.supports(SourceTiming.minimumJamfCLI, installed: installed) {
            return SourceTimingText.versionNeeded(installed: installed)
        }
        return model.holdRefusal
    }

    private var buttonDisabled: Bool {
        if model.running { return false }
        return workspace.demoMode || blockedReason != nil || chosen.isEmpty
    }

    var body: some View {
        if !rows.isEmpty {
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    Text("""
                        Runs each ticked command once with jamf-cli's request log on and records \
                        how long its calls take and how large the answers are. It only reads from \
                        the server. A command that passes a collect's time limit is stopped, and \
                        what it read until then is kept.
                        """)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("""
                        While it runs, no collect can start. \
                        A command can take up to \(lockMinutes) minutes.
                        """)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                    if !workspace.demoMode, !model.running, let reason = blockedReason {
                        note(reason, icon: "exclamationmark.circle", color: Theme.Colors.gold)
                    }
                    runStatus
                    resultBlock
                    commandRows
                }
            }
            .frame(maxWidth: .infinity)
            .task(id: workspace.demoMode) {
                if !workspace.demoMode { await model.loadSaved(profile: workspace.profile) }
            }
            .task(id: "\(workspace.isAnyCollectInFlight)|\(model.running)") {
                if !workspace.demoMode { await model.watchHold() }
            }
            .onDisappear { model.stop() }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "stopwatch")
                .foregroundStyle(Theme.Colors.tealBright)
                .font(.title3)
                .accessibilityHidden(true)
            SectionHeader(title: L("Source timing"))
            Spacer()
            Button(model.running ? L("Stop") : SourceTimingText.timeButton(ticked: chosen.count)) {
                if model.running {
                    model.stop()
                } else {
                    model.start(profile: workspace.profile, kinds: chosen)
                }
            }
            .disabled(buttonDisabled)
            .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
        }
    }

    /// A plan lists every command a collect can run (about fifty), so the list sits in a
    /// disclosure, closed until asked for; a list scrolling inside the page's own scroll view
    /// traps the trackpad.
    private var commandRows: some View {
        DisclosureGroup(isExpanded: $commandsOpen) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(rows) { row in
                    let atCap = !model.selected.contains(row.kind)
                        && chosen.count >= SourceTiming.commandCap
                    let disabled = model.running || atCap
                    let rowHelp = atCap
                        ? L("Up to \(SourceTiming.commandCap) commands at once; untick one first")
                        : row.command
                    Toggle(isOn: tick(row.kind)) {
                        Mono(text: row.command,
                             color: disabled ? Theme.Text.disabled(contrast) : Theme.Text.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(rowHelp)
                    }
                    .toggleStyle(.checkbox)
                    .disabled(disabled)
                }
                Text("""
                    Pick up to \(SourceTiming.commandCap) commands. \
                    Leaving this screen stops a run.
                    """)
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        } label: {
            HStack(alignment: .firstTextBaseline) {
                Text("Choose commands")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.Text.primary)
                Spacer()
                Text(L("\(chosen.count) of \(SourceTiming.commandCap) commands ticked"))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
    }

    private func tick(_ kind: String) -> Binding<Bool> {
        Binding(
            get: { model.selected.contains(kind) },
            set: { on in
                if on { model.selected.insert(kind) } else { model.selected.remove(kind) }
            })
    }

    @ViewBuilder
    private var runStatus: some View {
        if model.running {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if let progress = model.progress {
                    Text(L("Timing \(progress.position) of \(progress.total): \(progress.command)"))
                        .font(.caption)
                        .foregroundStyle(Theme.Text.secondary)
                        .lineLimit(2)
                } else {
                    Text("Starting").font(.caption).foregroundStyle(Theme.Text.secondary)
                }
            }
        }
        if let failure = model.failure {
            note(failure, icon: "exclamationmark.triangle.fill", color: Theme.Colors.danger)
                .announces(failure)
        }
    }

    @ViewBuilder
    private var resultBlock: some View {
        if model.savedUnreadable {
            note(L("The saved result could not be read"), icon: "exclamationmark.circle",
                 color: Theme.Colors.gold)
        }
        if let shown = model.shown {
            VStack(alignment: .leading, spacing: 8) {
                let started = shown.record.startedAt.formatted(date: .abbreviated, time: .shortened)
                Text(L("Timed \(started)"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.Text.secondary)
                ForEach(Array(shown.record.commands.enumerated()), id: \.offset) { _, command in
                    resultRow(command, skipReason: shown.skipReasons[command.kind])
                }
                footer(shown.saved)
            }
            .padding(.top, 4)
        }
    }

    private func resultRow(_ command: SourceTiming.Command, skipReason: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Mono(text: command.command, color: Theme.Text.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(command.command)
                Spacer(minLength: 8)
                Pill(text: SourceTimingText.outcome(command),
                     tone: SourceTimingText.tone(command))
            }
            Text(SourceTimingText.summary(command, skipReason: skipReason))
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func footer(_ saved: SourceTimingService.Saved) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            switch saved {
            case .file(let url):
                Text("Saved on this Mac for the next diagnostic bundle")
                    .font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
                Spacer()
                Button("Show in Finder") { SystemActions.reveal(url) }
            case .notKept:
                Text("Nothing was kept, so the last saved result stays")
                    .font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
            case .failed:
                Text("This result could not be saved and shows only until you leave this screen")
                    .font(.caption).foregroundStyle(Theme.Colors.gold)
            }
        }
    }

    private func note(_ text: String, icon: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color).accessibilityHidden(true)
            Text(text).font(.caption).foregroundStyle(Theme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#if DEBUG
private func previewPlan(_ product: ProfileProductType = .jamfPro) -> CollectSourcesPlan {
    CollectSourcesPlan.build(.init(product: product, profile: "demo", installedVersion: "1.38.0"))
}

/// The plan's longest row as Data Sources shows it (the Pro computers list, with its section
/// list), so a preview carries real, long text. Picked by length, not named, so this file reads
/// no device kind (`FleetScopeReaderScanTests`).
private func previewLongRow() -> (kind: String, command: String) {
    let row = previewPlan().timeableSources.max { $0.command.count < $1.command.count }
    return (row?.kind ?? "unknown", row?.command ?? "pro computers list")
}

private func previewCall(_ path: String?, headers: Int, total: Int? = nil) -> SourceTiming.Call {
    .init(method: "GET", path: path, page: nil, pageSize: nil, status: path == nil ? nil : 200,
          headersMs: headers, totalMs: total, size: nil, approxBytes: nil, drained: nil,
          retry: nil)
}

private func previewCommand(
    _ command: String, kind: String, outcome: SourceTiming.Outcome = .finished,
    wall: Double? = 12.4, exit: Int? = 0, calls: [SourceTiming.Call] = [], seen: Int? = nil,
    dropped: Int = 0, waited: Double? = nil, failed: Int = 0, retried: Int = 0,
    unanswered: Int? = nil
) -> SourceTiming.Command {
    let measured = wall != nil && (seen ?? calls.count) > 0
    return SourceTiming.Command(
        kind: kind, product: "pro", command: command, outcome: outcome, exitCode: exit,
        wallSeconds: wall, callsSeen: seen ?? calls.count, droppedLines: dropped,
        throttleWaitSeconds: waited, approxBytesTotal: measured ? 3_400_000 : nil,
        nonSuccessCalls: wall == nil ? nil : failed, retriedCalls: wall == nil ? nil : retried,
        callsWithoutResponse: unanswered, calls: calls)
}

private func previewShown(
    _ commands: [SourceTiming.Command], saved: SourceTimingService.Saved
) -> SourceTimingCardModel.Shown {
    SourceTimingCardModel.Shown(
        record: SourceTiming(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), jamfCLIVersion: "1.38.0",
            commands: commands),
        saved: saved, skipReasons: [:])
}

private let previewFile = SourceTimingService.Saved.file(
    URL(fileURLWithPath: "/tmp/source-timing.json"))

private func previewResult() -> SourceTimingCardModel.Shown {
    previewShown([
        previewCommand(
            previewLongRow().command, kind: previewLongRow().kind,
            calls: [
                previewCall("/api/v3/computers-inventory", headers: 410, total: 1_840),
                previewCall(nil, headers: 90),
            ], seen: 69),
        previewCommand(
            "pro scripts list", kind: "scripts",
            outcome: .stoppedAtLimit, wall: 180, exit: nil,
            calls: [previewCall("/api/v1/scripts", headers: 900, total: 2_100)], seen: 12),
        previewCommand(
            "pro patch-software-titles list", kind: "patch-software-titles",
            outcome: .skipped, wall: nil),
        previewCommand(
            "protect computers list", kind: "protect-overview", outcome: .launchFailed,
            wall: nil),
    ], saved: previewFile)
}

/// Every phrase the summary line can carry, on a command that exited non-zero.
private func previewAllPhrases() -> SourceTimingCardModel.Shown {
    previewShown([
        previewCommand(
            previewLongRow().command, kind: previewLongRow().kind, wall: 125,
            exit: 4,
            calls: [
                previewCall("/api/v3/computers-inventory", headers: 410, total: 1_840),
                previewCall("/api/v1/scripts", headers: 90, total: 120),
            ], seen: 69, dropped: 3, waited: 4.5, failed: 3, retried: 2, unanswered: 2),
    ], saved: .failed)
}

/// The Sources page's content width at `minSupportedWidth`: the page less its padding and the
/// scroller a legacy-scrollbar Mac draws.
private let previewContentWidth =
    PageScaffold<EmptyView>.minSupportedWidth - 2 * Theme.Metrics.pagePadH - 17

@MainActor
private func previewCard(
    _ model: SourceTimingCardModel, version: String? = "1.38.0", demo: Bool = false,
    product: ProfileProductType = .jamfPro, commandsOpen: Bool = false
) -> some View {
    let workspace = WorkspaceStore(demoMode: demo)
    workspace.jamfCLIVersion = version
    return SourceTimingCard(plan: previewPlan(product), model: model, commandsOpen: commandsOpen)
        .environment(workspace)
        .padding(16)
        .preferredColorScheme(.dark)
        .frame(width: previewContentWidth + 32)
}

private func previewKinds(_ count: Int) -> Set<String> {
    Set(previewPlan().timeableSources.prefix(count).map(\.kind))
}

#Preview("Source timing: result") {
    previewCard(SourceTimingCardModel(shown: previewResult()))
}

#Preview("Source timing: running") {
    previewCard(SourceTimingCardModel(shown: nil, running: true))
}

#Preview("Source timing: jamf-cli too old") {
    previewCard(SourceTimingCardModel(shown: nil), version: "1.37.0")
}

#Preview("Source timing: demo") {
    previewCard(SourceTimingCardModel(shown: nil), demo: true)
}

#Preview("Source timing: Jamf School") {
    previewCard(SourceTimingCardModel(shown: nil), product: .jamfSchool, commandsOpen: true)
}

#Preview("Source timing: one ticked, list open") {
    previewCard(
        SourceTimingCardModel(shown: nil, selected: [previewLongRow().kind]), commandsOpen: true)
}

#Preview("Source timing: five ticked") {
    previewCard(SourceTimingCardModel(shown: nil, selected: previewKinds(5)), commandsOpen: true)
}

#Preview("Source timing: running a long command") {
    previewCard(SourceTimingCardModel(
        shown: nil, running: true,
        progress: .init(position: 2, total: 3, command: previewLongRow().command),
        selected: previewKinds(3)))
}

#Preview("Source timing: notes and every phrase") {
    previewCard(SourceTimingCardModel(
        shown: previewAllPhrases(),
        failure: "Source timing is running — try again when it finishes",
        savedUnreadable: true))
}

#Preview("Source timing: nothing measured") {
    previewCard(SourceTimingCardModel(shown: previewShown([
        previewCommand(
            previewLongRow().command, kind: previewLongRow().kind, outcome: .launchFailed,
            wall: nil),
        // Exit 0 and log lines, but no call among them: amber, not a clean finish.
        previewCommand("pro scripts list", kind: "scripts", wall: 3.1, dropped: 40),
    ], saved: .notKept)))
}

#Preview("Source timing: on the Sources page") {
    SourcesView()
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 1700)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
