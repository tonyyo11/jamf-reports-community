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
            FleetDeviceStore.jamfProFacts(
                into: &facts, inventory: deviceSnapshot, patchCollected: true,
                mobile: DemoData.makeDemoSnapshot(), sites: [:], protect: protectSnapshot)
            facts.macSections = macSections
        }
        return facts
    }
}
