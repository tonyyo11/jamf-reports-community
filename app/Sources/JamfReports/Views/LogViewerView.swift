import SwiftUI
import AppKit

/// Snapshot+refresh viewer over the in-app `LogBuffer` (this session's diagnostic
/// events), embedded in Settings → Diagnostics. Loads on appear and on manual
/// Refresh — no continuous polling. Filter by minimum level, time window, and
/// free-text search (which also matches the `[category]` prefix). Messages are
/// `LogRedactor`-scrubbed at display, and also stripped of every known profile's Jamf host and
/// tenant IDs on export (`redactedForSharing`). Demo mode shows the demo org's run instead of this
/// session's buffer and does not export.
struct LogViewerView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @State private var entries: [LogEntry] = []
    @State private var search = ""
    @FocusState private var isSearchFocused: Bool
    @State private var minLevel: LogEntry.Level = .info
    @State private var windowHours = 4
    @State private var isLoading = false

    private var filtered: [LogEntry] {
        guard !search.isEmpty else { return entries }
        return entries.filter {
            $0.message.localizedCaseInsensitiveContains(search)
                || $0.category.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            controls
            if filtered.isEmpty {
                EmptyStateView(
                    systemImage: "doc.text.magnifyingglass",
                    title: L("No diagnostic events yet"),
                    message: workspace.demoMode
                        ? L("No demo events match these filters.")
                        : L("Events are captured as you use the app this session — trigger a Refresh or report run, then Refresh this view.")
                )
            } else {
                logRows
            }
        }
        .task(id: workspace.demoMode) { await load() }
    }

    /// The events to list: the demo org's run in demo mode, measured from the
    /// demo's "now", otherwise this session's buffer.
    static func events(demoMode: Bool, minLevel: LogEntry.Level, windowHours: Int,
                       buffer: LogBuffer = .shared, now: Date = Date()) -> [LogEntry] {
        let window = -Double(windowHours) * 3600
        guard demoMode else {
            return buffer.snapshot(minLevel: minLevel, since: now.addingTimeInterval(window))
        }
        return LogBuffer.select(
            DemoData.diagnosticEvents, minLevel: minLevel,
            since: DemoData.referenceDate.addingTimeInterval(window))
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Picker("Level", selection: $minLevel) {
                Text("Debug").tag(LogEntry.Level.debug)
                Text("Info").tag(LogEntry.Level.info)
                Text("Notice").tag(LogEntry.Level.notice)
                Text("Error").tag(LogEntry.Level.error)
            }
            .labelsHidden()
            .frame(width: 120)
            Picker("Window", selection: $windowHours) {
                Text("1h").tag(1); Text("4h").tag(4); Text("24h").tag(24)
            }
            .labelsHidden()
            .frame(width: 100)
            TextField("Search", text: $search).textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)
                .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in isSearchFocused = true }
            Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .disabled(isLoading)
            Button { export() } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .disabled(filtered.isEmpty || workspace.demoMode)
                .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
        }
    }

    private var logRows: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(filtered) { entry in
                    Text("\(time(entry.date))  [\(entry.category)]  \(LogRedactor.redact(entry.message))")
                        .font(Theme.Fonts.mono(11.5))
                        .foregroundStyle(color(for: entry.level))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(14)
        }
        .frame(minHeight: 220, maxHeight: 360)
        .background(Theme.Colors.codeBG)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @MainActor private func load() async {
        isLoading = true
        defer { isLoading = false }
        entries = Self.events(
            demoMode: workspace.demoMode, minLevel: minLevel, windowHours: windowHours)
    }

    private func export() {
        guard !workspace.demoMode else { return }
        let body = filtered.map { "\(time($0.date)) [\($0.category)] \($0.message)" }.joined(separator: "\n")
        // The buffer mixes every profile collected this session, so seed all of them.
        let profiles = workspace.profiles.map(\.name)
        Task {
            let (scrubbed, listed) = await Task.detached {
                LogRedactor.noticingGaps {
                    LogRedactor.redactedForSharing(body, profiles: profiles)
                }
            }.value
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "jamf-reports-logs.txt"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try Data(scrubbed.utf8).write(to: url, options: .atomic)
                SystemActions.warnOfSharingGap(isListed: listed)
            } catch {
                workspace.toast = Toast(
                    message: L("Could not export logs: \(error.localizedDescription)"),
                    style: .danger)
            }
        }
    }

    private func color(for level: LogEntry.Level) -> Color {
        switch level {
        case .error, .fault: return Theme.Colors.dangerSoft
        case .notice: return Theme.Colors.warnSoft
        case .debug: return Theme.Colors.fgMuted
        case .info: return Theme.Colors.fg2
        }
    }

    private func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .standard)
    }
}
