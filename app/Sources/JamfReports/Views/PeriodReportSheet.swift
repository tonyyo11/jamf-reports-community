import SwiftUI

/// Builds a period report: choose a window, choose what goes in it, generate.
/// Extension attributes start unselected — their values can identify a device.
/// What the sheet says went wrong. The note about the attribute list belongs to the list, so a
/// Generate replaces only the last one's error.
struct PeriodReportMessages: Equatable {
    var catalogNote: String?
    var error: String?
    /// Why a Generate did not start; said as information, since nothing failed.
    var notice: String?

    mutating func startGenerate() {
        error = nil
        notice = nil
    }

    static var unreadAttributesNote: String {
        L("The newest extension-attribute results file could not be read, so no extension attribute is offered.")
    }

    /// Why the list offers less than it could, or nil.
    static func catalogNote(protectOnly: Bool, attributesUnread: Bool) -> String? {
        if protectOnly { return PeriodReportService.ServiceError.noJamfPro.errorDescription }
        return attributesUnread ? unreadAttributesNote : nil
    }
}

struct PeriodReportSheet: View {
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.dismiss) private var dismiss

    @State private var rangeChoice: RangeChoice = .lastFullQuarter
    @State private var customStart = Calendar.current.date(
        byAdding: .month, value: -3, to: Date()) ?? Date()
    @State private var customEnd = Date()
    @State var state = PeriodReportSheetState()

    private enum RangeChoice: String, CaseIterable, Identifiable {
        case w4 = "4 weeks", w12 = "12 weeks", w26 = "26 weeks", w52 = "52 weeks"
        case lastFullMonth = "Last full month"
        case lastFullQuarter = "Last full quarter"
        case custom = "Custom dates"
        var id: String { rawValue }

        func kind(start: Date, end: Date) -> ReportPeriod.Kind {
            switch self {
            case .w4:  .rolling(weeks: 4)
            case .w12: .rolling(weeks: 12)
            case .w26: .rolling(weeks: 26)
            case .w52: .rolling(weeks: 52)
            case .lastFullMonth: .lastFullMonth
            case .lastFullQuarter: .lastFullQuarter
            case .custom: .explicit(start: start, end: end)
            }
        }
    }

    private var fleetMetrics: [PeriodMetric] { state.catalog.filter { $0.source == .fleet } }
    private var eaMetrics: [PeriodMetric] {
        state.catalog.filter {
            if case .extensionAttribute = $0.source { return true }
            return false
        }
    }

    /// Built from the reading's `syncedProvider` — no disk access here, so this stays a plain
    /// computed property safe to read from `body`.
    private var eaSectionCaption: String {
        let text = L("Not included unless you choose them. Values come from your own scripts and may identify individual devices.")
        guard let provider = state.syncedProvider else { return text }
        return L(
            "\(text) This report will be written to \(provider.localizedName), a synced folder.")
    }

    /// What a new reading is for.
    private struct LoadKey: Equatable {
        let range: RangeChoice
        let start: Date
        let end: Date
    }

    private var kind: ReportPeriod.Kind { rangeChoice.kind(start: customStart, end: customEnd) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Period report")
                .font(Theme.Fonts.title)
                .foregroundStyle(Theme.Colors.fg)
            Text("Fleet numbers for a window, with a start, an end and the change. Each figure carries the date it came from.")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.fgMuted)
                .fixedSize(horizontal: false, vertical: true)

            periodPicker
                .disabled(state.isGenerating)
            Divider().background(Theme.Hairline.standard)
            metricPicker
            // A list the app could not read is a warning; a failed Generate is an error.
            messageLine(state.messages.catalogNote, Theme.Colors.warn)
            messageLine(state.messages.error, Theme.Colors.danger)
            messageLine(state.messages.notice, Theme.Colors.fgMuted)
            if let resultPath = state.resultPath {
                let saved = L("Saved to \(resultPath)")
                Text(saved)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.ok)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .announces(saved)
            }
            footer
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 560)
        .background(Theme.Colors.winBG)
        .task(id: LoadKey(range: rangeChoice, start: customStart, end: customEnd)) {
            await state.load(profile: workspace.profile, kind: kind)
        }
        // A Generate still running says how it ended in a toast.
        .onDisappear { state.isClosed = true }
    }

    private var periodPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PERIOD").font(Theme.Fonts.kicker).foregroundStyle(Theme.Colors.fgMuted)
            Picker(L("PERIOD"), selection: $rangeChoice) {
                ForEach(RangeChoice.allCases) { Text(LShown($0.rawValue)).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            if rangeChoice == .custom {
                HStack(spacing: 12) {
                    DatePicker(L("From"), selection: $customStart, displayedComponents: .date)
                    DatePicker(L("To"), selection: $customEnd, displayedComponents: .date)
                }
                .font(Theme.Fonts.caption)
            }
        }
    }

    private var metricPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("INCLUDE").font(Theme.Fonts.kicker).foregroundStyle(Theme.Colors.fgMuted)
                Spacer()
                Text("\(state.selected.count) selected")
                    .font(Theme.Fonts.caption).foregroundStyle(Theme.Colors.fgMuted)
            }
            if state.isLoading {
                // The list's height, so nothing below moves when it arrives.
                ProgressView(L("Reading the collected Extension Attributes…"))
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: 260)
            } else {
                metricList
            }
        }
    }

    private var metricList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(fleetMetrics) { metricRow($0, advisory: nil) }
                if !eaMetrics.isEmpty {
                    Text("EXTENSION ATTRIBUTES")
                        .font(Theme.Fonts.kicker)
                        .foregroundStyle(Theme.Colors.fgMuted)
                        .padding(.top, 8)
                    Text(eaSectionCaption)
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Colors.fgMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(eaMetrics) {
                        // Not for this period until its warnings are in.
                        metricRow($0, advisory: state.advisories[$0.id])
                            .disabled(state.isReading)
                    }
                }
            }
            .disabled(state.isGenerating)
        }
        .frame(maxHeight: 260)
    }

    private func metricRow(_ metric: PeriodMetric, advisory: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle(isOn: Binding(
                get: { state.selected.contains(metric.id) },
                set: { on in
                    if on {
                        state.selected.insert(metric.id)
                    } else {
                        state.selected.remove(metric.id)
                    }
                }
            )) {
                Text(metric.label).font(Theme.Fonts.body()).lineLimit(1)
            }
            .toggleStyle(.checkbox)
            if let advisory {
                Text(advisory)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.gold)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
            }
        }
    }

    private var footer: some View {
        HStack {
            PNPButton(title: L("Cancel"), style: .ghost) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            PNPButton(
                title: state.isGenerating ? L("Generating...") : L("Generate"),
                icon: "calendar.badge.clock",
                style: .gold
            ) { state.generate(kind: kind, in: workspace) }
            .disabled(
                state.isGenerating || state.isReading || state.selected.isEmpty
                    || workspace.demoMode)
            .help(workspace.demoMode ? DemoData.liveOnlyHelp : L("Write the workbook"))
        }
    }

    @ViewBuilder
    private func messageLine(_ text: String?, _ color: Color) -> some View {
        if let text {
            Text(text)
                .font(Theme.Fonts.caption)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .announces(text)
        }
    }
}

#if DEBUG
@MainActor
private func previewSheet(_ state: PeriodReportSheetState) -> some View {
    PeriodReportSheet(state: state)
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: 520, height: 560)
        .preferredColorScheme(.dark)
}

#Preview("Period report: reading") {
    previewSheet(.preview(isLoading: true))
}

#Preview("Period report: attributes offered") {
    previewSheet(.preview(isLoading: false))
}

#Preview("Period report: attributes unread") {
    previewSheet(.preview(isLoading: false, note: PeriodReportMessages.unreadAttributesNote))
}
#endif
