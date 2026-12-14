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

    /// The Macs the Devices store lists: all 524 of the fleet, so its layer counts and the
    /// summary's read the same inventory. The first eight are `deviceSnapshot`'s own records; the
    /// rest are the Offline Outreach records with healthy security readings, inventoried when
    /// they last checked in.
    static let fleetInventory: DeviceInventorySnapshot = {
        var snapshot = deviceSnapshot
        let known = deviceSnapshot.devices.count
        snapshot.devices += outreachRecords.dropFirst(known).map { record in
            var record = record
            record.lastInventory = record.lastContact
            record.fileVault = "Encrypted"
            record.sip = "Enabled"
            record.firewall = "Enabled"
            record.gatekeeper = "Enabled"
            record.bootstrapToken = "Escrowed"
            return record
        }
        return snapshot
    }()
}
