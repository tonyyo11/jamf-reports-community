import SwiftUI

/// The Timeline section of a listed device's page, below Now (change log spec section 9).
extension DevicePageView {
    /// A new device, a workspace switch, a collect, the demo toggle or "Show all" reads again.
    var timelineLoadKey: String {
        guard case .device(let device) = input else { return "" }
        return "\(device.key)|\(workspace.overviewHealthLoadKey)|\(workspace.demoMode)|\(showAllTimeline)"
    }

    func loadTimeline(for device: FleetDevice) async {
        guard let reader = workspace.changeLogReader() else {
            timeline = nil
            return
        }
        let limit = showAllTimeline ? nil : TimelineText.lineCap
        timeline = await reader.timeline(for: device.key, source: device.source, limit: limit)
    }

    /// The workspace runs on a schedule, so the history build has later runs to finish in; nil
    /// before schedule health has been evaluated for it, and while the list cannot be read.
    static func scheduled(_ workspace: WorkspaceStore) -> Bool? {
        let health = AutomationHealthModel.shared
        guard health.evaluatedProfile == workspace.profile else { return nil }
        return health.scheduleCoveredIfKnown
    }

    @ViewBuilder func timelineSection(_ device: FleetDevice) -> some View {
        if let result = timeline {
            section(L("Timeline")) {
                TimelineBody(
                    result: result, device: device, today: workspace.configState.staleRule,
                    scheduled: workspace.demoMode ? true : Self.scheduled(workspace),
                    showAll: $showAllTimeline)
            }
        }
    }
}

/// The Timeline's lines; a plain view of a `TimelineResult` so a preview can draw it.
struct TimelineBody: View {
    let result: TimelineResult
    let device: FleetDevice
    let today: StaleRule
    let scheduled: Bool?
    @Binding var showAll: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            note(TimelineText.historyFrom(result))
            if let progress = result.building {
                note(TimelineText.building(progress, scheduled: scheduled))
            }
            ForEach(result.unreadMonths, id: \.self) { month in
                Text(TimelineText.unreadMonth(month)).font(.footnote).foregroundStyle(Theme.Colors.warn)
            }
            ForEach(Array(result.days.enumerated()), id: \.element.day) { index, day in
                dayGroup(day)
                if index == 0 { ForEach(nowNotes, id: \.self) { note($0) } }
            }
            ForEach(reversalFacts, id: \.self) { fact in
                note(TimelineText.reversalNote(fact, days: result.reversals[fact] ?? []))
            }
            if result.total > result.shown {
                Button(TimelineText.showAll(result.total)) { showAll = true }
                    .buttonStyle(.link)
                    .font(.footnote)
            }
        }
    }

    private var nowNotes: [String] { TimelineText.nowDiffers(result.latest, device: device) }

    private var reversalFacts: [ChangeFact] {
        result.reversals.keys.sorted { $0.rawValue < $1.rawValue }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Theme.Text.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func dayGroup(_ day: TimelineDay) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Mono(text: TimelineText.heading(day), size: 10.5, color: Theme.Text.secondary)
            ForEach(Array(day.items.enumerated()), id: \.offset) { _, item in
                Text(line(item, on: day.day)).font(.footnote).foregroundStyle(Theme.Colors.fg2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 12)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TimelineText.accessibility(day))
    }

    private func line(_ item: TimelineItem, on day: String) -> String {
        switch item {
        case .firstRecorded: return L("First recorded")
        case .notCompared(let why): return TimelineText.notCompared(why: why)
        case .noCollect(let from): return TimelineText.noCollect(from: from, to: day)
        case .change(let fact, let a, let b, let rollout, let rule):
            var text = TimelineText.change(
                fact, a: a, b: b, platform: DeviceListText.platformName(device.platform))
            if let rollout { text += " · " + TimelineText.rollout(rollout, source: device.source) }
            if let label = TimelineText.ruleLabel(rule, today: today, source: device.source) {
                text += " (" + label + ")"
            }
            return text
        }
    }
}

#if DEBUG
/// A demo Mac's Timeline (a rollout, a gap, a day over the read limit, rebuilt days, a one-day
/// reversal) drawn dark at the minimum page width.
@MainActor
func timelinePreview(named name: String) -> some View {
    let record = DemoData.fleetInventory.devices.first { $0.name == name }
    let key = record.map(FleetDeviceConverters.key(mac:)) ?? ""
    let result = ChangeLogTimeline.timeline(
        lines: DemoData.proChangeLog, key: key, source: .jamfProComputer, limit: nil,
        historyFrom: DemoData.changeLogDays.first, keptDays: nil, complete: true)
    var device = FleetDevice(
        key: key, source: .jamfProComputer, platform: .macOS, sourceID: record?.id ?? "",
        collected: DemoData.referenceDate)
    device.name = name
    return TimelineBody(
        result: result, device: device, today: StaleRule(days: 30), scheduled: true,
        showAll: .constant(true))
        .padding(Theme.Metrics.pagePadH)
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, alignment: .leading)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Timeline: rollout, gap and reversal") { timelinePreview(named: "MERIDIAN-JS-MBP") }
#Preview("Timeline: newest day") { timelinePreview(named: "MERIDIAN-LV-MBA") }
#endif
