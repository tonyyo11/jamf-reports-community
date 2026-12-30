import Foundation

/// Reads Extension Attribute results and definitions from the workspace's
/// jamf-cli data directory and prepares them for the `ExtensionAttributesView`.
/// Surfaces EA coverage gaps and value distributions to help admins understand
/// which EAs are actually populating data across the fleet.
///
/// Aggregates are pre-computed at decode time: the raw `[EAResultRow]` array
/// (which can reach tens of thousands of rows on large fleets — 600 devices ×
/// 90 EAs = 54k rows) is consumed in a single streaming pass and dropped
/// before the `Snapshot` is returned. The view holds only bounded aggregates:
/// one `Coverage` per EA, and a `ValueDistribution` whose `top` is capped at
/// `topValueLimit` plus an `otherCount` tail bucket.
struct ExtensionAttributeService: Sendable {

    /// Maximum number of distinct values kept per EA in the value
    /// distribution. Excess values are aggregated into `otherCount`.
    static let topValueLimit = 20

    /// Everything the ExtensionAttributesView needs from EA results and definitions.
    struct Snapshot: Sendable, Equatable {
        let definitions: [ExtensionAttribute]
        let coverage: [Coverage]
        let totalDevices: Int
        /// Total number of raw EA result rows that were decoded. Useful for
        /// the view to show "Top values shown per EA; full data in reports."
        let totalRowCount: Int
        let valueDistributions: [ValueDistribution]
        let sourceFile: URL?
        let snapshotDate: Date?
        /// Per-kind newest-file dates for the freshness chip row. Keys are the
        /// on-disk kind names (`ea-results`, `computer-extension-attributes`);
        /// a kind absent from disk is absent from the map.
        var sourceDates: [String: Date] = [:]
        /// Set when a read that should have happened did not: a data folder the path rules
        /// refuse, a linked kind folder, or a file that does not decode. Not the same fact as
        /// "no data yet", which leaves this nil. What did read is kept beside it.
        var loadError: PostureReadFailure?
        /// The kinds that did not read (`ea-results`, `computer-extension-attributes`), so a
        /// screen tells a half that could not be read from one that is empty.
        var unreadableKinds: [String] = []

        var cacheSource: CacheSource {
            CacheSource.from(snapshotDate: snapshotDate, kind: "ea-results")
        }

        /// Extension attributes defined in Jamf Pro (the definitions table's rows).
        var definedEAs: Int { definitions.count }

        /// Extension attributes with at least one row in the latest results (the coverage
        /// list's rows). Fewer than `definedEAs` when Jamf has attributes that never
        /// reported a value, or that `ea-results` leaves out.
        var reportingEAs: Int { coverage.count }

        /// The name the coverage list shows for an attribute, so a row in another list (a
        /// drift row) reads the same; nil for one the coverage list does not hold.
        func shownName(of eaName: String) -> String? {
            coverage.first { $0.eaName == eaName }?.displayName
        }

        struct Coverage: Sendable, Equatable, Identifiable {
            let eaName: String
            let definitionId: String?
            let populatedDevices: Int
            let totalDevices: Int
            var id: String { eaName }
            /// `eaName` for a screen or an accessibility label: the name is from Jamf Pro or a
            /// peer's config.yaml, and may hold control characters or run long. `shownName` is
            /// the name numbered against the other attributes' (`buildSnapshot`).
            var displayName: String { shownName ?? ConfigSchema.displayText(eaName) }
            var shownName: String? = nil
        }

        /// Bounded per-EA value frequency table. `top` holds the most common
        /// `topValueLimit` values sorted by descending count; `otherCount` is
        /// the total occurrences of all remaining distinct values.
        struct ValueDistribution: Sendable, Equatable, Identifiable {
            let eaName: String
            let top: [ValueCount]
            let otherCount: Int
            let distinctValueCount: Int
            var id: String { eaName }
            /// `eaName` for a screen or an accessibility label, numbered as its coverage row is.
            var displayName: String { shownName ?? ConfigSchema.displayText(eaName) }
            var shownName: String? = nil

            struct ValueCount: Sendable, Equatable {
                let value: String
                let count: Int
            }
        }

        static let empty = Snapshot(
            definitions: [],
            coverage: [],
            totalDevices: 0,
            totalRowCount: 0,
            valueDistributions: [],
            sourceFile: nil,
            snapshotDate: nil
        )

        static func failed(_ failure: PostureReadFailure) -> Snapshot {
            var snapshot = Snapshot.empty
            snapshot.loadError = failure
            return snapshot
        }

        // ExtensionAttribute does not conform to Equatable, so we compare
        // definitions by their identifier list (sufficient for the view's
        // diff needs — definition mutation between snapshots is rare and
        // a count/id change is enough to redraw).
        static func == (lhs: Snapshot, rhs: Snapshot) -> Bool {
            lhs.definitions.map(\.id) == rhs.definitions.map(\.id) &&
            lhs.coverage == rhs.coverage &&
            lhs.totalDevices == rhs.totalDevices &&
            lhs.totalRowCount == rhs.totalRowCount &&
            lhs.valueDistributions == rhs.valueDistributions &&
            lhs.sourceFile == rhs.sourceFile &&
            lhs.snapshotDate == rhs.snapshotDate &&
            lhs.sourceDates == rhs.sourceDates &&
            lhs.loadError == rhs.loadError &&
            lhs.unreadableKinds == rhs.unreadableKinds
        }
    }

    /// The sentence the error card and the partial-read banner show for `failure`.
    static func text(for failure: PostureReadFailure) -> String {
        switch failure {
        case .configUnreadable:
            L("Couldn't read the latest extension attribute snapshot — config.yaml could not be read, so the data folder is not known (Config Doctor says why).")
        case .folderNotUsed:
            L("Couldn't read the latest extension attribute snapshot — its folder is not used (check jamf_cli.data_dir, and that the folder is not a link).")
        case .damaged(let name):
            L("Couldn't read the latest extension attribute snapshot — \(name) may be corrupt.")
        case .unreadable:
            L("Couldn't read the latest extension attribute snapshot.")
        }
    }

    /// Returns the newest snapshot for `profile`. Returns `.empty` when no
    /// data is available — that's a normal state pre-first-collect. A data folder the path
    /// rules refuse, a linked kind folder or a file that does not decode is a read that did
    /// not happen, so it comes back in `loadError`, not as `.empty`.
    static func load(profile: String) -> Snapshot {
        guard WorkspacePaths.hasWorkspace(for: profile) else { return .empty }
        switch WorkspacePaths.dataDirOrRefusal(for: profile, category: .ui) {
        case .success(let dir)?: return load(dataDir: dir)
        case .failure(let refusal)?: return .failed(PostureReadFailure(refusal))
        case nil: return .failed(.folderNotUsed)
        }
    }

    /// `load(profile:)` over an explicit data directory, so tests need no workspace.
    static func load(dataDir dir: URL) -> Snapshot {
        let resultsDir = dir.appendingPathComponent("ea-results", isDirectory: true)
        let definitionsDir = dir.appendingPathComponent("computer-extension-attributes", isDirectory: true)
        // A kind folder the rules refuse is not read, and the other kind still is.
        let resultsRefused = FileManager.isUnreadableSnapshotFolder(resultsDir)
        let definitionsRefused = FileManager.isUnreadableSnapshotFolder(definitionsDir)

        let read = read(
            resultsURL: resultsRefused ? nil : FileManager.newestJSONFile(in: resultsDir),
            definitionsURL: definitionsRefused
                ? nil : FileManager.newestJSONFile(in: definitionsDir))
        var snapshot = read.snapshot ?? .empty
        if read.snapshot == nil, let damaged = read.damaged {
            snapshot = .failed(.damaged(damaged))
            snapshot.unreadableKinds = read.unread
        }
        if resultsRefused || definitionsRefused {
            snapshot.loadError = .folderNotUsed
            snapshot.unreadableKinds += (resultsRefused ? ["ea-results"] : [])
                + (definitionsRefused ? ["computer-extension-attributes"] : [])
        }
        return snapshot
    }

    /// Test seam: load directly from arbitrary file URLs.
    ///
    /// Returns `nil` when neither URL produced a usable input. Returns an
    /// explicit empty `Snapshot` (renderable as the "no data" state) when at
    /// least one file was read successfully but contained empty arrays — this
    /// distinguishes "no input given" from "input given but empty".
    ///
    /// Decode failures are logged via `AppLogger.collect.warning` so a
    /// truncated/malformed snapshot from a previous collect run shows up in
    /// `Console.app` instead of silently rendering the same empty state as
    /// pre-first-collect.
    static func load(resultsURL: URL?, definitionsURL: URL?) -> Snapshot? {
        read(resultsURL: resultsURL, definitionsURL: definitionsURL).snapshot
    }

    /// `load(resultsURL:definitionsURL:)`, and the name of the first file that is there and did
    /// not read or decode, which a snapshot cannot carry when nothing else read.
    private static func read(
        resultsURL: URL?, definitionsURL: URL?
    ) -> (snapshot: Snapshot?, damaged: String?, unread: [String]) {
        var damaged: String?
        var unread: [String] = []
        func damage(_ url: URL, kind: String) {
            damaged = damaged ?? ConfigSchema.displayText(url.lastPathComponent)
            unread.append(kind)
        }
        var definitions: [ExtensionAttribute] = []
        var results: [EAResultRow] = []
        var sourceFile: URL?
        var snapshotDate: Date?
        var readSomething = false

        if let definitionsURL,
           FileManager.default.fileExists(atPath: definitionsURL.path) {
            if let data = BoundedFile.readSnapshotLogged(definitionsURL) {
                do {
                    definitions = try JSONDecoder().decode(
                        [ExtensionAttribute].self, from: data.nullAsEmptyList)
                    sourceFile = definitionsURL
                    snapshotDate = FileManager.snapshotDate(of: definitionsURL)
                    readSomething = true
                } catch {
                    AppLogger.collect.warning(
                        "ExtensionAttributeService: failed to decode definitions at \(definitionsURL.lastPathComponent, privacy: .private): \(error.englishDescription, privacy: .private)"
                    )
                    damage(definitionsURL, kind: "computer-extension-attributes")
                }
            } else {
                damage(definitionsURL, kind: "computer-extension-attributes")
            }
        }

        if let resultsURL,
           FileManager.default.fileExists(atPath: resultsURL.path) {
            if let data = BoundedFile.readSnapshotLogged(resultsURL) {
                let decoded = EAResultRow.decodeSnapshot(data)
                // A cut-off file is part of the fleet: no coverage figure comes from it.
                if let rows = decoded.rows, !EAResultRow.isSalvageReason(decoded.reason) {
                    results = rows
                    if sourceFile == nil {
                        sourceFile = resultsURL
                        snapshotDate = FileManager.snapshotDate(of: resultsURL)
                    }
                    readSomething = true
                } else {
                    // `reason` is keys-only (PII-safe).
                    AppLogger.collect.warning(
                        "ExtensionAttributeService: failed to decode results at \(resultsURL.lastPathComponent, privacy: .private): \(decoded.reason, privacy: .private)"
                    )
                    damage(resultsURL, kind: "ea-results")
                }
            } else {
                damage(resultsURL, kind: "ea-results")
            }
        }

        guard readSomething else { return (nil, damaged, unread) }
        let loadError = damaged.map { PostureReadFailure.damaged($0) }

        // Per-kind freshness for the chip row, based on file presence — honest
        // even when a kind's own decode failed (see PatchStatusService).
        var sourceDates: [String: Date] = [:]
        if let definitionsURL, FileManager.default.fileExists(atPath: definitionsURL.path),
           let d = FileManager.snapshotDate(of: definitionsURL) {
            sourceDates["computer-extension-attributes"] = d
        }
        if let resultsURL, FileManager.default.fileExists(atPath: resultsURL.path),
           let d = FileManager.snapshotDate(of: resultsURL) {
            sourceDates["ea-results"] = d
        }

        if definitions.isEmpty && results.isEmpty {
            return (Snapshot(
                definitions: [],
                coverage: [],
                totalDevices: 0,
                totalRowCount: 0,
                valueDistributions: [],
                sourceFile: sourceFile,
                snapshotDate: snapshotDate,
                sourceDates: sourceDates,
                loadError: loadError,
                unreadableKinds: unread
            ), damaged, unread)
        }

        var snapshot = buildSnapshot(
            results: results,
            definitions: definitions,
            sourceFile: sourceFile,
            snapshotDate: snapshotDate,
            sourceDates: sourceDates
        )
        snapshot.loadError = loadError
        snapshot.unreadableKinds = unread
        return (snapshot, damaged, unread)
    }

    // MARK: - Internals

    /// Per-EA accumulator. Sized once per distinct EA name (≤90 typical),
    /// independent of fleet size.
    private struct Accumulator {
        var populatedDeviceIds: Set<String> = []
        var valueCounts: [String: Int] = [:]
    }

    /// Single streaming pass over the raw rows. We accumulate per-EA stats
    /// into small `Accumulator`s and a global `Set` of seen device ids, then
    /// release the raw rows by virtue of leaving scope. Peak memory is bounded
    /// by `O(devices + distinctValues)` rather than `O(rows)`.
    private static func buildSnapshot(
        results: [EAResultRow],
        definitions: [ExtensionAttribute],
        sourceFile: URL?,
        snapshotDate: Date?,
        sourceDates: [String: Date] = [:]
    ) -> Snapshot {
        var accumulators: [String: Accumulator] = [:]
        var allDeviceIds: Set<String> = []

        for row in results {
            // Identity fallback chain (computerId ?? serial ?? device ?? computerName):
            // prod ea-results carry only `device`, so computerId alone yields 0 devices.
            let cid = MSCPComplianceService.primaryIdentifier(for: row)?.lowercased()
            if let cid { allDeviceIds.insert(cid) }
            let eaName = row.eaName ?? "Unknown"
            let normalized = normalizedPopulatedValue(row.value)

            // Made for a blank value too, so the attribute is still listed. Changed where it is
            // stored: taken out and put back, it copies the set of device ids on every row.
            if accumulators[eaName] == nil { accumulators[eaName] = Accumulator() }
            if let normalized {
                if let cid { accumulators[eaName]?.populatedDeviceIds.insert(cid) }
                accumulators[eaName]?.valueCounts[normalized, default: 0] += 1
            }
        }

        let totalDevices = allDeviceIds.count
        // First definition wins, NOT uniqueKeysWithValues: EA display names come
        // from the server and are not unique — a tenant with two extension
        // attributes sharing a name traps and takes the whole process down. That
        // crashed a scheduled run on a tenant with many EAs. Same defect
        // class as PatchReleaseDateService.releaseDateLookup (duplicate
        // title_id). The collision is named in the log because the dropped
        // definition's id silently changes which EA a coverage row links to.
        var definitionIdByName: [String: String?] = [:]
        var collidedNames: Set<String> = []
        for def in definitions {
            guard let name = def.name else { continue }
            if definitionIdByName.keys.contains(name) {
                collidedNames.insert(name)
            } else {
                definitionIdByName[name] = def.id
            }
        }
        if !collidedNames.isEmpty {
            let names = collidedNames.sorted().joined(separator: ", ")
            AppLogger.report.warning(
                """
                ExtensionAttributeService: duplicate extension-attribute display \
                names; the first definition wins and the rest are dropped: \
                \(names, privacy: .private)
                """
            )
        }

        var coverage: [Snapshot.Coverage] = []
        coverage.reserveCapacity(accumulators.count)
        var distributions: [Snapshot.ValueDistribution] = []
        distributions.reserveCapacity(accumulators.count)

        // Sorted, so the numbering of names that read alike does not follow dictionary order.
        let labels = ConfigSchema.distinctDisplayTexts(accumulators.keys.sorted())
        for (eaName, acc) in accumulators {
            coverage.append(Snapshot.Coverage(
                eaName: eaName,
                definitionId: definitionIdByName[eaName] ?? nil,
                populatedDevices: acc.populatedDeviceIds.count,
                totalDevices: totalDevices,
                shownName: labels[eaName]
            ))
            if var dist = makeDistribution(eaName: eaName, counts: acc.valueCounts) {
                dist.shownName = labels[eaName]
                distributions.append(dist)
            }
        }

        coverage.sort { $0.populatedDevices < $1.populatedDevices }
        distributions.sort { $0.eaName < $1.eaName }

        return Snapshot(
            definitions: definitions,
            coverage: coverage,
            totalDevices: totalDevices,
            totalRowCount: results.count,
            valueDistributions: distributions,
            sourceFile: sourceFile,
            snapshotDate: snapshotDate,
            sourceDates: sourceDates
        )
    }

    /// Sorts the per-value counts descending and splits at `topValueLimit`,
    /// rolling the remainder into `otherCount`. Returns `nil` when there are
    /// no populated values — the view has nothing to render in that case.
    private static func makeDistribution(
        eaName: String,
        counts: [String: Int]
    ) -> Snapshot.ValueDistribution? {
        guard !counts.isEmpty else { return nil }
        let sorted = counts.sorted { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.key < rhs.key
        }
        let topSlice = sorted.prefix(topValueLimit)
        let top = topSlice.map { Snapshot.ValueDistribution.ValueCount(value: $0.key, count: $0.value) }
        let otherCount = sorted.dropFirst(topValueLimit).reduce(0) { $0 + $1.value }
        return Snapshot.ValueDistribution(
            eaName: eaName,
            top: top,
            otherCount: otherCount,
            distinctValueCount: sorted.count
        )
    }

    /// Returns the normalized form of a populated value, or `nil` if the
    /// value is empty / null / "nil". Normalization is lowercased + trimmed
    /// so case-variant values group together in the distribution.
    private static func normalizedPopulatedValue(_ value: AnyCodable?) -> String? {
        guard let value else { return nil }
        let raw = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        guard lower != "null" && lower != "nil" else { return nil }
        return lower
    }
}
