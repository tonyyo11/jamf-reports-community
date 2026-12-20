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
        /// Devices of platform "Unknown" left out: in neither population's count, so the note
        /// names them apart.
        var unplatformedLeftOut: Int?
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
            leftOut: anyFlag ? devices.count - counted.devices.count : nil,
            unplatformedLeftOut: devices.filter {
                $0.platform == "Unknown" && !scope.keeps(managed: $0.isManaged)
            }.count)
    }
}

extension SchoolFleetService {
    /// What the scope left out of a School device list, the Macs and the other platforms apart,
    /// for a tab's note. nil with the switch off. A population with no device is absent (no
    /// sentence), and one where no device reports a managed state is uncounted, never 0.
    static func scopeNote(rows: [[String: Any]], scope: FleetScope) -> FleetScopeNote? {
        guard scope.excludesUnmanaged else { return nil }
        func population(
            _ belongs: (String) -> Bool
        ) -> (present: Bool, leftOut: Int?, unknown: Int) {
            let part = partitionDevices(
                rows.filter { belongs(platform(ofOS: text($0, "os"))) }, scope: scope)
            return (!part.members.isEmpty || part.leftOut != nil, part.leftOut,
                    part.members.filter { managedFlag($0) == nil }.count)
        }
        let macs = population { $0 == "macOS" }
        let mobile = population { !["macOS", "Unknown"].contains($0) }
        let unplatformed = population { $0 == "Unknown" }
        return FleetScopeNote(
            macsLeftOut: macs.leftOut, mobileLeftOut: mobile.leftOut,
            macsUnknown: macs.present ? macs.unknown : nil,
            mobileUnknown: mobile.present ? mobile.unknown : nil,
            macsAbsent: !macs.present, mobileUncounted: mobile.present && mobile.leftOut == nil,
            unplatformedLeftOut: unplatformed.leftOut)
    }
}

extension SchoolFleetService.Snapshot {
    /// The note for a district whose config.yaml could not be read: the scope is unknown, so each
    /// population the district has says its unmanaged devices could not be counted, and one it
    /// has none of says nothing. Every surface that gets here with an unreadable scope builds
    /// its note from this, so a Mac-less district is never told about its Macs. With no devices
    /// snapshot read (none collected, or one that could not be read) the district's populations
    /// are not known, so both are uncounted: an empty list there is not "no Macs".
    var unreadableScopeNote: FleetScopeNote {
        guard devicesDate != nil, !unreadable.contains(SchoolFleetService.devicesKind) else {
            return FleetScopeNote(macsLeftOut: nil, mobileUncounted: true)
        }
        let platforms = Set(devices.map(\.platform))
        return FleetScopeNote(
            macsLeftOut: nil, macsAbsent: !platforms.contains("macOS"),
            mobileUncounted: platforms.contains { $0 != "macOS" && $0 != "Unknown" })
    }
}

extension SchoolFleetService.ScopedSnapshot {
    /// What the scope left out of the Overview's device tiles, Macs and mobile devices apart;
    /// the caller asks only with the switch on.
    var scopeNote: FleetScopeNote {
        let kept = snapshot.devices.map(\.platform)
        let macsPresent = kept.contains("macOS") || macs.leftOut != nil
        let mobilePresent = kept.contains { $0 != "macOS" && $0 != "Unknown" } || mobile.leftOut != nil
        return FleetScopeNote(
            macsLeftOut: macs.leftOut, mobileLeftOut: mobile.leftOut,
            macsUnknown: macsPresent ? macs.unknown : nil,
            mobileUnknown: mobilePresent ? mobile.unknown : nil,
            macsAbsent: !macsPresent, mobileUncounted: mobilePresent && mobile.leftOut == nil,
            unplatformedLeftOut: unplatformedLeftOut)
    }
}
