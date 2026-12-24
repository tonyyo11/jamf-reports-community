import Foundation

/// The jamf-cli version gate (one table for every source an older jamf-cli cannot
/// serve), and the Protect sources added in 2.13 (wave E) and what reaches disk of each.
extension ReportEngine {

    static let protectSignatureVersionsKind = "protect-signature-versions"
    static let protectInstallerKind = "protect-installer"
    static let protectAnalyticSetsKind = "protect-analytic-sets"
    static let protectStorageControlSetsKind = "protect-storage-control-sets"
    static let protectPreventListSetsKind = "protect-prevent-list-sets"
    static let protectDataForwardingKind = "protect-data-forwarding"
    static let protectDataRetentionKind = "protect-data-retention"
    static let protectConfigFreezeKind = "protect-config-freeze"

    /// The Protect settings objects (not lists), each saved through its own allow-list.
    static let protectSettingsKinds: Set<String> = [
        protectDataForwardingKind, protectDataRetentionKind, protectConfigFreezeKind,
    ]

    /// The set lists whose rows are saved as one boolean each: whether the set is attached to a
    /// plan. The set and plan names never reach disk.
    static let protectSetKinds: Set<String> = [
        protectAnalyticSetsKind, protectStorageControlSetsKind, protectPreventListSetsKind,
    ]

    /// The four Protect sources the dashboard and reports were built on; the "every Protect
    /// source off" rule reads these, so turning off a newer source never drops Protect.
    static let protectReportKinds = [
        "protect-overview", "protect-alerts", "protect-computers", "protect-plans",
    ]

    /// The sources a jamf-cli older than this cannot serve: `dashboard` is the 1.31.0 command;
    /// `threat-prevention-versions list` and the server-health commands were first run on
    /// 1.38.0; `downloads summary`, App Installers deployments and patch policies are gated at
    /// 1.35.0, the oldest command catalog that lists them (not checked on 1.29-1.34, where an
    /// unknown command would print help and read as a failed source).
    static let minimumJamfCLI: [String: String] = [
        dashboardKind: "1.31.0",
        protectSignatureVersionsKind: "1.38.0",
        protectInstallerKind: "1.35.0",
        // The `plans` column on a set row was seen on 1.38.0; earlier versions are unchecked.
        protectAnalyticSetsKind: "1.38.0",
        protectStorageControlSetsKind: "1.38.0",
        protectPreventListSetsKind: "1.38.0",
        protectDataForwardingKind: "1.38.0",
        protectDataRetentionKind: "1.38.0",
        protectConfigFreezeKind: "1.38.0",
        "certificate-authority": "1.38.0",
        "jamf-pro-notifications": "1.38.0",
        "volume-purchasing-locations": "1.38.0",
        "device-enrollment-syncs": "1.38.0",
        "sso-settings": "1.38.0",
        "sso-certificate": "1.38.0",
        "client-check-in": "1.38.0",
        "re-enrollment": "1.38.0",
        "log-flushing": "1.38.0",
        "ade-devices": "1.38.0",
        "computer-prestage-scope": "1.38.0",
        "restricted-software": "1.38.0",
        "laps-pending-rotations": "1.38.0",
        "admin-accounts": "1.38.0",
        "api-integrations": "1.38.0",
        // `pro action-logs` first appeared in the 1.40.0 catalog.
        actionLogsKind: "1.40.0",
        // `school groups list`: in the 1.38.0 catalog, the oldest the app holds.
        SchoolFleetService.userGroupsKind: "1.38.0",
        // The oldest catalog the app ships (1.35.0) lists both; earlier versions are unchecked.
        "app-installers-deployments": "1.35.0",
        "patch-policies": "1.35.0",
        "patch-title-configurations": "1.38.0",
        computerCertificatesKind: "1.38.0",
        computerLocalAccountsKind: "1.38.0",
        computerStorageKind: "1.38.0",
    ]

    /// Whether `installed` can serve `kind`: always for a kind with no entry.
    static func jamfCLIAllows(_ kind: String, installed: String?) -> Bool {
        guard let required = minimumJamfCLI[kind] else { return true }
        return JamfCLIInstaller.supports(required, installed: installed)
    }

    /// The skip reason for a gated kind `installed` cannot serve; nil otherwise.
    static func jamfCLISkip(_ kind: String, installed: String?) -> CollectSkipReason? {
        guard let required = minimumJamfCLI[kind],
              !JamfCLIInstaller.supports(required, installed: installed) else { return nil }
        return .needsJamfCLI(required: required, installed: installed)
    }

    /// Per kind, the only row keys saved. A kind listed here is never saved raw.
    static let reducedProtectKinds: [String: Set<String>] = [
        protectSignatureVersionsKind: ["id", "created"],
        protectInstallerKind: ["installerVersion"],
    ]

    /// The payload as an array of rows holding only the kind's keys, each kept only when it is
    /// a string, a number or a boolean. A top-level `null` is an empty list; for
    /// `protect-installer` a top-level object is one row. Nil, so nothing is saved, for a kind
    /// with no keep-list, any other payload, a row that is not an object or a row left with no
    /// kept key: a wrong shape must not land as a measured empty list.
    static func reducingProtect(kind: String, data: Data) -> Data? {
        if protectSetKinds.contains(kind) { return reducingProtectSets(data) }
        if protectSettingsKinds.contains(kind) { return reducingProtectSettings(kind, data) }
        guard let keys = reducedProtectKinds[kind],
              let object = try? JSONSerialization.jsonObject(
                  with: data, options: [.fragmentsAllowed]) else { return nil }
        let rows: [Any]
        if object is NSNull {
            rows = []
        } else if let array = object as? [Any] {
            rows = array
        } else if kind == protectInstallerKind, let row = object as? [String: Any] {
            rows = [row]
        } else {
            return nil
        }
        var kept: [[String: Any]] = []
        for row in rows {
            guard let row = row as? [String: Any] else { return nil }
            let reduced = row.filter {
                keys.contains($0.key) && ($0.value is String || $0.value is NSNumber)
            }
            guard !reduced.isEmpty else { return nil }
            kept.append(reduced)
        }
        return try? JSONSerialization.checkedData(withJSONObject: kept, options: [.sortedKeys])
    }

    /// A set list as `[{"attached": Bool}]`, one row per set. jamf-cli leaves `plans` out, or
    /// blank, for a set no plan uses and joins the plan names with commas otherwise, so the
    /// value is read only as "has any text". A top-level `null` is an empty list; any other
    /// shape, or a row that is not an object, is nil and nothing is saved.
    static func reducingProtectSets(_ data: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(
            with: data, options: [.fragmentsAllowed]) else { return nil }
        let rows: [Any]
        if object is NSNull { rows = [] } else if let array = object as? [Any] { rows = array
        } else { return nil }
        var kept: [[String: Bool]] = []
        for row in rows {
            guard let row = row as? [String: Any] else { return nil }
            let plans = (row["plans"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            kept.append(["attached": !(plans ?? "").isEmpty])
        }
        return try? JSONSerialization.checkedData(withJSONObject: kept, options: [.sortedKeys])
    }

    /// One of the Protect settings objects reduced to its allow-list; nil, so nothing is saved,
    /// for any other shape.
    static func reducingProtectSettings(_ kind: String, _ data: Data) -> Data? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        let kept: [String: Any]
        switch kind {
        case protectDataForwardingKind:
            // Only each destination's on/off: the rest holds credentials and locators.
            guard let forward = root["forward"] as? [String: Any] else { return nil }
            kept = ["s3", "sentinel", "sentinelV2"].reduce(into: [:]) { out, name in
                if let enabled = strictBool((forward[name] as? [String: Any])?["enabled"]) {
                    out[name] = enabled
                }
            }
        case protectDataRetentionKind:
            var out: [String: Any] = [:]
            let database = root["database"] as? [String: Any]
            func days(_ group: Any?) -> Int? {
                wholeNumber((group as? [String: Any])?["numberOfDays"])
            }
            func count(_ group: Any?) -> Int? {
                wholeNumber((group as? [String: Any])?["recordCount"])
            }
            let log = database?["log"], alert = database?["alert"]
            let cold = (root["cold"] as? [String: Any])?["alert"]
            for (key, value) in [
                ("databaseLogDays", days(log)), ("databaseAlertDays", days(alert)),
                ("coldAlertDays", days(cold)), ("databaseLogRecordCount", count(log)),
                ("databaseAlertRecordCount", count(alert)),
            ] { if let value { out[key] = value } }
            if let updated = (root["updated"] as? String).flatMap(ISO8601Time.strictText) {
                out["updated"] = updated
            }
            kept = out
        default:
            guard let frozen = strictBool(root["configFreeze"]) else { return nil }
            kept = ["configFreeze": frozen]
        }
        // Nothing recognised is a shape this reducer does not know: not saved, not collected.
        guard !kept.isEmpty else { return nil }
        return try? JSONSerialization.checkedData(withJSONObject: kept, options: [.sortedKeys])
    }

    /// `as? Bool` would read a JSON 0 or 1 as a Boolean; only a real JSON boolean counts.
    private static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    private static func wholeNumber(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue >= 0, number.doubleValue == number.doubleValue.rounded(),
              number.doubleValue < 1e12 else { return nil }
        return number.intValue
    }
}
