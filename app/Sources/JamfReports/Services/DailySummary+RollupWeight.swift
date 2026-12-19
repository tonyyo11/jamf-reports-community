import Foundation

extension DailySummary {
    /// What `RecordedFleetScope.macsBase` ends with when the day's aggregate already left the
    /// unmanaged Macs out (`SummaryScopeRun.recorded` writes it; `FleetRollupWeightTests` pins the
    /// two together).
    static let managedOnlyBaseSuffix = ":managed-only"

    /// The Macs a figure of `reach` was measured over: the weight a rollup gives this day.
    /// `totalDevices` is the kept count under the scope. A whole-fleet figure weighs the
    /// aggregate the day would have counted with the switch off, so the day before a flip and
    /// the day after weigh a workspace alike: the kept plus the left-out Macs, or the kept ones
    /// alone when that aggregate was Managed Computers already (it never held the Macs left out).
    /// A day that recorded no left-out count (no marker, or Macs it could not scope) weighs its
    /// total, which is then the whole aggregate. The marker is peer-written: a wrong value moves
    /// a weight, nothing else.
    func rollupWeight(_ reach: ScopeReach) -> Int {
        guard let scope = fleetScope, let leftOut = scope.macsLeftOut else { return totalDevices }
        let aggregate = scope.macsBase?.hasSuffix(Self.managedOnlyBaseSuffix) == true
            ? totalDevices : totalDevices + leftOut
        switch reach {
        // No caller weighs a mobile figure by Macs; `.mobile` and `.macsAndMobile` (a Security
        // Cloud share) complete the switch and weigh as they did when they read as `.macs`.
        case .macs, .mobile, .macsAndMobile:
            return totalDevices
        case .none:
            return aggregate
        case .security:
            // A share of a day whose rows could not be recounted is over its aggregate. A
            // recounted day's score also reads whole-fleet factors (patch, agents, mSCP), so no
            // population fits it better than the kept Macs.
            return scope.securityWholeFleet ? aggregate : totalDevices
        }
    }
}
