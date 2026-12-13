import Foundation

extension ReportEngine {
    /// One `pro computers list --section` call each (jamf-cli 1.38.0), read by
    /// `MacSectionFacts` for Management Health. Separate kinds, not more sections on
    /// `computers`, so their reduction never honours `keep_account_names`.
    static let computerCertificatesKind = "computer-certificates"
    static let computerLocalAccountsKind = "computer-local-accounts"
    static let computerStorageKind = "computer-storage"
    static let inventorySectionKinds: Set<String> = [
        computerCertificatesKind, computerLocalAccountsKind, computerStorageKind,
    ]
}

/// Allow-list reductions for the per-Mac section kinds: each row keeps `id`, `udid` and the
/// figures Management Health reads, never a name, username, serial, key or disk detail.
enum MacSectionReduction {

    /// The saved list, or nil when `payload` is not a list of rows that each carry an `id`.
    static func reduce(kind: String, payload: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(
                  with: payload, options: [.fragmentsAllowed]),
              let rows = ReportEngine.listRows(of: object) else { return nil }
        var kept: [[String: Any]] = []
        for item in rows {
            guard let row = item as? [String: Any], let id = computerID(row["id"]) else {
                return nil
            }
            // The Jamf Pro ID is the join key; the UDID is read by nothing, so it is not kept.
            var out: [String: Any] = ["id": id]
            switch kind {
            case ReportEngine.computerCertificatesKind:
                if let list = row["certificates"] as? [Any] {
                    out["certificates"] = certificates(list)
                }
            case ReportEngine.computerLocalAccountsKind:
                if let list = row["localUserAccounts"] as? [Any] {
                    out.merge(accountCounts(list)) { $1 }
                }
            case ReportEngine.computerStorageKind:
                if let storage = row["storage"] as? [String: Any] {
                    out.merge(bootDrive(storage)) { $1 }
                }
            default:
                return nil
            }
            kept.append(out)
        }
        return try? JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys])
    }

    /// The Jamf Pro computer ID as text: digits, as a string or a whole number (the records
    /// join on a numeric ID, so anything else is a shape this reducer does not know).
    static func computerID(_ value: Any?) -> String? {
        if let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let digits = text.allSatisfy { $0.isASCII && $0.isNumber }
            return !text.isEmpty && text.count <= 20 && digits ? text : nil
        }
        return wholeCount(value).map(String.init)
    }

    /// Each certificate as `{expirationDate, identity, lifecycleStatus, certificateStatus}`, a
    /// field left out when missing or of another type; a date is kept only as a whole timestamp.
    private static func certificates(_ list: [Any]) -> [[String: Any]] {
        list.compactMap { item in
            guard let cert = item as? [String: Any] else { return nil }
            var out: [String: Any] = [:]
            if let date = (cert["expirationDate"] as? String).flatMap(ISO8601Time.strictText) {
                out["expirationDate"] = date
            }
            if let identity = strictBool(cert["identity"]) { out["identity"] = identity }
            // Jamf's enums (ACTIVE, ISSUED, EXPIRING...); any other text is not kept.
            for key in ["lifecycleStatus", "certificateStatus"] {
                if let text = cert[key] as? String,
                   text.range(of: "^[A-Z_]{1,40}$", options: .regularExpression) != nil {
                    out[key] = text
                }
            }
            return out
        }
    }

    /// `{accounts, admins, adminsWithoutFileVault}`; empty when any account's `admin` is not a
    /// boolean, and no `adminsWithoutFileVault` when an admin lacks a boolean
    /// `fileVault2Enabled`. No account field itself is kept.
    private static func accountCounts(_ list: [Any]) -> [String: Any] {
        var admins = 0, withoutFileVault = 0, fileVaultKnown = true
        for item in list {
            guard let account = item as? [String: Any],
                  let admin = strictBool(account["admin"]) else { return [:] }
            guard admin else { continue }
            admins += 1
            switch strictBool(account["fileVault2Enabled"]) {
            case false?: withoutFileVault += 1
            case true?: break
            case nil: fileVaultKnown = false
            }
        }
        var out: [String: Any] = ["accounts": list.count, "admins": admins]
        if fileVaultKnown { out["adminsWithoutFileVault"] = withoutFileVault }
        return out
    }

    /// The boot drive's free space and the `BOOT` partition's size and percent used; the
    /// `disks` list itself never reaches disk. The first `BOOT` partition is the boot volume.
    private static func bootDrive(_ storage: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        if let free = number(storage["bootDriveAvailableSpaceMegabytes"]) {
            out["bootDriveAvailableSpaceMegabytes"] = free
        }
        let partitions = (storage["disks"] as? [Any] ?? []).flatMap {
            ($0 as? [String: Any])?["partitions"] as? [Any] ?? []
        }
        let boot = partitions.lazy.compactMap { $0 as? [String: Any] }
            .first { $0["partitionType"] as? String == "BOOT" }
        if let size = number(boot?["sizeMegabytes"]) { out["bootPartitionSizeMegabytes"] = size }
        if let used = number(boot?["percentUsed"]) { out["bootPercentUsed"] = used }
        return out
    }

    /// `as? Bool` would read a JSON 0 or 1 as a Boolean; only a real JSON boolean counts.
    private static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    /// A JSON number that is not a boolean, finite and not negative.
    private static func number(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite, number.doubleValue >= 0 else { return nil }
        return number
    }
}
