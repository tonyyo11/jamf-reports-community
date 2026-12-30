import Foundation

/// How the Config screen reads each key of the blocks it writes, and what of a block it did not read.
extension ConfigService {
    static let listBlocks: Set<String> = ["security_agents", "custom_eas"]

    /// How the screen reads a key, so what it cannot read there.
    enum Field {
        case text, flag
        /// Any single value: text that is not a number stays as typed (`setWholeNumbers`).
        case number
        /// A whole number. Other text would be dropped by a save (`optionalInt`).
        case wholeNumber
        case list
        /// One word or a list of words, read together.
        case words
        /// A list of settings.
        case mappings
        /// A switch that takes yes, on and 1 too (`WorkspacePaths.optIn`).
        case optIn
        case attributeType
    }

    typealias NamedField = (key: String, field: Field)

    static let blockFields: [String: [NamedField]] = [
        "thresholds": [
            ("stale_device_days", .number), ("checkin_overdue_days", .number),
            ("warning_disk_percent", .number), ("critical_disk_percent", .number),
            ("cert_warning_days", .number), ("profile_error_warning", .number),
            ("deployment_failure_warning_percent", .number),
            ("deployment_failure_critical_percent", .number),
            ("stale_basis", .words), ("contact_gap_days", .number)
        ],
        "compliance": [
            ("enabled", .flag), ("baseline_label", .text), ("failures_count_column", .text),
            ("failures_list_column", .text), ("framework", .text), ("baselines", .mappings)
        ],
        "platform": [("compliance_benchmarks", .list)],
        "output": [
            ("output_dir", .text), ("archive_dir", .text), ("file_prefix", .text),
            ("timestamp_outputs", .flag), ("archive_enabled", .flag),
            ("keep_latest_runs", .number), ("latest_copy", .flag), ("csv_folder", .flag),
            ("timestamp_authority", .text), ("allow_absolute_paths", .optIn)
        ],
        "jamf_cli": [
            ("use_cached_data", .flag), ("require_manifest", .flag), ("collect_skip", .list),
            ("collect_opt_in", .list), ("data_dir", .text), ("profile", .text),
            ("max_cache_age_hours", .number), ("keep_account_names", .flag),
            ("run_budget_minutes", .number), ("scan_budget_minutes", .number)
        ],
        "branding": [("org_name", .text), ("logo_path", .text), ("accent_color", .text)],
        "devices": [("exclude_unmanaged", .flag)]
    ]

    /// The keys an Extension Attribute of each type uses besides its name, column and type; a save
    /// removes the others.
    static let attributeFields: [String: [NamedField]] = [
        "boolean": [("true_value", .text)],
        "percentage": [("warning_threshold", .wholeNumber), ("critical_threshold", .wholeNumber)],
        "version": [("current_versions", .list)],
        "text": [],
        "date": [("warning_days", .wholeNumber)]
    ]

    static func entryFields(
        _ block: String, _ entry: YAMLCodec.YAMLMapping?
    ) -> [NamedField] {
        guard block == "custom_eas" else {
            return [("name", .text), ("column", .text), ("connected_value", .text)]
        }
        let type = entry?.value(for: "type")?.stringValue ?? ""
        return [("name", .text), ("column", .text), ("type", .attributeType)]
            + (attributeFields[type] ?? [])
    }

    /// Where an unread value sits in its block; no part set means the whole block.
    struct UnreadPath: Hashable {
        var entry: Int?
        var key: String?
        var item: Int?

        /// `custom_eas[1].type`. A key the app does not know is text from the file.
        func text(in block: String) -> String {
            block + (entry.map { "[\($0)]" } ?? "")
                + (key.map { "." + ConfigSchema.displayText($0) } ?? "")
                + (item.map { "[\($0)]" } ?? "")
        }
    }

    /// What the app did not read of one block.
    struct Unread {
        /// Named, each with the line it stands on.
        var paths: [UnreadPath: Int] = [:]
        /// Not read whole, so shown as their defaults, with their keys as the reader took them.
        var cleared: Set<UnreadPath> = []
        /// Lines no key names, counted from 1.
        var runs: [(lines: ClosedRange<Int>, from: String?)] = []

        var isEmpty: Bool { paths.isEmpty && runs.isEmpty }
        static let whole = Unread(paths: [UnreadPath(): 1])
        var isWhole: Bool { paths[UnreadPath()] != nil }

        mutating func add(line: Int, from: String? = nil, joining: Bool = false) {
            if let last = runs.last, joining || last.lines.upperBound + 1 == line {
                runs[runs.count - 1].lines =
                    last.lines.lowerBound...max(line, last.lines.upperBound)
            } else {
                runs.append((line...line, from))
            }
        }
    }

    /// The values of `block` that are not what their key takes.
    static func unreadValues(
        _ block: String, _ value: YAMLCodec.YAMLValue
    ) -> [UnreadPath] {
        if let mapping = value.mapping {
            return unreadValues(in: mapping, fields: blockFields[block] ?? [], entry: nil)
        }
        return (value.sequence ?? []).enumerated().flatMap { offset, entry -> [UnreadPath] in
            if entry == .scalar(.null) { return [] }
            guard let mapping = entry.mapping else { return [UnreadPath(entry: offset)] }
            return unreadValues(in: mapping, fields: entryFields(block, mapping), entry: offset)
        }
    }

    /// `paths` by entry, then as the screen lists the keys, then as typed.
    static func inFieldOrder(
        _ block: String, _ paths: [UnreadPath: Int]
    ) -> [UnreadPath] {
        let names = listBlocks.contains(block)
            ? entryFields(block, nil).map(\.key) + attributeFields.values.flatMap { $0 }.map(\.key)
                .sorted()
            : (blockFields[block] ?? []).map(\.key)
        func rank(_ path: UnreadPath) -> [Int] {
            let place = path.key.map { names.firstIndex(of: $0) ?? names.count } ?? -1
            return [path.entry ?? -1, place, paths[path] ?? 0, path.item ?? -1]
        }
        return paths.keys.sorted {
            let (left, right) = (rank($0), rank($1))
            // Two keys the app does not know can stand on one line only in a flow mapping.
            return left == right ? ($0.key ?? "") < ($1.key ?? "")
                : left.lexicographicallyPrecedes(right)
        }
    }

    static func unreadValues(
        in mapping: YAMLCodec.YAMLMapping, fields: [NamedField], entry: Int?
    ) -> [UnreadPath] {
        fields.flatMap { key, field -> [UnreadPath] in
            let path = UnreadPath(entry: entry, key: key)
            let value = mapping.value(for: key) ?? .scalar(.null)
            if case .list = field, let items = value.sequence {
                return items.indices.filter { items[$0].stringValue == nil }
                    .map { UnreadPath(entry: entry, key: key, item: $0) }
            }
            if case .attributeType = field {
                return value.stringValue.map { attributeFields[$0] != nil } == true ? [] : [path]
            }
            return reads(value, as: field) ? [] : [path]
        }
    }

    static func reads(_ value: YAMLCodec.YAMLValue, as field: Field) -> Bool {
        if value == .scalar(.null) { return true }
        switch field {
        case .text, .number: return value.stringValue != nil
        case .flag: return value.boolValue != nil
        case .wholeNumber: return value.stringValue.map(isBlankOrWholeNumber) ?? false
        case .words: return value.stringValue != nil
            || value.sequence?.allSatisfy { $0.stringValue != nil } == true
        case .mappings: return value.sequence?.allSatisfy { $0.mapping != nil } == true
        case .optIn:
            return value.boolValue != nil
                || ["yes", "no", "on", "off", "1", "0"]
                    .contains(value.stringValue?.lowercased() ?? "")
        case .list, .attributeType: return false
        }
    }

    static func isBlankOrWholeNumber(_ text: String) -> Bool {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty || Int(typed) != nil
    }
}
