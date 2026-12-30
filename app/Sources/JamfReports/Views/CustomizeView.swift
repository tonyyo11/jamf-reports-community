import SwiftUI

/// Report options that live outside the Config tab: the two chart settings the
/// workbook reads, the HTML-with-every-workbook switch, and pointers to where the rest of a
/// report's shape is chosen.
///
/// Before 2.8.1 this screen also had a grid of sheet toggles, an Executive preset,
/// a workbook preview and three more chart switches. None of them was saved or
/// read by any generate path, yet Apply then read "Saved" (#207 G9). The Overview
/// generates the Full Instance template; the Generate sheet (Generated Reports) and the
/// command-line tool's `--template` make the others.
struct CustomizeView: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var chartPerMajor: Bool = true
    @State private var chartSavePNGs: Bool = false
    @State private var chartsLoaded = false
    @State private var htmlWithWorkbook: Bool = false
    @State private var percentDecimals: Int = 1
    @State private var chartStory: ChartStory = .standard
    @State private var chartColourSet: ChartColourSet = .standard

    @State private var applySaved = false
    @State private var saveError: ProfileSaveNote?
    /// What Apply did not keep (a backup was made), shown while its profile is live.
    @State private var saveNote: ProfileSaveNote?
    /// The three blocks the options were read from, which Apply refuses to write over once
    /// another Mac has changed one.
    @State private var optionBases = OptionBases()
    @State private var showGuide = false

    /// The smaller templates `jamf-reports generate --template` accepts; the CLI
    /// refuses `custom`, which needs a sheet list only a GUI could supply.
    private static let cliTemplates: [String] = TemplateResolver.allTemplates
        .map(\.identifier)
        .filter { $0 != FullInstanceTemplate().identifier && $0 != "custom" }

    /// Non-breaking hyphens keep `security-posture` whole when the caption wraps.
    /// Display only: the caption is not selectable, so nothing pastes them.
    private static let cliTemplateList: String = cliTemplates
        .map { $0.replacingOccurrences(of: "-", with: "\u{2011}") }
        .joined(separator: ", ")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                statusBanners
                HStack(alignment: .top, spacing: 14) {
                    sheetsCard
                    rightRail
                }
            }
            .padding(EdgeInsets(
                top: Theme.Metrics.pagePadTop,
                leading: Theme.Metrics.pagePadH,
                bottom: Theme.Metrics.pagePadBottom,
                trailing: Theme.Metrics.pagePadH
            ))
        }
        .onAppear {
            guard !chartsLoaded else { return }
            chartsLoaded = true
            loadOptions()
        }
        // A profile switch or leaving demo mode keeps this view, so the toggles reload.
        // Before, Apply wrote the previous profile's values, or the demo's defaults, into
        // the current profile's config.yaml.
        .onChange(of: chartSource) {
            // A note and a failure belong to the Apply that made them, not to the next workspace.
            saveError = nil
            saveNote = nil
            loadOptions()
        }
    }

    /// What the percentage picker shows: the file's value, else the format the screens show for
    /// this workspace when its file does not load, not one decimal and not the last workspace's,
    /// whichever load finishes first.
    static func shownDecimals(read: Int?, profile: String, in workspace: WorkspaceStore) -> Int {
        read ?? workspace.rememberedPercentFormat(for: profile).decimals
    }

    /// Which config the chart options were read from.
    private var chartSource: String { "\(workspace.demoMode)|\(workspace.profile)" }

    /// Every option here is a config key, so it comes from config.yaml. Before 2.7.0
    /// the chart options were never loaded or saved at all. Demo mode has no config.yaml to
    /// read, so it shows the defaults.
    private func loadOptions() {
        let profile = workspace.profile
        let demo = workspace.demoMode
        // Three reads of config.yaml, which can sit on a synced share: off the main actor.
        Task {
            // The bases come first in the tuple, so they are read before the values.
            let (bases, charts, html, decimals) = await Task.detached(priority: .userInitiated) {
                demo ? (OptionBases(), ChartsOptions.defaults, false, 1)
                    : (OptionBases.read(profile: profile),
                       ChartsConfigLoader.load(profile: profile),
                       HTMLReportConfigLoader.withWorkbook(profile: profile),
                       DisplayConfigLoader.readPercentFormat(profile: profile)?.decimals)
            }.value
            guard profile == workspace.profile, demo == workspace.demoMode else { return }
            optionBases = bases
            chartSavePNGs = charts.savePNGs
            chartPerMajor = charts.perMajorCharts
            chartStory = charts.story
            chartColourSet = charts.colourSet
            htmlWithWorkbook = html
            percentDecimals = Self.shownDecimals(read: decimals, profile: profile, in: workspace)
        }
    }

    /// A failed Apply, and what a saved one did not keep.
    @ViewBuilder
    private var statusBanners: some View {
        if let err = saveError?.line(for: workspace.profile) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.system(size: 13))
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.primary)
                Spacer()
                Button {
                    saveError = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss error banner")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.red.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.3), lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .announces(err, event: saveError?.id)
        }
        if let line = saveNote?.line(for: workspace.profile) {
            saveNoteLine(line).announces(line, event: saveNote?.id)
        }
    }

    private func saveNoteLine(_ note: String) -> some View {
        Text(note)
            .font(.footnote)
            .foregroundStyle(Theme.Colors.warn)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        PageHeader(
            kicker: L("Report Options"),
            title: L("Customize Reports"),
            subtitle: L("Chart and HTML options for generated reports, and where to change what else a report shows"),
            wrapsTrailing: true
        ) {
            WrappingRow {
                PNPButton(
                    title: L("How to customize"),
                    icon: "questionmark.circle",
                    style: .ghost,
                    size: .sm
                ) {
                    showGuide = true
                }
                // Apply writes the options into config.yaml, which in
                // demo mode would create one under the demo profile's name.
                PNPButton(
                    title: applySaved ? L("Saved") : L("Apply"),
                    icon: applySaved ? "checkmark.circle" : "checkmark",
                    style: .gold
                ) {
                    saveError = nil
                    applyAndSave()
                }
                .disabled(workspace.demoMode)
                .help(workspace.demoMode ? DemoData.liveOnlyHelp : "")
            }
            .sheet(isPresented: $showGuide) {
                CustomizeGuideSheet()
            }
        }
    }

    // MARK: Left column — workbook sheets

    /// Which sheets a workbook has is set by its report template, not here.
    private var sheetsCard: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: L("Workbook sheets"), style: .body)
                Text("The Overview's Generate makes the Full Instance report, with every sheet. For a shorter one, choose a template or your own sheets with Generate\u{2026} on the Generated Reports screen, or use the command-line tool:")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                // One line in a horizontal scroll: wrapping broke the command at
                // its hyphens, and it must copy exactly as shown.
                ScrollView(.horizontal) {
                    Mono(
                        text: "\(ProductName.command) generate "
                            + ProfileName.profileOption(workspace.profile)
                            + " --template executive",
                        size: 11,
                        color: Theme.Text.primary
                    )
                    .textSelection(.enabled)
                    .fixedSize()
                }
                Text("Templates: \(Self.cliTemplateList).")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                PNPButton(title: L("Command-line tool"), icon: "terminal", size: .sm) {
                    NotificationCenter.default.post(
                        name: .navigateToTab,
                        object: nil,
                        userInfo: ["tab": Tab.settings.rawValue]
                    )
                }
                .help("Open Settings, where the command-line tool is installed.")
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Right rail

    private var rightRail: some View {
        VStack(spacing: 12) {
            scoreCardsCard
            chartsCard
            ChartStyleCard(story: $chartStory, colourSet: $chartColourSet,
                           isDemo: workspace.demoMode)
            HTMLWithWorkbookCard(isOn: $htmlWithWorkbook, isDemo: workspace.demoMode)
            PercentagesCard(decimals: $percentDecimals, isDemo: workspace.demoMode)
        }
        .frame(width: 260)
    }

    /// Two whole sentences, so one card reads "1 score card selected".
    nonisolated static func scoreCardsNote(selected count: Int) -> String {
        count == 1
            ? L("Score cards and Overview sections — what shows, in what order — are chosen on the Overview. \(count) score card selected.")
            : L("Score cards and Overview sections — what shows, in what order — are chosen on the Overview. \(count) score cards selected.")
    }

    /// The selected cards the Overview shows: one whose control the policy ignores is not.
    private var offeredScoreCardCount: Int {
        workspace.shownScoreCards.count
    }

    /// The Overview's score cards and sections are chosen in one editor on the
    /// Overview itself, where it can say which ones this profile can fill.
    /// This card only points there; a second, availability-blind copy of the
    /// toggles would drift from it.
    private var scoreCardsCard: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: L("Overview"), style: .body)
                Text(Self.scoreCardsNote(selected: offeredScoreCardCount))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                PNPButton(title: L("Customize Overview"), icon: "slider.horizontal.3", size: .sm) {
                    workspace.overviewCustomizeRequested = true
                    NotificationCenter.default.post(
                        name: .navigateToTab,
                        object: nil,
                        userInfo: ["tab": Tab.overview.rawValue]
                    )
                }
                .help("Open the Overview with its Customize sheet.")
            }
        }
    }

    private var chartsCard: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 0) {
                SectionHeader(title: L("Charts"), style: .body)
                    .padding(.bottom, 10)

                chartToggleRow(
                    title: L("Per-major macOS charts"),
                    detail: L("Majors found in the fleet"),
                    isOn: $chartPerMajor,
                    hasDivider: true
                )
                chartToggleRow(
                    title: L("Save PNGs alongside xlsx"),
                    detail: L("Charts/*.png"),
                    isOn: $chartSavePNGs,
                    hasDivider: false
                )
                Text("The device-state trend and the compliance trend are set under charts in config.yaml.")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
    }

    private func chartToggleRow(
        title: String,
        detail: String,
        isOn: Binding<Bool>,
        hasDivider: Bool
    ) -> some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Text.primary)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                Spacer()
                PNPToggle(isOn: isOn, label: title)
            }
            .padding(.vertical, 8)
            if hasDivider {
                Divider().background(Theme.Hairline.standard)
            }
        }
    }

    // MARK: Actions

    private func applyAndSave() {
        guard !workspace.demoMode else { return }
        let chartOptions = ChartsOptions(
            savePNGs: chartSavePNGs, perMajorCharts: chartPerMajor,
            story: chartStory, colourSet: chartColourSet
        )
        let profile = workspace.profile
        // Before the first read lands, or after a profile switch, the form holds defaults.
        guard optionBases.isFor(profile) else {
            saveError = ProfileSaveNote(
                profile: profile,
                line: ConfigService.ConfigError.changedOnDisk.localizedDescription)
            loadOptions()
            return
        }
        let withWorkbook = htmlWithWorkbook
        let decimals = percentDecimals
        Task {
            var bases = optionBases
            let noteBefore = saveNote?.id
            do {
                // Only this screen's options. It edits nothing else, so it
                // no longer saves the Config tab's unsaved edits along with them.
                try Self.writeOptions(
                    chartOptions, withWorkbook: withWorkbook, percentDecimals: decimals,
                    profile: profile, bases: &bases
                ) { saveNote = $0 }
                optionBases = bases
                workspace.reloadPercentFormat()
                workspace.applyChartOptions(chartOptions)
                applySaved = true
                // A new note says itself.
                if saveNote?.id == noteBefore {
                    AccessibilityNotification.Announcement(L("Saved")).post()
                }
                try? await Task.sleep(for: .seconds(2))
                applySaved = false
            } catch {
                let cause = (error as? PartialApply)?.underlying ?? error
                AppLogger.ui.warning(
                    "CustomizeView: save failed: \(cause.englishDescription, privacy: .private)"
                )
                // What an earlier write in this Apply landed is the file's now.
                optionBases = bases
                saveError = Self.failureBanner(
                    error, profile: profile, options: chartOptions, in: workspace)
                // A block changed since the options were read: show the file, so the next
                // Apply is made on what is there now.
                if case ConfigService.ConfigError.changedOnDisk = cause { loadOptions() }
            }
        }
    }
}

extension CustomizeView {
    /// An Apply that failed after an earlier write was kept: charts are written first, then the
    /// HTML switch, then the display setting. What was written stays on disk, so the message
    /// says so and the screen adopts it (`settle`) instead of reporting that nothing was saved.
    struct PartialApply: LocalizedError {
        /// The HTML report switch was written too; only the display setting failed.
        let htmlKept: Bool
        let underlying: Error

        var errorDescription: String? {
            let reason = underlying.localizedDescription
            return htmlKept
                ? L("The chart and HTML report settings were saved, but the display setting was not: \(reason)")
                : L("The chart options were saved, but the HTML report and display settings were not: \(reason)")
        }
    }

    /// The banner's line. A partial apply says what was kept, so a "Save failed" lead would
    /// contradict it.
    static func bannerText(_ error: Error, reason: String) -> String {
        error is PartialApply ? reason : L("Save failed: \(reason)")
    }

    /// The banner for a failed Apply, for the profile it was made for: a switch to another
    /// profile before it fails does not show it there. Adopts what a partial one wrote (`settle`).
    @MainActor
    static func failureBanner(
        _ error: Error, profile: String, options: ChartsOptions, in workspace: WorkspaceStore
    ) -> ProfileSaveNote {
        ProfileSaveNote(
            profile: profile,
            line: bannerText(error, reason: settle(error, options: options, in: workspace)))
    }

    /// What the screen takes from a failed Apply: for a partial one, the display format as it
    /// now is on disk and the chart options that were written, so the live screens match the
    /// file; the text for the banner either way.
    @MainActor
    static func settle(
        _ error: Error, options: ChartsOptions, in workspace: WorkspaceStore
    ) -> String {
        if error is PartialApply {
            workspace.reloadPercentFormat()
            workspace.applyChartOptions(options)
        }
        return error.localizedDescription
    }

    /// The three blocks Apply writes, as the screen read them. Each write is refused once its
    /// block differs, and adopts what it wrote, so a later write in the same Apply and the next
    /// Apply compare against the file as this screen left it.
    struct OptionBases: Sendable {
        var charts: ConfigBlockBase?
        var html: ConfigBlockBase?
        var display: ConfigBlockBase?
        var profile: String?

        /// Whether these were read for `profile`: before the first read lands, or after a profile
        /// switch, the screen holds defaults and Apply must not write them.
        func isFor(_ profile: String) -> Bool { self.profile == profile }

        static func read(profile: String) -> OptionBases {
            OptionBases(
                charts: ConfigService.blockBase(key: "charts", profile: profile),
                html: ConfigService.blockBase(key: "html", profile: profile),
                display: ConfigService.blockBase(key: "display", profile: profile),
                profile: profile)
        }
    }

    /// Writes this screen's options, charts first. Each write's note reaches `noting` as soon
    /// as it is made, so a failed later write does not lose an earlier write's note. A failure
    /// after the charts were written throws `PartialApply`; one at the first write, where nothing
    /// was saved, throws as it is. `bases` is updated after each write that lands, also when a
    /// later one throws. A block that holds something the app did not read refuses all three.
    nonisolated static func writeOptions(
        _ chartOptions: ChartsOptions, withWorkbook: Bool, percentDecimals: Int,
        profile: String, bases: inout OptionBases, noting: (ProfileSaveNote) -> Void
    ) throws {
        try ConfigService.requireNoneHeld([
            ("charts", { ChartsConfigWriter.apply(chartOptions, to: &$0) }),
            ("html", { HTMLReportConfigWriter.apply(withWorkbook: withWorkbook, to: &$0) }),
            ("display", { DisplayConfigWriter.apply(percentDecimals: percentDecimals, to: &$0) }),
        ], profile: profile)
        let charts = try ChartsConfigWriter.save(
            chartOptions, profile: profile, ifBlockUnchangedFrom: bases.charts)
        bases.charts = ConfigBlockBase(value: charts.block)
        var lines = [charts.report.statusLine].compactMap { $0 }
        if let saved = charts.report.note(for: profile) { noting(saved) }
        var htmlKept = false
        do {
            let html = try HTMLReportConfigWriter.save(
                withWorkbook: withWorkbook, profile: profile, ifBlockUnchangedFrom: bases.html)
            bases.html = ConfigBlockBase(value: html.block)
            htmlKept = true
            if let line = html.report.statusLine {
                lines.append(line)
                noting(ProfileSaveNote(profile: profile, line: lines.joined(separator: " ")))
            }
            let display = try DisplayConfigWriter.save(
                percentDecimals: percentDecimals, profile: profile,
                ifBlockUnchangedFrom: bases.display)
            bases.display = ConfigBlockBase(value: display.block)
            if let line = display.report.statusLine {
                lines.append(line)
                noting(ProfileSaveNote(profile: profile, line: lines.joined(separator: " ")))
            }
        } catch {
            throw PartialApply(htmlKept: htmlKept, underlying: error)
        }
    }
}

/// The switch for `html.with_workbook`: the HTML report is written with every workbook.
/// A card of its own, so the chart toggles' row layout is untouched.
private struct HTMLWithWorkbookCard: View {
    @Binding var isOn: Bool
    let isDemo: Bool

    @Environment(\.colorSchemeContrast) private var contrast

    private static var title: String { L("Write the HTML report with every workbook") }

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: L("HTML report"), style: .body)
                HStack(alignment: .top, spacing: 12) {
                    Text(Self.title)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.Text.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    PNPToggle(isOn: $isOn, label: Self.title)
                        .disabled(isDemo)
                        .help(isDemo ? DemoData.liveOnlyHelp : "")
                }
                Text("Scheduled runs and the command-line tool write it too.")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// `charts.story` and `charts.palette`: how much each chart says, and the colours of its
/// categories. Both apply to the screens and the workbook's charts; the colours also to the
/// HTML report's bars.
private struct ChartStyleCard: View {
    @Binding var story: ChartStory
    @Binding var colourSet: ChartColourSet
    let isDemo: Bool

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: L("Chart style"), style: .body)
                Picker(L("Story"), selection: $story) {
                    Text("Plain").tag(ChartStory.plain)
                    Text("Guided").tag(ChartStory.guided)
                    Text("Annotated").tag(ChartStory.annotated)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(Self.storyDetail(story))
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                Picker(L("Colors"), selection: $colourSet) {
                    Text("Standard colors").tag(ChartColourSet.standard)
                    Text("Color-blind safe").tag(ChartColourSet.colourBlindSafe)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .padding(.top, 4)
                swatches
                Text("Color-blind safe uses six hues that stay apart for red-green and blue-yellow color blindness. It also colors compliance bands from blue (Pass) to orange (High).")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(isDemo)
            .help(isDemo ? DemoData.liveOnlyHelp : "")
        }
    }

    /// The first six category colours of the chosen set, as the dark screens draw them.
    private var swatches: some View {
        let hexes = ChartPalette.$reportColourSet.withValue(colourSet) {
            (0..<6).map { ChartPalette.hex(slot: $0, scheme: .dark) }
        }
        return HStack(spacing: 4) {
            ForEach(Array(hexes.enumerated()), id: \.offset) { _, hex in
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(hex: hex))
                    .frame(width: 22, height: 12)
            }
        }
        .accessibilityHidden(true)
    }

    nonisolated static func storyDetail(_ story: ChartStory) -> String {
        switch story {
        case .plain: L("The data and a legend. Definition changes and alert levels are still marked.")
        case .guided: L("Adds a one-line takeaway, shading past an alert level, and labels at the ends of lines.")
        case .annotated: L("Also labels each line's high, low and largest change, and how much of a ranked list its top entries hold.")
        }
    }
}

/// The picker for `display.percent_decimals`: how every screen and report prints a percentage.
private struct PercentagesCard: View {
    @Binding var decimals: Int
    let isDemo: Bool

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: L("Percentages"), style: .body)
                Picker(L("Percentages"), selection: $decimals) {
                    Text(verbatim: PercentFormat.standard.text(56.7)).tag(1)
                    Text(verbatim: PercentFormat.whole.text(56.7)).tag(0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(isDemo)
                .help(isDemo ? DemoData.liveOnlyHelp : "")
                Text("Screens, workbooks, HTML reports and alert cards round to this. Stored figures and thresholds keep full precision.")
                    .font(.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

#if DEBUG
extension CustomizeView {
    /// The screen with the Apply failure banner already up, for a preview. The note belongs to
    /// `profile`, which the preview's workspace has, or the banner is not shown.
    init(previewSaveError: String, profile: String) {
        self.init()
        _saveError = State(initialValue: ProfileSaveNote(profile: profile, line: previewSaveError))
    }
}

/// Nothing was written: the banner leads with "Save failed".
#Preview("Customize: Apply failed, nothing saved") {
    let error = CocoaError(.fileWriteNoPermission)
    let workspace = WorkspaceStore(demoMode: true)
    return pagePreview(
        CustomizeView(
            previewSaveError: CustomizeView.bannerText(error, reason: error.localizedDescription),
            profile: workspace.profile),
        workspace: workspace)
}
/// The charts were written and the later settings were not: the banner says what was kept and
/// does not lead with "Save failed".
#Preview("Customize: Apply partly saved") {
    let partial = CustomizeView.PartialApply(
        htmlKept: false, underlying: CocoaError(.fileWriteNoPermission))
    let workspace = WorkspaceStore(demoMode: true)
    return pagePreview(
        CustomizeView(
            previewSaveError: CustomizeView.bannerText(
                partial, reason: partial.localizedDescription),
            profile: workspace.profile),
        workspace: workspace)
}
#endif
