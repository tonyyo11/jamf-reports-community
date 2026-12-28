import Foundation

/// Collapses `jamf-cli pro diff --output json` into what actually changed.
///
/// jamf-cli reports one entry per changed object and names the changed
/// *top-level field*, but dumps that field's entire value as a JSON string on
/// both sides. In practice a single leaf differs inside a multi-kilobyte blob
/// — measured against a real pair of backups, one entry carried one changed
/// key out of thirty-two. Rendering the raw entries is why the diff sheet
/// reads as a wall of JSON.
///
/// This does two reductions, both deterministic:
///
/// 1. **Leaf diff** — decode both sides and report only the leaf paths whose
///    values differ (`used_vpp_licenses: 667 → 660`).
/// 2. **Grouping** — objects whose change is byte-identical collapse into one
///    row ("47 objects, same change"), which is the common case when a fleet-
///    wide counter moves.
///
/// Deliberately not an AI summary: these are numbers an operator acts on, and
/// exactness matters more than prose. It also keeps the feature working on
/// every supported macOS with no model available.
enum BackupDiffModel {

    /// One leaf-level difference inside a changed field.
    struct Change: Equatable, Hashable, Sendable {
        let path: String
        let old: String?
        let new: String?
    }

    /// A set of objects whose change is identical, inside a group whose members
    /// changed the SAME FIELD but to different values.
    struct Variant: Equatable, Sendable {
        let names: [String]
        let changes: [Change]
    }

    /// One changed object as reported by jamf-cli, reduced to its leaf changes.
    struct Item: Equatable, Sendable {
        let resource: String
        let name: String
        let field: String
        let change: String
        let changes: [Change]
        /// True when the leaf diff hit `maxChangesPerItem` and was cut short.
        let truncated: Bool
        /// True only when a value was replaced wholesale AND is too long to read
        /// as a before/after pair. A short scalar swap is a perfectly legible
        /// change and must NOT be labelled opaque — saying "not structured JSON"
        /// there leaks an implementation detail and tells the reader nothing.
        let opaque: Bool
    }

    /// Objects sharing a resource, change verb, and identical leaf changes.
    struct Group: Identifiable, Equatable, Sendable {
        let resource: String
        let change: String
        /// Changes shared by every member. Empty when members changed the same
        /// field to DIFFERENT values — see `variants`.
        let changes: [Change]
        /// Populated only when members differ: one entry per distinct value.
        /// Lets six titles that each gained a different version read as one card
        /// with six lines instead of six near-identical cards.
        let variants: [Variant]
        let names: [String]
        let truncated: Bool
        let opaque: Bool
        /// Field paths every member touched, used as the card's subheading when
        /// the values differ.
        let fields: [String]
        var id: String {
            let fieldList = fields.joined(separator: ",")
            return "\(resource)|\(change)|\(names.first ?? "")|\(fieldList)|\(names.count)"
        }
    }

    /// Values longer than this are reported as an opaque replacement rather than
    /// printed as a before/after pair.
    static let opaqueValueLength = 120

    /// Cap on leaf changes reported per object. A genuinely large rewrite
    /// (a replaced script body) would otherwise reproduce the wall of JSON
    /// this type exists to avoid.
    static let maxChangesPerItem = 25

    // MARK: - Parsing

    private struct RawEntry: Decodable {
        let change: String?
        let field: String?
        let name: String?
        let resource: String?
        let oldValue: JSONAny?
        let newValue: JSONAny?

        enum CodingKeys: String, CodingKey {
            case change, field, name, resource
            case oldValue = "old_value"
            case newValue = "new_value"
        }
    }

    /// Minimal any-JSON box: jamf-cli sends `old_value`/`new_value` as a JSON
    /// *string* today, but a number or object would otherwise abort the decode
    /// of the whole diff.
    private struct JSONAny: Decodable {
        let text: String?
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { text = nil }
            else if let s = try? c.decode(String.self) { text = s }
            else if let b = try? c.decode(Bool.self) { text = String(b) }
            else if let i = try? c.decode(Int.self) { text = String(i) }
            else if let d = try? c.decode(Double.self) { text = String(d) }
            else { text = nil }
        }
    }

    /// Decode a diff payload. Returns nil when the payload is not the expected
    /// JSON array, so the caller can fall back to showing raw output rather
    /// than claiming there were no changes.
    static func parse(_ data: Data) -> [Item]? {
        guard let entries = try? JSONDecoder().decode([RawEntry].self, from: data) else {
            return nil
        }
        return entries.map { entry in
            let old = entry.oldValue?.text
            let new = entry.newValue?.text
            let verb = entry.change ?? "modified"
            // A value changed as a whole is named by its field, so that two hidden ones of
            // different fields do not read as one change.
            var (changes, truncated, opaque) = leafChanges(
                old: old, new: new, change: verb, field: entry.field ?? "")
            if let field = entry.field, isSensitiveLeafKey(field, holding: [old, new]) {
                changes = changes.map {
                    // A path into an object has no field in it, and with its values hidden
                    // nothing else says which secret changed.
                    let isNamed = $0.path == field || $0.path.hasPrefix("\(field) ")
                    return Change(
                        path: isNamed ? $0.path : "\(field).\($0.path)",
                        old: $0.old.map { _ in redactedPlaceholder },
                        new: $0.new.map { _ in redactedPlaceholder })
                }
            }
            return Item(
                resource: entry.resource ?? "unknown",
                name: entry.name.map(masked) ?? "(unnamed)",
                field: entry.field ?? "",
                change: entry.change ?? "modified",
                changes: changes,
                truncated: truncated,
                opaque: opaque
            )
        }
    }

    // MARK: - Leaf diffing

    /// Leaf-level differences between two JSON-encoded field values.
    /// Falls back to a single whole-value change when either side is not JSON.
    static func leafChanges(
        old: String?,
        new: String?,
        change: String = "modified",
        field: String = ""
    ) -> (changes: [Change], truncated: Bool, opaque: Bool) {
        // For an added or removed object there is no before/after to diff — the
        // object's existence IS the change, and its name (rendered by the caller)
        // is the useful detail. Reporting a "replacement" here produced rows that
        // stated nothing at all.
        guard change.lowercased() == "modified" else { return ([], false, false) }

        let oldObject = old.flatMap(jsonObject)
        let newObject = new.flatMap(jsonObject)
        guard let oldObject, let newObject else {
            // One or both sides aren't JSON — report the field as replaced
            // rather than inventing a structural diff.
            if old == new { return ([], false, false) }
            let longest = max(old?.count ?? 0, new?.count ?? 0)
            return ([shownChange(path: field, old: old.map(masked), new: new.map(masked))], false,
                    longest > opaqueValueLength)
        }
        var collected: [Change] = []
        diff(oldObject, newObject, path: "", field: field, into: &collected)
        collected.sort { $0.path < $1.path }
        let truncated = collected.count > maxChangesPerItem
        return (Array(collected.prefix(maxChangesPerItem)), truncated, false)
    }

    private static func jsonObject(_ json: String) -> Any? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    /// Recursive two-sided diff.
    ///
    /// Arrays are compared as MULTISETS, never by index. Jamf's version lists
    /// are newest-first, so a single new release prepends an element and shifts
    /// every index below it — an index-wise diff reported one added version as
    /// four hundred modified ones. Comparing membership reports the one real
    /// change and says nothing about the rest.
    /// `field` names the value itself, where there is no path into it yet.
    private static func diff(
        _ old: Any, _ new: Any, path: String, field: String, into out: inout [Change]
    ) {
        switch (old, new) {
        case let (oldDict as [String: Any], newDict as [String: Any]):
            let keys = Set(oldDict.keys).union(newDict.keys).sorted()
            for key in keys {
                let childPath = path.isEmpty ? key : "\(path).\(key)"
                let named = isSensitiveLeafKey(childPath, holding: [oldDict[key], newDict[key]])
                let sensitive = named
                    || isCredentialValue(key, in: oldDict) || isCredentialValue(key, in: newDict)
                switch (oldDict[key], newDict[key]) {
                case let (.some(o), .some(n)):
                    // Two lists under a sensitive name say what was added, masked by that name.
                    let lists = o is [Any] && n is [Any] && named
                    guard sensitive, !lists else {
                        diff(o, n, path: childPath, field: field, into: &out)
                        continue
                    }
                    if canonical(o) != canonical(n) {
                        out.append(Change(
                            path: childPath, old: redactedPlaceholder, new: redactedPlaceholder))
                    }
                case let (.some(o), .none):
                    out.append(Change(
                        path: "\(childPath) removed",
                        old: sensitive ? redactedPlaceholder : label(o), new: nil
                    ))
                case let (.none, .some(n)):
                    out.append(Change(
                        path: "\(childPath) added",
                        old: nil, new: sensitive ? redactedPlaceholder : label(n)
                    ))
                case (.none, .none):
                    continue
                }
            }

        case let (oldArray as [Any], newArray as [Any]):
            let oldCanon = oldArray.map(canonical)
            let newCanon = newArray.map(canonical)
            let added = multisetSubtract(newCanon, oldCanon)
            let removed = multisetSubtract(oldCanon, newCanon)
            // The array's own field name decides sensitivity — elements are
            // opaque blobs to `summarize`/`label`, which falls back to a raw
            // JSON snippet for a dict with no name/version/id, so a redacted
            // field must never reach `summarize` at all.
            let sensitive = isSensitiveLeafKey(path, holding: [oldArray, newArray])
            let itemsPath = !path.isEmpty ? path : field.isEmpty ? "items" : field
            if !added.isEmpty {
                let value = sensitive
                    ? redactedPlaceholder : summarize(added, from: newArray, canon: newCanon)
                out.append(Change(path: "\(itemsPath) added", old: nil, new: value))
            }
            if !removed.isEmpty {
                let value = sensitive
                    ? redactedPlaceholder : summarize(removed, from: oldArray, canon: oldCanon)
                out.append(Change(path: "\(itemsPath) removed", old: value, new: nil))
            }

        default:
            // Compared before they are masked: a secret that changed is still a change.
            if rawLabel(old) != rawLabel(new) {
                let renderedPath = !path.isEmpty ? path : field.isEmpty ? "(value)" : field
                if isSensitiveLeafKey(path, holding: [old, new]) {
                    out.append(Change(
                        path: renderedPath, old: redactedPlaceholder, new: redactedPlaceholder
                    ))
                } else {
                    out.append(shownChange(path: renderedPath, old: label(old), new: label(new)))
                }
            }
        }
    }

    /// Rendered in place of a secret's actual value — the change is still
    /// reported (a credential rotating is real signal), the value never is.
    private static let redactedPlaceholder = "<redacted>"

    /// A JSON key that carries a secret: the credential-shaped keys the
    /// diagnostic bundle already redacts, plus a suffix catch-all for
    /// compound names (`wifi_password`, `vpn-secret`, `auth_token`,
    /// `network_psk`) that would not otherwise be listed.
    private static let sensitiveKeySuffixes = [
        "password", "passwd", "password_sha256", "passphrase", "secret", "token", "psk",
    ]

    /// Names that end like a credential and hold none: `product_key` is a genuine
    /// `update-status --scan-failures` column, `groupRdnKey` an LDAP attribute's name, and a bare
    /// `key` is too ambiguous on its own.
    private static let ordinaryNames: Set<String> = ["key", "product_key", "group_rdn_key"]

    /// True when the last dot-separated component of `path` looks like it holds a secret, in any
    /// spelling: as written (`PassWord`) or in words (`snakeCased`).
    /// A trailing "key" only counts as a compound, credential-shaped form (`api_key`,
    /// `encryption_key`), never one of `ordinaryNames`.
    /// A short word for a password (`isShortPasswordName`) counts too, unless it holds a yes or no
    /// or the shell's folder; a test's `pass` may hold a count.
    /// `values` is what the name holds. A yes or no under `hasPersonalRecoveryKey` or
    /// `rotateRecoveryLockPassword`, and a policy's group of settings under
    /// `open_firmware_efi_password` (its hash has a name of its own), are no secret; with no value
    /// to look at, they count as one.
    /// `countsShortNames` and `countsWordsBehind` say how much of the rule one pass uses.
    private static func isSensitiveLeafKey(
        _ path: String, holding values: [Any?] = [], countsShortNames: Bool = true,
        countsWordsBehind: Bool = true
    ) -> Bool {
        guard let last = path.split(separator: ".").last else { return false }
        if isSensitiveName(last, holding: values, countsShortNames) { return true }
        if countsWordsBehind, CredentialWords.haveWordBehind(
            in: snakeCased(last), countsShortNames: countsShortNames) {
            return values.isEmpty || !values.allSatisfy(isYesOrNo)
        }
        // `password2`, `password_2`: a second password. The name as written goes first, since a
        // digit can be part of it.
        guard countsShortNames, last.last?.isNumber == true else { return false }
        let stem = last.dropLast()
        return isSensitiveName(
            stem.last == "_" || stem.last == "-" ? stem.dropLast() : stem, holding: values, true)
    }

    /// Whether `name` in a log or a bundle's file holds a secret: the comparison's rule with a
    /// list of words of its own, since much of a log is no setting.
    static func isCredential(_ name: String, holding value: Any) -> Bool {
        let last = name.replacingOccurrences(of: ".", with: "_")
        let words = snakeCased(Substring(last)).split(separator: "_")
        guard words.contains(where: { word in
            CredentialWords.long.contains { word.hasPrefix($0) }
        }) || zip(words, words.dropFirst()).contains(where: {
            $1 == "key" && CredentialWords.keys.contains($0)
        }) else { return false }
        return !isYesOrNo(value)
            && isSensitiveLeafKey(last, holding: [value], countsShortNames: false)
    }

    /// The words of a name (`snakeCased`) with others behind the one that names a credential.
    private enum CredentialWords {
        static let long: Set<Substring> = [
            "password", "passwd", "passphrase", "secret", "token", "psk", "apikey"
        ]
        static let keys: Set<Substring> = [
            "api", "private", "shared", "secret", "access", "encryption", "signing", "recovery"
        ]
        /// Words that say which credential a name means.
        private static let which: Set<Substring> = [
            "prod", "production", "dev", "development", "test", "testing", "stage", "staging",
            "qa", "uat", "sandbox", "live", "new", "old", "current", "previous", "prev", "next",
            "backup", "default", "primary", "secondary", "temp", "tmp", "hash", "b64", "base64",
            "encoded", "enc", "encrypted"
        ]
        /// Words of a setting's name.
        private static let settings: Set<Substring> = [
            "policy", "policies", "rule", "rules", "regex", "pattern", "complexity", "strength",
            "quality", "min", "max", "minimum", "maximum", "length", "len", "size", "count",
            "limit", "history", "depth", "characters", "alphanumeric", "attempts", "retries",
            "age", "expiry", "expiration", "expires", "expire", "expired", "date", "day", "days",
            "hours", "minutes", "seconds", "time", "timeout", "ttl", "lifetime", "duration",
            "interval", "delay", "grace", "change", "changed", "valid", "action", "require",
            "auto", "fill", "sharing", "requests", "rotation", "type", "kind", "format",
            "algorithm", "scope", "scopes", "status", "url", "uri", "endpoint", "port", "path",
            "file", "filename", "dir", "name", "label", "title", "description", "hint", "prompt",
            "message", "field", "column", "mode", "method", "option", "options", "required",
            "enabled", "disabled", "allowed", "reset", "provider", "manager", "exists", "check"
        ]

        static func haveWordBehind(
            in name: String, countsShortNames: Bool, isDotted: Bool = false
        ) -> Bool {
            let words = name.split(separator: "_")
            // Fixed names of Jamf Pro and macOS.
            guard let last = words.last, words.count > 1,
                  !name.hasPrefix("policy_category_password_content"),
                  name != "token_to_user_mapping" else { return false }
            for place in words.indices.dropLast().reversed() {
                let word = words[place]
                let isKey = word == "key" && place > 0 && !isDotted
                if long.contains(word) || isKey && ["api", "private"].contains(words[place - 1]) {
                    return !settings.contains(last)
                }
                if isKey || countsShortNames && ["pass", "pwd", "pw"].contains(word) {
                    return words[(place + 1)...].allSatisfy {
                        which.contains($0) || $0.allSatisfy(\.isNumber)
                    }
                }
            }
            return false
        }
    }

    private static func isSensitiveName(
        _ last: Substring, holding values: [Any?], _ countsShortNames: Bool
    ) -> Bool {
        let words = snakeCased(last)
        let written = last.lowercased().replacingOccurrences(of: "-", with: "_")
        guard isCredentialName(words) || isCredentialName(written) else {
            guard countsShortNames, isShortPasswordName(words, written) else { return false }
            return values.isEmpty || !values.allSatisfy {
                isYesOrNo($0) || isCount($0, of: words) || isShellFolder($0)
            }
        }
        guard !values.isEmpty else { return true }
        if words == "open_firmware_efi_password" { return !values.allSatisfy(isGroupOfSettings) }
        let asksYesOrNo = words == "rotate_recovery_lock_password"
            || (words.hasSuffix("_key") && (words.hasPrefix("has_") || words.hasPrefix("is_")))
        return !(asksYesOrNo && values.allSatisfy(isYesOrNo))
    }

    private static func isCredentialName(_ name: String) -> Bool {
        guard !ordinaryNames.contains(name) else { return false }
        return DiagnosticRedactor.sensitiveJSONKeys.contains(name) || name.hasSuffix("_key")
            || sensitiveKeySuffixes.contains { name.hasSuffix($0) }
    }

    /// `adminPwd`, `jamfpass`, `API_PW`: a password in a script's own spelling. `PWD` and `OLDPWD`
    /// are the shell's folders, and some words and products only end like one.
    private static func isShortPasswordName(_ words: String, _ written: String) -> Bool {
        if written.hasSuffix("pass") {
            return ![
                "bypass", "compass", "overpass", "surpass", "lastpass", "keepass", "multipass",
            ].contains { written.hasSuffix($0) }
        }
        return words == "pw" || words.hasSuffix("_pw")
            || (words.hasSuffix("pwd") && !["pwd", "oldpwd"].contains(words))
    }

    /// `$(pwd)` or `$PWD`: the folder a script is in.
    private static func isShellFolder(_ value: Any?) -> Bool {
        (value as? String)?.range(
            of: #"^\s*["']?\$(?:\(pwd\)|\{?(?:OLD)?PWD\}?)["']?[\s,}\]]*$"#,
            options: .regularExpression) != nil
    }

    /// A number under a bare `pass`, as test results have it.
    private static func isCount(_ value: Any?, of words: String) -> Bool {
        guard words == "pass" else { return false }
        return value is NSNumber || (value as? String)?.range(
            of: #"^\s*["']?\d{1,6}["']?[\s,}\]]*$"#, options: .regularExpression) != nil
    }

    /// Nothing, a boolean, or the word for one and no more than the punctuation after it.
    private static func isYesOrNo(_ value: Any?) -> Bool {
        guard let value, !(value is NSNull) else { return true }
        if let number = value as? NSNumber { return CFGetTypeID(number) == CFBooleanGetTypeID() }
        return (value as? String)?.range(
            of: #"^\s*["']?(?:true|false|yes|no)["']?[\s,}\]]*$"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Nothing, or an object, as it is or as JSON: the names in it are judged on their own.
    private static func isGroupOfSettings(_ value: Any?) -> Bool {
        guard let value, !(value is NSNull) else { return true }
        return value is [String: Any]
            || (value as? String).flatMap(jsonObject) is [String: Any]
    }

    /// `sharedKey`, `Shared Key` and `shared-key` as `shared_key`.
    private static func snakeCased(_ name: Substring) -> String {
        var out = ""
        var previous: Character = "_"
        for character in name {
            if character.isUppercase, previous.isLowercase || previous.isNumber { out += "_" }
            out += character == "-" || character == " " ? "_" : character.lowercased()
            previous = character
        }
        return out
    }

    /// Whether `key` holds the secret that another field of `dict` names: a changed field's two
    /// values, or the value of a `{"key": "wifi_password", "value": …}` pair. A name with a space
    /// in it is a title ("Bootstrap Token"), not a key.
    private static func isCredentialValue(_ key: String, in dict: [String: Any]) -> Bool {
        func names(_ field: String) -> String? {
            dict.first { $0.key.lowercased() == field }?.value as? String
        }
        switch key.lowercased() {
        case "old_value", "new_value":
            return names("field").map { isSensitiveLeafKey($0, holding: [dict[key]]) } ?? false
        case "value", "values":
            return ["key", "name", "field", "setting", "label", "type"].compactMap(names)
                .contains { !$0.contains(" ") && isSensitiveLeafKey($0, holding: [dict[key]]) }
        default:
            return false
        }
    }

    /// A change whose two sides read the same once masked is hidden whole: what differs is in the
    /// hidden part.
    private static func shownChange(path: String, old: String?, new: String?) -> Change {
        guard let old, let new, old == new else { return Change(path: path, old: old, new: new) }
        return Change(path: path, old: redactedPlaceholder, new: redactedPlaceholder)
    }

    /// `text` for the Summary, with the rules of the raw copy.
    private static func masked(_ text: String) -> String {
        redactingSecrets(in: text)?.0 as? String ?? text
    }

    // MARK: - Raw text redaction

    /// What Copy takes, and whether every folder and file that names something to hide could be
    /// read: the summary as shown, else `redactedRawText`. The summary and a payload that is
    /// JSON hide no linked or other workspace's name, so they are never short of one and Copy
    /// says nothing there.
    static func copyText(
        summary: Bool, groups: [Group], raw: String, profile: String?
    ) -> (text: String, listed: Bool) {
        let copied = LogRedactor.noticingGaps {
            summary ? plainText(groups) : redactedRawText(raw, profile: profile)
        }
        return (copied.value, copied.listed)
    }

    /// `text` (a raw `pro diff` payload) with the value of every credential-shaped key
    /// replaced, by the key rule the Summary view uses. jamf-cli puts each changed object in
    /// `old_value`/`new_value` as a JSON string, so those are read as JSON too; a value
    /// under a credential-shaped `field` is masked as well. JSON with nothing to mask comes
    /// back byte for byte. Text that is not JSON goes through `LogRedactor.redactedForSharing`
    /// (credential patterns, hosts, and `profile`'s tenant and environment IDs). Only that path
    /// hides linked and other workspaces' names.
    static func redactedRawText(
        _ text: String,
        profile: String?,
        scopeIDs: (String) -> [String] = { DiagnosticBundleService.scopeIDs(profile: $0) }
    ) -> String {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data),
              let (redacted, changed) = redactingSecrets(in: root)
        else {
            if isBrokenJSON(text), namesACredential(text) { return redactedPlaceholder }
            return LogRedactor.redactedForSharing(
                maskingCredentialText(text, beforeLogRules: true) ?? text, profile: profile,
                scopeIDs: scopeIDs)
        }
        guard changed else { return maskingRepeatedKeys(text) ?? text }
        // Failing to re-encode must not fall back to the unmasked text.
        guard let out = try? JSONSerialization.checkedData(
                withJSONObject: redacted,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let result = String(data: out, encoding: .utf8)
        else { return redactedPlaceholder }
        return result
    }

    private static func redactingSecrets(in value: Any) -> (Any, Bool)? {
        switch value {
        case let dict as [String: Any]:
            var out: [String: Any] = [:]
            var changed = false
            for (key, child) in dict {
                let mask = isSensitiveLeafKey(key, holding: [child])
                    || isCredentialValue(key, in: dict)
                if mask, !(child is NSNull) {
                    out[key] = redactedPlaceholder
                    changed = true
                } else if let (inner, innerChanged) = redactingSecrets(in: child) {
                    out[key] = inner
                    changed = changed || innerChanged
                } else {
                    out[key] = child
                }
            }
            return (out, changed)
        case let array as [Any]:
            let parts = array.map { redactingSecrets(in: $0) ?? ($0, false) }
            return (parts.map(\.0), parts.contains { $0.1 })
        case let string as String:
            return redactingEmbeddedJSON(string) ?? maskingCredentialText(string).map { ($0, true) }
        default:
            return nil
        }
    }

    /// A string that holds a JSON object or array, with its secrets masked and re-encoded; nil
    /// when there is nothing to mask or it is ordinary text. Broken JSON is replaced whole when
    /// it names a credential: where the value ends is a guess.
    private static func redactingEmbeddedJSON(_ string: String) -> (Any, Bool)? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") || trimmed.hasPrefix("[") else { return nil }
        guard let object = jsonObject(trimmed) else {
            return isBrokenJSON(string) && namesACredential(string)
                ? (redactedPlaceholder, true) : nil
        }
        guard let (inner, changed) = redactingSecrets(in: object), changed else {
            return maskingRepeatedKeys(string).map { ($0, true) } ?? (string, false)
        }
        guard let data = try? JSONSerialization.checkedData(
                withJSONObject: inner, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8)
        else { return (redactedPlaceholder, true) }
        return (text, true)
    }

    /// For text that does not parse: whether it is taken for JSON.
    private static func isBrokenJSON(_ text: String) -> Bool {
        text.range(
            of: #"^[\s]*(?:\{(?!\\)|\[(?!\w|\[ (?![\s]*[{\[])[^\r\n]* \]\]))"#,
            options: .regularExpression) != nil
    }

    /// Whether `text` has a credential-shaped key: quoted, before a `:` or `=`, or in a plist. An
    /// escaped character (`\\u0070`) can spell one, so it counts; an escaped line break ends one.
    private static func namesACredential(_ text: String) -> Bool {
        guard !text.contains(#"\u"#) else { return true }
        let text = RedactionScan.replacing(writtenLineEnd, in: text, withTemplate: "\n")
        // Not read to its end, so it counts.
        guard !text.hasSuffix(RedactionScan.unreadMark) else { return true }
        let ns = text as NSString
        let (matches, unread) = RedactionScan.matches(of: credentialNamePattern, in: text)
        return unread != nil || matches.contains { match in
            let quoted = match.range(at: 1)
            let name = quoted.location == NSNotFound ? match.range(at: 2) : quoted
            return isSensitiveLeafKey(ns.substring(with: name))
        }
    }

    /// Looks ahead at each quote, since broken text need not have them in pairs. A bare name is
    /// taken whole or not at all, so a long run is read once.
    static let credentialNamePattern = RedactionScan.compiled(
        #"(?=["']([^"'\\\r\n]{1,80})(?:\\{100})*+\\{0,99}+["']"#
            + #"(?![\s]*:[\s]*null[\s]*[,}\]]))"#
            + #"|(?<![A-Za-z0-9_.-])((?>[A-Za-z0-9_.-]+))(?>[\s]*)(?:[:=]|</key>)"#)

    static let writtenLineEnd = RedactionScan.compiled(#"(?<!\\)(?>[\\]+)[nrt]"#)

    /// Text that is not JSON (a profile payload, a script setting) with the value of each
    /// credential-shaped key masked, by the same key rule: `key: value` and `key = value` lines, a
    /// quoted key and what follows it, XML elements and plist `<key>…</key><string>…</string>`
    /// pairs. `null` stays. Private keys and a script's own forms (`scriptPatterns`) go too; nil
    /// when nothing was masked.
    private static func maskingCredentialText(
        _ text: String, beforeLogRules: Bool = false
    ) -> String? {
        // The plain names first, for themselves: a short name can take a line from them. Then the
        // keys: with a key's lines hidden, what stands behind it is on its name's line.
        var masked = MaskedText(text)
        mask(
            &masked, by: credentialTextPatterns, countsShortNames: false, countsWordsBehind: false)
        let keys = privateKeys(in: masked.original)
        masked.hideKeys(keys.parts)
        mask(&masked, by: credentialTextPatterns, countsWordsBehind: false)
        mask(&masked, by: scriptPatterns, isScript: true, countsWordsBehind: false)
        // Only now the names with a word behind them, so that none takes a line from the others.
        mask(&masked, by: credentialTextPatterns)
        mask(&masked, by: scriptPatterns + optionPattern, isScript: true)
        // Last, since a name in one of these can have a value that goes on behind it.
        masked.hide(keys.lineEnds)
        if beforeLogRules, masked.isChanged { keepWhatLogRulesFind(in: &masked) }
        return masked.isChanged ? masked.text : nil
    }

    /// Hides what the rules for logs find in the text as it came, or in what is left of it, and
    /// then find no more: a mark can take the name one of them needs. Each part hidden here can do
    /// so again, so it looks again, and after a few rounds hides all they ever found.
    private static func keepWhatLogRulesFind(in masked: inout MaskedText) {
        func places(_ parts: [NSRange]) -> IndexSet {
            parts.reduce(into: IndexSet()) { $0.insert(integersIn: Range($1) ?? 0..<0) }
        }
        // What starts in a hidden part whose end is known is hidden and would go on past that end.
        // Of that only what stands right behind the closing tags is the rule's.
        let closed = places(
            masked.closedParts.map { NSRange(location: $0.location, length: $0.length + 1) })
        let original = masked.original
        let found = LogRedactor.credentialParts(in: original as String)
        var wanted = places(
            found.unread + found.parts.joined().compactMap { part in
                guard closed.contains(part.location) else { return part }
                let tag = original.range(of: "</", options: .literal, range: part).location
                guard tag != NSNotFound else { return nil }
                let scan = RedactionScan.matches(
                    of: behindTags, in: original as String, options: .anchored,
                    range: NSRange(location: tag, length: NSMaxRange(part) - tag))
                return scan.unread == nil ? scan.found.first?.range(at: 1) : part
            })
        for _ in 0..<4 {
            let rules = LogRedactor.credentialParts(in: masked.text)
            let found = (rules.parts + [rules.unread]).reduce(into: IndexSet()) {
                var after = masked
                after.hide(inText: $1)
                $0.formUnion(places(after.hidden))
            }
            wanted.formUnion(found)
            let missing = wanted.subtracting(found)
            guard !missing.isEmpty else { return }
            masked.hide(missing.rangeView.map { NSRange($0) })
        }
        masked.hide(wanted.rangeView.map { NSRange($0) })
    }

    /// A text and which parts of it are hidden, by their places in the text as it came. A rule
    /// reads `text`, with a mark for each part, and `original`. It can add parts but not bring
    /// one back.
    private struct MaskedText {
        let original: NSString
        /// In order and apart from each other.
        private(set) var hidden: [NSRange] = []
        /// Where the hidden lines of a key end. That is no end of a value which starts in them.
        private var keyEnds: Set<Int> = []

        init(_ text: String) { original = text as NSString }

        var isChanged: Bool { !hidden.isEmpty }

        /// Front to back: replacing in place moves the rest of the text once per part.
        var text: String {
            var out = ""
            var end = 0
            for part in hidden {
                out += original.substring(
                    with: NSRange(location: end, length: part.location - end))
                out += redactedPlaceholder
                end = NSMaxRange(part)
            }
            return out + original.substring(from: end)
        }

        /// By places in `original`, in any order.
        mutating func hide(_ parts: [NSRange]) {
            var merged: [NSRange] = []
            for part in (hidden + parts).sorted(by: { $0.location < $1.location }) {
                if let last = merged.last, part.location < NSMaxRange(last) {
                    merged[merged.count - 1].length =
                        max(NSMaxRange(last), NSMaxRange(part)) - last.location
                } else {
                    merged.append(part)
                }
            }
            hidden = merged
        }

        /// The lines of private keys.
        mutating func hideKeys(_ parts: [NSRange]) {
            hide(parts)
            keyEnds.formUnion(parts.map(NSMaxRange))
        }

        /// The hidden parts whose end is known, in order: an address's password, before its `@`,
        /// and a tag's content, before its `</`, from the tag on when the part began before it.
        var closedParts: [NSRange] {
            hidden.compactMap { part in
                let end = NSMaxRange(part)
                guard !keyEnds.contains(end) else { return nil }
                let after = original.substring(
                    with: NSRange(location: end, length: min(2, original.length - end)))
                if after.hasPrefix("@") { return part }
                guard after == "</" else { return nil }
                let tag = original.range(of: "<", options: [.backwards, .literal], range: part)
                let start = tag.location == NSNotFound ? part.location : NSMaxRange(tag)
                return NSRange(location: start, length: end - start)
            }
        }

        /// By places in `text`, in order.
        mutating func hide(inText parts: [NSRange]) {
            let mark = (redactedPlaceholder as NSString).length
            var next = 0
            var shift = 0
            /// The place in `original`; for one inside a mark, an end of the part it stands for.
            func place(_ at: Int, isEnd: Bool) -> Int {
                while next < hidden.count, at >= hidden[next].location - shift + mark {
                    shift += hidden[next].length - mark
                    next += 1
                }
                guard next < hidden.count, at > hidden[next].location - shift else {
                    return at + shift
                }
                return isEnd ? NSMaxRange(hidden[next]) : hidden[next].location
            }
            hide(parts.map { part in
                let start = place(part.location, isEnd: false)
                return NSRange(
                    location: start, length: place(NSMaxRange(part), isEnd: true) - start)
            })
        }
    }

    /// Each rule reads the text as the rules before it left it, where a mark can stand for the tag
    /// or the name it looks for, and as it came. In the latter, what starts in a hidden part whose
    /// end is known is passed over: an open value would go on past that end.
    private static func mask(
        _ masked: inout MaskedText, by patterns: [NSRegularExpression?], isJSON: Bool = false,
        isScript: Bool = false, countsShortNames: Bool = true, countsWordsBehind: Bool = true
    ) {
        func values(
            of pattern: NSRegularExpression?, in text: String, outside closed: [NSRange] = [],
            rule: String
        ) -> [NSRange] {
            let ns = text as NSString
            var values: [NSRange] = []
            var next = 0
            let (matches, unread) = RedactionScan.matches(of: pattern, in: text, rule: rule)
            for match in matches {
                // With one group there is no name to judge: what stands there is a credential.
                let hasName = match.numberOfRanges > 2
                let found = match.range(at: hasName ? 2 : 1)
                while next < closed.count, NSMaxRange(closed[next]) <= found.location { next += 1 }
                if next < closed.count, closed[next].location <= found.location { continue }
                let start = valueStart(found, in: ns)
                let name = hasName ? ns.substring(with: match.range(at: 1)) : ""
                guard !hasName || isSensitiveLeafKey(
                    name, holding: [isJSON ? jsonValue(start) : start],
                    countsShortNames: countsShortNames, countsWordsBehind: countsWordsBehind)
                    || countsWordsBehind && isDottedCredential(name, holding: start)
                else { continue }
                if let last = values.last, found.location < NSMaxRange(last) {
                    let end = endOfValue(last, over: found, start, in: ns, isScript: isScript)
                    values[values.count - 1].length = end - last.location
                    continue
                }
                values.append(wholeValue(found, in: ns, isScript: isScript))
            }
            guard let unread else { return values }
            // What was not read goes on from the last value, or from inside it.
            let start = values.last.map { min($0.location, unread.location) } ?? unread.location
            return values.filter { $0.location < start }
                + [NSRange(location: start, length: ns.length - start)]
        }
        for (index, pattern) in patterns.enumerated() {
            let rule = "comparison \(index + 1) of \(patterns.count)"
            let first = masked.isChanged
                ? values(
                    of: pattern, in: masked.original as String, outside: masked.closedParts,
                    rule: rule)
                : []
            masked.hide(inText: values(of: pattern, in: masked.text, rule: rule))
            masked.hide(first)
        }
    }

    private static func wholeValue(
        _ found: NSRange, in text: NSString, isScript: Bool
    ) -> NSRange {
        throughContinuations(
            found.length > 0
                ? found : openEndedValue(at: found.location, in: text, isScript: isScript),
            in: text)
    }

    /// Where `value`, masked to the end of its line, ends with the one `found` in it.
    private static func endOfValue(
        _ value: NSRange, over found: NSRange, _ start: String, in text: NSString, isScript: Bool
    ) -> Int {
        let end = NSMaxRange(value)
        // Only an object or a list goes further.
        if !isScript, end < text.length, start.hasPrefix("{") || start.hasPrefix("[") {
            return text.length
        }
        // One that is on the next line, which the value it stands in does not hide.
        guard start.trimmingCharacters(in: .whitespaces) == "\\" else { return end }
        return max(end, NSMaxRange(wholeValue(found, in: text, isScript: isScript)))
    }

    /// `clientSecret.prod`: text can have the word behind a dot, where a path has its last name.
    private static func isDottedCredential(_ name: String, holding start: String) -> Bool {
        name.contains(".") && !isYesOrNo(start) && CredentialWords.haveWordBehind(
            in: snakeCased(Substring(name.replacingOccurrences(of: ".", with: "_"))),
            countsShortNames: false, isDotted: true)
    }

    /// What stands in each private key of `text`: up to its END, or for one that is cut off the
    /// lines that look like a key's. No pattern spans a key, so that its length does not matter.
    /// `lineEnds` is what follows, on its line, a key behind a cut-off one: the first one's lines
    /// can take the name of the second, and with it what tells that the rest is a secret.
    static func privateKeys(in text: NSString) -> (parts: [NSRange], lineEnds: [NSRange]) {
        let (marks, unread) = RedactionScan.matches(
            of: keyEnd == nil ? nil : keyBegin, in: text as String)
        var parts: [NSRange] = []
        var lineEnds: [NSRange] = []
        var isBehindCutOff = false
        // Kept, so that many keys on one line do not each look for its end.
        var hiddenTo = 0
        func add(_ start: Int, _ end: Int, isCutOff: Bool) {
            // A key that begins on a line hidden so far goes on with it.
            if isBehindCutOff || start <= hiddenTo, end >= hiddenTo {
                let stop = text.rangeOfCharacter(
                    from: Self.lineEnds, options: [],
                    range: NSRange(location: end, length: text.length - end)).location
                hiddenTo = stop == NSNotFound ? text.length : stop
                if hiddenTo > end {
                    lineEnds.append(NSRange(location: end, length: hiddenTo - end))
                }
            }
            if end > start { parts.append(NSRange(location: start, length: end - start)) }
            isBehindCutOff = isCutOff && end > start
        }
        for match in marks {
            let start = NSMaxRange(match.range)
            let mark = text.range(
                of: "-----", options: .literal,
                range: NSRange(location: start, length: text.length - start))
            let stop = mark.location == NSNotFound ? text.length : mark.location
            if stop > start, stop < text.length, stands(keyEnd, at: stop, in: text) {
                add(start, stop, isCutOff: false)
                continue
            }
            let lineEnd = text.rangeOfCharacter(
                from: Self.lineEnds, options: [],
                range: NSRange(location: start, length: stop - start)).location
            let last = lineEnd == NSNotFound ? stop : lineEnd
            let isBegun = hasKeyBody(from: start, to: last, in: text)
            var end = isBegun ? last : start
            if lineEnd != NSNotFound {
                // A script that only looks for the mark has more on its line, and so has a key
                // written line by line: there the next line has to have a key's length.
                let isOpen = text.substring(
                    with: NSRange(location: start, length: last - start))
                    .utf16.allSatisfy {
                        keyGaps.contains($0) || (isBegun && base64.contains($0))
                    }
                end = endOfKeyLines(
                    from: last, to: stop, in: text, first: isOpen ? (isBegun ? nil : 16) : 40)
                    ?? end
            }
            add(start, end, isCutOff: true)
        }
        if let unread { parts.append(unread) }
        return (parts, lineEnds)
    }

    /// Whether a key stands on the line of its BEGIN: right behind it, or after blanks and
    /// tabs and line ends written out or as character references, however many. A loop, since a
    /// pattern without a limit gives up on a long run.
    private static func hasKeyBody(from start: Int, to stop: Int, in text: NSString) -> Bool {
        var place = start
        while let next = endOfKeyGap(at: place, to: stop, in: text) { place = next }
        guard stop - place >= 40 else { return false }
        return (place..<place + 40).allSatisfy { base64.contains(text.character(at: $0)) }
    }

    /// Behind the blank, the written-out line end or the header at `place`, if one stands there.
    private static func endOfKeyGap(at place: Int, to stop: Int, in text: NSString) -> Int? {
        guard place < stop else { return nil }
        var next = place
        switch text.character(at: place) {
        case 0x20, 0x09:
            return place + 1
        case 0x5C:
            while next < stop, text.character(at: next) == 0x5C { next += 1 }
            return next < stop && writtenOut.contains(text.character(at: next)) ? next + 1 : nil
        case 0x26:
            let gap = text.range(
                of: "^&#(?:x0*[9AaDd]|0*(?:9|10|13));", options: .regularExpression,
                range: NSRange(location: place, length: min(8, stop - place)))
            return gap.location == NSNotFound ? nil : NSMaxRange(gap)
        default:
            let near = NSRange(location: place, length: min(10, stop - place))
            guard keyHeaders.contains(where: {
                text.range(of: $0, options: [.anchored, .literal], range: near).length > 0
            }) else { return nil }
            // To its line end, which is written out here.
            while next < stop, ![0x5C, 0x26].contains(text.character(at: next)) { next += 1 }
            return next
        }
    }

    /// Where the lines of base64 from `start` on end, quotes and backslashes around them aside.
    /// The first has at least `least` characters; `nil` is for a key that began before `start`.
    private static func endOfKeyLines(
        from start: Int, to stop: Int, in text: NSString, first least: Int?
    ) -> Int? {
        var end: Int?
        var least = least
        let body = text.substring(with: NSRange(location: start, length: stop - start))
        var place = start
        for line in body.components(separatedBy: lineEnds) {
            let units = Array(line.utf16)
            defer { place += units.count + 1 }
            let first = units.firstIndex { !keyEdges.contains($0) } ?? units.count
            let content = String(decoding: units[first...], as: UTF16.self)
            if content.isEmpty || keyHeaders.contains(where: content.hasPrefix) {
                continue
            }
            let run = units[first...].prefix { base64.contains($0) }
            // Behind a line with more than the mark a command can stand; a key starts like this.
            if least == 40, !content.hasPrefix("M"), !content.hasPrefix("b3Bl") { break }
            // A script's word can stand behind a key.
            guard run.count >= least ?? 16 || (least == nil && run.last == 0x3D) else { break }
            end = place + run.endIndex
            least = nil
            let isWhole = units[run.endIndex...].allSatisfy { keyEdges.contains($0) }
            guard run.last != 0x3D, isWhole || run.count >= 40 else { break }
        }
        return end
    }

    private static func stands(
        _ pattern: NSRegularExpression?, at place: Int, in text: NSString
    ) -> Bool {
        let near = NSRange(location: place, length: min(99, text.length - place))
        return pattern?.firstMatch(in: text as String, options: .anchored, range: near) != nil
    }

    /// Closing tags and what stands between them and the next tag. A `<` starts none when no `>`
    /// follows it within the part.
    static let behindTags = RedactionScan.compiled(
        #"(?>(?:</(?>[^<>\s]*)>){1,500})++((?>[^<]*)"#
            + #"(?>(?:<(?![/!?_A-Za-z](?>[^<>]*)>)(?>[^<]*)){1,500})*+)"#)
    static let keyBegin = RedactionScan.compiled(
        "-----BEGIN [A-Z ]{0,40}PRIVATE KEY(?: BLOCK)?-----")
    static let keyEnd = RedactionScan.compiled("-----END [A-Z ]{0,40}PRIV")
    /// PEM's and PGP's, which can stand between the mark and the key.
    private static let keyHeaders = ["Proc-Type:", "DEK-Info:", "Version:", "Comment:"]
    private static let keyGaps = Set(" \t\\".utf16)
    /// The letters that a backslash makes a tab or a line end.
    private static let writtenOut = Set("nrt".utf16)
    private static let keyEdges = Set(" \t\\\"'".utf16)
    private static let base64 = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=".utf16)

    /// For JSON in which the parse found nothing to mask: it keeps one of two equal keys, and the
    /// text as it came holds both. Only a key counts, not the words of a string.
    private static func maskingRepeatedKeys(_ text: String) -> String? {
        var masked = MaskedText(text)
        mask(
            &masked, by: repeatedKeyPatterns, isJSON: true, countsShortNames: false,
            countsWordsBehind: false)
        mask(&masked, by: repeatedKeyPatterns, isJSON: true, countsWordsBehind: false)
        mask(&masked, by: repeatedKeyPatterns, isJSON: true)
        return masked.isChanged ? masked.text : nil
    }

    /// Enough of a value in text to tell a yes or no: the match, or the rest of its line for a
    /// quoted key. One that is longer ends in a mark, so that it is not taken for its start.
    private static func valueStart(_ found: NSRange, in text: NSString) -> String {
        let limit = 40
        let length = found.length > 0 ? found.length : text.length - found.location
        let start = text.substring(
            with: NSRange(location: found.location, length: min(limit, length)))
        if found.length == 0, let end = start.rangeOfCharacter(from: lineEnds) {
            return String(start[..<end.lowerBound])
        }
        return length > limit ? start + "…" : start
    }

    /// The same where the text around it parses, so that a comma or a brace does end the value
    /// and the names in an object are judged on their own.
    private static func jsonValue(_ start: String) -> Any {
        if start.hasPrefix("{") { return [String: Any]() }
        return start.range(
            of: #"^(?:true|false|"\s*(?:true|false|yes|no)\s*")\s*[,}\]]"#,
            options: [.regularExpression, .caseInsensitive]) != nil ? true : start
    }

    static let repeatedKeyPatterns = [
        #"<key>[\s]*([A-Za-z0-9_.-]+)[\s]*</key>[\s]*<string>([^<]+)</string>"#,
        #"(?<!\\)"([^"\\\r\n]{1,80})"[\s]*:[\s]*(?!null[\s]*[,}\]])()(?=\S)"#
    ].map { RedactionScan.compiled($0) }

    /// The value of a quoted key that starts at `location`: the rest of its line, or of the text
    /// when it opens an object or a list, whose end is a guess.
    private static func openEndedValue(
        at location: Int, in text: NSString, isScript: Bool
    ) -> NSRange {
        let rest = NSRange(location: location, length: text.length - location)
        let first = text.substring(with: NSRange(location: location, length: 1))
        guard isScript || (first != "{" && first != "[") else { return rest }
        let stop = text.rangeOfCharacter(from: lineEnds, options: [], range: rest)
        return stop.location == NSNotFound
            ? rest : NSRange(location: location, length: stop.location - location)
    }

    /// A masked part that is nothing but the backslash at its line's end goes on through the next.
    private static func throughContinuations(_ range: NSRange, in text: NSString) -> NSRange {
        var range = range
        var part = range
        while part.length > 0, NSMaxRange(range) < text.length,
              text.substring(with: part).trimmingCharacters(in: .whitespaces) == "\\" {
            let isCRLF = NSMaxRange(range) + 1 < text.length
                && text.substring(with: NSRange(location: NSMaxRange(range), length: 2)) == "\r\n"
            let line = NSMaxRange(range) + (isCRLF ? 2 : 1)
            guard isCRLF || [0x0A, 0x0D].contains(text.character(at: line - 1)) else { break }
            let stop = text.rangeOfCharacter(
                from: lineEnds, options: [],
                range: NSRange(location: line, length: text.length - line))
            let end = stop.location == NSNotFound ? text.length : stop.location
            part = NSRange(location: line, length: end - line)
            range.length = end - range.location
        }
        return range
    }

    /// Only these end a value. The other line separators, which `.newlines` and `$` know as well,
    /// can stand inside one.
    private static let lineEnds = CharacterSet(charactersIn: "\r\n")

    static let credentialTextPatterns = [
        #"<key>[\s]*([A-Za-z0-9_.-]+)[\s]*</key>[\s]*<string>([^<]+)</string>"#,
        #"<([A-Za-z0-9_.-]+)>([^<]+)</"#,
        // A quoted key anywhere, before the line rule takes a `{` for its value. The value is left
        // to `openEndedValue`, so that the next key on the line is seen too.
        #"["']([^"'\\\r\n]{1,80})(?:\\{100})*+\\{0,99}+["'][\s]*:"#
            + #"[\s]*(?!null[\s]*(?:[,}\]]|$))()(?=\S)"#,
        // `null` is no secret, but what follows it on the line may be.
        #"(?m)^(?>[ \t]*)(?:[-*#$+>](?>[ \t]*))?["']?([A-Za-z0-9_.-]+)["']?[ \t]*[:=][ \t]*"#
            + #"(?!null[ \t,}\]]*(?:[\r\n]|\z))(\S[^\r\n]*)$"#,
    ].map { RedactionScan.compiled($0, .caseInsensitive) }

    /// Scripts, where a name need not come first on its line. The value is left to
    /// `openEndedValue`, but for a pattern that says where it ends. One with a single group has no
    /// name to judge: the `user:password` of an address or a request. A name is read a hundred
    /// characters at a time, so that its length does not matter.
    static let scriptPatterns = [
        #"//[^\s/@:"']{0,80}+:([^\s/"']{1,200})@"#,
        #"(?<![A-Za-z0-9_.-])(?=[A-Za-z0-9_.-])((?:[A-Za-z0-9_.-]{100})*+[A-Za-z0-9_.-]{0,99}+)"#
            + #"["'\]]{0,3}+(?>[ \t]*)\+?="#
            // A test for an empty value holds none.
            + #"(?!=?(?>[ \t]*)(?:""|'')(?:[\s;\])]|\z))(?>[ \t]*)()(?=\S)"#,
        #"\$\{(?=[A-Za-z0-9_])((?:[A-Za-z0-9_]{100})*+[A-Za-z0-9_]{0,99}+):?[-=]()"#
            + #"(?=[^}\s])"#,
        #"(?<!\S)--?(?!-|no-)(?=[A-Za-z0-9])((?:[A-Za-z0-9-]{100})*+"#
            + #"[A-Za-z0-9-]{0,99}+)(?>[ \t]+)()"#
            + #"(?=[^\s-]|-[^\sA-Za-z-])"#,
        #"(?<!\S)(?:-pass(?:in|out)|--oauth2-bearer)(?>[ \t]+)()(?=\S)"#,
        #"(?<![A-Za-z0-9-])(?:-[A-Za-z]{0,9}(?-i:H)|--(?:proxy-)?header)(?>[ \t=]*)\\?["']?"#
            + #"(?=[A-Za-z0-9-])((?:[A-Za-z0-9-]{100})*+[A-Za-z0-9-]{0,99}+)"#
            + #"(?>[ \t]*):(?>[ \t]*)()(?=\S)"#,
        // The same behind other text, with a gap or a short name: a long run is read once.
        #"(?:-H|--header)(?=[ \t="']|[A-Za-z0-9-]{1,40}+(?>[ \t]*):)(?>[ \t=]*)["']?"#
            + #"((?>[A-Za-z0-9-]+))(?>[ \t]*):(?>[ \t]*)()(?=\S)"#,
        #"(?<![A-Za-z0-9_])(authorization)["']?(?>[ \t]*)[:=](?>[ \t]*)()(?=\S)"#,
        #"(?<![^\s"'(])(?:-[sSfLkgiv]{0,6}u(?>[ \t]*)|(?:--user|--proxy-user)(?:(?>[ \t]+)|=))"#
            + #"(?!(?>[\d]+):(?>[\d]+)(?!\S))(?:"(?!\+)[^"\r\n:]{1,80}+|'(?!\+)[^'\r\n:]{1,80}+"#
            + #"|[^\s"':+][^\s"':]{0,80}+):(?!/)()(?=\S)"#,
    ].map { RedactionScan.compiled($0, .caseInsensitive) }

    /// `--db_password x`.
    static let optionPattern = [
        #"(?<!\S)--?(?!-|no-)(?=[A-Za-z0-9])((?:[A-Za-z0-9_-]{100})*+"#
            + #"[A-Za-z0-9_-]{0,99}+)(?>[ \t]+)()(?=[^\s-]|-[^\sA-Za-z-])"#
    ].map { RedactionScan.compiled($0, .caseInsensitive) }

    /// Elements of `lhs` not matched by `rhs`, preserving duplicates.
    private static func multisetSubtract(_ lhs: [String], _ rhs: [String]) -> [String] {
        var remaining: [String: Int] = [:]
        for item in rhs { remaining[item, default: 0] += 1 }
        var result: [String] = []
        for item in lhs {
            if let count = remaining[item], count > 0 {
                remaining[item] = count - 1
            } else {
                result.append(item)
            }
        }
        return result
    }

    /// "4: 26.139.0720.0007, 26.134.0713.0007, 26.134.0713.0004 …"
    private static func summarize(
        _ picked: [String], from source: [Any], canon: [String]
    ) -> String {
        let labels = picked.prefix(3).map { needle -> String in
            guard let index = canon.firstIndex(of: needle) else { return needle }
            return label(source[index])
        }
        let ellipsis = picked.count > 3 ? " …" : ""
        return "\(picked.count): \(labels.joined(separator: ", "))\(ellipsis)"
    }

    /// Stable serialization used for multiset membership.
    private static func canonical(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.checkedData(
                  withJSONObject: [value], options: [.sortedKeys]
              ),
              let text = String(data: data, encoding: .utf8) else {
            return String(describing: value)
        }
        return text
    }

    /// Short human label for a value: prefer an identifying scalar field when
    /// the value is an object, so an added array element reads as a version or
    /// a name rather than a wall of JSON.
    private static func label(_ value: Any) -> String { masked(rawLabel(value)) }

    private static func rawLabel(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let dict = value as? [String: Any] {
            for key in ["software_version", "version", "name", "displayName", "id"] {
                if let found = dict[key], !(found is [String: Any]), !(found is [Any]) {
                    return rawLabel(found)
                }
            }
            // Masked before it is cut: the rest of it may name what a value is.
            return String(canonical(redactingSecrets(in: dict)?.0 ?? dict).prefix(60))
        }
        if let array = value as? [Any] { return "\(array.count) item(s)" }
        if let number = value as? NSNumber {
            // Bools bridge to NSNumber; render them as true/false, not 1/0.
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        return String(describing: value)
    }

    // MARK: - Grouping

    /// Collapse objects into cards, in two tiers.
    ///
    /// Tier 1 merges objects whose leaf changes are byte-identical — the common
    /// case when a fleet-wide counter moves, so fifty apps read as one line.
    ///
    /// Tier 2 then merges the CARDS that touched the same field but landed on
    /// different values. Without it, six patch titles that each gained a
    /// different version rendered as six near-identical cards; now they are one
    /// card with six lines. Ordered by descending object count so the widest
    /// change reads first.
    static func group(_ items: [Item]) -> [Group] {
        let tier1 = groupByIdenticalChange(items)
        return mergeByField(tier1).sorted { $0.names.count > $1.names.count }
    }

    private static func groupByIdenticalChange(_ items: [Item]) -> [Group] {
        var order: [String] = []
        var buckets: [String: [Item]] = [:]
        for item in items {
            let key = signature(item)
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(item)
        }
        return order.compactMap { key -> Group? in
            guard let members = buckets[key], let first = members.first else { return nil }
            return Group(
                resource: first.resource,
                change: first.change,
                changes: first.changes,
                variants: [],
                names: members.map(\.name).sorted(),
                truncated: first.truncated,
                opaque: first.opaque,
                fields: first.changes.map(\.path)
            )
        }
    }

    /// Merge tier-1 groups that share (resource, change, field paths). A bucket
    /// of one is passed through untouched, so a group whose members really do
    /// share a value keeps rendering as "N objects, one change".
    private static func mergeByField(_ groups: [Group]) -> [Group] {
        var order: [String] = []
        var buckets: [String: [Group]] = [:]
        for group in groups {
            let fieldList = group.fields.joined(separator: "\u{1E}")
            let key = "\(group.resource)\u{1D}\(group.change)\u{1D}\(fieldList)"
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(group)
        }
        return order.compactMap { key -> Group? in
            guard let bucket = buckets[key], let first = bucket.first else { return nil }
            guard bucket.count > 1 else { return first }
            return Group(
                resource: first.resource,
                change: first.change,
                changes: [],
                variants: bucket.map { Variant(names: $0.names, changes: $0.changes) },
                names: bucket.flatMap(\.names).sorted(),
                truncated: bucket.contains { $0.truncated },
                opaque: bucket.allSatisfy { $0.opaque },
                fields: first.fields
            )
        }
    }

    private static func signature(_ item: Item) -> String {
        let body = item.changes
            .map { "\($0.path)\u{1F}\($0.old ?? "")\u{1F}\($0.new ?? "")" }
            .joined(separator: "\u{1E}")
        return "\(item.resource)\u{1D}\(item.change)\u{1D}\(body)"
    }

    /// One-line headline for the whole diff, e.g. "10 changes across 2 resources".
    static func headline(_ items: [Item]) -> String {
        guard !items.isEmpty else { return "No differences" }
        let resources = Set(items.map(\.resource)).count
        let objects = items.count == 1 ? "1 object" : "\(items.count) objects"
        let scope = resources == 1 ? "1 resource" : "\(resources) resources"
        return "\(objects) changed across \(scope)"
    }

    /// Plain-text rendering of the collapsed diff, for the Copy button.
    static func plainText(_ groups: [Group]) -> String {
        groups.map { group in
            var lines = ["\(group.resource) · \(group.change) · \(group.names.count) object(s)"]
            for change in group.changes {
                lines.append("    \(describe(change))")
            }
            for variant in group.variants {
                let detail = variant.changes.map(describe).joined(separator: "; ")
                lines.append("    \(variant.names.joined(separator: ", ")): \(detail)")
            }
            if group.truncated { lines.append("    … more changes not shown") }
            if group.changes.isEmpty && group.variants.isEmpty {
                lines.append("    objects: \(group.names.joined(separator: ", "))")
            } else if group.variants.isEmpty {
                lines.append("    objects: \(group.names.joined(separator: ", "))")
            }
            return lines.joined(separator: "\n")
        }
        .joined(separator: "\n\n")
    }

    /// The field name to print before a variant's before → after pair. A card whose members
    /// touched one field already names it in its subheading, so the pair stands alone; with
    /// several fields each pair needs its own, or "333; 667" cannot be told apart.
    static func fieldLabel(for change: Change, among fields: [String]) -> String? {
        guard fields.count > 1 else { return nil }
        return change.path.isEmpty ? "(value)" : change.path
    }

    private static func describe(_ change: Change) -> String {
        let path = change.path.isEmpty ? "(value)" : change.path
        return "\(path): \(change.old ?? "—") → \(change.new ?? "—")"
    }
}
