import Foundation

extension DemoData {
    /// The demo's devices come from the same snapshots its screens draw, through the same
    /// conversion as a live workspace.
    nonisolated static func fleetDeviceFacts(
        school: Bool, into facts: FleetDeviceStore.Facts
    ) -> FleetDeviceStore.Facts {
        var facts = facts
        if school {
            FleetDeviceStore.schoolFacts(
                into: &facts, snapshot: schoolSnapshot, locations: [:], protect: .empty)
        } else {
            // Each layer the workspace has is dated at the reference date, so none is withheld.
            if facts.source.protect { facts.layerStamps[.protect] = referenceDate }
            if facts.source.securityCloud {
                facts.layerStamps[.securityCloud] = referenceDate
                facts.securityCloudRead = .rows(securityRiskRows)
            }
            FleetDeviceStore.jamfProFacts(
                into: &facts, inventory: fleetInventory, patchCollected: true,
                mobile: DemoData.makeDemoSnapshot(), sites: [:], protect: protectSnapshot)
            facts.macSections = macSections
        }
        return facts
    }

    /// The Macs the Devices store lists and the Stale devices screen reads: all 524 of the fleet,
    /// so every screen counts one inventory. The first nine are `deviceSnapshot`'s own records;
    /// the rest are the Offline Outreach records, inventoried when they last checked in, with the
    /// control readings `controlGapsByPosition` gives them (bootstrap token escrowed on every one).
    static let fleetInventory: DeviceInventorySnapshot = {
        var snapshot = deviceSnapshot
        let known = deviceSnapshot.devices.count
        snapshot.devices += outreachRecords.enumerated().dropFirst(known).map { position, record in
            var record = record
            let gaps = controlGapsByPosition[position] ?? []
            record.lastInventory = record.lastContact
            record.fileVault = gaps.contains(.fileVault) ? "Not Enabled" : "Encrypted"
            record.sip = gaps.contains(.sip) ? "Disabled" : "Enabled"
            record.firewall = gaps.contains(.firewall) ? "Disabled" : "Enabled"
            record.gatekeeper = gaps.contains(.gatekeeper) ? "Disabled" : "Enabled"
            record.bootstrapToken = "Escrowed"
            return record
        }
        return snapshot
    }()
}
