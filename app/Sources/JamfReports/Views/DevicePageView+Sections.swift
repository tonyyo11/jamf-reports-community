import SwiftUI

/// The device page's parts: header, Now, Attention, Groups, Jamf Protect and Refresh from server.
extension DevicePageView {
    func deviceHeader(_ device: FleetDevice) -> some View {
        Card(padding: 18) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SectionHeader(title: device.name ?? L("Unnamed device")).fixedSize()
                    if let name = device.name { CopyButton(text: name, what: L("device name")) }
                    Spacer()
                    openInJamfPro(source: device.source, id: device.sourceID)
                }
                WrappingRow(spacing: 14) {
                    fact(L("Platform"), DeviceListText.platformName(device.platform))
                    if let model = device.model { fact(L("Model"), model) }
                    if let os = device.osVersion { fact(L("OS"), os) }
                    if let ownership = Self.ownershipText(device) {
                        fact(L("Ownership"), ownership)
                    }
                    if let serial = device.serial {
                        fact(L("Serial"), serial, copy: L("serial number"))
                    }
                    if let user = device.user { fact(L("User"), user) }
                    fact(L("Last contact"), DeviceColumns.text(.lastContact, of: device))
                    if let jamfPro = jamfProLastContact(device) {
                        fact(L("Jamf Pro last contact"), jamfPro)
                    }
                    if let inventory = Self.lastInventoryText(macRecord(device)) {
                        fact(L("Last inventory"), inventory)
                    }
                    if device.riskLevel != nil {
                        fact(DeviceColumns.sourcedRiskTitle, DeviceColumns.text(.risk, of: device))
                    }
                }
            }
        }
    }

    /// A Jamf Pro mobile device's enrollment method in Jamf Pro's words; nil elsewhere.
    nonisolated static func ownershipText(_ device: FleetDevice) -> String? {
        guard device.source == .jamfProMobile, let raw = device.enrollmentMethod else { return nil }
        return MobileFleetService.Snapshot.enrollmentMethodLabel(for: raw)
    }

    /// A Mac's last inventory date, shown only beside a check-in: without one, Last contact
    /// already is this date.
    nonisolated static func lastInventoryText(_ record: DeviceInventoryRecord?) -> String? {
        guard let record, record.checkInDate != nil, let inventory = record.inventoryDate
        else { return nil }
        return DeviceListText.day(inventory)
    }

    func lookedUpHeader(_ detail: DeviceDetail, source: DeviceSource) -> some View {
        Card(padding: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SectionHeader(title: Self.title(of: detail))
                Text(DeviceListText.sourceName(source))
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.secondary)
                Spacer()
                openInJamfPro(source: source, id: detail.lookupID)
            }
        }
    }

    @ViewBuilder func deviceSections(_ device: FleetDevice) -> some View {
        nowSection(device)
        timelineSection(device)
        if !device.reasons.isEmpty {
            section(L("Attention")) {
                ForEach(device.reasons, id: \.self) { reason in
                    Text(reason.screenTitle).font(.footnote).foregroundStyle(Theme.Colors.fg2)
                }
            }
        }
        let groups = Self.groupRows(device.groups)
        if !groups.isEmpty {
            section(L("Groups")) {
                ForEach(groups, id: \.title) { row in labelled(row.title, row.value) }
            }
        }
        if let protect = device.protect { protectSection(protect) }
        layerSectionViews(device)
        guidanceSections(device)
        scanSections(device)
        refreshSection(device)
    }

    private func nowSection(_ device: FleetDevice) -> some View {
        section(L("Now")) {
            let rows = Self.nowRows(
                device, collected: workspace.fleetDevices.collected,
                fileVaultNoted: workspace.fleetDevices.fileVaultNoted().contains(device.key))
            if rows.isEmpty {
                Text(L("No readings for this device"))
                    .font(.footnote)
                    .foregroundStyle(Theme.Text.secondary)
            }
            ForEach(Array(Self.nowGroups(rows).enumerated()), id: \.offset) { _, group in
                Mono(text: group.caption, size: 10.5, color: Theme.Text.secondary)
                ForEach(group.rows, id: \.title) { row in labelled(row.title, row.state) }
            }
        }
    }

    private func protectSection(_ protect: ProtectFacts) -> some View {
        section("Jamf Protect") {
            let rows: [(String, String?)] = [
                (L("Connection"), protect.connection), (L("Plan"), protect.plan),
                (L("Signatures"), protect.signatures), (L("Agent version"), protect.agentVersion),
            ]
            ForEach(rows.compactMap { title, value in value.map { (title, $0) } }, id: \.0) { row in
                labelled(row.0, row.1)
            }
        }
    }

    @ViewBuilder private func layerSectionViews(_ device: FleetDevice) -> some View {
        let sections = Self.layerSections(
            for: device, collected: workspace.fleetDevices.layerDates)
        ForEach(Array(sections.enumerated()), id: \.offset) { _, layerSection in
            switch layerSection {
            case .securityCloud(let facts, let collected):
                securityCloudSection(facts, collected: collected)
            case .line(let layer, let text):
                section(DeviceListText.layerName(layer)) {
                    Text(text).font(.footnote).foregroundStyle(Theme.Colors.fg2)
                }
            }
        }
    }

    private func securityCloudSection(
        _ facts: SecurityCloudFacts, collected: Date?
    ) -> some View {
        let name = DeviceListText.layerName(.securityCloud)
        return section(name) {
            ForEach(Self.securityCloudRows(facts), id: \.title) { row in
                labelled(row.title, row.value)
            }
            if let collected {
                Mono(text: L("\(name), collected \(DeviceListText.day(collected))"),
                     size: 10.5, color: Theme.Text.secondary)
            }
        }
    }

    @ViewBuilder private func refreshSection(_ device: FleetDevice) -> some View {
        let action = Self.refreshAction(device, demoMode: workspace.demoMode, refusal: refusal)
        if action != .hidden {
            section(L("From the server")) {
                PNPButton(title: refreshing ? L("Refreshing…") : L("Refresh from server"),
                          icon: "arrow.clockwise", style: .neutral, size: .sm) {
                    refresh(device)
                }
                .disabled(action != .enabled || refreshing)
                .help(Self.help(action))
                switch live {
                case .loaded(let detail, let staleSince)?:
                    if let staleSince { StaleDataBanner(source: .stale(at: staleSince)) }
                    DeviceDetailSections(detail: detail)
                case .failed(let message)?:
                    Text(message).font(.footnote).foregroundStyle(Theme.Colors.warn)
                        .textSelection(.enabled)
                case nil:
                    EmptyView()
                }
            }
        }
    }

    nonisolated static func help(_ action: LiveAction) -> String {
        if case .disabled(let why) = action { return why }
        return L("Ask Jamf Pro for this device's current record")
    }

    @ViewBuilder private func openInJamfPro(source: DeviceSource, id: String) -> some View {
        if let url = Self.consoleURL(source: source, id: id, in: workspace) {
            PNPButton(title: L("Open in Jamf Pro"), icon: "arrow.up.right.square", size: .sm) {
                SystemActions.open(url)
            }
            .disabled(workspace.demoMode)
            .help(workspace.demoMode
                  ? DemoData.liveOnlyHelp : L("Open this device's record in the Jamf Pro console"))
        }
    }

    /// The listed Mac's inventory record; nil for any other device.
    private func macRecord(_ device: FleetDevice) -> DeviceInventoryRecord? {
        guard device.source == .jamfProComputer else { return nil }
        return workspace.fleetDevices.macRecord(sourceID: device.sourceID)
    }

    /// The Mac's Jamf Pro last contact, a different date from the list's check-in.
    private func jamfProLastContact(_ device: FleetDevice) -> String? {
        macRecord(device)?.contactDate.map(DeviceListText.day)
    }

    func section<Content: View>(
        _ title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        let body = content()
        return Card(padding: 18) {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: title, style: .body)
                body
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func labelled(_ title: String, _ value: String, note: String = "") -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.caption)
                .foregroundStyle(Theme.Text.secondary)
                .frame(width: 150, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg2)
                    .textSelection(.enabled)
                if !note.isEmpty { Mono(text: note, size: 10.5, color: Theme.Text.secondary) }
            }
            Spacer(minLength: 0)
        }
    }

    private func fact(_ title: String, _ value: String, copy what: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(Theme.Text.secondary)
            HStack(spacing: 4) {
                Text(value).font(.footnote).foregroundStyle(Theme.Colors.fg).textSelection(.enabled)
                if let what { CopyButton(text: value, what: what) }
            }
        }
    }
}

/// A Jamf Pro detail record's sections, as jamf-cli returned them.
struct DeviceDetailSections: View {
    let detail: DeviceDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(detail.sections) { section in
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(title: section.title, style: .body)
                    ForEach(section.items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.label)
                                .font(.caption)
                                .foregroundStyle(Theme.Text.secondary)
                                .frame(width: 150, alignment: .leading)
                            Text(Self.shown(item.value))
                                .font(.footnote)
                                .foregroundStyle(Theme.Colors.fg2)
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            ForEach(Array(detail.warnings.enumerated()), id: \.offset) { _, warning in
                Text(warning).font(.caption).foregroundStyle(Theme.Colors.warn)
            }
        }
    }

    /// The server's "no value" ("N/A", or blank, which the parser writes as "N/A") reads as
    /// the device list's "Not reported", so one device does not show two answers.
    static func shown(_ value: String) -> String {
        let text = value.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || text.caseInsensitiveCompare("N/A") == .orderedSame
            ? L("Not reported") : value
    }
}
