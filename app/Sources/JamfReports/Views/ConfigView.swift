import SwiftUI
import AppKit
import TipKit

/// Bounds-checked binding to an array element by index.
///
/// `ForEach(array.indices, id: \.self)` re-evaluates a row's body for an index
/// that no longer exists during SwiftUI's removal diff. A plain
/// `$array[index]` binding traps (`Array index out of range`) when its getter
/// runs against the shrunken array — the crash seen when deleting a Security
/// Agent / Custom EA / Compliance Benchmark row. This binding returns `default`
/// for an out-of-range read and ignores an out-of-range write, so the
/// disappearing row renders harmlessly instead of crashing.
@MainActor
func safeElementBinding<T>(
    _ array: Binding<[T]>, _ index: Int, default fallback: T
) -> Binding<T> {
    Binding(
        get: { index >= 0 && index < array.wrappedValue.count
            ? array.wrappedValue[index] : fallback },
        set: { newValue in
            if index >= 0 && index < array.wrappedValue.count {
                array.wrappedValue[index] = newValue
            }
        }
    )
}

// MARK: - ConfigView

struct ConfigView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    /// A problem to show instead of reading one, for a state the demo data does not reach.
    private let pinnedProblem: String?
    /// The same for what a save left as typed.
    private let pinnedReport: ConfigSaveReport?
    /// The same for the held sections of other screens.
    private let pinnedSections: [ConfigHeldBlock]?

    init(
        pinnedProblem: String? = nil, pinnedReport: ConfigSaveReport? = nil,
        pinnedSections: [ConfigHeldBlock]? = nil
    ) {
        self.pinnedProblem = pinnedProblem
        self.pinnedReport = pinnedReport
        self.pinnedSections = pinnedSections
    }

    enum ConfigTab: String, CaseIterable {
        case agents, eas, thresholds, platform, output, scoring, fromFile
        var label: String {
            switch self {
            case .agents:     L("Security Agents")
            case .eas:        L("Custom EAs")
            case .thresholds: L("Thresholds")
            case .platform:   L("Platform API")
            case .output:     L("Output & Branding")
            case .scoring:    L("Scoring")
            case .fromFile:   L("From config.yaml")
            }
        }
        var icon: String {
            switch self {
            case .agents:     "shield"
            case .eas:        "sparkles"
            case .thresholds: "bolt"
            case .platform:   "arrow.triangle.branch"
            case .output:     "folder"
            case .scoring:    "scalemass"
            case .fromFile:   "doc.text"
            }
        }
        /// Lets the strip fit PageScaffold.minSupportedWidth when the full labels do not.
        var shortLabel: String {
            switch self {
            case .agents:   L("Agents")
            case .eas:      L("EAs")
            case .platform: L("Platform")
            case .output:   L("Output")
            case .fromFile: L("From file")
            default:        label
            }
        }

        /// The tabs a workspace can use. Jamf School has no security agents, Extension
        /// Attributes, Platform API or score, so it keeps Thresholds, Output and the file view.
        static func offered(_ environment: EnvironmentProducts) -> [ConfigTab] {
            if environment.isSchool || environment.isProtectOnly {
                return [.thresholds, .output, .fromFile]
            }
            return environment.has(.platform) ? allCases : allCases.filter { $0 != .platform }
        }
    }

    // MARK: Save-status feedback pill

    enum SaveStatus: Equatable {
        case idle, saving, saved, error(String)
    }

    /// A save's state with the workspace it was for: the screen stays when the workspace changes,
    /// and shows `idle` for another one (`ProfileSaveNote` does the same for a sentence).
    struct ProfileSaveStatus: Equatable {
        var profile = ""
        var status = SaveStatus.idle

        func shown(for live: String) -> SaveStatus { live == profile ? status : .idle }
    }

    @State private var tab: ConfigTab = .agents
    @State private var saveStatus = ProfileSaveStatus()
    private var shownSaveStatus: SaveStatus { saveStatus.shown(for: workspace.profile) }
    @State private var saveTask: Task<Void, Never>?
    /// Key-path detail from the report engine's strict parse, when it fails
    /// on a file the lenient GUI editor tolerates (#181 recovery card).
    @State private var engineParseDetail: String?
    /// `Line N: …` for each line the YAML reader did not take as written.
    @State private var parseNotes: [String] = []
    @State private var showRestoreConfirm = false
    /// A Save found config.yaml changed since the screen read it, and wrote nothing.
    @State private var changedOnDisk = false
    /// Counts save results, so a second one with the same notice is spoken too.
    @State private var saveAttempts = 0
    /// What the last Save left as typed.
    @State private var saveReport: ConfigSaveReport?
    /// The held block whose Replace waits for its confirmation.
    @State private var replacing: ConfigHeldBlock?
    /// The sections other screens write that hold something the app could not read.
    @State private var heldSections: [ConfigHeldBlock] = []
    /// The held section whose Keep waits for its confirmation.
    @State private var keeping: ConfigHeldBlock?
    /// What config.yaml holds that the other tabs do not edit, for the From config.yaml tab.
    @State private var fileReading: ConfigFileReading = .sections(ConfigFileSections())
    /// config.yaml exists, whether or not the tab could read it.
    @State private var canRevealFile = false

    var body: some View {
        PageScaffold(spacing: 16) {
            header
            tabStrip
            if let problem = configProblem {
                configRecoveryCard(problem)
            }
            // The From config.yaml tab lists the skipped lines itself.
            let bannerNotes = tab == .fromFile ? [] : parseNotes
            if !workspace.configRepairedKeys.isEmpty || !bannerNotes.isEmpty {
                configHealedKeysCard(workspace.configRepairedKeys, notes: bannerNotes)
            }
            let report = pinnedReport ?? saveReport
            let notice = Self.saveNotice(changedOnDisk: changedOnDisk, report: report)
            // After a change on disk these are the old file's; Reload reads them again.
            let sections = changedOnDisk ? [] : pinnedSections ?? heldSections
            if notice != nil || !sections.isEmpty {
                saveNoticeCard(
                    notice ?? (title: L("Some sections of config.yaml were not read in full"),
                               lines: []),
                    // A line led by a tab goes with a Keep, among the sections.
                    held: changedOnDisk ? [] : (report?.held ?? []).filter { $0.tabLine == nil },
                    sections: sections)
            }
            tabContent
        }
        .task(id: "\(workspace.demoMode)|\(workspace.profile)") {
            changedOnDisk = false
            saveReport = nil
            replacing = nil
            keeping = nil
            showRestoreConfirm = false
            do {
                try await workspace.loadConfig()
            } catch {
                workspace.configError = ConfigLoader.screenText(for: error)
            }
            refreshEngineParseStatus()
        }
        .onChange(of: tab) { _, selected in
            if selected == .fromFile { refreshFileReading() }
        }
        .confirmationDialog(
            replacing.map { Self.replaceTitle($0) } ?? "",
            isPresented: Binding(
                get: { replacing != nil }, set: { if !$0 { replacing = nil } }),
            titleVisibility: .visible, presenting: replacing
        ) { held in
            Button("Replace", role: .destructive) { save(replacing: held.block) }
            Button("Cancel", role: .cancel) {}
        } message: { held in
            Text(verbatim: Self.replaceText(held, entriesShown: entriesShown(in: held.block)))
        }
        .confirmationDialog(
            keeping.map { Self.keepTitle($0) } ?? "",
            isPresented: Binding(get: { keeping != nil }, set: { if !$0 { keeping = nil } }),
            titleVisibility: .visible, presenting: keeping
        ) { held in
            Button("Remove the rest", role: .destructive) {
                save { try await $0.keepReadable(in: held.block) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { held in
            Text(verbatim: Self.keepText(held))
        }
        .confirmationDialog(
            "Restore the default config.yaml?",
            isPresented: $showRestoreConfirm, titleVisibility: .visible
        ) {
            Button("Restore default", role: .destructive) {
                Task {
                    if let failure = await workspace.restoreDefaultConfig() {
                        workspace.toast = Toast(message: failure, style: .danger)
                    }
                    refreshEngineParseStatus()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let summary = workspace.clearedConfigSummary()
            Text(
                (summary.isEmpty
                    ? L("This reseeds the default config.")
                    : L("This clears \(summary)."))
                + " Your current file is kept beside the new one as config.yaml.broken-<timestamp> — nothing is deleted, so you can copy values back. Rebuild quickly with Adopt EAs in Data Sources."
            )
        }
    }

    /// The first config problem to surface: the GUI editor's load error, or —
    /// when the editor copes but the report engine cannot parse the file —
    /// the engine decoder's key-path detail (#181).
    private var configProblem: String? {
        pinnedProblem ?? workspace.configError ?? engineParseDetail
    }

    /// Re-run the engine's strict parse and keep its key-path detail for the
    /// recovery card. The GUI's lenient YAMLCodec can tolerate a file that
    /// still breaks report generation, so both checks matter. Also lists the
    /// lines the reader did not take as written, for the healed-keys card.
    private func refreshEngineParseStatus() {
        refreshFileReading()
        heldSections = workspace.heldSections()
        guard !workspace.demoMode,
              let url = ProfileService.workspaceURL(for: workspace.profile)?
                  .appendingPathComponent("config.yaml"),
              ConfigLoader.isPresent(url) else {
            engineParseDetail = nil
            parseNotes = []
            return
        }
        parseNotes = ((try? ConfigLoader.readText(at: url))
            .flatMap { try? YAMLCodec.decode($0) }?.parseNotes ?? []).map(\.display)
        do {
            _ = try ConfigLoader.load(from: url)
            engineParseDetail = nil
        } catch let error as ConfigLoader.LoadError {
            engineParseDetail = error.keyPathDetail ?? ConfigLoader.screenText(for: error)
        } catch {
            engineParseDetail = error.localizedDescription
        }
    }

    private var configFileURL: URL? {
        ProfileService.workspaceURL(for: workspace.profile)?
            .appendingPathComponent("config.yaml")
    }

    /// Re-reads config.yaml for the From config.yaml tab only; the editors keep their state.
    private func refreshFileReading() {
        fileReading = ConfigFileReading.read(at: configFileURL, demoMode: workspace.demoMode)
        canRevealFile = ConfigFileReading.canReveal(at: configFileURL, demoMode: workspace.demoMode)
    }

    private func revealConfigFile() {
        guard !workspace.demoMode, let url = configFileURL else { return }
        SystemActions.reveal(url)
    }

    private func configRecoveryCard(_ problem: String) -> some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.Colors.danger)
                        .accessibilityHidden(true)
                    Text("Configuration file problem")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                }
                Text(problem)
                    .font(.footnote.monospaced())
                    .foregroundStyle(Theme.Colors.dangerSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Configuration error: \(problem)")
                HStack(spacing: 8) {
                    PNPButton(title: L("Open config.yaml"), icon: "doc.text", size: .sm) {
                        if let url = ProfileService.workspaceURL(for: workspace.profile)?
                            .appendingPathComponent("config.yaml") {
                            SystemActions.open(url)
                        }
                    }
                    PNPButton(title: L("Restore default config…"), style: .danger, size: .sm) {
                        showRestoreConfirm = true
                    }
                }
            }
        }
    }

    /// Informational card shown when the YAML parser auto-healed orphaned
    /// sequence items on load, or read some lines other than as written. Not a
    /// parse failure — the file is still readable. Saving heals the repaired
    /// keys only, so the Save button shows only for them.
    private func configHealedKeysCard(_ keys: [String], notes: [String]) -> some View {
        let text = Self.readerCardText(keys: keys, notes: notes)
        return Card(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "wand.and.sparkles")
                        .foregroundStyle(Theme.Colors.warn)
                        .accessibilityHidden(true)
                    Text(text.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    Pill(text: text.pill, tone: .warn)
                }
                Text(text.summary)
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Mono(text: text.detail, size: 11.5, color: Theme.Colors.warnSoft)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(text.detail)
                if !keys.isEmpty {
                    PNPButton(title: L("Save now"), icon: "checkmark", style: .gold, size: .sm) {
                        save()
                    }
                }
            }
        }
    }

    /// The healed-keys card's text, for repaired keys, `Line N: …` parse notes, or both. Notes
    /// past 20 are counted rather than listed.
    static func readerCardText(
        keys: [String], notes: [String]
    ) -> (title: String, pill: String, summary: String, detail: String) {
        let shown = notes.prefix(20) + (notes.count > 20 ? [L("…and \(notes.count - 20) more")] : [])
        let summary = [
            keys.isEmpty ? nil : L("The following YAML keys had malformed sequence items that were auto-reattached. The file reads correctly but is still malformed on disk. Save from this screen to persist the cleanup."),
            notes.isEmpty ? nil : L("The app did not read the lines below as written. Correct them in config.yaml."),
        ]
        return (
            title: keys.isEmpty
                ? L("Some lines in config.yaml were not read as written")
                : L("Config auto-healed on load"),
            pill: [
                keys.isEmpty ? nil : (keys.count == 1 ? L("\(keys.count) key") : L("\(keys.count) keys")),
                notes.isEmpty ? nil : (notes.count == 1 ? L("\(notes.count) line") : L("\(notes.count) lines")),
            ].compactMap { $0 }
                .joined(separator: " · "),
            summary: summary.compactMap { $0 }.joined(separator: " "),
            detail: [keys.isEmpty ? nil : keys.joined(separator: ", "),
                     shown.isEmpty ? nil : shown.joined(separator: "\n")]
                .compactMap { $0 }.joined(separator: "\n")
        )
    }

    /// What the last Save could not do, or nil when there is nothing to say.
    static func saveNotice(
        changedOnDisk: Bool, report: ConfigSaveReport?
    ) -> (title: String, lines: [String])? {
        if changedOnDisk {
            return (
                title: L("Not saved"),
                lines: [L("config.yaml changed on disk since this screen loaded it. Reload reads the file again and discards the changes you have not saved here.")]
            )
        }
        guard let report, !report.notes.isEmpty else { return nil }
        let title = !report.heldEdits && !report.otherEdits ? L("Saved with notes")
            : report.savedEdits || report.replacedBlock != nil || report.keptReadable != nil
                ? L("Partly saved") : L("Not saved")
        return (title: title, lines: report.notes)
    }

    static func replaceTitle(_ held: ConfigHeldBlock) -> String {
        L("Replace \(held.block) with what this screen shows")
    }

    /// What a Replace does to the block, for its confirmation. `entriesShown`: how many entries
    /// the screen has for a list block, nil for any other.
    static func replaceText(_ held: ConfigHeldBlock, entriesShown: Int?) -> String {
        var sentences = [held.keysText]
        if held.isWhole {
            sentences.append(L("""
                \(held.block) in config.yaml will hold only what this screen shows. Everything \
                else typed in it is removed.
                """))
            if held.block == "jamf_cli" {
                sentences.append(L("""
                    That includes settings from other screens: the login (profile), the data \
                    folder and the skipped sources.
                    """))
            }
        } else {
            sentences.append(L("""
                \(held.block) in config.yaml will hold what this screen shows. A key named \
                above that the screen does not show goes back to its default, and an entry \
                named above is removed.
                """))
            if let entriesShown {
                sentences.append(
                    L("Entries kept: \(entriesShown). Entries removed: \(held.unreadEntries)."))
            }
        }
        sentences.append(L("""
            Reports use the new values from the next run. If this workspace is shared, folders, \
            the file prefix, the logo and the skipped sources change on each Mac, this one \
            included, only after someone confirms them in Config Doctor on that Mac. A copy of \
            config.yaml is made first.
            """))
        return (sentences + goingToo(held)).joined(separator: " ")
    }

    /// What goes with a Replace or a Keep besides the text the app could not read.
    private static func goingToo(_ held: ConfigHeldBlock) -> [String] {
        var sentences: [String] = []
        if !held.inUse.isEmpty {
            sentences.append(L("""
                The settings under \(Localization.joinedNarrow(held.inUse)) that the app uses now \
                go too, and go back to their defaults.
                """))
        }
        if !held.editsLost.isEmpty {
            sentences.append(L("""
                Your unsaved changes to \(Localization.joined(held.editsLost)) on this screen go \
                too.
                """))
        }
        if let omitted = ConfigSaveReport.omissionNote(for: held.backupOmitted) {
            sentences.append(omitted)
        }
        return sentences
    }

    static func keepTitle(_ held: ConfigHeldBlock) -> String {
        L("Keep what the app could read in \(held.block)")
    }

    /// What a Keep does to the section, for its confirmation.
    static func keepText(_ held: ConfigHeldBlock) -> String {
        if let line = held.tabLine {
            return ([tabLineText(held, line)] + goingToo(held)).joined(separator: " ")
        }
        var sentences = [held.keysText]
        if held.readsNothing {
            sentences.append(L("""
                The app could read nothing in \(held.block), so the whole section is removed. A \
                copy of config.yaml is made first.
                """))
        } else {
            sentences.append(L("""
                Everything named above is removed. Everything else in \(held.block) stays. A copy \
                of config.yaml is made first.
                """))
            if held.hasComment { sentences.append(L("Comments in \(held.block) are not kept.")) }
        }
        if ["profiles", "protect", "school_cli"].contains(held.block) {
            sentences.append(L("""
                A login on a line that goes is not in use now and will not be used later unless \
                you connect it again.
                """))
        }
        return (sentences + goingToo(held)).joined(separator: " ")
    }

    private static func tabLineText(_ held: ConfigHeldBlock, _ line: Int) -> String {
        if held.losesOnlyTab {
            return L("""
                Line \(line) of config.yaml starts with a tab. Only that tab is removed, so \
                \(held.block) keeps the settings the app uses now. Every other line stays as \
                typed. A copy of config.yaml is made first.
                """)
        }
        if held.isOutsideSections {
            return L("""
                Line \(line) of config.yaml starts with a tab and takes the place of \
                \(held.block). That line is removed. Every other line stays as typed. A copy of \
                config.yaml is made first. After this, the app reads \(held.block) from the \
                rest of the file, or uses the defaults.
                """)
        }
        return L("""
            Line \(line) of config.yaml starts with a tab and takes the place of \
            \(held.block). That line is removed, and the lines under it count for the section \
            above it again. Every other line stays as typed. A copy of config.yaml is made \
            first. After this, the app reads \(held.block) from the rest of the file, or uses \
            the defaults.
            """)
    }

    private func entriesShown(in block: String) -> Int? {
        switch block {
        case "custom_eas": workspace.configState.customEAs.count
        case "security_agents": workspace.configState.securityAgents.count
        default: nil
        }
    }

    private func saveNoticeCard(
        _ notice: (title: String, lines: [String]), held: [ConfigHeldBlock],
        sections: [ConfigHeldBlock]
    ) -> some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.Colors.warn)
                        .accessibilityHidden(true)
                    Text(notice.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                }
                ForEach(notice.lines, id: \.self) { line in
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if changedOnDisk {
                    PNPButton(title: L("Reload"), icon: "arrow.clockwise", size: .sm) { reload() }
                }
                ForEach(held) { block in
                    PNPButton(title: Self.replaceTitle(block), size: .sm) { replacing = block }
                }
                ForEach(sections) { block in
                    let text = block.tabNote ?? block.keysText
                    // After a save the notice says it of a section this screen writes.
                    if !notice.lines.contains(where: { $0.hasPrefix(text) }) {
                        Text(text)
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !block.isBlocked {
                        PNPButton(title: Self.keepTitle(block), size: .sm) {
                            heldSections = workspace.heldSections()
                            keeping = heldSections.first { $0.id == block.id }
                        }
                    }
                }
            }
        }
        .announces(
            ([notice.title] + notice.lines).joined(separator: ". "), event: saveAttempts)
    }

    /// Reads config.yaml again, dropping the edits not yet saved; the notice says so.
    private func reload() {
        Task { @MainActor in
            do {
                try await workspace.loadConfig()
            } catch {
                workspace.configError = ConfigLoader.screenText(for: error)
            }
            changedOnDisk = false
            saveReport = nil
            refreshEngineParseStatus()
        }
    }

    // MARK: Tab strip

    /// Full labels need ~804 pt; the page has 672 at the minimum window with the
    /// sidebar expanded, and a wider row pushes the sidebar off the window.
    private var tabStrip: some View {
        ViewThatFits(in: .horizontal) {
            segments(\.label, scrolls: false)
            segments(\.shortLabel, scrolls: false)
            // The icons cost about 15 pt a tab: without them the short labels fit 640 pt
            // (the render with icons cut "From file" off at the right).
            segments(\.shortLabel, scrolls: false, icons: false)
            ScrollView(.horizontal, showsIndicators: false) { segments(\.shortLabel, scrolls: false, icons: false) }
        }
    }

    private func segments(
        _ label: KeyPath<ConfigTab, String>, scrolls: Bool, icons: Bool = true
    ) -> some View {
        SegmentedControl(
            selection: Binding(get: { shownTab }, set: { tab = $0 }),
            options: offeredTabs.map { ($0, $0[keyPath: label], icons ? $0.icon : nil) },
            scrollsWhenNarrow: scrolls
        )
    }

    // MARK: Header

    private var header: some View {
        PageHeader(
            kicker: L("Workspace · \(workspace.profile)"),
            title: "config.yaml",
            subtitle: configDisplayPath,
            wrapsTrailing: true
        ) {
            WrappingRow {
                if workspace.hasUnsavedChanges && shownSaveStatus == .idle {
                    Pill(text: L("Unsaved changes"), tone: .warn, icon: "pencil")
                        .transition(.opacity)
                }
                saveStatusPill
                PNPButton(title: L("View YAML"), icon: "chevron.left.forwardslash.chevron.right", action: viewYAML)
                    .disabled(workspace.demoMode)
                    .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
                // Demo edits apply on screen but have no file to be saved to.
                PNPButton(title: L("Save"), icon: "checkmark", style: .gold) { save() }
                    .disabled(workspace.demoMode)
                    .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
            }
        }
    }

    /// The demo's own path, not this Mac's root, which may have been moved.
    private var configDisplayPath: String {
        workspace.demoMode
            ? DemoData.workspaceDisplayPath(profile: workspace.profile, subpath: "config.yaml")
            : WorkspaceRootStore.displayPath(profile: workspace.profile, subpath: "config.yaml")
    }

    private func viewYAML() {
        guard !workspace.demoMode else { return }
        guard let url = ProfileService.workspaceURL(for: workspace.profile) else {
            workspace.toast = Toast(
                message: L("Workspace not found for profile `\(workspace.profile)`."),
                style: .danger
            )
            return
        }
        let config = url.appendingPathComponent("config.yaml")
        if let refusal = ConfigFileReading.openRefusal(at: config) {
            workspace.toast = Toast(message: refusal, style: .danger)
            return
        }
        SystemActions.open(config)
    }

    @ViewBuilder
    private var saveStatusPill: some View {
        switch shownSaveStatus {
        case .saved:
            Pill(text: "saved", tone: .teal, icon: "checkmark")
                // A save with notes is said by the notice card; a clean one only shows this.
                .announces(
                    saveReport?.notes.isEmpty == false ? nil : L("Saved"), event: saveAttempts)
                .transition(.opacity)
        case .error(let msg):
            // The message goes in the tooltip and a toast: Pill is fixed-size, so a
            // long error here widened the header past the window.
            Pill(text: L("save failed"), tone: .danger, icon: "exclamationmark.triangle")
                .help(msg)
                .transition(.opacity)
        case .saving:
            Pill(text: L("saving…"), tone: .muted)
                .transition(.opacity)
        case .idle:
            EmptyView()
        }
    }

    /// Device records carry the managed flag the scope reads: Protect-only and Security Cloud-only
    /// workspaces have none, so the switch is hidden there.
    static func offersDeviceScope(_ environment: EnvironmentProducts) -> Bool {
        SecurityCoverage.hasInventory(environment)
    }

    // MARK: Tab routing

    private var offeredTabs: [ConfigTab] {
        ConfigTab.offered(workspace.environmentProducts)
    }

    /// The selected tab, or the first offered one when the workspace does not offer it.
    private var shownTab: ConfigTab {
        offeredTabs.contains(tab) ? tab : offeredTabs[0]
    }

    @ViewBuilder
    private var tabContent: some View {
        switch shownTab {
        case .agents:     AgentsTab()
        case .eas:        EasTab()
        case .thresholds: ThresholdsTab()
        case .platform:   PlatformTab()
        case .output:     OutputTab()
        case .scoring:    ScoringTab()
        case .fromFile:
            ConfigFromFileTab(
                reading: fileReading, isDemo: workspace.demoMode, canReveal: canRevealFile,
                reveal: revealConfigFile, reload: refreshEngineParseStatus)
        }
    }

    // MARK: Button actions

    /// `replacing`: the held block a confirmed Replace writes, and nothing else.
    private func save(replacing block: String? = nil) {
        save { try await $0.saveConfig(replacing: block) }
    }

    private func save(
        _ write: @escaping @MainActor (WorkspaceStore) async throws -> ConfigSaveReport
    ) {
        guard !workspace.demoMode else { return }
        saveTask?.cancel()
        let started = workspace.profile
        saveStatus = .init(profile: started, status: .saving)
        saveTask = Task { @MainActor in
            // What was confirmed for one workspace is not written to another.
            guard workspace.profile == started else { return }
            do {
                let report = try await write(workspace)
                saveReport = report
                saveAttempts += 1
                changedOnDisk = false
                // A save rewrites the blocks this screen edits; re-read what the card lists.
                refreshEngineParseStatus()
                withMotionSafeAnimation {
                    // A held edit, or one a Replace did not write, is still unsaved: no "saved"
                    // pill over it.
                    saveStatus = workspace.hasUnsavedChanges
                        ? .init() : .init(profile: started, status: .saved)
                }
            } catch ConfigService.ConfigError.changedOnDisk {
                // Nothing was written: the notice says why and offers Reload.
                changedOnDisk = true
                saveAttempts += 1
                saveStatus = .init()
                return
            } catch {
                let message = (error as? LocalizedError)?.errorDescription
                    ?? error.localizedDescription
                withMotionSafeAnimation {
                    saveStatus = .init(profile: started, status: .error(message))
                }
                workspace.toast = Toast(message: L("Save failed: \(message)"), style: .danger)
            }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withMotionSafeAnimation { saveStatus = .init() }
        }
    }
}

// MARK: - Agents tab

private struct AgentsTab: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        @Bindable var ws = workspace
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: L("Security Agents"))
                    Spacer()
                    PNPButton(title: L("Add agent"), icon: "plus", style: .gold, size: .sm, action: { ws.addSecurityAgent() })
                }
                agentsTable
            }
        }
    }

    private var agentsTable: some View {
        @Bindable var ws = workspace
        return VStack(spacing: 0) {
            agentsHeader
            Divider().background(Theme.Hairline.standard)
            if ws.configState.securityAgents.isEmpty {
                Text("No security agents configured. Add one to track install rates.")
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .padding(16)
            } else {
                ForEach(Array(ws.configState.securityAgents.enumerated()), id: \.element.id) { i, _ in
                    agentRow(i)
                    if i < ws.configState.securityAgents.count - 1 { Divider().background(Theme.Hairline.standard) }
                }
            }
        }
        .background(Color.white.opacity(0.015))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.Hairline.standard, lineWidth: 0.5)
        )
    }

    /// Mirrors `agentRow`: same spacing, the same fixed 140 and 36 point columns, so each
    /// title sits over its field.
    private var agentsHeader: some View {
        HStack(spacing: 8) {
            tableHeaderCell(L("Agent Name"),      width: nil)
            tableHeaderCell(L("EA Column"),       width: nil)
            tableHeaderCell(L("Connected Value"), width: 140)
            Color.clear.frame(width: 36, height: 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    /// A fixed-width title when `width` is set, else one that shares the row's spare width.
    /// A `maxWidth` cap, as this had, let the title shrink to its text and drift from its field.
    @ViewBuilder
    private func tableHeaderCell(_ title: String, width: CGFloat?) -> some View {
        let label = Text(title)
            .font(.caption.monospaced().weight(.semibold))
            .foregroundStyle(Theme.Text.tertiary(contrast))
        if let width {
            label.frame(width: width, alignment: .leading)
        } else {
            label.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func agentRow(_ index: Int) -> some View {
        @Bindable var ws = workspace
        // Bounds-checked element binding: a `ForEach(indices, id: \.self)` row can
        // be re-evaluated for a now-deleted index during SwiftUI's removal diff;
        // a raw `$array[index]` subscript traps there. See safeElementBinding.
        let agent = safeElementBinding(
            $ws.configState.securityAgents, index,
            default: ConfigSecurityAgent(name: "", column: "", connectedValue: ""))
        return HStack(spacing: 8) {
            PNPTextField(value: agent.name, label: L("Agent Name"))
                .frame(maxWidth: .infinity, alignment: .leading)
            PNPTextField(value: agent.column, label: L("EA Column"), mono: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            PNPTextField(value: agent.connectedValue, label: L("Connected Value"), mono: true)
                .frame(width: 140, alignment: .leading)
            Menu {
                Button(role: .destructive) { workspace.removeSecurityAgent(at: index) } label: {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .frame(width: 36, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            // Left flexible, the menu took an equal share of the row beside the two text
            // fields and drew its chevron at the far edge, pushing the columns out of line
            // with the header.
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(actionsMenuLabel(name: agent.wrappedValue.name))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }
}

/// Spoken name of a row's actions menu: for the agent by name when it has one.
func actionsMenuLabel(name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? L("Actions for agent") : L("Actions for \(trimmed)")
}

enum RemovableConfigItem { case benchmark, extensionAttribute }

/// Spoken name of an icon-only remove button: what it removes, by name when it has one. One
/// whole sentence per item, since a translated noun cannot be slotted into another language's.
func removeButtonLabel(_ item: RemovableConfigItem, name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    switch (item, trimmed.isEmpty) {
    case (.benchmark, true): return L("Remove benchmark")
    case (.benchmark, false): return L("Remove benchmark \(trimmed)")
    case (.extensionAttribute, true): return L("Remove extension attribute")
    case (.extensionAttribute, false): return L("Remove extension attribute \(trimmed)")
    }
}

// MARK: - Custom EAs tab

private struct EasTab: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        @Bindable var ws = workspace
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeader(title: L("Custom Extension Attribute Sheets"))
                    Spacer()
                    PNPButton(title: L("Add EA sheet"), icon: "plus", style: .gold, size: .sm, action: { ws.addCustomEA() })
                }
                if ws.configState.customEAs.isEmpty {
                    Text("No custom EA sheets configured.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                } else {
                    VStack(spacing: 12) {
                        ForEach(Array(ws.configState.customEAs.enumerated()), id: \.element.id) { i, _ in
                            EACardEdit(index: i)
                        }
                    }
                }
            }
        }
    }
}

private struct EACardEdit: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    let index: Int

    var body: some View {
        @Bindable var ws = workspace
        // Bounds-checked element binding — a deleted row can be re-evaluated for
        // a stale index during SwiftUI's removal diff; a raw `[index]` subscript
        // traps. See safeElementBinding.
        let ea = safeElementBinding(
            $ws.configState.customEAs, index,
            default: ConfigCustomEA(
                name: "", column: "", type: "text", trueValue: "",
                warningThreshold: "", criticalThreshold: "",
                currentVersions: [], warningDays: ""))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    FieldLabel(label: L("Sheet name"))
                    PNPTextField(value: ea.name, label: L("Sheet name"))
                }
                VStack(alignment: .leading, spacing: 8) {
                    FieldLabel(label: L("EA Column"))
                    PNPTextField(value: ea.column, label: L("EA Column"), mono: true)
                        .help(ea.column.wrappedValue)
                }
                .layoutPriority(1)
                VStack(alignment: .leading, spacing: 8) {
                    FieldLabel(label: L("Type"))
                    Picker(L("Type"), selection: ea.type) {
                        Text("Boolean").tag("boolean")
                        Text("Percentage").tag("percentage")
                        Text("Version").tag("version")
                        Text("Text").tag("text")
                        Text("Date").tag("date")
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }
                Button(role: .destructive) { workspace.removeCustomEA(at: index) } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(Theme.Colors.danger)
                }
                .buttonStyle(.plain)
                .padding(.top, 24)
                .accessibilityLabel(removeButtonLabel(.extensionAttribute, name: ea.wrappedValue.name))
                .help("Remove this extension attribute mapping.")
            }

            let type = ea.wrappedValue.type
            HStack(spacing: 16) {
                if type == "boolean" {
                    eaField(label: L("True value"), value: ea.trueValue, help: L("Value that means compliant"))
                } else if type == "percentage" {
                    eaField(label: L("Warning ≥"), value: ea.warningThreshold, unit: "%")
                    eaField(label: L("Critical ≥"), value: ea.criticalThreshold, unit: "%")
                } else if type == "date" {
                    eaField(label: L("Warning days"), value: ea.warningDays, unit: "days")
                } else if type == "version" {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(label: L("Current versions"))
                        Text("Comma-separated list").font(.caption2).foregroundStyle(Theme.Text.tertiary(contrast))
                        PNPTextField(value: Binding(
                            get: { ea.wrappedValue.currentVersions.joined(separator: ", ") },
                            set: { ea.wrappedValue.currentVersions = $0.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                        ), label: L("Current versions"), mono: true)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.025))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.Hairline.strong, lineWidth: 0.5)
        )
    }

    private func eaField(label: String, value: Binding<String>, unit: String? = nil, help: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldLabel(label: label)
            HStack(spacing: 8) {
                PNPTextField(value: value, label: label, mono: true).frame(width: 80)
                if let unit {
                    Text(unit).font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
            if let help {
                FieldHelp(text: help)
            }
        }
    }
}

// MARK: - Thresholds tab

private struct ThresholdsTab: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if workspace.isSchoolWorkspace { schoolBody } else { proBody }
    }

    /// Jamf School reports one date per device, its last check-in, so only the stale
    /// threshold applies.
    private var schoolBody: some View {
        @Bindable var ws = workspace
        return Card(padding: 18) {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: L("General Thresholds")).padding(.bottom, 14)
                thresholdField(
                    label: L("Stale device threshold"), key: "stale_device_days",
                    value: $ws.configState.staleDeviceDays, unit: "days",
                    help: L("A device is stale when its last check-in with Jamf School is more than this many days ago")
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var proBody: some View {
        @Bindable var ws = workspace
        return HStack(alignment: .top, spacing: 14) {
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 0) {
                    SectionHeader(title: L("General Thresholds")).padding(.bottom, 14)
                    thresholdField(
                        label: L("Stale device threshold"), key: "stale_device_days",
                        value: $ws.configState.staleDeviceDays, unit: "days",
                        help: L("A device is flagged stale when a date counted below is more than this many days old")
                    )
                    StaleBasisControls()
                    thresholdField(
                        label: L("Check-in overdue"), key: "checkin_overdue_days",
                        value: $ws.configState.checkinOverdueDays, unit: "days",
                        help: L("Check-in Health counts a Mac overdue after this many days")
                    )
                    thresholdField(
                        label: L("Certificate and token expiry warning"), key: "cert_warning_days",
                        value: $ws.configState.certWarningDays, unit: "days",
                        help: L("Warning window in days for date EAs, the built-in certificate authority and ADE tokens")
                    )

                    Divider().background(Theme.Hairline.standard).padding(.vertical, 14)
                    SectionHeader(title: L("Disk Usage")).padding(.bottom, 14)
                    thresholdField(
                        label: L("Disk usage warning"), key: "warning_disk_percent",
                        value: $ws.configState.warningDiskPercent, unit: "%",
                        help: L("Yellow highlight in Disk Usage sheet")
                    )
                    thresholdField(
                        label: L("Disk usage critical"), key: "critical_disk_percent",
                        value: $ws.configState.criticalDiskPercent, unit: "%",
                        help: L("Red highlight in Disk Usage sheet")
                    )

                    Divider().background(Theme.Hairline.standard).padding(.vertical, 14)
                    SectionHeader(title: L("Deployments and Patch Policies")).padding(.bottom, 14)
                    thresholdField(
                        label: L("Deployment failure warning"),
                        key: "deployment_failure_warning_percent",
                        value: $ws.configState.deploymentFailureWarningPercent, unit: "%",
                        help: L("Failed share of a deployment's or patch policy's Macs that needs attention")
                    )
                    thresholdField(
                        label: L("Deployment failure critical"),
                        key: "deployment_failure_critical_percent",
                        value: $ws.configState.deploymentFailureCriticalPercent, unit: "%",
                        help: L("Failed share that reads as critical")
                    )
                }
            }

            VStack(spacing: 14) {
                Card(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: L("Compliance Baseline")).padding(.bottom, 2)
                        FieldLabel(label: L("Baseline label"))
                        PNPTextField(
                            value: $ws.configState.baselineLabel, label: L("Baseline label"))
                        FieldLabel(label: L("Failures count column"))
                        PNPTextField(
                            value: $ws.configState.failuresCountColumn,
                            label: L("Failures count column"), mono: true)
                        FieldLabel(label: L("Failed-list column"))
                        PNPTextField(
                            value: $ws.configState.failuresListColumn,
                            label: L("Failed-list column"), mono: true)
                        Divider().background(Theme.Hairline.standard).padding(.top, 6)
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Generate compliance sheet")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(Theme.Text.primary)
                                Text("Failed-rule counts per device")
                                    .font(.caption)
                                    .foregroundStyle(Theme.Text.tertiary(contrast))
                            }
                            Spacer()
                            PNPToggle(isOn: $ws.configState.complianceEnabled, label: L("Generate compliance sheet"))
                        }
                    }
                }

                Card(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: L("jamf-cli Errors")).padding(.bottom, 2)
                        thresholdField(
                            label: L("Profile error warning"), key: "profile_error_warning",
                            value: $ws.configState.profileErrorWarning, unit: "errors",
                            help: L("Yellow highlight on Profile Status sheet")
                        )
                    }
                }
            }
        }
    }

    private func thresholdField(
        label: String, key: String, value: Binding<String>, unit: String, help: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldLabel(label: label, trailing: key)
            HStack(spacing: 8) {
                PNPTextField(value: value, label: label, mono: true).frame(width: 100)
                Text(unit).font(.footnote).foregroundStyle(Theme.Text.tertiary(contrast))
            }
            FieldHelp(text: help)
        }
        .padding(.bottom, 14)
    }
}

// MARK: - Platform API tab

private struct PlatformTab: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    private var isPlatformProfile: Bool {
        workspace.environmentProducts.has(.platform)
    }

    var body: some View {
        @Bindable var ws = workspace
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                // The Platform API Gateway went GA in September 2026.
                HStack(alignment: .center, spacing: 10) {
                    SectionHeader(title: L("Jamf Platform API"))
                    Pill(text: L("GA"), tone: .teal)
                }
                (Text("Generally available · reached through ")
                 + Text("jamf-cli").font(.caption.monospaced())
                 + Text(" with a Platform Gateway profile."))
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                Divider().background(Theme.Hairline.standard)
                if isPlatformProfile {
                    platformReadyCallout
                } else {
                    platformSetupCallout
                }
                Divider().background(Theme.Hairline.standard)
                VStack(alignment: .leading, spacing: 8) {
                    FieldLabel(label: L("Compliance benchmarks"))
                    ForEach(benchmarkRows) { row in
                        let i = row.index
                        let benchmark = safeElementBinding(
                            $ws.configState.complianceBenchmarks, i, default: "")
                        HStack(spacing: 8) {
                            PNPTextField(value: benchmark, label: L("Compliance benchmarks"))
                            Button(role: .destructive) { ws.removeComplianceBenchmark(at: i) } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(Theme.Colors.danger)
                                    .frame(minWidth: 24, minHeight: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                removeButtonLabel(.benchmark, name: benchmark.wrappedValue))
                        }
                    }
                    PNPButton(title: L("Add benchmark"), icon: "plus", style: .ghost, size: .sm, action: { ws.addComplianceBenchmark() })
                    FieldHelp(text: L("Exact titles, case-sensitive. Empty collects every benchmark."))
                }
            }
        }
    }

    /// Position plus a stable id, so a removed title does not hand its field state to the next.
    private struct BenchmarkRow: Identifiable {
        let index: Int
        let id: UUID
    }

    private var benchmarkRows: [BenchmarkRow] {
        let state = workspace.configState
        return state.complianceBenchmarks.indices.map {
            BenchmarkRow(index: $0, id: state.benchmarkRowIDs.id(at: $0))
        }
    }

    private var platformReadyCallout: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Theme.Colors.ok)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("Platform Gateway profile active")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.Text.primary)
                Text("Profile \"\(workspace.profile)\" is configured for Platform Gateway auth. Collect runs the Platform API reports for it.")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.ok.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius)
                .strokeBorder(Theme.Colors.ok.opacity(0.2), lineWidth: 0.5)
        )
    }

    private var platformSetupCallout: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(Theme.Colors.gold)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("Requires a Platform Gateway profile")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.Text.primary)
                Text("Create an integration in Jamf Account under Integrations, then add it with Settings → Add connection and choose Platform API. That routes Jamf Pro API traffic through the gateway and unlocks the Platform commands these sheets use.")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.secondary)
                Button {
                    if let url = URL(string: "https://github.com/Jamf-Concepts/jamf-cli/wiki/"
                                    + "Setup-Guide#jamf-pro-quick-start--platform-gateway-recommended") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("Setup guide")
                            .font(.caption)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(Theme.Colors.goldBright)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open jamf-cli platform setup guide in browser")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.gold.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius)
                .strokeBorder(Theme.Colors.gold.opacity(0.2), lineWidth: 0.5)
        )
    }
}

// MARK: - Output tab

private struct OutputTab: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    /// `output.file_prefix`, with the name it gives so a prefix the app cannot use shows here.
    private var filePrefixField: some View {
        @Bindable var ws = workspace
        let typed = ws.configState.filePrefix
        let prefix = ExportNaming.validFilePrefix(typed) ?? ExportNaming.defaultFilePrefix
        let example = ExportNaming.stem(
            for: .xlsx, profile: ws.profile,
            schoolMode: ws.environmentProducts.has(.jamfSchool), prefix: prefix)
        return VStack(alignment: .leading, spacing: 4) {
            FieldLabel(label: L("File name prefix"), trailing: "file_prefix")
            PNPTextField(
                value: $ws.configState.filePrefix, label: L("File name prefix"),
                placeholder: ExportNaming.defaultFilePrefix, mono: true)
                .frame(maxWidth: 240)
            FieldHelp(text: L("Starts every report's file name: \(example)_<date>.xlsx. Letters, digits and hyphens, up to 24. Blank uses jamf."))
            if !typed.trimmingCharacters(in: .whitespaces).isEmpty,
               ExportNaming.validFilePrefix(typed) == nil {
                FieldHelp(text: L("This prefix cannot start a file name, so reports keep jamf."))
                    .foregroundStyle(Theme.Colors.warn)
            }
        }
    }

    var body: some View {
        @Bindable var ws = workspace
        HStack(alignment: .top, spacing: 14) {
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 0) {
                    SectionHeader(title: L("Output")).padding(.bottom, 14)
                    FieldLabel(label: L("Output folder"), trailing: "output_dir")
                    HStack(spacing: 6) {
                        PNPTextField(
                            value: $ws.configState.outputDir, label: L("Output folder"), mono: true)
                        PNPButton(title: L("Choose output folder"), icon: "folder", size: .md, iconOnly: true) {
                            pickFolder { ws.configState.outputDir = $0 }
                        }
                        .help(L("Choose output folder"))
                    }
                    FieldHelp(text: L("Relative paths resolve from config.yaml's folder"))
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(label: L("Archive folder"), trailing: "archive_dir")
                        HStack(spacing: 6) {
                            PNPTextField(
                                value: $ws.configState.archiveDir,
                                label: L("Archive folder"), mono: true)
                            PNPButton(title: L("Choose archive folder"), icon: "folder", size: .md, iconOnly: true) {
                                pickFolder { ws.configState.archiveDir = $0 }
                            }
                            .help(L("Choose archive folder"))
                        }
                        FieldHelp(text: L("Optional. Leave blank to use 'archive' next to output_dir."))
                    }
                    .padding(.top, 14)
                    filePrefixField.padding(.top, 14)

                    Divider().background(Theme.Hairline.standard).padding(.vertical, 14)
                    outputToggleRow(
                        title: L("Timestamp output filenames"),
                        detail: "_\(ReportEngine.workbookTimestamp())",
                        isOn: $ws.configState.timestampOutputs
                    )
                    Divider().background(Theme.Hairline.standard).padding(.vertical, 10)
                    outputToggleRow(
                        title: L("Keep a copy with a fixed name for dashboards and scripts"),
                        detail: L("Copied into the \(WorkspacePaths.latestFolderName) folder, named without the date"),
                        isOn: $ws.configState.latestCopy
                    )
                    Divider().background(Theme.Hairline.standard).padding(.vertical, 10)
                    outputToggleRow(
                        title: L("Auto-archive older runs"),
                        detail: L("Keep latest \(ws.configState.keepLatestRuns)"),
                        isOn: $ws.configState.archiveEnabled
                    )
                    Divider().background(Theme.Hairline.standard).padding(.vertical, 10)
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel(label: L("Runs to keep"), trailing: "keep_latest_runs")
                        PNPTextField(
                            value: $ws.configState.keepLatestRuns,
                            label: L("Runs to keep"), mono: true)
                            .frame(width: 80)
                    }
                }
            }

            VStack(spacing: 14) {
                Card(padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: L("jamf-cli Cache"))
                        outputToggleRow(
                            title: L("Use cached jamf-cli data"),
                            detail: "jamf_cli.use_cached_data",
                            isOn: $ws.configState.jamfCLIUseCachedData
                        )
                        Divider().background(Theme.Hairline.standard).padding(.vertical, 10)
                        outputToggleRow(
                            title: L("Require snapshot manifest"),
                            detail: L("jamf_cli.require_manifest — records checksums for most Jamf Pro snapshots; a failed check stops the workbook, HTML, PDF and Jamf School reports; a missing entry does not"),
                            isOn: $ws.configState.jamfCLIRequireManifest
                        )
                    }
                }

                if ConfigView.offersDeviceScope(ws.environmentProducts) {
                    Card(padding: 18) {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionHeader(title: L("Device scope"))
                            outputToggleRow(
                                title: L("Leave unmanaged devices out"),
                                detail: "devices.exclude_unmanaged",
                                isOn: $ws.configState.excludeUnmanaged,
                                help: L("Figures, reports and alerts leave out devices that Jamf lists as unmanaged. A device with no managed state stays in, and so does one that is overdue or has no Jamf binary. Trends mark the day this changes, and every Mac that shares this workspace follows it.")
                            )
                        }
                    }
                }

                // Branding: keys ARE in config.example.yaml and DEFAULT_CONFIG.
                Card(padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionHeader(title: L("Branding"))
                        VStack(alignment: .leading, spacing: 4) {
                            FieldLabel(label: L("Organization name"))
                            PNPTextField(
                                value: $ws.configState.orgName,
                                label: L("Organization name"), placeholder: ws.org.name)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            FieldLabel(label: L("Logo path"))
                            PNPTextField(
                                value: $ws.configState.logoPath, label: L("Logo path"), mono: true)
                        }
                        // The swatch is the colour the reports will use: a value that is not
                        // #RGB or #RRGGBB reads as the default, as it does in the reports.
                        colorField(
                            label: L("Accent color"), value: $ws.configState.accentColor,
                            hexColor: Color(hex: BrandingConfig(
                                accentColor: ws.configState.accentColor).sanitizedAccentRGB))
                    }
                }
            }
        }
    }

    private func pickFolder(completion: @escaping @MainActor (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("Select")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in completion(url.path) }
        }
    }

    private func outputToggleRow(
        title: String, detail: String, isOn: Binding<Bool>, help: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.medium)).foregroundStyle(Theme.Text.primary)
                    Text(detail).font(.caption).foregroundStyle(Theme.Text.tertiary(contrast))
                }
                Spacer()
                PNPToggle(isOn: isOn, label: title)
            }
            if let help { FieldHelp(text: help) }
        }
    }

    private func colorField(label: String, value: Binding<String>, hexColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldLabel(label: label)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hexColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Theme.Hairline.strong, lineWidth: 0.5)
                    )
                    .frame(width: 28, height: 28)
                PNPTextField(value: value, label: label, mono: true)
            }
        }
    }
}

#if DEBUG
#Preview("Config") { pagePreview(ConfigView()) }
/// config.yaml is a link: the recovery card with the app's own sentence for it.
#Preview("Config: config.yaml is a link") {
    pagePreview(ConfigView(pinnedProblem: ConfigLoader.screenText(
        for: ConfigLoader.LoadError.linked(URL(fileURLWithPath: "/tmp/config.yaml"), hard: false))))
}
#Preview("Config: one block held") {
    pagePreview(ConfigView(pinnedReport: ConfigSaveReport(
        held: [ConfigHeldBlock(block: "output", keys: ["output.keep_latest_runs"])])))
}
#Preview("Config: two blocks held, edits not saved") {
    pagePreview(ConfigView(pinnedReport: ConfigSaveReport(
        held: [
            ConfigHeldBlock(
                block: "security_agents", keys: ["security_agents"], edited: true),
            ConfigHeldBlock(
                block: "custom_eas",
                keys: ["custom_eas[1].type", "custom_eas[4].warning_threshold", "custom_eas[7]"],
                edited: true)
        ], savedEdits: true)))
}
/// Sections of other screens held, and a line led by a tab in one of them.
@MainActor func configHeldPreview() -> ConfigView {
    ConfigView(pinnedSections: [
        ConfigHeldBlock(block: "output", keys: ["line 52"], tabLine: 52),
        ConfigHeldBlock(block: "backup", keys: ["backup"], readsNothing: true),
        ConfigHeldBlock(block: "notify", keys: ["notify.heartbeat", "line 41"]),
        ConfigHeldBlock(block: "profiles", keys: ["line 52"], tabLine: 52, isBlocked: true)
    ])
}
#Preview("Config: sections of other screens held") { pagePreview(configHeldPreview()) }
#Preview("Config: Keep confirmation text") {
    configKeepTextPreview().preferredColorScheme(.dark)
}
/// Each confirmation of a Keep at the width of its dialog, and the refusals of a write.
@MainActor func configKeepTextPreview() -> some View {
    VStack(alignment: .leading, spacing: 24) {
        ForEach([
            ConfigHeldBlock(
                block: "profiles", keys: ["profiles.protect", "lines 12 to 14"], hasComment: true),
            ConfigHeldBlock(block: "backup", keys: ["backup"], readsNothing: true),
            ConfigHeldBlock(
                block: "security_policy", keys: ["security_policy.controls"],
                inUse: ["security_policy.controls"]),
            ConfigHeldBlock(
                block: "output", keys: ["line 52"], tabLine: 52, losesOnlyTab: true,
                backupOmitted: ["notify.url", "output.timestamp_authority"]),
            ConfigHeldBlock(
                block: "platform", keys: ["line 52"], tabLine: 52,
                editsLost: ["thresholds", "platform"], backupOmitted: ["notify.url"]),
            ConfigHeldBlock(
                block: "charts", keys: ["line 1"], tabLine: 1, isOutsideSections: true)
        ]) { held in
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: ConfigView.keepTitle(held)).font(.headline)
                Text(verbatim: ConfigView.keepText(held)).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        ForEach([
            ConfigService.ConfigError.wouldNotOpen(line: 52),
            .wouldDropSettings(["custom_eas", "exceptions"])
        ].map(\.localizedDescription), id: \.self) { text in
            Text(verbatim: text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
    .frame(width: 420).padding(24)
}
/// The confirmation's text at the width of its dialog, which a preview cannot open.
#Preview("Config: Replace confirmation text") {
    configReplaceTextPreview().preferredColorScheme(.dark)
}
@MainActor func configReplaceTextPreview() -> some View {
    VStack(alignment: .leading, spacing: 24) {
        ForEach([
            ConfigHeldBlock(block: "jamf_cli", keys: ["jamf_cli"]),
            ConfigHeldBlock(block: "custom_eas", keys: ["custom_eas[1].type", "custom_eas[7]"]),
            ConfigHeldBlock(
                block: "compliance", keys: ["compliance.baselines"],
                inUse: ["compliance.baselines"], backupOmitted: ["notify.url"])
        ]) { held in
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: ConfigView.replaceTitle(held)).font(.headline)
                Text(verbatim: ConfigView.replaceText(
                    held, entriesShown: held.block == "custom_eas" ? 7 : nil)).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    .frame(width: 420).padding(24)
}
#Preview("Config, Output tab") { pagePreview(OutputTab()) }
#endif
