import Foundation
import os

/// The demo fleet under `devices.exclude_unmanaged` (spec Decision 13). The demo goes through the
/// same partition a live run does, so the switch is live in demo mode and every screen that reads
/// the demo's mobile figures counts the same devices: the 25 demo mobile devices are 23 with the
/// switch on (devices 10 and 20 are unmanaged). Every demo Mac is managed and stays so.
extension DemoData {

    /// What one scope counts of the demo fleet: the mobile devices it keeps, the figures taken
    /// from them and the marker a live summary would carry.
    struct ScopedFleet: Sendable {
        let scope: FleetScope
        /// The kept mobile devices (every one with the switch off).
        let mobile: MobileFleetService.Snapshot
        /// The kept Macs' inventory records (every one: the demo Macs are all managed).
        let macRecords: [DeviceInventoryRecord]
        let mobileLeftOut: Int
        let mobileUnknown: Int
        let macsLeftOut: Int
        let macsUnknown: Int
        let mobileSummary: MobileSummary?
        let mobileFormFactorCounts: [String: Int]?
        /// The Macs' and the kept mobile devices' maps, as `SummaryDeviceMaps` writes a summary's.
        let deviceMaps: SummaryDeviceMaps.Fields

        /// The kept mobile devices, which every screen's mobile count reads.
        var mobileCount: Int { mobile.richDevices.count }

        /// The marker a summary written under this scope carries; nil with the switch off. The
        /// mobile half is there only for a day that holds mobile figures.
        func marker(hasMobile: Bool) -> RecordedFleetScope? {
            guard scope.excludesUnmanaged else { return nil }
            let key = RecordedFleetScope.unmanagedOut
            return RecordedFleetScope(
                key: key, macsKey: key, mobileKey: hasMobile ? key : nil, macsBase: "security",
                macsLeftOut: macsLeftOut, mobileLeftOut: hasMobile ? mobileLeftOut : nil,
                macsUnknown: macsUnknown, mobileUnknown: hasMobile ? mobileUnknown : nil)
        }
    }

    /// The demo fleet under `scope`. With the switch off this is the whole fleet the demo has
    /// always shown, figure for figure.
    static func scoped(_ scope: FleetScope) -> ScopedFleet {
        scope.excludesUnmanaged ? unmanagedOutFleet : wholeFleet
    }

    /// What the newest demo summary of `workspace` says it left out, for the footnote; nil with
    /// the switch off. Kept per workspace and scope, since a page body asks on every render.
    static func scopeNote(for workspace: String, scope: FleetScope) -> FleetScopeNote? {
        scopeSummary(for: workspace, scope: scope)?.scopeNote
    }

    /// The newest demo summary of `workspace` under `scope`, which carries the marker the note is
    /// made from; nil with the switch off.
    static func scopeSummary(for workspace: String, scope: FleetScope) -> DailySummary? {
        guard scope.excludesUnmanaged else { return nil }
        if let kept = scopeSummaries.withLock({ $0[workspace] }) { return kept.summary }
        let summary = fleetSummaries(for: workspace, scope: scope).last
        scopeSummaries.withLock { $0[workspace] = Kept(summary: summary) }
        return summary
    }

    private struct Kept: Sendable { let summary: DailySummary? }
    private static let scopeSummaries = OSAllocatedUnfairLock(initialState: [String: Kept]())

    private static let wholeFleet = makeScopedFleet(.whole)
    private static let unmanagedOutFleet = makeScopedFleet(FleetScope(excludesUnmanaged: true))

    private static func makeScopedFleet(_ scope: FleetScope) -> ScopedFleet {
        let (snapshot, leftOut) = makeDemoSnapshot().scoped(by: scope)
        let macs = scope.partition(outreachRecords) { BinaryMissing.managed($0.managedState) }
        let devices = snapshot.richDevices
        let summary = MobileSummary.build(
            devices.map { MobileSummary.device($0) }, latestByFeed: demoLatestByFeed,
            staleDays: 30, now: referenceDate)
        let macMaps = SummaryDeviceMaps.computers(
            macs.kept, rule: StaleRule(days: 30), now: referenceDate)
        let mobileMaps = SummaryDeviceMaps.mobile(devices, now: referenceDate)
        return ScopedFleet(
            scope: scope, mobile: snapshot, macRecords: macs.kept, mobileLeftOut: leftOut ?? 0,
            mobileUnknown: snapshot.unknownManagedState(by: scope),
            macsLeftOut: macs.leftOut, macsUnknown: macs.unknown, mobileSummary: summary,
            mobileFormFactorCounts: mobileMaps.formFactor,
            deviceMaps: SummaryDeviceMaps.Fields(
                osMajor: macMaps.osMajor.merging(mobileMaps.osMajor, uniquingKeysWith: +),
                modelFamily: macMaps.modelFamily.isEmpty ? nil : macMaps.modelFamily,
                formFactor: mobileMaps.formFactor,
                lastSeen: LastSeenBuckets(computers: macMaps.lastSeen, mobile: mobileMaps.lastSeen),
                osVersion: macMaps.osVersion.merging(mobileMaps.osVersion, uniquingKeysWith: +)))
    }
}
