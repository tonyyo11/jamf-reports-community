import AppKit
import SwiftUI

/// The bar above the table: search, platform, Needs attention, Group by and Export, then the
/// filters in force and what this workspace did not collect, in words.
extension DeviceListView {
    func filterBar(_ computed: DeviceListComputed) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            WrappingRow(spacing: 8) {
                TextField(L("Search name, serial, user, asset tag, ID"), text: $query.search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 280)
                    .focused($isSearchFocused)
                    // On the field, so a device page (which hides the bar) does not take it.
                    .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in isSearchFocused = true }
                if computed.platformCounts.count > 1 { platformPicker(computed) }
                Toggle(L("Needs attention"), isOn: needsAttention)
                    .toggleStyle(.button)
                if !computed.riskKeys.isEmpty || Self.chosenRisk(query) != nil {
                    riskMenu(computed)
                }
                if Self.showsReasonMenu(query) {
                    reasonMenu(computed)
                } else if !Self.groupChoices(
                    offered: computed.offered,
                    attention: query.predicates.contains(.needsAttention)).isEmpty {
                    groupPicker(computed)
                }
                if changeSummary.hasHistory || Self.chosenChange(query) != nil {
                    changeMenu(computed)
                }
                exportButton(computed)
            }
            // Beside the filters it clears, so the bar above keeps to one row at the usual width.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(DeviceListText.filters(
                    computed.query, rule: workspace.configState.staleRule,
                    sources: computed.sources,
                    asOf: DeviceListText.asOf(store.collected, sources: computed.sources),
                    leftOut: computed.leftOut))
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if Self.hasLinkFilters(query), Self.changeFilters(in: query).isEmpty {
                    Button(L("Show all devices")) { query = Self.showingAll(query) }
                        .buttonStyle(.link)
                        .font(.footnote)
                        .fixedSize()
                }
                scopeButton(computed)
            }
            ForEach(changeLogNotes(computed), id: \.self) { note in
                Text(note).font(.footnote).foregroundStyle(Theme.Text.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = DeviceListText.reasonGroupingNote(computed.query.group) {
                Text(note).font(.footnote).foregroundStyle(Theme.Text.secondary)
            }
            notCollectedLine(computed)
        }
    }

    /// The fleet scope's way out and back: the chip in the sentence names what the list leaves
    /// out, and this lists those devices too. Nothing shows while the switch is off.
    @ViewBuilder private func scopeButton(_ computed: DeviceListComputed) -> some View {
        if includesUnmanaged, store.fleetScope.excludesUnmanaged {
            Button(L("Leave unmanaged devices out")) { includesUnmanaged = false }
                .buttonStyle(.link).font(.footnote).fixedSize()
        } else if computed.query.predicates.contains(FleetScope.keptPredicate) {
            Button(L("Include unmanaged devices")) { includesUnmanaged = true }
                .buttonStyle(.link).font(.footnote).fixedSize()
        }
    }

    private func platformPicker(_ computed: DeviceListComputed) -> some View {
        let total = computed.platformCounts.reduce(0) { $0 + $1.count }
        // A mobile count's link opens several platforms at once; the menu names that choice.
        let mobile = computed.platformCounts.filter { query.platforms.contains($0.platform) }
        return Picker(L("Platform"), selection: $query.platforms) {
            Text(L("All platforms (\(total))")).tag(Set<DevicePlatform>())
            if DevicePlatform.isMobile(query.platforms) {
                Text(L("\(L("Mobile")) (\(mobile.reduce(0) { $0 + $1.count }))"))
                    .tag(query.platforms)
            }
            ForEach(computed.platformCounts, id: \.platform) { entry in
                Text(L("\(DeviceListText.platformName(entry.platform)) (\(entry.count))"))
                    .tag(Set([entry.platform]))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
    }

    /// The groupings besides None: the reason while Needs attention is on (which turns it on,
    /// so it must be possible to turn off), then the fields with values. Empty hides the menu.
    nonisolated static func groupChoices(
        offered: [DeviceGroupField], attention: Bool
    ) -> [DeviceGroupField] {
        (attention ? [.reason] : []) + offered
    }

    private func groupPicker(_ computed: DeviceListComputed) -> some View {
        groupChoicesPicker(computed)
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
    }

    /// Items that name themselves, so the menu needs no label beside it.
    private func groupChoicesPicker(_ computed: DeviceListComputed) -> some View {
        let choices = Self.groupChoices(
            offered: computed.offered, attention: query.predicates.contains(.needsAttention))
        return Picker(L("Group by"), selection: $query.group) {
            Text(L("No grouping")).tag(DeviceGroupField?.none)
            ForEach(choices, id: \.self) { field in
                Text(L("Group by: \(DeviceListText.groupFieldTitle(field))"))
                    .tag(DeviceGroupField?.some(field))
            }
        }
    }

    /// In Group by's place while a reason can be chosen: the reasons with their counts, then
    /// the same groupings, both settable at once.
    private func reasonMenu(_ computed: DeviceListComputed) -> some View {
        let chosen = Self.chosenReason(query)
        return Menu {
            Picker(L("Reason"), selection: reasonChoice) {
                Text(L("All reasons")).tag(ReasonChoice.all)
                if chosen == .several { Text(L("Several reasons")).tag(ReasonChoice.several) }
                ForEach(Self.menuReasons(computed.reasonOptions, chosen: chosen), id: \.reason) {
                    option in
                    Text(L("\(option.reason.screenTitle) (\(option.count))"))
                        .tag(ReasonChoice.one(option.reason))
                }
            }
            .pickerStyle(.inline)
            groupChoicesPicker(computed).pickerStyle(.inline)
        } label: {
            Text(Self.reasonMenuTitle(chosen))
        }
        .fixedSize()
        .accessibilityLabel(L("Reason and grouping"))
        .accessibilityValue(Self.reasonMenuTitle(chosen))
    }

    /// The Security Cloud risk categories present, one choice at a time, beside Group by.
    private func riskMenu(_ computed: DeviceListComputed) -> some View {
        let keys = Self.menuRiskKeys(computed.riskKeys, chosen: Self.chosenRisk(query))
        return Picker(L("Security Cloud risk"), selection: riskChoice) {
            Text(L("Any Security Cloud risk")).tag(String?.none)
            ForEach(keys, id: \.self) { key in
                Text(L("Security Cloud risk: \(Self.riskTitle(key))")).tag(String?.some(key))
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
    }

    /// Any change in the last 7 or 30 days, or one kind of change; a window that starts before
    /// the first recorded day of every listed source is shown disabled and says why.
    private func changeMenu(_ computed: DeviceListComputed) -> some View {
        let chosen = Self.chosenChange(query)
        return Menu {
            Picker(L("Changed"), selection: changeWindow) {
                Text(L("Any time")).tag(ChangeWindow?.none)
                ForEach(ChangeWindow.allCases, id: \.self) { window in
                    let enabled = changeSummary.isEnabled(window, sources: computed.sources)
                    Text(DeviceListText.changeWindowTitle(window, enabled: enabled))
                        .tag(ChangeWindow?.some(window))
                        .disabled(!enabled && chosen?.window != window)
                }
            }
            .pickerStyle(.inline)
            Picker(L("Kind of change"), selection: changeKind) {
                Text(L("Any kind")).tag(ChangeFact?.none)
                ForEach(Self.changeKinds, id: \.self) { fact in
                    Text(TimelineText.factTitle(fact)).tag(ChangeFact?.some(fact))
                }
            }
            .pickerStyle(.inline)
            .disabled(chosen == nil)
        } label: {
            Text(chosen.map { DeviceListText.changedWords($0.window, $0.fact) } ?? L("Changed"))
        }
        .fixedSize()
        .accessibilityLabel(L("Changed"))
    }

    private func changeLogNotes(_ computed: DeviceListComputed) -> [String] {
        guard let chosen = Self.chosenChange(query),
              let match = computed.inputs.changeLogMatches[.changed(chosen.window, chosen.fact)]
        else { return [] }
        return DeviceListText.changeLogNotes(match, sources: computed.sources)
    }

    private var changeWindow: Binding<ChangeWindow?> {
        Binding(
            get: { Self.chosenChange(query)?.window },
            set: { query = Self.choosingChange(window: $0, fact: Self.chosenChange(query)?.fact, in: query) })
    }

    private var changeKind: Binding<ChangeFact?> {
        Binding(
            get: { Self.chosenChange(query)?.fact },
            set: { query = Self.choosingChange(window: Self.chosenChange(query)?.window, fact: $0, in: query) })
    }

    /// The kinds the menu offers: the facts a person asks "what changed" about.
    nonisolated static let changeKinds: [ChangeFact] = [
        .os, .fileVault, .name, .user, .managed, .stale, .seen,
    ]

    /// The window and kind a Changed filter names; nil with none.
    nonisolated static func chosenChange(
        _ query: DeviceQuery
    ) -> (window: ChangeWindow, fact: ChangeFact?)? {
        query.predicates.lazy.compactMap { predicate -> (ChangeWindow, ChangeFact?)? in
            if case .changed(let window, let fact) = predicate { (window, fact) } else { nil }
        }.first
    }

    /// Replaces every Changed filter; no window clears them. Other filters stay.
    nonisolated static func choosingChange(
        window: ChangeWindow?, fact: ChangeFact?, in query: DeviceQuery
    ) -> DeviceQuery {
        var query = query
        query.predicates.removeAll { if case .changed = $0 { true } else { false } }
        if let window { query.predicates.append(.changed(window, fact)) }
        return query
    }

    private var riskChoice: Binding<String?> {
        Binding(
            get: { Self.chosenRisk(query) },
            set: { query = Self.choosingRisk($0, in: query) })
    }

    private var reasonChoice: Binding<ReasonChoice> {
        Binding(
            get: { Self.chosenReason(query) },
            set: { choice in
                switch choice {
                case .all: query = Self.choosingReason(nil, in: query)
                case .one(let reason): query = Self.choosingReason(reason, in: query)
                case .several: break
                }
            })
    }

    /// The categories the Security Cloud risk menu lists: the keys the part counts, in its order.
    /// Empty when no device carries a row, which is the withheld case.
    nonisolated static func securityCloudRiskKeys(devices: [FleetDevice]) -> [String] {
        SecurityCloudPartModel.orderedKeys(
            devices.compactMap { DeviceField.securityCloudRisk.value(of: $0) })
    }

    /// The category a risk filter names, from a choice or the part's link; nil with none.
    nonisolated static func chosenRisk(_ query: DeviceQuery) -> String? {
        query.predicates.lazy.compactMap { predicate -> String? in
            if case .field(.securityCloudRisk, let key) = predicate { key } else { nil }
        }.first
    }

    /// Replaces every risk filter with `key`; nil clears them. Other filters stay.
    nonisolated static func choosingRisk(_ key: String?, in query: DeviceQuery) -> DeviceQuery {
        var query = query
        query.predicates.removeAll {
            if case .field(.securityCloudRisk, _) = $0 { true } else { false }
        }
        if let key { query.predicates.append(.field(.securityCloudRisk, key)) }
        return query
    }

    /// The menu's categories, plus a chosen one no device has, so the choice always shows.
    nonisolated static func menuRiskKeys(_ keys: [String], chosen: String?) -> [String] {
        guard let chosen, !keys.contains(chosen) else { return keys }
        return keys + [chosen]
    }

    /// A category key for the menu: Jamf's word, first letter up.
    nonisolated static func riskTitle(_ key: String) -> String {
        key.prefix(1).uppercased() + key.dropFirst()
    }

    private func exportButton(_ computed: DeviceListComputed) -> some View {
        PNPButton(title: L("Export CSV"), icon: "square.and.arrow.up", style: .neutral) {
            export(computed)
        }
        .disabled(workspace.demoMode || computed.result.total == 0)
        .help(workspace.demoMode
              ? DemoData.liveOnlyHelp : L("Export the listed devices to a CSV file"))
    }

    @ViewBuilder private func notCollectedLine(_ computed: DeviceListComputed) -> some View {
        // The workspace's reasons first; a listed device's own reason names a fact it lacks.
        let reasons = store.notCollected.merging(computed.deviceNotCollected) { workspace, _ in
            workspace
        }
        let listed = DeviceListText.listedNotCollected(reasons, shown: computed.columns)
        if let line = DeviceListText.notCollectedLine(listed) {
            let warning = listed.contains { DeviceListText.isWarning($0.reason) }
            Text(line)
                .font(.footnote)
                .foregroundStyle(warning ? Theme.Colors.warn : Theme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var needsAttention: Binding<Bool> {
        Binding(
            get: { query.predicates.contains(.needsAttention) },
            set: { query = Self.needsAttention($0, in: query) })
    }

    /// The save panel is the user's consent for that path, as on every other export.
    private func export(_ computed: DeviceListComputed) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ExportNaming.filename(
            kind: "devices", profile: workspace.profile, ext: "csv")
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let devices = store.devices
        let query = computed.query
        let inputs = computed.inputs
        let noted = store.fileVaultNoted()
        let profile = workspace.profile
        exportError = nil
        Task {
            // Built and written off the main actor: a large fleet's file would stall the window.
            let written = await Task.detached(priority: .userInitiated) {
                Result {
                    try DeviceExport.csv(
                        devices: devices, query: query, resolved: inputs, fileVaultNoted: noted)
                        .write(to: url, atomically: true, encoding: .utf8)
                }
            }.value
            do {
                try written.get()
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                exportError = ProfileSaveNote(
                    profile: profile,
                    line: L("Could not save the export: \(error.localizedDescription)"))
            }
        }
    }
}
