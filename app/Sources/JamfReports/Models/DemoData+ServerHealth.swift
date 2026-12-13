import Foundation

extension DemoData {
    /// The server's own credentials: the built-in CA expiring 40 days after `referenceDate`, and
    /// one volume purchasing location whose token expires 200 days after it, 80 of 100 used, and
    /// two ADE instances, one whose newest sync failed. Jamf Pro's notifications follow those
    /// facts, and the opt-in admin rows show one count and one refused privilege.
    static let serverHealth: ServerHealth = {
        let expires = Calendar.current.date(byAdding: .day, value: caDaysLeft, to: referenceDate)
            ?? referenceDate
        let credential = CredentialExpiry(
            key: "ca", label: "Built-in CA", raw: Int(expires.timeIntervalSince1970),
            warningDays: ManagementHealth.defaultWarningDays, now: referenceDate)
        let vppExpires = Calendar.current.date(byAdding: .day, value: 200, to: referenceDate)
            ?? referenceDate
        let token = CredentialExpiry(
            key: "vpp:1", label: ServerHealth.vppLabel, name: "Main",
            raw: ISO8601Time.string(vppExpires),
            warningDays: ManagementHealth.defaultWarningDays, now: referenceDate)
        let ssoExpires = Calendar.current.date(byAdding: .day, value: 45, to: referenceDate)
            ?? referenceDate
        let sso = CredentialExpiry(
            key: "sso", label: ServerHealth.ssoLabel, raw: Int(ssoExpires.timeIntervalSince1970),
            warningDays: ManagementHealth.defaultWarningDays, now: referenceDate)
        var health = ServerHealth(credentials: [
            .init(key: "ca", label: "Built-in CA",
                  fact: .value(.credential(credential), stale: nil)),
            .init(key: "sso", label: ServerHealth.ssoLabel,
                  fact: .value(.credential(sso), stale: nil)),
            .init(key: "vpp:1", label: ServerHealth.vppLabel,
                  fact: .value(.credential(token), stale: nil), name: "Main"),
        ])
        health.volumePurchasing = .value(
            .licences([.init(name: "Main", used: 80, purchased: 100)]), stale: nil)
        health.adeSyncs = .value(.adeSyncs([
            .init(instanceId: "2", name: "Staff devices", state: "FAILED",
                  newest: referenceDate.addingTimeInterval(-2 * 3_600)),
            .init(instanceId: "1", name: "Student devices", state: "SUCCESSFUL",
                  newest: referenceDate.addingTimeInterval(-3 * 3_600)),
        ]), stale: nil)
        health.notifications = .value(.notifications(.init(types: demoNotificationTypes)),
                                      stale: nil)
        health.adminHygiene = [
            .init(kind: ServerHealth.lapsKind,
                  label: ServerHealth.sourceName(ServerHealth.lapsKind),
                  fact: .value(.lapsPending(lapsPendingMacs), stale: nil)),
            .init(kind: ServerHealth.accountsKind,
                  label: ServerHealth.sourceName(ServerHealth.accountsKind),
                  fact: .notPermitted(["Read Accounts"])),
        ]
        return health
    }()

    /// The notification Jamf Pro raises for each demo credential inside its warning window: the
    /// built-in CA and the first ADE token.
    static let demoNotificationTypes: [String?] =
        (caDaysLeft <= ManagementHealth.defaultWarningDays ? ["BUILT_IN_CA_EXPIRING"] : [])
        + enrollmentTokens.tokens.compactMap {
            guard let days = $0.daysLeft, days <= ManagementHealth.defaultWarningDays else {
                return nil
            }
            return "DEP_INSTANCE_WILL_EXPIRE"
        }

    /// Days from `referenceDate` to the demo CA's expiry.
    static let caDaysLeft = 40

    /// Fleet Macs whose LAPS password is waiting to rotate: every 75th.
    static var lapsPendingMacs: Int { fleetMacs.indices.filter { $0 % 75 == 0 }.count }
}
