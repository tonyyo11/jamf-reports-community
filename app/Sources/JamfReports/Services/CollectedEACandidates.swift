import Foundation

/// One Extension Attribute jamf-cli already collected, offered for adoption into `config.yaml`.
/// Carries values only — never the device a value came from.
struct CollectedEACandidate: Identifiable, Sendable, Equatable {
    let name: String
    /// Rows with a value in the newest `ea-results`.
    let valueCount: Int
    let distinctValueCount: Int
    /// One of `boolean|date|percentage|version|text`.
    let type: String
    /// The most common value (ties: alphabetical): the default `true_value` and connected value.
    let sampleValue: String
    /// The first values seen, capped at `CollectedEACandidates.sampleCap`, for the parse check.
    let sampleValues: [String]
    /// Defined in Jamf Pro, but `ea-results` holds no value for it.
    var hasNoValues: Bool { valueCount == 0 }
    /// Already a `custom_eas` or `security_agents` column.
    let alreadyTracked: Bool
    var id: String { name }

    /// `column` is the EA name: `ea-results` rows are keyed by it.
    var proposal: ProposedEA {
        ProposedEA(name: name, column: name, type: type, sampleValue: sampleValue)
    }
}

/// What `CollectedEACandidates.load` found, and the kinds whose newest file is there but could
/// not be read, so a list missing names is not taken for a fleet that collected none.
struct CollectedEARead: Sendable {
    var candidates: [CollectedEACandidate]
    var unreadable: [String]
    /// The newest `ea-results` file was cut short: its rows are the part that could be salvaged.
    var valuesSalvaged = false

    /// A candidate with no value may have one in the part of the file that is missing.
    var valuesIncomplete: Bool {
        unreadable.contains(CollectedEACandidates.valuesKind) || valuesSalvaged
    }

    /// What the walkthrough says about the files it could not read whole; nil when all read.
    var warning: String? {
        let values = unreadable.contains(CollectedEACandidates.valuesKind)
        let definitions = unreadable.contains(CollectedEACandidates.definitionsKind)
        if values && definitions {
            return L("The collected values and the Extension Attribute definitions could not be read.")
        }
        var sentences: [String] = []
        if values {
            sentences.append(L("The collected values file could not be read, so no values are shown."))
        } else if valuesSalvaged {
            sentences.append(L("The newest collected values file was cut short, so the list may be missing Extension Attributes and values."))
        }
        if definitions {
            sentences.append(L("The Extension Attribute definitions could not be read, so types are guessed from the values and any Extension Attribute with no values is left out."))
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// The caption of an Extension Attribute that has no value in the list. "Defined in Jamf
    /// Pro" is only said when the definitions were read: without them the row came from the
    /// values file alone.
    var noValuesNote: String {
        switch (unreadable.contains(CollectedEACandidates.definitionsKind), valuesIncomplete) {
        case (false, true): L("Defined in Jamf Pro; no values could be read")
        case (false, false): L("Defined in Jamf Pro; no values collected yet")
        case (true, true): L("No values could be read")
        case (true, false): L("No values collected yet")
        }
    }
}

/// What the collected-EA walkthrough shows for a read: the candidates still to adopt, the note
/// under each one with no value, the rows preselected, and the notice for a file not read whole.
struct CollectedEASheetState {
    var proposals: [ProposedEA]
    /// Proposal id → values for the dry-run parse check.
    var valueSamples: [String: [String]]
    /// Proposal id → caption for a collected EA that has no values.
    var rowNotes: [String: String]
    var selected: Set<String>
    var alreadyTracked: Int
    var warning: String?
}

extension CollectedEARead {
    /// Both kinds named unreadable: the workspace's data folder was refused, so nothing could be
    /// read, which is not a fleet that collected none.
    static var noDataFolder: CollectedEARead {
        CollectedEARead(
            candidates: [],
            unreadable: [CollectedEACandidates.valuesKind, CollectedEACandidates.definitionsKind])
    }

    var sheetState: CollectedEASheetState {
        let open = candidates.filter { !$0.alreadyTracked }
        return CollectedEASheetState(
            proposals: open.map(\.proposal),
            valueSamples: Dictionary(uniqueKeysWithValues: open.map { ($0.id, $0.sampleValues) }),
            rowNotes: Dictionary(uniqueKeysWithValues: open.filter(\.hasNoValues).map {
                ($0.id, noValuesNote)
            }),
            // A value-less one has nothing to parse, and free text has no type to adopt.
            selected: Set(open.filter { !$0.hasNoValues && $0.type != "text" }.map(\.id)),
            alreadyTracked: candidates.count - open.count,
            warning: warning)
    }
}

enum CollectedEACandidates {
    static let sampleCap = 50
    static let valuesKind = "ea-results"
    static let definitionsKind = "computer-extension-attributes"

    /// The walkthrough's whole read: the workspace's data folder (`.noDataFolder` when the path
    /// rules refuse it), the columns config.yaml already tracks, then the files. Both reads
    /// touch the workspace folder, so the sheet runs this off the main actor.
    static func load(profile: String) -> CollectedEARead {
        guard let dir = WorkspacePaths.dataDirOrLog(for: profile, category: .collect) else {
            return .noDataFolder
        }
        return load(dataDir: dir, tracked: trackedColumns(profile: profile))
    }

    /// Columns `config.yaml` already tracks as custom EAs or security agents; none when it does
    /// not load, which the adopt step then refuses on its own read.
    static func trackedColumns(profile: String) -> Set<String> {
        guard let state = try? ConfigService.load(profile: profile).state else { return [] }
        return Set(state.customEAs.map(\.column) + state.securityAgents.map(\.column))
    }

    /// Candidates from the newest `ea-results` and `computer-extension-attributes` snapshots of
    /// `dataDir`, flagged against the columns `config.yaml` already tracks. A kind with no file
    /// is absent; a kind whose file cannot be read or decoded is named in `unreadable`, and an
    /// `ea-results` file read only in part (`EAResultRow.isSalvageReason`) is `valuesSalvaged`.
    static func load(dataDir: URL, tracked: Set<String>) -> CollectedEARead {
        var unreadable: [String] = []
        var salvaged = false
        func read<T>(_ kind: String, decode: (Data) -> T?) -> T? {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            // A linked folder, or a newest entry that is not a regular file, is there and
            // cannot be read: the seam every reader that claims "none collected" asks first.
            if FileManager.isUnreadableSnapshotFolder(folder) {
                unreadable.append(kind)
                return nil
            }
            guard let file = FileManager.newestJSONFile(in: folder) else { return nil }
            if let data = BoundedFile.readLogged(file, inside: dataDir) {
                // jamf-cli writes `null` for an empty list (as `ChangeLogFacts.lookup` reads it):
                // a tenant with none defined has nothing collected, which is not unreadable.
                if String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) == "null" { return nil }
                if let value = decode(data) { return value }
                AppLogger.event(.collect, .error, "\(kind): newest snapshot could not be decoded")
            }
            unreadable.append(kind)
            return nil
        }
        let rows = read(valuesKind) { data -> [EAResultRow]? in
            let decoded = EAResultRow.decodeSnapshot(data)
            salvaged = EAResultRow.isSalvageReason(decoded.reason)
            return decoded.rows
        } ?? []
        let definitions = read(definitionsKind) {
            try? JSONDecoder().decode([ExtensionAttribute].self, from: $0.nullAsEmptyList)
        } ?? []
        return CollectedEARead(
            candidates: build(rows: rows, definitions: definitions, tracked: tracked),
            unreadable: unreadable, valuesSalvaged: salvaged)
    }

    static func build(
        rows: [EAResultRow], definitions: [ExtensionAttribute], tracked: Set<String>
    ) -> [CollectedEACandidate] {
        var counts: [String: [String: Int]] = [:]
        var firstSeen: [String: [String]] = [:]
        for row in rows {
            guard let name = row.eaName, !name.isEmpty else { continue }
            if counts[name] == nil { counts[name] = [:] }
            let raw = row.value?.stringValue ?? ""
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            counts[name, default: [:]][value, default: 0] += 1
            if firstSeen[name, default: []].count < sampleCap {
                firstSeen[name, default: []].append(value)
            }
        }
        // First definition wins: display names are not unique.
        var dataTypes: [String: String] = [:]
        for def in definitions {
            guard let name = def.name, !name.isEmpty else { continue }
            if dataTypes[name] == nil { dataTypes[name] = (def.dataType ?? "").uppercased() }
            if counts[name] == nil { counts[name] = [:] }
        }
        let trackedLower = Set(tracked.map { $0.lowercased() })
        return counts.map { name, valueCounts in
            let top = valueCounts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? ""
            let samples = firstSeen[name] ?? []
            let type = guessType(
                dataType: dataTypes[name] ?? "", values: Array(valueCounts.keys),
                top: top, samples: samples)
            return CollectedEACandidate(
                name: name,
                valueCount: valueCounts.values.reduce(0, +),
                distinctValueCount: valueCounts.count,
                type: type,
                sampleValue: top,
                sampleValues: samples,
                alreadyTracked: trackedLower.contains(name.lowercased()))
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Jamf's own data type decides a date; an integer is a percentage only when every value
    /// fits 0-100; a string goes through the CSV guess over the values alone (the name would
    /// misread "Enrolled Via DEP" as a date).
    private static func guessType(
        dataType: String, values: [String], top: String, samples: [String]
    ) -> String {
        if dataType == "DATE" { return "date" }
        if values.isEmpty { return "text" }
        if dataType == "INTEGER" {
            let fits = values.allSatisfy { Double($0).map { (0...100).contains($0) } ?? false }
            return fits ? "percentage" : "text"
        }
        return EATypeGuess.guess(header: "", sampleValue: top, samples: samples)
    }
}
