import SwiftUI

/// The wording of the issues block, apart from the view so a test reads it without one.
enum IssuesBlockText {
    /// "Dec 9" for a summary's `yyyy-MM-dd`; the text itself when it is not a day. Every day an
    /// Overview screen shows goes through this, never through the AI input's `safeDate`.
    static func day(_ text: String, yearUnlessCurrent: Bool = false) -> String {
        guard let date = SummaryJSONParser.dateFormatter.date(from: String(text.prefix(10)))
        else { return text }
        return day(date, yearUnlessCurrent: yearUnlessCurrent)
    }

    /// "Dec 9" ("9 déc." in French): short by design; a year is only ambiguous for data over a
    /// year old, which the freshness line already flags. Screen text only, so the user's locale;
    /// a report or log formats its own days in POSIX.
    /// `yearUnlessCurrent` adds the year for a day outside this year (a release a year back).
    static func day(
        _ date: Date, locale: Locale = .current, yearUnlessCurrent: Bool = false, now: Date = Date()
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        let showYear = yearUnlessCurrent
            && !Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        formatter.setLocalizedDateFormatFromTemplate(showYear ? "yMMMd" : "MMMd")
        return formatter.string(from: date)
    }

    static func heading(judgedDay: String) -> String { L("Issues as of \(day(judgedDay))") }

    /// "FileVault · Macs": every line that names a figure names its group, so a mobile figure
    /// never reads as a Mac one.
    static func title(_ row: IssueRow) -> String { title(row.figure) }

    static func title(_ figure: IssueFigure) -> String {
        "\(figure.displayName) · \(figure.group.displayName)"
    }

    /// A share row has its count and total; an admin's count rule on a stale figure has neither.
    private static func isPercent(_ row: IssueRow) -> Bool {
        row.total != nil || [.fileVault, .patch, .onCurrentOS].contains(row.figure)
    }

    /// "89.6%", "3 of 40 (7.5%)" or "12 Macs"; a dash when the day did not measure it.
    static func value(_ row: IssueRow, format: PercentFormat) -> String {
        guard let value = row.value else { return "—" }
        if let count = row.count, let total = row.total {
            return L("\(count) of \(total) (\(format.text(value)))")
        }
        return isPercent(row)
            ? format.text(value, beside: row.level) : count(Int(value.rounded()), of: row.figure)
    }

    /// A count with what it counts: "1 Mac", "2 alerts".
    private static func count(_ count: Int, of figure: IssueFigure) -> String {
        switch figure {
        case .protectHighAlerts: count == 1 ? L("\(count) alert") : L("\(count) alerts")
        case .staleDevices, .jailbroken: count == 1 ? L("\(count) device") : L("\(count) devices")
        default: count == 1 ? L("\(count) Mac") : L("\(count) Macs")
        }
    }

    /// "below 90%" or "above 5"; nil for a count over 0, where any count is over the level.
    static func level(_ row: IssueRow, format: PercentFormat) -> String? {
        guard let level = levelText(row, format: format) else { return nil }
        return row.comparison == .below ? L("below \(level)") : L("above \(level)")
    }

    /// The level as printed; nil for a count rule at 0, where "above 0" says nothing.
    private static func levelText(_ row: IssueRow, format: PercentFormat) -> String? {
        if !isPercent(row), row.comparison == .above, row.level == 0 { return nil }
        return isPercent(row) ? format.text(row.level) : MetricAlertEvaluator.trim(row.level)
    }

    /// A score card's caption for its crossed figure: "Below 80% · since Nov 12 (32 days
    /// measured)". Nil only when there is neither a level nor an age to say.
    static func cardCaption(_ row: IssueRow, format: PercentFormat) -> String? {
        let level = levelText(row, format: format).map {
            row.comparison == .below ? L("Below \($0)") : L("Above \($0)")
        }
        let today = SummaryJSONParser.dateFormatter.string(from: Date())
        let parts = [level, age(row, today: today)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// "since Dec 11 (3 days measured)"; a run that starts on the judged day is new. `today` is
    /// today's `yyyy-MM-dd`: a run that began on an older judged day is "new on" that day.
    static func age(_ row: IssueRow, today: String? = nil) -> String? {
        guard let runStart = row.runStart, let kind = row.ageKind else { return nil }
        let start = day(runStart)
        switch kind {
        case .dated where row.measuredDays == 1:
            return runStart == today ? L("new today") : L("new on \(start)")
        case .dated: return L("since \(start) (\(row.measuredDays) days measured)")
        case .measuredDifferentlyBefore: return L("since \(start) · measured differently before")
        case .sinceAtLeast: return L("since at least \(start)")
        }
    }

    /// "On current OS · Mobile: not measured since Dec 7".
    static func notMeasured(_ row: IssueRow) -> String? {
        guard case .notMeasured(let last) = row.state else { return nil }
        return L("\(title(row)): not measured since \(day(last))")
    }

    static func notCollected(_ figures: [IssueFigure]) -> String? {
        figures.isEmpty ? nil
            : L("Not collected in this workspace: \(figures.map(title).joined(separator: ", "))")
    }

    static var rulesUnreadable: String {
        L("Alert rules could not be read; using built-in levels")
    }

    /// The line shown when no row is crossed or unmeasured; nil when there is something to list.
    static func emptyState(_ health: OverviewHealth) -> String? {
        guard health.crossed.isEmpty, health.notMeasured.isEmpty else { return nil }
        return health.hasApplicableRule
            ? L("Nothing over its level") : L("No figure is watched for this workspace")
    }

    /// A row read as one sentence for VoiceOver.
    static func sentence(_ row: IssueRow, format: PercentFormat, today: String? = nil) -> String {
        [title(row), value(row, format: format), level(row, format: format), age(row, today: today)]
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// A screen the block may link to: shown in the sidebar and not the page the block is on.
    static func reachable(_ tab: Tab, visibility: TabVisibility, omit: Set<Tab>) -> Bool {
        !omit.contains(tab) && visibility.navigationRefusal(to: tab) == nil
    }

    /// The row's link only when its screen can be reached; otherwise the row is plain text. A
    /// row with a device list opens Devices, unless the workspace has no device list.
    static func link(_ row: IssueRow, reachable: (Tab) -> Bool) -> Tab? {
        if row.query != nil, reachable(.devices) { return .devices }
        return row.link.flatMap { reachable($0) ? $0 : nil }
    }
}

/// Which watched figures are over their level, how long, and what could not be judged. Shared
/// by the Overview hosts; it draws nothing before a day has been collected.
struct IssuesBlock: View {
    let health: OverviewHealth
    let format: PercentFormat
    /// Screens never linked to: the page the block is on, on the Jamf Protect-only Overview.
    var omitLinks: Set<Tab> = []
    let navigate: (Tab) -> Void

    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage("hiddenTabs") private var hiddenTabsRaw: String = ""

    var body: some View {
        if let judgedDay = health.judgedDay {
            let visibility = workspace.tabVisibility(hiddenRaw: hiddenTabsRaw)
            Card(padding: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: IssuesBlockText.heading(judgedDay: judgedDay))
                    ForEach(health.crossed) { crossedRow($0, visibility: visibility) }
                    ForEach(health.notMeasured) { row in
                        if let text = IssuesBlockText.notMeasured(row) { note(text) }
                    }
                    if let text = IssuesBlockText.emptyState(health) { note(text) }
                    if let text = IssuesBlockText.notCollected(health.notCollected) { note(text) }
                    if health.rulesUnreadable { note(IssuesBlockText.rulesUnreadable) }
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func crossedRow(_ row: IssueRow, visibility: TabVisibility) -> some View {
        let link = IssuesBlockText.link(row) {
            IssuesBlockText.reachable($0, visibility: visibility, omit: omitLinks)
        }
        let today = SummaryJSONParser.dateFormatter.string(from: Date())
        let detail = [
            IssuesBlockText.value(row, format: format), IssuesBlockText.level(row, format: format),
            IssuesBlockText.age(row, today: today),
        ].compactMap { $0 }.joined(separator: " · ")
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.Colors.warn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(IssuesBlockText.title(row))
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.Colors.fg)
                Text(verbatim: detail)
                    .font(.callout)
                    .foregroundStyle(Theme.Colors.fg2)
                    .help("Ages use today's levels.")
            }
            Spacer(minLength: 8)
            if let link {
                PNPButton(title: link.label, icon: "arrow.right", size: .sm) {
                    if link == .devices, let query = row.query { query.open() } else { navigate(link) }
                }
                    .help("Opens \(link.label).")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: link == nil ? .ignore : .contain)
        .accessibilityLabel(IssuesBlockText.sentence(row, format: format, today: today))
    }
}

/// The block for a host that reads `OverviewHealth` through `loadsOverviewHealth`; nothing is
/// drawn until the first load has returned.
struct OverviewIssuesBlock: View {
    let health: OverviewHealth?
    var omitLinks: Set<Tab> = []
    let navigate: (Tab) -> Void

    @Environment(\.percentFormat) private var percentFormat

    var body: some View {
        if let health {
            IssuesBlock(health: health, format: percentFormat, omitLinks: omitLinks, navigate: navigate)
        }
    }
}

/// Reads `OverviewHealth` into the host's state whenever `overviewHealthLoadKey` changes. A
/// modifier on the host's root, not on the block: a block that draws nothing yet has no view
/// to hang a task on. The previous workspace's value is dropped when the workspace changes.
private struct LoadsOverviewHealth: ViewModifier {
    @Binding var health: OverviewHealth?
    let enabled: Bool
    @Environment(WorkspaceStore.self) private var workspace
    @State private var loadedFor: String?

    func body(content: Content) -> some View {
        content.task(id: workspace.overviewHealthLoadKey) {
            guard enabled else { return }
            let source = workspace.fleetOverviewLoadKey
            if loadedFor != source { health = nil }
            let loaded = await workspace.loadOverviewHealth()
            guard !Task.isCancelled else { return }
            health = loaded
            loadedFor = source
        }
    }
}

extension View {
    /// `when` false leaves the host's `health` nil without reading anything.
    func loadsOverviewHealth(into health: Binding<OverviewHealth?>, when enabled: Bool = true)
        -> some View {
        modifier(LoadsOverviewHealth(health: health, enabled: enabled))
    }
}

#if DEBUG
/// The block over hand-built rows, dark, at the minimum page width. A run that began today reads
/// "new today"; an older one "since Dec 8 (7 days measured)".
@MainActor
func issuesBlockPreview(newToday: Bool, crossed: Bool = true) -> some View {
    let formatter = SummaryJSONParser.dateFormatter
    func day(_ back: Int) -> String {
        formatter.string(
            from: Calendar.current.date(byAdding: .day, value: -back, to: Date()) ?? Date())
    }
    func row(_ figure: IssueFigure, _ comparison: AlertRule.Comparison, level: Double,
             value: Double, since: Int, share: (Int, Int)? = nil) -> IssueRow {
        IssueRow(key: "\(figure)", figure: figure, comparison: comparison, level: level,
                 value: value, count: share?.0, total: share?.1, state: .crossed,
                 runStart: day(since), measuredDays: since + 1, ageKind: .dated, link: nil)
    }
    let rows = crossed ? [
        row(.fileVault, .below, level: 90, value: 82.4, since: newToday ? 0 : 6, share: (88, 500)),
        row(.protectHighAlerts, .above, level: 0, value: 2, since: 3),
        row(.onCurrentOS, .below, level: 80, value: 64, since: 9),
    ] : []
    let health = OverviewHealth(
        crossed: rows, notMeasured: [], notCollected: [], hasApplicableRule: true,
        judgedDay: day(0), summaryWrittenAt: nil, cacheSource: .fresh, rulesUnreadable: false,
        summaries: [])
    return IssuesBlock(health: health, format: .standard, navigate: { _ in })
        .padding(Theme.Metrics.pagePadH)
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Issues: a new problem today") { issuesBlockPreview(newToday: true) }
#Preview("Issues: none new") { issuesBlockPreview(newToday: false) }
#Preview("Issues: nothing over its level") { issuesBlockPreview(newToday: false, crossed: false) }
#endif
