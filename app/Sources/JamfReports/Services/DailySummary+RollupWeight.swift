import Foundation

extension DailySummary {
    /// What `RecordedFleetScope.macsBase` ends with when the day's aggregate already left the
    /// unmanaged Macs out (`SummaryScopeRun.recorded` writes it; `FleetRollupWeightTests` pins the
    /// two together).
    static let managedOnlyBaseSuffix = ":managed-only"

    /// The Macs a figure of `reach` was measured over: the weight a rollup gives this day.
    /// `totalDevices` is the kept count under the scope, so a whole-fleet figure adds the Macs
    /// left out; a day that recorded none (no marker, or Macs it could not scope) weighs its total.
    func rollupWeight(_ reach: ScopeReach) -> Int {
        guard let scope = fleetScope, let leftOut = scope.macsLeftOut else { return totalDevices }
        let wholeFleet = totalDevices + leftOut
        switch reach {
        case .macs, .mobile:
            return totalDevices
        case .none:
            return wholeFleet
        case .security:
            // A share of a day whose rows could not be recounted is over its aggregate: every
            // Mac, unless that aggregate was Managed Computers already, which never held the
            // Macs left out. A recounted day's score also reads whole-fleet factors (patch,
            // agents, mSCP), so no population fits it better than the kept Macs.
            guard scope.securityWholeFleet else { return totalDevices }
            let aggregateIsManagedOnly = scope.macsBase?.hasSuffix(Self.managedOnlyBaseSuffix) == true
            return aggregateIsManagedOnly ? totalDevices : wholeFleet
        }
    }
}
