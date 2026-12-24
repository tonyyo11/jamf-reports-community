import SwiftUI

enum OverviewDrillDown: Hashable {
    case metric(TrendSeries.Metric)
    case osDistribution
    case failingRules
    case securityAgent(String)
    case recentActivity
}

extension View {
    func drillDownChrome() -> some View {
        modifier(DrillDownChromeModifier())
    }
}

struct DrillDownChromeModifier: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Theme.Colors.goldBright)
                    .padding(8)
                    .background(.ultraThinMaterial, in: Circle())
                    .padding(10)
                    .opacity(isHovering ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                    .strokeBorder(
                        isHovering ? Theme.Colors.gold.opacity(0.4) : Theme.Colors.hairlineStrong,
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
            .onHover { hovering in
                withMotionSafeAnimation(.easeOut(duration: 0.15)) {
                    isHovering = hovering
                }
            }
    }
}

/// A card's status chrome: amber when its figure is over the admin's level, red when it moved
/// the wrong way (`ScoreCardFigure.isCrossed` wins), none otherwise.
struct StatTileHealthModifier: ViewModifier {
    let figure: ScoreCardFigure

    private var tone: Color? {
        figure.isCrossed ? Theme.Colors.warn : figure.isDanger ? Theme.Colors.danger : nil
    }

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                    .fill(tone?.opacity(0.08) ?? Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                    .strokeBorder(tone?.opacity(0.35) ?? Color.clear, lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
    }
}

struct AgentCardView: View {
    @Environment(\.percentFormat) var percentFormat
    let agent: SecurityAgent
    let fleetCount: Int
    @Environment(\.colorSchemeContrast) var contrast
    @State private var isHovering = false

    // WCAG 1.4.4: Dynamic Type scaling for KPI numerals
    @ScaledMetric(relativeTo: .title) private var summaryKPISize: CGFloat = 22

    var body: some View {
        let pct = agent.pct
        let isAtRisk = agent.isAtRisk
        let barColor: Color = isAtRisk ? Theme.Colors.warn : Theme.Colors.ok
        let trackColor: Color = isAtRisk ? Theme.Colors.warn.opacity(0.15) : Color.white.opacity(0.05)
        let riskNote = agentRiskNote(agent: agent, fleetCount: fleetCount, format: percentFormat)

        return VStack(alignment: .leading, spacing: 4) {
            Text(agent.displayName).font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.Colors.fg)
            Text(agent.coverageText(percentFormat))
                .font(Theme.Fonts.serif(summaryKPISize, weight: .bold))
                .foregroundStyle(Theme.Colors.fg)
                .monospacedDigit()
            HStack(spacing: 6) {
                Mono(text: agentInstalledOverTotalLabel(installed: agent.installed, fleetCount: fleetCount), size: 10.5)
                    .fixedSize(horizontal: false, vertical: true)
                if agent.trend == .up {
                    Image(systemName: "arrow.up").font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.Colors.ok)
                        .accessibilityHidden(true)
                }
            }
            ZStack(alignment: .leading) {
                Capsule().fill(trackColor).frame(height: 4)
                GeometryReader { geo in
                    Capsule().fill(barColor).frame(width: geo.size.width * pct / 100, height: 4)
                }
                .frame(height: 4)
            }
            .padding(.top, 4)
            .accessibilityHidden(true)
            if let riskNote {
                Mono(text: riskNote, size: 10, color: Theme.Text.tertiary(contrast))
                    .padding(.top, 2)
            }
        }
        .padding(12)
        // Fills the row EqualHeightTileGrid offers, so a card without the
        // "not installed" line matches its neighbours.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .shadow(color: .black.opacity(isHovering ? 0.25 : 0), radius: isHovering ? 8 : 0, y: isHovering ? 4 : 0)
        .onHover { hovering in
            withMotionSafeAnimation(.easeOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(agentCardAccessibilityLabel(
            agent: agent, fleetCount: fleetCount, format: percentFormat))
    }
}

// MARK: - Pure helpers (testable; M-02 regression guard)
//
// AgentCardView previously hardcoded a fleet size of 502 in its progress
// labels, accessibility text, and the "Top Failing Rules" subtitle. The
// helpers below are the single source of truth for those strings and
// take the fleet count as an explicit parameter — a future hardcode
// would fail `OverviewViewFleetCountTests`.

/// Inline label rendered as "<installed> of <fleetCount> Macs" beside an
/// agent's coverage percentage, so the card says what the share is of: every
/// Mac, as the daily summary counts it. `fleetCount <= 0` signals "fleet total
/// unknown" (e.g. live mode before any trend snapshot lands) — render the
/// count alone rather than nonsensical "47 of 0 Macs".
func agentInstalledOverTotalLabel(installed: Int, fleetCount: Int) -> String {
    let counts: String
    if fleetCount > 0 {
        counts = L("\(installed) of \(fleetCount) Macs")
    } else {
        counts = installed == 1 ? L("\(installed) Mac") : L("\(installed) Macs")
    }
    // Source named: Security > Security coverage counts Jamf Protect's own list instead.
    return L("\(counts) · connected, per Jamf Pro")
}

/// Composite accessibility label announcing coverage and gap.
/// `fleetCount <= 0` omits the "of N installed" and gap clauses.
func agentCardAccessibilityLabel(
    agent: SecurityAgent, fleetCount: Int, format: PercentFormat
) -> String {
    var parts: [String] = [
        L("\(agent.displayName): \(agent.coverageNumberText(format))% coverage"),
    ]
    if fleetCount > 0 {
        parts.append(L("\(agent.installed) of \(fleetCount) installed"))
    } else {
        parts.append(L("\(agent.installed) installed"))
    }
    if agent.trend == .up { parts.append(L("trending up")) }
    // The gap is read for every agent that has one, at risk or not; only the fallback for an
    // unknown fleet belongs to an at-risk agent.
    if let gap = agentNotInstalledLabel(installed: agent.installed, fleetCount: fleetCount) {
        parts.append(gap)
    } else if let note = agentRiskNote(agent: agent, fleetCount: fleetCount, format: format) {
        parts.append(note)
    }
    return parts.joined(separator: ", ")
}

/// The words under an at-risk agent card, so the warn colour is not the only sign: the Macs
/// without it when the fleet is known, else the line it fell below; nil at or above the line.
func agentRiskNote(agent: SecurityAgent, fleetCount: Int, format: PercentFormat) -> String? {
    guard agent.isAtRisk else { return nil }
    return agentNotInstalledLabel(installed: agent.installed, fleetCount: fleetCount)
        ?? L("Coverage below \(format.text(SecurityAgent.atRiskBelow))")
}

/// "<N> not installed" under an at-risk agent card; nil when the denominator is
/// unknown or nothing is missing, where "0 not installed" read as a finding.
func agentNotInstalledLabel(installed: Int, fleetCount: Int) -> String? {
    let gap = fleetCount - installed
    guard fleetCount > 0, gap > 0 else { return nil }
    return L("\(gap) not installed")
}

/// "Top Failing Rules" card subtitle — "<baseline> · across <N> Macs with results".
/// N is the Macs whose results the card read, not the managed or the active count, so it
/// differs from the other tiles. `macsWithResults <= 0` falls back to the baseline alone
/// rather than "across 0 Macs with results".
func failingRulesSubtitle(baseline: String, macsWithResults: Int) -> String {
    guard macsWithResults > 0 else { return baseline }
    let macs = (macsWithResults == 1 ? L("\(macsWithResults) Mac") : L("\(macsWithResults) Macs"))
    return L("\(baseline) · across \(macs) with results")
}

/// Whether the stored list holds a schedule of `profile` that will run: switched on, with a
/// time that can be read, and not refused by the product guard.
func hasRunnableSchedule(
    _ records: [ScheduleRecord]?, profile: String,
    refusal: (Schedule) -> String? = CollectRouter.scheduleRunRefusal
) -> Bool {
    (records ?? []).map { $0.toSchedule() }.contains {
        $0.profile == profile && $0.enabled
            && (try? LaunchAgentWriter.calendarIntervals(for: $0.schedule)) != nil
            && refusal($0) == nil
    }
}

/// Pure "set up a schedule" coverage rule for `reloadChecklist`. A profile is
/// covered by a per-profile agent, or by managed automation (which discovers
/// profiles dynamically) as long as it hasn't been excluded.
func scheduleCovered(hasAgent: Bool, policyIsManaged: Bool, excluded: Bool) -> Bool {
    hasAgent || (policyIsManaged && !excluded)
}


/// The Current, Previous and Change tiles of a metric drill-down. A value that does not exist
/// is not shown as 0: with no values every tile says so, and with one there is a current
/// figure but no previous one and no change.
struct MetricDetailFigures: Equatable {
    let current: String
    let previous: String
    let change: String
    /// Whether `change` is a figure rather than a dash.
    let hasChange: Bool

    static var noData: String { L("No data yet") }

    /// `comparable` is the newest run of `values` measured one way (the whole series when
    /// nil); the previous figure and the change come from it, never across a definition change.
    static func make(
        values: [Double], comparable: [Double]? = nil,
        value: (Double) -> String, delta: (Double) -> String
    ) -> MetricDetailFigures {
        guard let latest = values.last else {
            return MetricDetailFigures(
                current: noData, previous: noData, change: "—", hasChange: false)
        }
        let run = comparable ?? values
        guard run.count > 1 else {
            return MetricDetailFigures(
                current: value(latest), previous: "—",
                change: values.count > 1 ? L("Not comparable") : "—", hasChange: false)
        }
        // Against the previous figure, as the Overview tiles do; the chart shows first and latest.
        let previous = run[run.count - 2]
        return MetricDetailFigures(
            current: value(latest), previous: value(previous),
            change: delta(latest - previous), hasChange: true)
    }

    /// "1 summary", "3 summaries"; "2 of 5 summaries" when some loaded summaries do not
    /// carry the metric, so a metric no summary has does not read as no summaries at all.
    static func summaryCount(_ count: Int, of total: Int? = nil) -> String {
        if let total, total > count {
            return total == 1 ? L("\(count) of 1 summary") : L("\(count) of \(total) summaries")
        }
        return count == 1 ? L("1 summary") : L("\(count) summaries")
    }
}

struct PeerActivityKey: Equatable {
    let profile: String
    let demoMode: Bool
}

#if DEBUG
/// The demo Overview with only `section` shown, dark, at the minimum page width. Setting the
/// layout persists it to the preferences of the process running the preview.
@MainActor
func overviewSectionPreview(_ section: OverviewSection) -> some View {
    let workspace = WorkspaceStore(demoMode: true)
    workspace.overviewLayout = OverviewLayout(
        hidden: Set(OverviewSection.allCases).subtracting([section]))
    return OverviewView()
        .environment(workspace)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 900)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

/// A screen over the demo workspace, dark, at the minimum page width.
@MainActor
func pagePreview(
    _ page: some View, workspace: WorkspaceStore = WorkspaceStore(demoMode: true)
) -> some View {
    page
        .environment(workspace)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 900)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif

#if DEBUG
#Preview("Agent cards, at risk: fleet known, fleet unknown") {
    let agent = SecurityAgent(
        name: "Tailscale", installed: 389, pct: 74.2, column: "Tailscale - Status", trend: .up)
    HStack(alignment: .top, spacing: 12) {
        AgentCardView(agent: agent, fleetCount: 524)
        AgentCardView(agent: agent, fleetCount: 0)
    }
    .frame(width: PageScaffold<EmptyView>.minSupportedWidth - 2 * Theme.Metrics.pagePadH)
    .padding()
    .background(Theme.Colors.winBG)
    .preferredColorScheme(.dark)
}
#endif
