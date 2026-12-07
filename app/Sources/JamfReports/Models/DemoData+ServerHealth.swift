import Foundation

extension DemoData {
    /// The server's own credentials: the built-in CA expiring 40 days after `referenceDate`, and
    /// one volume purchasing location whose token expires 200 days after it, 80 of 100 used.
    static let serverHealth: ServerHealth = {
        let expires = Calendar.current.date(byAdding: .day, value: 40, to: referenceDate)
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
        var health = ServerHealth(credentials: [
            .init(key: "ca", label: "Built-in CA", fact: .value(.credential(credential), stale: nil)),
            .init(key: "vpp:1", label: ServerHealth.vppLabel,
                  fact: .value(.credential(token), stale: nil), name: "Main"),
        ])
        health.volumePurchasing = .value(
            .licences([.init(name: "Main", used: 80, purchased: 100)]), stale: nil)
        return health
    }()
}
