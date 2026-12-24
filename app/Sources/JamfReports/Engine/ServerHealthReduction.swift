import Foundation

/// Allow-list reductions for the server-health kinds: only the figure a screen needs reaches
/// disk, and never a name, whatever `jamf_cli.keep_account_names` says.
enum ServerHealthReduction {

    /// The saved payload for `kind`, or nil when `payload` is not the shape the command prints,
    /// so nothing is saved on a guess.
    static func reduce(kind: String, payload: Data, now: Date = Date()) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(
            with: payload, options: [.fragmentsAllowed]) else { return nil }
        switch kind {
        case "certificate-authority": return certificateAuthority(object)
        case ServerHealth.ssoKind: return ssoCertificate(object)
        case "jamf-pro-notifications": return notifications(object)
        case ReportEngine.volumePurchasingKind: return volumePurchasing(object)
        case ServerHealth.adeSyncsKind: return adeSyncs(object)
        case "laps-pending-rotations": return lapsPending(object)
        case "admin-accounts": return accounts(object, now: now)
        case "api-integrations": return apiClients(object)
        case ServerHealth.actionLogsKind: return actionLogs(object, now: now)
        case "log-flushing": return logRetention(object)
        case ReportEngine.patchTitleConfigurationsKind: return patchTitles(object)
        case ReportEngine.adeDevicesKind: return adeDevices(object)
        case ReportEngine.prestageScopeKind: return prestageScope(object)
        case ReportEngine.restrictedSoftwareKind: return restrictedSoftware(object)
        default:
            guard let fields = settingsFields[kind] else { return nil }
            return settings(object, fields: fields)
        }
    }

    /// `{notAfter}` as epoch seconds; `{}` when the answer carries none (read as "expiry not
    /// reported"). One object, or a list of one.
    private static func certificateAuthority(_ object: Any) -> Data? {
        // An envelope with no `notAfter` of its own may hold the row in `results`.
        let dict = object as? [String: Any]
        let row = dict.flatMap { $0["notAfter"] != nil ? $0 : nil }
            ?? (ReportEngine.pageRows(of: object)?.first as? [String: Any]) ?? dict
        guard let row else { return nil }
        var kept: [String: Any] = [:]
        if let number = row["notAfter"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            kept["notAfter"] = number
        } else if let text = (row["notAfter"] as? String)
                    .flatMap({ CredentialExpiry.savedText($0) }) {
            kept["notAfter"] = text
        }
        return try? JSONSerialization.checkedData(withJSONObject: kept)
    }

    /// `{expiration}` from `keystoreDetails`; `{}` when none is uploaded or the value is not a
    /// date (read as "no certificate", never "expired"). The keystore, keys, subject, issuer and
    /// serial number never reach disk.
    private static func ssoCertificate(_ object: Any) -> Data? {
        guard let details = (object as? [String: Any])?["keystoreDetails"] as? [String: Any]
        else { return nil }
        var kept: [String: Any] = [:]
        if let number = details["expiration"] as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID() {
            kept["expiration"] = number
        } else if let text = (details["expiration"] as? String)
                    .flatMap({ CredentialExpiry.savedText($0) }) {
            kept["expiration"] = text
        }
        return try? JSONSerialization.checkedData(withJSONObject: kept)
    }

    /// One `{id, locationName, tokenExpiration, totalPurchasedLicenses, totalUsedLicenses}` per
    /// location; a field missing or of another type is left out, never 0. The Apple ID, email,
    /// organization name and the app `content` never reach disk.
    private static func volumePurchasing(_ object: Any) -> Data? {
        guard let rows = ReportEngine.recordRows(of: object) else { return nil }
        let kept: [[String: Any]] = rows.map { row in
            var location: [String: Any] = [:]
            location["id"] = ReportEngine.idText(row["id"])
            location["locationName"] = row["locationName"] as? String
            location["tokenExpiration"] = (row["tokenExpiration"] as? String)
                .flatMap { CredentialExpiry.savedText($0) }
            location["totalPurchasedLicenses"] = wholeCount(row["totalPurchasedLicenses"])
            location["totalUsedLicenses"] = wholeCount(row["totalUsedLicenses"])
            return location
        }
        return try? JSONSerialization.checkedData(withJSONObject: kept)
    }

    /// The most ADE instances saved; a server has a handful.
    static let maxADESyncInstances = 50

    /// The newest row per `instanceId` as `{instanceId, syncState, timestamp}`, the time
    /// normalised to an ISO instant with `Z`. A row whose time cannot be read never wins
    /// "newest"; an instance with only such rows keeps its first row with no time.
    private static func adeSyncs(_ object: Any) -> Data? {
        guard let rows = ReportEngine.recordRows(of: object) else { return nil }
        var newest: [String: (row: [String: Any], date: Date?)] = [:]
        for row in rows {
            guard let id = ReportEngine.idText(row["instanceId"]) else { continue }
            let date = (row["timestamp"] as? String).flatMap(ADESyncTime.parse)
            var kept: [String: Any] = ["instanceId": id]
            if let state = row["syncState"] as? String,
               !state.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                kept["syncState"] = state
            }
            if let date { kept["timestamp"] = ISO8601Time.string(date) }
            guard let current = newest[id] else { newest[id] = (kept, date); continue }
            if let date, current.date.map({ date > $0 }) ?? true { newest[id] = (kept, date) }
        }
        // Rows that name no instance at all were not read: saving none would read as measured.
        guard rows.isEmpty || !newest.isEmpty else { return nil }
        // Failing first, so the cap never drops a failing instance before a successful one.
        func failing(_ row: [String: Any]) -> Bool {
            ServerHealth.ADESync.isFailing(state: row["syncState"] as? String)
        }
        let kept = newest.values
            .sorted { lhs, rhs in
                let (lf, rf) = (failing(lhs.row), failing(rhs.row))
                if lf != rf { return lf }
                return (lhs.date ?? .distantPast, "\(rhs.row["instanceId"] ?? "")")
                    > (rhs.date ?? .distantPast, "\(lhs.row["instanceId"] ?? "")")
            }
            .prefix(maxADESyncInstances).map(\.row)
        return try? JSONSerialization.checkedData(withJSONObject: Array(kept))
    }

    /// One `{type}` per notification: `params` names Jamf objects and `id` is the server's, and
    /// neither is shown. An empty list is a real zero and is saved as `[]`.
    private static func notifications(_ object: Any) -> Data? {
        guard let rows = ReportEngine.recordRows(of: object) else { return nil }
        let kept: [[String: Any]] = rows.map { row in
            guard let type = row["type"] as? String else { return [:] }
            return ["type": type]
        }
        return try? JSONSerialization.checkedData(withJSONObject: kept)
    }
}

/// The opt-in admin-hygiene reductions: counts only, so no username, name, email, client ID or
/// display name is ever saved.
extension ServerHealthReduction {

    /// `{totalCount}`: the rotations waiting, from the envelope's own count or its record rows.
    fileprivate static func lapsPending(_ object: Any) -> Data? {
        let count = int((object as? [String: Any])?["totalCount"])
            ?? ReportEngine.recordRows(of: object)?.count
        guard let count else { return nil }
        return try? JSONSerialization.checkedData(withJSONObject: ["totalCount": count])
    }

    fileprivate static func accounts(_ object: Any, now: Date) -> Data? {
        guard let rows = ReportEngine.recordRows(of: object) else { return nil }
        var counts = ["total": rows.count, "fullAccessLocal": 0, "fullAccessFederated": 0,
                      "withFailedLogins": 0, "passwordOlderThanYear": 0, "passwordAgeUnknown": 0,
                      "failedLoginsUnknown": 0]
        for row in rows {
            let enabled = row["accountStatus"] as? String == "Enabled"
            let type = row["accountType"] as? String
            let fullAdmin = enabled && row["accessLevel"] as? String == "FullAccess"
                && row["privilegeLevel"] as? String == "ADMINISTRATOR"
            if fullAdmin, type == "DEFAULT" { counts["fullAccessLocal", default: 0] += 1 }
            if fullAdmin, type == "FEDERATED" { counts["fullAccessFederated", default: 0] += 1 }
            if let failed = int(row["failedLoginAttempts"]) {
                if failed > 0 { counts["withFailedLogins", default: 0] += 1 }
            } else {
                counts["failedLoginsUnknown", default: 0] += 1
            }
            guard enabled, type == "DEFAULT" else { continue }
            let changed = (row["lastPasswordChange"] as? String).flatMap(passwordChangeDate)
            if let changed {
                if now.timeIntervalSince(changed) > 365 * 86_400 {
                    counts["passwordOlderThanYear", default: 0] += 1
                }
            } else {
                counts["passwordAgeUnknown", default: 0] += 1
            }
        }
        return try? JSONSerialization.checkedData(withJSONObject: counts)
    }

    fileprivate static func apiClients(_ object: Any) -> Data? {
        guard let rows = ReportEngine.recordRows(of: object) else { return nil }
        var counts = ["total": rows.count, "disabled": 0, "enabledWithTokenOverOneDay": 0,
                      "tokenLifetimeUnknown": 0, "enabledUnknown": 0]
        for row in rows {
            switch bool(row["enabled"]) {
            case nil: counts["enabledUnknown", default: 0] += 1
            case false?: counts["disabled", default: 0] += 1
            case true?:
                if let lifetime = int(row["accessTokenLifetimeSeconds"]) {
                    if lifetime > 86_400 { counts["enabledWithTokenOverOneDay", default: 0] += 1 }
                } else {
                    counts["tokenLifetimeUnknown", default: 0] += 1
                }
            }
        }
        return try? JSONSerialization.checkedData(withJSONObject: counts)
    }

    /// The mass-action log as `{capturedAt, windowDays, byTypeStatus, notRecognised}`: a row is
    /// read for `actionType`, `status` and (for a finished action) `createdTime`, and no further,
    /// so no requestor, target, device name or id is ever held. A finished action counts only
    /// inside the window, cut from `now`; a waiting one counts at any age, so the oldest open
    /// action is never cut. A row of a type or status this build does not know, a finished one with
    /// no readable `createdTime` and an entry that is not a record count as not recognised.
    fileprivate static func actionLogs(_ object: Any, now: Date) -> Data? {
        guard let rows = ReportEngine.listRows(of: object) else { return nil }
        // A list with entries and no record among them is not an action log, so nothing is saved.
        if !rows.isEmpty, !rows.contains(where: { $0 is [String: Any] }) { return nil }
        let cutoff = now.addingTimeInterval(-Double(ServerHealth.ActionLogs.windowDays) * 86_400)
        var counts: [String: [String: Int]] = [:]
        var notRecognised = 0
        for entry in rows {
            guard let row = entry as? [String: Any],
                  let type = row["actionType"] as? String,
                  ServerHealth.ActionLogs.types.contains(type),
                  let status = row["status"] as? String,
                  ServerHealth.ActionLogs.statuses.contains(status) else {
                notRecognised += 1
                continue
            }
            if !ServerHealth.ActionLogs.waiting.contains(status) {
                guard let created = (row["createdTime"] as? String).flatMap(ISO8601Time.parse) else {
                    notRecognised += 1
                    continue
                }
                if created < cutoff { continue }
            }
            counts[type, default: [:]][status, default: 0] += 1
        }
        let saved: [String: Any] = [
            "capturedAt": ISO8601Time.string(now), "windowDays": ServerHealth.ActionLogs.windowDays,
            "byTypeStatus": counts, "notRecognised": notRecognised,
        ]
        return try? JSONSerialization.checkedData(withJSONObject: saved)
    }

    /// Jamf prints `yyyy-MM-ddTHH:mm:ss` with no zone; read as UTC, so every Mac agrees.
    private static func passwordChangeDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.date(from: text)
    }

    private static func int(_ value: Any?) -> Int? { wholeCount(value) }

    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }
}

extension ReportEngine {
    /// The rows of a saved list: a bare list, jamf-cli's `null` for an empty one, or the
    /// `results` of an envelope. Nil for anything else.
    static func listRows(of object: Any) -> [Any]? {
        if let envelope = object as? [String: Any], wholeResults(envelope) == nil { return nil }
        return pageRows(of: object)
    }

    /// The rows a file or answer holds, whatever the envelope's count says: for a reader that
    /// strips names from each row, or that asked for the first row alone. Never for a count.
    static func pageRows(of object: Any) -> [Any]? {
        if object is NSNull { return [] }
        return object as? [Any] ?? (object as? [String: Any])?["results"] as? [Any]
    }

    /// The `results` of an envelope, the one spelling a saved list uses. Nil when that is no list,
    /// and when the envelope's own `totalCount` is higher or is no count at all: one page of a
    /// longer list is not read, never taken for the whole.
    static func wholeResults(_ envelope: [String: Any]) -> [Any]? {
        guard let rows = envelope["results"] as? [Any] else { return nil }
        if let total = envelope["totalCount"], !(total is NSNull) {
            guard let count = wholeCount(total), count <= rows.count else { return nil }
        }
        return rows
    }

    /// The rows of a saved list when every entry is a record, for a reduction that counts or
    /// keeps them. A list with an entry that is not a record was not read whole, a shape this
    /// reader has not seen, so it gives nil and never a count or an empty list shown as
    /// measured; `null` and `[]` stay an empty list.
    static func recordRows(of object: Any) -> [[String: Any]]? {
        guard let rows = listRows(of: object) else { return nil }
        let records = rows.compactMap { $0 as? [String: Any] }
        return records.count == rows.count ? records : nil
    }
}

extension Data {
    /// A saved list that holds only `null`, as `[]`; any other bytes unchanged. A command can
    /// print `null` for an empty list (Jamf School's devices list does; Jamf Pro's computer list
    /// prints `[]`), so a typed list decode takes its input through this at each jamf-cli list
    /// file. A list in its envelope is read too (`unwrappingResults`). A truncated file, any other
    /// object, text and a string that merely starts with `null` stay as they are and fail the
    /// decode as before.
    var nullAsEmptyList: Data { isJSONNull ? Data("[]".utf8) : unwrappingResults }

    /// The list of a `{"results": [...]}` file, a form a list can be saved in, as the bytes of a
    /// bare list; any other bytes unchanged. For a reader that treats `null` its own way; the
    /// others go through `nullAsEmptyList`. One page of a longer list stays as it is, so its
    /// reader says the file was not read, and so does a list with a number JSON cannot hold: a
    /// typed reader refuses the bare list too, and the `null` a write gives it can read as "none",
    /// a failure scan with no failures. Only a file that starts as an object is parsed.
    var unwrappingResults: Data {
        guard let rows = envelope.flatMap(ReportEngine.wholeResults),
              JSONSerialization.isValidJSONObject(rows),
              let list = try? JSONSerialization.checkedData(withJSONObject: rows)
        else { return self }
        return list
    }

    /// The bytes are an envelope whose own count is higher than the rows it holds.
    var isOnePageOfALongerList: Bool {
        guard let envelope else { return false }
        return envelope["results"] is [Any] && ReportEngine.wholeResults(envelope) == nil
    }

    private var envelope: [String: Any]? {
        guard first(where: { !Self.jsonSpace.contains($0) }) == UInt8(ascii: "{")
        else { return nil }
        return try? JSONSerialization.jsonObject(with: self) as? [String: Any]
    }

    private static let jsonSpace: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]

    /// The bytes are `null` alone, in JSON whitespace. The detector behind `nullAsEmptyList`, for
    /// a caller that tells a damaged file from an empty list instead of reading it as one.
    var isJSONNull: Bool {
        let body = drop { Self.jsonSpace.contains($0) }
        return body.starts(with: "null".utf8)
            && body.dropFirst(4).allSatisfy { Self.jsonSpace.contains($0) }
    }
}

/// The time of an ADE sync row. Jamf's API reference shows `+0000`; two 11.34 servers sent no
/// zone at all, which is read as UTC (the server's own zone is not in the answer), so every Mac
/// stores the same instant.
enum ADESyncTime {
    static func parse(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = ISO8601Time.parse(trimmed) { return date }
        // `+0000` with no colon: insert one and read it again.
        let scalars = Array(trimmed)
        if scalars.count > 5, ["+", "-"].contains(scalars[scalars.count - 5]),
           scalars.suffix(4).allSatisfy(\.isNumber) {
            let colon = String(scalars.dropLast(2)) + ":" + String(scalars.suffix(2))
            if let date = ISO8601Time.parse(colon) { return date }
        }
        return ISO8601Time.parse(trimmed + "Z")
    }
}

/// The management-settings reductions: each `get`'s settings with their JSON type, plus the
/// newest change's date. The SSO sub-objects, the group name and every history row's user,
/// note and details never reach disk.
extension ServerHealthReduction {
    enum SettingField { case string, bool, wholeNumber }

    /// Kept keys per settings kind with a history; every other key is dropped.
    static let settingsFields: [String: [String: SettingField]] = [
        "sso-settings": [
            "configurationType": .string, "ssoEnabled": .bool, "ssoBypassAllowed": .bool,
            "ssoForEnrollmentEnabled": .bool, "ssoForMacOsSelfServiceEnabled": .bool,
            "groupEnrollmentAccessEnabled": .bool,
            "enrollmentSsoForAccountDrivenEnrollmentEnabled": .bool,
        ],
        "client-check-in": [
            "checkInFrequency": .wholeNumber, "createHooks": .bool, "hookLog": .bool,
            "hookPolicies": .bool, "createStartupScript": .bool, "startupLog": .bool,
            "startupPolicies": .bool, "startupSsh": .bool,
            "enableLocalConfigurationProfiles": .bool,
        ],
        "re-enrollment": [
            "flushMDMQueue": .string, "isFlushPolicyHistoryEnabled": .bool,
            "isFlushLocationInformationEnabled": .bool,
            "isFlushLocationInformationHistoryEnabled": .bool,
            "isFlushExtensionAttributesEnabled": .bool,
            "isFlushSoftwareUpdatePlansEnabled": .bool,
        ],
    ]

    /// The merged `{get, history, historyError}` from the collect: the kept settings, plus
    /// `historyRead` and, when the newest history row has a readable date, `lastChanged`.
    fileprivate static func settings(_ object: Any, fields: [String: SettingField]) -> Data? {
        guard let merged = object as? [String: Any],
              let get = merged["get"] as? [String: Any] else { return nil }
        var kept: [String: Any] = [:]
        for (key, field) in fields {
            if let value = typed(get[key], as: field) { kept[key] = value }
        }
        // jamf-cli prints an empty history as `null`: read, with no change.
        let answered = merged["historyError"] == nil || merged["historyError"] is NSNull
        // One row was asked for, so an envelope counts more changes than it holds.
        let rows = answered ? merged["history"].flatMap(ReportEngine.pageRows(of:)) : nil
        let date = ((rows?.first as? [String: Any])?["date"] as? String)
            .flatMap(ISO8601Time.strictText)
        // A newest row with no readable date says nothing about when: not read.
        // Empty by the whole-list rule: a page with no row of a longer history is not "no change".
        let unchanged = answered
            && merged["history"].flatMap(ReportEngine.listRows(of:))?.isEmpty == true
        kept["historyRead"] = unchanged || date != nil
        if let date { kept["lastChanged"] = date }
        return try? JSONSerialization.checkedData(withJSONObject: kept, options: [.sortedKeys])
    }

    /// `{hourOfDay, retentionPolicies: [{displayName, retentionPeriod, retentionPeriodUnit}]}`;
    /// log retention has no change history. jamf-cli's `null` for no policies is an empty list.
    fileprivate static func logRetention(_ object: Any) -> Data? {
        guard let dict = object as? [String: Any],
              let policies = dict["retentionPolicies"].flatMap(ReportEngine.recordRows(of:))
        else { return nil }
        let fields: [String: SettingField] = [
            "displayName": .string, "retentionPeriod": .wholeNumber,
            "retentionPeriodUnit": .string,
        ]
        var kept: [String: Any] = [:]
        if let hour = typed(dict["hourOfDay"], as: .wholeNumber) { kept["hourOfDay"] = hour }
        kept["retentionPolicies"] = policies.map { row -> [String: Any] in
            fields.reduce(into: [:]) { out, entry in
                if let value = typed(row[entry.key], as: entry.value) { out[entry.key] = value }
            }
        }
        return try? JSONSerialization.checkedData(withJSONObject: kept, options: [.sortedKeys])
    }

    /// `value` when it is the JSON type asked for; any other type is left out, never coerced.
    fileprivate static func typed(_ value: Any?, as field: SettingField) -> Any? {
        switch field {
        case .string: return value as? String
        case .bool: return bool(value)
        case .wholeNumber: return wholeCount(value)
        }
    }
}

/// Patch title configurations: whether each title's target versions have a package, and
/// whether its patch source is on. Names of packages, publishers and categories are dropped.
extension ServerHealthReduction {
    /// One `{id, softwareTitleName, patchSourceEnabled, packages: [{version}]}` per title; a
    /// value of another type is left out. jamf-cli's `null` for no titles saves as `[]`.
    fileprivate static func patchTitles(_ object: Any) -> Data? {
        guard let rows = ReportEngine.recordRows(of: object) else { return nil }
        var kept: [[String: Any]] = []
        for row in rows {
            var title: [String: Any] = [:]
            if let id = row["id"] as? String { title["id"] = id }
            if let name = row["softwareTitleName"] as? String { title["softwareTitleName"] = name }
            if let on = bool(row["patchSourceEnabled"]) { title["patchSourceEnabled"] = on }
            // One package with no string version leaves the list out, so the title reads
            // "packages not reported", never "no package".
            if let packages = row["packages"].flatMap(ReportEngine.listRows(of:)) {
                let versions = packages.map { ($0 as? [String: Any])?["version"] as? String }
                if !versions.contains(nil) {
                    title["packages"] = versions.compactMap { $0 }.map { ["version": $0] }
                }
            }
            kept.append(title)
        }
        return try? JSONSerialization.checkedData(withJSONObject: kept, options: [.sortedKeys])
    }
}

/// The enrollment safety net's reductions. ADE rows keep six strings; their asset tag,
/// description, colour, assignment times, id and sync state never reach disk.
extension ServerHealthReduction {
    static let adeDeviceFields = [
        "serialNumber", "model", "profileStatus", "profilePushTime", "prestageId",
        "deviceEnrollmentProgramInstanceId",
    ]

    /// `{instances, rows}` from the walk's merged `{instances, results}`.
    fileprivate static func adeDevices(_ object: Any) -> Data? {
        guard let merged = object as? [String: Any],
              let instances = wholeCount(merged["instances"]),
              let results = merged["results"].flatMap(ReportEngine.recordRows(of:))
        else { return nil }
        let rows = results.map { row in
            adeDeviceFields.reduce(into: [String: Any]()) { out, key in
                if let value = row[key] as? String { out[key] = value }
            }
        }
        return try? JSONSerialization.checkedData(
            withJSONObject: ["instances": instances, "rows": rows], options: [.sortedKeys])
    }

    /// `{serialsByPrestageId}`: every serial key, with its prestage id as text ("" when the id is
    /// not text or a number). Only the keys are read, so a dropped key would read as "in no
    /// prestage".
    fileprivate static func prestageScope(_ object: Any) -> Data? {
        guard let map = (object as? [String: Any])?["serialsByPrestageId"] as? [String: Any]
        else { return nil }
        let kept = map.mapValues { ($0 as? String) ?? ($0 as? Int).map(String.init) ?? "" }
        return try? JSONSerialization.checkedData(
            withJSONObject: ["serialsByPrestageId": kept], options: [.sortedKeys])
    }

    /// `{total}`: how many restricted-software records the server holds. The names, ids and
    /// process names name the software an organization blocks and are not saved. `null` and `[]`
    /// are a real zero (jamf-cli prints an empty list as `null`; this command's own empty answer
    /// is unseen). A list with an entry that is not a record, and an answer that is not a list,
    /// save nothing and the collect is recorded as failed.
    fileprivate static func restrictedSoftware(_ object: Any) -> Data? {
        guard let rows = ReportEngine.recordRows(of: object) else { return nil }
        return try? JSONSerialization.checkedData(withJSONObject: ["total": rows.count])
    }
}
