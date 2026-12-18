import Foundation

extension MobileFleetService.Snapshot {
    /// The snapshot with the mobile devices the scope leaves out removed, and how many that is.
    /// The count is nil with the switch off, with no inventory rows to tell (the list rows carry
    /// no managed flag), and when no row says either way: it could not be counted, which is not
    /// zero. A device with no readable flag is kept.
    func scoped(by scope: FleetScope) -> (snapshot: Self, leftOut: Int?) {
        guard scope.excludesUnmanaged, !richDevices.isEmpty else { return (self, nil) }
        let split = scope.partition(richDevices, managed: MobileSummary.managedFlag(of:))
        var counted = Self(
            // The list rows carry no managed flag; with no kept device left they would stand in
            // for the fleet in `totalDevices`.
            isDetected: isDetected, lightDevices: split.kept.isEmpty ? [] : lightDevices,
            richDevices: split.kept,
            profiles: profiles, sourceFile: sourceFile, snapshotDate: snapshotDate)
        counted.sourceDates = sourceDates
        counted.inventoryCollected = inventoryCollected
        counted.latestByFeed = latestByFeed
        counted.updateErrors = updateErrors
        counted.inventoryKind = inventoryKind
        return (counted, split.unknown == richDevices.count ? nil : split.leftOut)
    }

    /// How many of the inventory devices report no managed state; they are kept and counted.
    func unknownManagedState(by scope: FleetScope) -> Int {
        scope.partition(richDevices, managed: MobileSummary.managedFlag(of:)).unknown
    }
}
