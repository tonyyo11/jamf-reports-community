import SwiftUI

/// A Jamf Pro Mac's DDM and MDM command lines from the device scan's snapshots, moved from the
/// Computers panel (2.13). Mobile and School pages have none: the scan reports Macs only.
extension DevicePageView {
    struct ScanSectionModel {
        var ddmLines: [(String, String)] = []
        var mdmLines: [(String, String)] = []
        var ddmDate: Date?
        var mdmDate: Date?
    }

    /// What one scan section shows for a Mac.
    enum ScanSection: Equatable {
        case hidden
        case notCollected
        case unreadable
        case lines
    }

    /// The scan's two snapshots for the page's workspace, read off the main actor.
    struct ScanSnapshots: Sendable {
        let ddm: DDMDeviceStatusService.Snapshot
        let health: MDMCommandHealthService.Snapshot
    }

    /// Snapshot-fed lines for one device.
    nonisolated static func scanSectionModel(
        ddm: DDMDeviceStatusService.Snapshot, health: MDMCommandHealthService.Snapshot,
        jamfID: String?
    ) -> ScanSectionModel {
        guard let jamfID, !jamfID.isEmpty else { return ScanSectionModel() }
        var m = ScanSectionModel(ddmDate: ddm.snapshotDate, mdmDate: health.snapshotDate)
        if let r = ddm.record(forDeviceId: jamfID) {
            m.ddmLines.append((L("Reported"), r.ddmReported ? L("Yes") : L("Not yet")))
            m.ddmLines.append((L("Declarations"), declarationsText(r.declarations)))
            if let v = r.softwareUpdate.pendingOSVersion {
                let state = r.softwareUpdate.installState.map { " (\($0))" } ?? ""
                m.ddmLines.append((L("Pending update"), v + state))
            }
            if let f = r.softwareUpdate.failureReason {
                m.ddmLines.append((L("Update failure"), f))
            }
        }
        if let h = health.record(forDeviceId: jamfID) {
            let shown = h.failedCommands.map(ManagementDetail.commandValue)
            let names = shown.isEmpty ? "" : " — " + shown.joined(separator: ", ")
            m.mdmLines.append((L("Failed"), "\(h.failedCount)\(names)"))
            let pending = h.oldestPendingDays.map { L("\(h.pendingCount), oldest \($0)d") }
                ?? "\(h.pendingCount)"
            m.mdmLines.append((L("Pending"), pending))
        }
        return m
    }

    /// The declaration count with how many are inactive or invalid, each form one whole string.
    nonisolated static func declarationsText(
        _ declarations: [DDMDeviceStatusRecord.Declaration]
    ) -> String {
        let count = declarations.count
        let inactive = declarations.filter { $0.active == false }.count
        let invalid = declarations.filter { $0.valid == false }.count
        switch (inactive > 0, invalid > 0) {
        case (true, true): return L("\(count) (\(inactive) inactive, \(invalid) invalid)")
        case (true, false): return L("\(count) (\(inactive) inactive)")
        case (false, true): return L("\(count) (\(invalid) invalid)")
        case (false, false): return "\(count)"
        }
    }

    /// A read failure first, then a source never collected, then the Mac's lines. A workspace
    /// that collects neither snapshot shows neither section, so a Mac page never says "Not
    /// collected" twice for a scan the organisation does not run.
    nonisolated static func scanSection(
        readFailed: Bool, detected: Bool, otherCollected: Bool, hasLines: Bool
    ) -> ScanSection {
        if readFailed { return .unreadable }
        if !detected { return otherCollected ? .notCollected : .hidden }
        return hasLines ? .lines : .hidden
    }

    /// Reads the scan's snapshots for a listed Jamf Pro Mac; none in demo mode or for any other
    /// device. A reload of the same Mac keeps its sections until the new read lands; a load that
    /// was cancelled or overtaken leaves the newer one in place.
    func loadScan(for device: FleetDevice) async {
        let owner = "\(workspace.profile)|\(device.key)"
        if scan?.owner != owner { scan = nil }
        guard device.source == .jamfProComputer, !workspace.demoMode else { return }
        let profile = workspace.profile
        if let read = await ScreenLoad.paint(stillCurrent: { profile == workspace.profile }, read: {
            ScanSnapshots(ddm: DDMDeviceStatusService.load(profile: profile),
                          health: MDMCommandHealthService.load(profile: profile))
        }) {
            scan = (owner, read)
        }
    }

    @ViewBuilder func scanSections(_ device: FleetDevice) -> some View {
        if let scan = scan?.snapshots, device.source == .jamfProComputer {
            let m = Self.scanSectionModel(
                ddm: scan.ddm, health: scan.health, jamfID: device.sourceID)
            let ddmCollected = scan.ddm.isDetected || scan.ddm.readFailed
            let mdmCollected = scan.health.isDetected || scan.health.readFailed
            scanSection(L("DDM"), Self.scanSection(
                readFailed: scan.ddm.readFailed, detected: scan.ddm.isDetected,
                otherCollected: mdmCollected, hasLines: !m.ddmLines.isEmpty),
                lines: m.ddmLines, date: m.ddmDate)
            scanSection(L("MDM commands"), Self.scanSection(
                readFailed: scan.health.readFailed, detected: scan.health.isDetected,
                otherCollected: ddmCollected, hasLines: !m.mdmLines.isEmpty),
                lines: m.mdmLines, date: m.mdmDate)
        }
    }

    @ViewBuilder private func scanSection(
        _ title: String, _ shown: ScanSection, lines: [(String, String)], date: Date?
    ) -> some View {
        switch shown {
        case .hidden: EmptyView()
        case .notCollected: section(title) { note(L("Not collected")) }
        case .unreadable: section(title) { note(L("Could not be read")) }
        case .lines:
            section(title) {
                ForEach(lines, id: \.0) { line in labelled(line.0, line.1) }
                if let date {
                    let when = FileDisplay.date(date)
                    Mono(text: L("snapshot \(when)"), size: 10.5, color: Theme.Text.secondary)
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(Theme.Text.secondary)
    }
}
