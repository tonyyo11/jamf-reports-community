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
                into: &facts, inventory: deviceSnapshot, patchCollected: true,
                mobile: DemoData.makeDemoSnapshot(), sites: [:], protect: protectSnapshot)
            facts.macSections = macSections
        }
        return facts
    }
}
