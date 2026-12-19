import SwiftUI

/// What the Source timing card says about a record, apart from the view so a test can pin it.
/// Every measured value is Optional in the record, so an absent one reads as a dash, never 0.
enum SourceTimingText {
    static let dash = "—"

    static func versionNeeded(installed: String?) -> String {
        let minimum = SourceTiming.minimumJamfCLI
        guard let installed else { return L("Needs jamf-cli \(minimum) or later; jamf-cli was not found") }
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

    /// A command that ran to its end but exited non-zero is not shown as a success.
    static func tone(_ command: SourceTiming.Command) -> Pill.Tone {
        if command.outcome == .finished, let code = command.exitCode, code != 0 { return .warn }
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
        guard let seconds, seconds >= 0 else { return dash }
        return duration(milliseconds: Int((seconds * 1_000).rounded()))
    }

    static func size(bytes: Int?) -> String {
        guard let bytes else { return dash }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// "N calls" or, when the cap kept fewer than were seen, "N of M calls".
    static func calls(_ command: SourceTiming.Command) -> String {
        let kept = command.calls.count
        if command.callsSeen > kept { return L("\(kept) of \(command.callsSeen) calls") }
        return command.callsSeen == 1 ? L("1 call") : L("\(command.callsSeen) calls")
    }

    /// The slowest kept call with its path; a call whose request line was lost to parallel calls
    /// has no path, and the text says so.
    static func slowest(_ command: SourceTiming.Command) -> String {
        let timed = command.calls.filter { $0.elapsedMs != nil }
        guard let call = timed.max(by: { ($0.elapsedMs ?? 0) < ($1.elapsedMs ?? 0) }),
              let milliseconds = call.elapsedMs else { return L("slowest response \(dash)") }
        let time = duration(milliseconds: milliseconds)
        guard let path = call.path else {
            return L("slowest response \(time), path unknown (parallel calls)")
        }
        return L("slowest response \(time) on \(path)")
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
        if let code = command.exitCode, code != 0 { pieces.append(L("exit code \(code)")) }
        pieces.append(L("took \(duration(seconds: command.wallSeconds))"))
        pieces.append(calls(command))
        pieces.append(slowest(command))
        pieces.append(L("about \(size(bytes: command.approxBytesTotal))"))
        // Nothing read is not "none failed": a dash, so a format change is not read as a clean run.
        let seen = command.callsSeen > 0
        pieces.append(L("non-2xx \(seen ? command.nonSuccessCalls.map(String.init) ?? dash : dash)"))
        pieces.append(L("retried \(seen ? command.retriedCalls.map(String.init) ?? dash : dash)"))
        if command.droppedLines > 0 {
            pieces.append(command.droppedLines == 1 ? L("1 other line skipped")
                          : L("\(command.droppedLines) other lines skipped"))
        }
        if let waited = command.throttleWaitSeconds, waited > 0 {
            pieces.append(L("rate-limit wait \(duration(seconds: waited))"))
        }
        return pieces.joined(separator: "  ·  ")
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

    init(
        executor: any CLIExecutor = DefaultCLIExecutor(bridge: CLIBridge()),
        dependencies: SourceTimingService.Dependencies = .live
    ) {
        self.executor = executor
        self.dependencies = dependencies
    }

    /// A model showing a result, for previews.
    convenience init(shown: Shown?, running: Bool = false) {
        self.init()
        self.shown = shown
        self.running = running
    }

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
        holdRefusal = await CLIBridge.collectRefusalOffMain()?.errorDescription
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
            savedUnreadable = false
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

    init(plan: CollectSourcesPlan?, model: SourceTimingCardModel = SourceTimingCardModel()) {
        self.plan = plan
        _model = State(initialValue: model)
    }

    /// About eight rows; the rest scroll. A fixed height, since a `ScrollView` offered no height
    /// can collapse to nothing.
    private static let listHeight: CGFloat = 190
    private static let rowHeight: CGFloat = 24

    private var rows: [CollectSourcesPlan.Source] { plan?.timeableSources ?? [] }

    private var chosen: [String] {
        rows.filter { model.selected.contains($0.kind) }.map(\.kind)
    }

    /// Why Time selected is off, in words the card shows; demo has its own hover text.
    private var blockedReason: String? {
        if !JamfCLIInstaller.supports(SourceTiming.minimumJamfCLI, installed: workspace.jamfCLIVersion) {
            return SourceTimingText.versionNeeded(installed: workspace.jamfCLIVersion)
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
                    Text("Runs each ticked command once with jamf-cli's request log on and records how long its calls take and how large the answers are. It only reads from the server. A command that passes a collect's time limit is stopped, and what it read until then is kept.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                    if !workspace.demoMode, !model.running, let reason = blockedReason {
                        note(reason, icon: "exclamationmark.circle", color: Theme.Colors.gold)
                    }
                    commandRows
                    runStatus
                    resultBlock
                }
            }
            .frame(maxWidth: .infinity)
            .task(id: workspace.demoMode) {
                if !workspace.demoMode { await model.loadSaved(profile: workspace.profile) }
            }
            .task(id: "\(workspace.isAnyCollectInFlight)|\(model.running)") {
                if !workspace.demoMode { await model.refreshHold() }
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
            Button(model.running ? L("Stop") : L("Time selected")) {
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

    /// A plan lists every command a collect can run (about fifty), so the list scrolls inside
    /// the card instead of pushing the result off the screen.
    private var commandRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows) { row in
                        Toggle(isOn: tick(row.kind)) {
                            Mono(text: row.command, color: Theme.Text.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(row.command)
                        }
                        .toggleStyle(.checkbox)
                        .disabled(model.running || (!model.selected.contains(row.kind)
                            && chosen.count >= SourceTiming.commandCap))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(Self.listHeight, CGFloat(rows.count) * Self.rowHeight))
            Text("Pick up to \(SourceTiming.commandCap) commands. Leaving this screen stops a run.")
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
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
                Text(L("Timed \(shown.record.startedAt.formatted(date: .abbreviated, time: .shortened))"))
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
                Pill(text: SourceTimingText.outcome(command.outcome),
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
                Text("Nothing was measured, so the last saved result stays")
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
private func previewCommand(
    _ command: String, kind: String, outcome: SourceTiming.Outcome = .finished,
    wall: Double? = 12.4, calls: [SourceTiming.Call] = [], seen: Int? = nil
) -> SourceTiming.Command {
    SourceTiming.Command(
        kind: kind, product: "pro", command: command, outcome: outcome, exitCode: 0,
        wallSeconds: wall, callsSeen: seen ?? calls.count, droppedLines: 0,
        throttleWaitSeconds: nil, approxBytesTotal: wall == nil ? nil : 3_400_000,
        nonSuccessCalls: wall == nil ? nil : 0, retriedCalls: wall == nil ? nil : 0,
        calls: calls)
}

private let previewShown = SourceTimingCardModel.Shown(
    record: SourceTiming(
        startedAt: Date(timeIntervalSince1970: 1_800_000_000), jamfCLIVersion: "1.38.0",
        commands: [
            previewCommand(
                "pro computers list", kind: "computers",
                calls: [
                    .init(method: "GET", path: "/api/v3/computers-inventory", page: 0,
                          pageSize: 100, status: 200, headersMs: 410, totalMs: 1_840,
                          size: "1.4 MB", approxBytes: 1_468_006, drained: true, retry: nil),
                    .init(method: "GET", path: nil, page: nil, pageSize: nil, status: nil,
                          headersMs: 90, totalMs: nil, size: nil, approxBytes: nil,
                          drained: nil, retry: nil),
                ], seen: 69),
            previewCommand(
                "pro scripts list", kind: "scripts", outcome: .stoppedAtLimit, wall: 180,
                calls: []),
            previewCommand(
                "pro patch-software-titles list", kind: "patch-software-titles",
                outcome: .skipped, wall: nil),
            previewCommand(
                "protect computers list", kind: "protect-overview", outcome: .launchFailed,
                wall: nil),
        ]),
    saved: .file(URL(fileURLWithPath: "/tmp/source-timing.json")), skipReasons: [:])

private func previewPlan(_ product: ProfileProductType = .jamfPro) -> CollectSourcesPlan {
    CollectSourcesPlan.build(.init(product: product, profile: "demo", installedVersion: "1.38.0"))
}

@MainActor
private func previewCard(
    _ model: SourceTimingCardModel, version: String? = "1.38.0", demo: Bool = false,
    product: ProfileProductType = .jamfPro
) -> some View {
    let workspace = WorkspaceStore(demoMode: demo)
    workspace.jamfCLIVersion = version
    return SourceTimingCard(plan: previewPlan(product), model: model)
        .environment(workspace)
        .padding(16)
        .preferredColorScheme(.dark)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
}

#Preview("Source timing: result") {
    previewCard(SourceTimingCardModel(shown: previewShown))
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
    previewCard(SourceTimingCardModel(shown: nil), product: .jamfSchool)
}
#endif
