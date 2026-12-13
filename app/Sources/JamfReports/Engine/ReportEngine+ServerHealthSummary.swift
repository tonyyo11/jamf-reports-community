import Foundation

extension ReportEngine {
    /// The server-health figures a Jamf Pro environment's daily summary records. Expiries come
    /// from the newest snapshot of the built-in CA and the ADE instances when it is within
    /// `maxCacheAgeHours` (an inventory-tier kind lands every 48 hours, so it is present every
    /// day); the notification count only when the kind landed this run. Nil when neither group
    /// measured anything, so an earlier value stands.
    static func serverHealthSummaryFigures(
        dataDir: URL, landed: Set<String>, maxCacheAgeHours: Int, now: Date = Date(),
        calendar: Calendar = .current
    ) -> ServerHealthSummaryFigures? {
        func asOf(_ kind: String) -> String? {
            guard let url = try? latestSnapshotURL(
                kind: kind, dataDir: dataDir, maxCacheAgeHours: maxCacheAgeHours, now: now)
            else { return nil }
            // No trusted date (a stamp planted far ahead) is no figure, never 0001-01-01.
            return FileManager.snapshotDate(of: url, now: now)
                .map(SummaryJSONParser.dateFormatter.string(from:))
        }
        let health = ServerHealth.load(
            dataDir: dataDir, warningDays: ManagementHealth.defaultWarningDays, now: now,
            calendar: calendar, optIn: landed.intersection([ServerHealth.lapsKind]))
        var expiries: [String: CredentialExpiryEntry] = [:]
        if let day = asOf(ServerHealth.caKind),
           case .value(.credential(let credential), _)?
               = health.credentials.first(where: { $0.key == "ca" })?.fact,
           let text = credential.expiresText {
            expiries["ca"] = .init(expires: text, asOf: day)
        }
        var ssoMeasured = false
        if let day = asOf(ServerHealth.ssoKind),
           case .value(.credential(let credential), _)?
               = health.credentials.first(where: { $0.key == "sso" })?.fact {
            ssoMeasured = true
            if let text = credential.expiresText {
                expiries["sso"] = .init(expires: text, asOf: day)
            }
        }
        var adeMeasured = false
        if let day = asOf("device-enrollment-instances") {
            let snapshot = EnrollmentTokenSnapshot.load(
                dataDir: dataDir, warningDays: ManagementHealth.defaultWarningDays, now: now,
                calendar: calendar)
            // An unreadable list is not measured: the earlier `ade:` expiries stand.
            adeMeasured = !snapshot.readFailed
            for token in cappedTokens(snapshot.tokens) {
                // The id comes from a snapshot a peer can write and becomes part of a key.
                guard let id = token.id, let expires = token.expiryDay, isSafeKeyPart(id)
                else { continue }
                expiries["ade:\(id)"] = .init(expires: expires, asOf: day)
            }
        }
        // Volume purchasing tokens: measured when the newest list is recent and readable, so a
        // location no longer in it is gone.
        var vppMeasured = false
        if let day = asOf(ServerHealth.vppKind),
           case .value(.licences, _) = health.volumePurchasing {
            vppMeasured = true
            let tokens = health.credentials.compactMap { row -> CredentialExpiry? in
                guard row.key.hasPrefix(ServerHealth.vppKeyPrefix),
                      case .value(.credential(let credential), _) = row.fact else { return nil }
                return credential
            }
            for token in capped(tokens, daysLeft: \.daysLeft) {
                guard let text = token.expiresText else { continue }
                expiries[token.key] = .init(expires: text, asOf: day)
            }
        }
        let count = landed.contains(ServerHealth.notificationsKind)
            ? health.notificationFigure?.value.total : nil
        // Only a kind that landed this run: an opted-out or failed source leaves the earlier value.
        let laps = landed.contains(ServerHealth.lapsKind) ? health.lapsPendingFigure : nil
        let adeFailing = landed.contains(ServerHealth.adeSyncsKind)
            ? health.adeSyncFailingFigure : nil
        let measured = adeMeasured || vppMeasured || ssoMeasured
        guard !expiries.isEmpty || measured || count != nil || laps != nil || adeFailing != nil
        else { return nil }
        return .init(
            expiries: expiries.isEmpty && !measured ? nil : expiries,
            adeMeasured: adeMeasured, ssoMeasured: ssoMeasured, vppMeasured: vppMeasured,
            notificationCount: count,
            lapsPendingCount: laps, adeSyncFailingCount: adeFailing)
    }

    static let maxADEInstances = 20

    /// The tokens the cap keeps: those not yet expired, soonest first, then the expired ones,
    /// most recently expired first (any past the ledger's retention window left out), so the
    /// cap never drops the token about to expire. A token with no readable day is not kept.
    static func cappedTokens(_ tokens: [EnrollmentToken]) -> [EnrollmentToken] {
        capped(tokens, daysLeft: \.daysLeft)
    }

    /// The `cappedTokens` rule for any credential list, `maxADEInstances` of them; the summary
    /// keeps as many volume purchasing tokens as ADE tokens.
    static func capped<T>(_ items: [T], daysLeft: (T) -> Int?) -> [T] {
        let dated = items.compactMap { item in daysLeft(item).map { (item, $0) } }
            .filter { $0.1 >= -MetricAlertLedger.credentialRetentionDays }
        let live = dated.filter { $0.1 >= 0 }.sorted { $0.1 < $1.1 }
        let expired = dated.filter { $0.1 < 0 }.sorted { $0.1 > $1.1 }
        return Array((live + expired).map(\.0).prefix(maxADEInstances))
    }

    static func isSafeKeyPart(_ id: String) -> Bool {
        (1...40).contains(id.count)
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}
