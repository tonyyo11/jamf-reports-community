import SwiftUI

/// A Jamf Pro Mac's guidance, moved from the Computers panel: its risk factors with what to do,
/// the steps for a Mac without the Jamf binary, its management fields and gaps, and its failed
/// patch titles. Mobile and School pages have none: these read the Mac inventory record.
extension DevicePageView {
    /// The Mac's inventory record and risk as the device list judged them; nil for any other
    /// device or before the store has loaded.
    func macGuidance(_ device: FleetDevice) -> FleetDeviceStore.MacGuidance? {
        guard device.source == .jamfProComputer else { return nil }
        return workspace.fleetDevices.macGuidance(sourceID: device.sourceID)
    }

    /// True when the Mac has a risk factor, no binary, or a management field or step to show.
    nonisolated static func hasGuidance(_ g: FleetDeviceStore.MacGuidance) -> Bool {
        if !g.risk.triggered.isEmpty || g.record.isBinaryMissing { return true }
        guard let facts = g.record.management else { return false }
        return !ManagementDetail.rows(facts, now: g.now).isEmpty
            || !ManagementDetail.remediation(facts, warningDays: g.certWarningDays, now: g.now)
                .isEmpty
    }

    /// True when the card holds a step to take: a risk factor, no binary, or a management fix.
    nonisolated static func hasActions(_ g: FleetDeviceStore.MacGuidance) -> Bool {
        if !g.risk.triggered.isEmpty || g.record.isBinaryMissing { return true }
        guard let facts = g.record.management else { return false }
        return !ManagementDetail.remediation(facts, warningDays: g.certWarningDays, now: g.now)
            .isEmpty
    }

    @ViewBuilder func guidanceSections(_ device: FleetDevice) -> some View {
        if let g = macGuidance(device) {
            if Self.hasGuidance(g) {
                section(L("What to do")) {
                    if !Self.hasActions(g) {
                        // The Management rows below are facts, not to-dos, on a clean Mac.
                        Text("Nothing to do: no risk factor or management gap.")
                            .font(.footnote).foregroundStyle(Theme.Text.secondary)
                    }
                    riskFactors(g.risk)
                    binaryMissingSteps(g.record)
                    managementBlock(g)
                }
            }
            if !g.record.patchFailures.isEmpty { patchFailures(g.record) }
        }
    }

    @ViewBuilder private func riskFactors(_ risk: DeviceRisk) -> some View {
        if !risk.triggered.isEmpty {
            let agentName = workspace.edrAgentName
            let agentNames = workspace.configState.securityAgents.map(\.name)
            HStack {
                SectionHeader(title: L("Priority Risk"), style: .body)
                Spacer()
                Pill(text: "\(DeviceCell.riskPillText(risk.level)) · \(risk.score)",
                     tone: DeviceCell.riskTone(for: risk.level))
            }
            ForEach(risk.triggered, id: \.factor) { entry in
                let label = entry.factor.displayLabel(
                    agentName: agentName, agentNames: agentNames)
                let remedy = entry.factor.remediation(
                    agentName: agentName, agentNames: agentNames)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(label).font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.Colors.fg)
                        Spacer()
                        Pill(text: "+\(entry.points)", tone: .warn)
                    }
                    if let detail = entry.detail { Mono(text: detail) }
                    Text(remedy).font(.caption).foregroundStyle(Theme.Text.secondary)
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(L("\(label), \(entry.points) points. Remediation: \(remedy)"))
            }
        }
    }

    @ViewBuilder private func binaryMissingSteps(_ record: DeviceInventoryRecord) -> some View {
        if record.isBinaryMissing {
            SectionHeader(title: BinaryMissing.title, style: .body)
            Text("Jamf Pro lists this Mac as not managed or as never inventoried, and it has never checked in. It needs manual intervention. Any one of these gets the binary on:")
                .font(.footnote).foregroundStyle(Theme.Text.secondary)
            ForEach(Array(BinaryMissing.remediation.enumerated()), id: \.offset) { step in
                Text("\(step.offset + 1). \(step.element)")
                    .font(.footnote).foregroundStyle(Theme.Colors.fg2)
            }
        }
    }

    @ViewBuilder private func managementBlock(_ g: FleetDeviceStore.MacGuidance) -> some View {
        if let facts = g.record.management {
            let rows = ManagementDetail.rows(facts, now: g.now)
            let steps = ManagementDetail.remediation(
                facts, warningDays: g.certWarningDays, now: g.now)
            if !rows.isEmpty || !steps.isEmpty {
                SectionHeader(title: L("Management"), style: .body)
                ForEach(rows.filter { !$0.1.isEmpty }, id: \.0) { row in labelled(row.0, row.1) }
                ForEach(steps, id: \.self) { step in
                    Text(step).font(.footnote).foregroundStyle(Theme.Colors.fg2)
                }
            }
        }
    }

    private func patchFailures(_ record: DeviceInventoryRecord) -> some View {
        section(L("Patch")) {
            ForEach(record.patchFailures) { failure in
                VStack(alignment: .leading, spacing: 2) {
                    Text(failure.title).font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.Colors.fg)
                    HStack(spacing: 6) {
                        Pill(text: failure.status, tone: .warn)
                        if !failure.latestVersion.isEmpty { Mono(text: failure.latestVersion) }
                        if !failure.date.isEmpty { Mono(text: failure.date) }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}
