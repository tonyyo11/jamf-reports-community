import Foundation

extension SchoolFleetService {
    /// What the fleet scope did to one population of School devices: the Macs, or every other
    /// platform ("Unknown" is neither).
    struct PopulationScope: Sendable, Equatable {
        /// The switch is on and some device of the population reports a managed state, so the
        /// scope could be applied to it. An unkeyed population counts every device it has.
        var keyed = false
        /// Devices left out; nil unless keyed, since an uncounted population is not zero.
        var leftOut: Int?
        /// Devices with no readable managed state; they are kept.
        var unknown = 0
    }

    /// A snapshot under the scope: the devices a figure counts, and what the scope did to each
    /// population. With the switch off `snapshot` is the input and every count is nil.
    struct ScopedSnapshot: Sendable {
        let snapshot: Snapshot
        let macs: PopulationScope
        let mobile: PopulationScope
        /// Devices of any platform left out; nil when the scope could not tell for any device.
        let leftOut: Int?
    }
}

extension SchoolFleetService.Snapshot {
    /// The snapshot with the devices Jamf School marks unmanaged removed (trashed devices are
    /// already apart). A device with no readable flag is kept. `users`, the DEP list and the
    /// scan are not devices of the fleet and stay as read.
    func scoped(by scope: FleetScope) -> SchoolFleetService.ScopedSnapshot {
        guard scope.excludesUnmanaged else {
            return .init(snapshot: self, macs: .init(), mobile: .init(), leftOut: nil)
        }
        func population(_ belongs: (SchoolFleetService.Device) -> Bool) -> SchoolFleetService.PopulationScope {
            let members = devices.filter(belongs)
            let split = scope.partition(members, managed: \.isManaged)
            guard split.unknown < members.count else { return .init(unknown: split.unknown) }
            return .init(keyed: true, leftOut: split.leftOut, unknown: split.unknown)
        }
        var counted = self
        counted.devices = devices.filter { scope.keeps(managed: $0.isManaged) }
        let anyFlag = devices.contains { $0.isManaged != nil }
        return .init(
            snapshot: counted,
            macs: population { $0.platform == "macOS" },
            mobile: population { !["macOS", "Unknown"].contains($0.platform) },
            leftOut: anyFlag ? devices.count - counted.devices.count : nil)
    }
}
