import Foundation

extension MobileFleetService {

    /// Whether a row carries a GENERAL or SECURITY section. A row with neither (an "Unknown"
    /// record, or the flat list older jamf-cli wrote) counts toward the device total and toward
    /// no figure, so the summary and the findings skip it.
    static func reportsPosture(_ device: MobileDeviceInventoryItem) -> Bool {
        device.general != nil || device.security != nil
    }
}

extension MobileFleetService.Snapshot {

    /// What the rules judge this snapshot's devices against.
    func findingContext(staleDays: Int, now: Date) -> MobileFinding.Context {
        MobileFinding.Context(
            latestByFeed: latestByFeed, staleDays: staleDays, now: now,
            updateErrors: updateErrors)
    }

    /// The positions in `richDevices`, ascending, of the devices each finding affects, from one
    /// pass over the fleet: what the Health Audit card counts and lists and the Mobile Devices
    /// filter shows. A finding no device reports the field for is absent, never empty; a finding
    /// that judged devices and found none is empty.
    func findingMembers(_ context: MobileFinding.Context) -> [MobileFinding: [Int]] {
        var members: [MobileFinding: [Int]] = [:]
        let listRows = lightDevicesByID
        for (position, device) in richDevices.enumerated()
        where MobileFleetService.reportsPosture(device) {
            let reading = MobileSummary.device(
                device, listRow: device.mobileDeviceId.flatMap { listRows[$0] })
            let identity = identity(of: device, listRows: listRows)
            for finding in MobileFinding.allCases {
                guard let hit = finding.isAffected(
                    reading, serial: identity.serial, name: identity.name, context: context)
                else { continue }
                if hit {
                    members[finding, default: []].append(position)
                } else if members[finding] == nil {
                    members[finding] = []
                }
            }
        }
        return members
    }

    /// How the update scan names a device: its serial and display name.
    private func identity(
        of device: MobileDeviceInventoryItem, listRows: [String: MobileDeviceListRow]
    ) -> (serial: String?, name: String?) {
        (MobileFleetService.serialNumber(
            of: device, listRow: device.mobileDeviceId.flatMap { listRows[$0] }),
         device.general?.displayName)
    }
}
