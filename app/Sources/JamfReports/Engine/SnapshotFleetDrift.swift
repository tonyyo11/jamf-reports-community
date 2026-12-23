import Foundation

/// What changed between two `computers` snapshots: Macs that joined or left, macOS versions
/// that changed, and Macs that crossed the stale rule. Macs are joined by Jamf ID, then serial
/// (`ComputerDateIndex`); a Mac with neither is counted in `unidentified`, never joined by name,
/// and one whose identifier more than one record of the other snapshot holds is counted in
/// `ambiguous`, never listed as joined or left.
struct SnapshotFleetDrift {
    struct StaleChange {
        let current: ComputerDates
        let priorAge: StaleAge?
        let currentAge: StaleAge?
    }

    let joined: [ComputerDates]
    let left: [ComputerDates]
    /// Macs in both snapshots that the scope counted on one day only: unmanaged since the
    /// baseline (`leftScope`) or counted again (`enteredScope`). They are neither joined nor
    /// left, and empty with the switch off.
    let leftScope: [ComputerDates]
    let enteredScope: [ComputerDates]
    let osChanged: [(prior: ComputerDates, current: ComputerDates)]
    let becameStale: [StaleChange]
    let noLongerStale: [StaleChange]
    let unidentified: Int
    let ambiguous: Int
    /// True when either snapshot carries no check-in or inventory date at all (collected
    /// without `general`), so every Mac would read as never checked in.
    let staleNotCompared: Bool
    let currentCount: Int, priorCount: Int
    /// Matched Macs whose FileVault went from on or warning to a gap, and from a value to
    /// none. Nil when either snapshot carries no FileVault value at all; empty at `ignore`.
    let fileVaultOff: [(prior: ComputerDates, current: ComputerDates)]?
    let fileVaultStoppedReporting: [(prior: ComputerDates, current: ComputerDates)]?

    /// The share of the larger snapshot that joined or left, when that is more than
    /// max(20, a quarter of the smaller snapshot) or the smaller is under half the larger.
    /// Mass enrollment and retirement are normal, so this only prompts a check.
    /// The halving rule needs 20 Macs, so a tiny fleet's normal change (1 to 3) does not warn.
    /// A snapshot with no Macs against one with some always does: an empty list is what a
    /// partial collect or a site-limited login saves, at any fleet size.
    var largeChangePercent: Int? {
        Self.largeChangePercent(
            moved: joined.count + left.count, currentCount: currentCount, priorCount: priorCount)
    }

    /// The rule on counts alone, shared with the device change log (`ChangeLogCompare`).
    static func largeChangePercent(moved: Int, currentCount: Int, priorCount: Int) -> Int? {
        let (small, large) = (min(currentCount, priorCount), max(currentCount, priorCount))
        guard moved > 0,
              small == 0 || Double(moved) > max(20, Double(small) * 0.25)
                || (large >= 20 && 2 * small < large)
        else { return nil }
        return Int((Double(moved) / Double(large) * 100).rounded())
    }

    /// Each snapshot is judged as of its own collection time, so a Mac that went quiet after the
    /// baseline was taken shows as newly stale.
    init(
        current: [ComputerDates], currentAt: Date,
        prior: [ComputerDates], priorAt: Date, rule: StaleRule
    ) {
        self.init(
            current: ComputerSnapshot(rows: current), currentAt: currentAt,
            prior: ComputerSnapshot(rows: prior), priorAt: priorAt, rule: rule,
            policy: .default)
    }

    init(
        current currentSnapshot: ComputerSnapshot, currentAt: Date,
        prior priorSnapshot: ComputerSnapshot, priorAt: Date,
        rule: StaleRule, policy: SecurityControlPolicy, scope: FleetScope = .whole
    ) {
        // Each day's rows by the summary's membership when the snapshot carries its keys
        // (`decode` with the switch on), else by their own managed flag: a Mac that went
        // unmanaged since the baseline has left the counted fleet, and one that came back has
        // joined it.
        let (current, prior) = (
            Self.kept(currentSnapshot, scope), Self.kept(priorSnapshot, scope))
        func identified(_ macs: [ComputerDates]) -> [ComputerDates] {
            macs.filter { $0.jamfID != nil || $0.serial != nil }
        }
        let now = identified(current), before = identified(prior)
        (currentCount, priorCount) = (current.count, prior.count)
        unidentified = (current.count - now.count) + (prior.count - before.count)
        let priorIndex = ComputerDateIndex(before), currentIndex = ComputerDateIndex(now)
        func sortedByName(_ macs: [ComputerDates]) -> [ComputerDates] {
            macs.sorted { ($0.name ?? "").localizedCaseInsensitiveCompare($1.name ?? "")
                == .orderedAscending }
        }
        func isNew(_ mac: ComputerDates, in index: ComputerDateIndex) -> Bool {
            !index.contains(jamfID: mac.jamfID, serial: mac.serial)
        }
        func isAmbiguous(_ mac: ComputerDates, in index: ComputerDateIndex) -> Bool {
            index.match(jamfID: mac.jamfID, serial: mac.serial) == nil && !isNew(mac, in: index)
        }
        // A Mac the other day's whole snapshot lists was not enrolled or removed: the scope
        // moved it, which is its own change. Only a Mac that snapshot places uniquely moved; one
        // whose identifier several of its records hold is ambiguous, as in the counted list.
        let wholeCurrent = ComputerDateIndex(identified(currentSnapshot.rows))
        let wholePrior = ComputerDateIndex(identified(priorSnapshot.rows))
        func placed(_ mac: ComputerDates, _ index: ComputerDateIndex) -> Bool {
            index.match(jamfID: mac.jamfID, serial: mac.serial) != nil
        }
        func absent(_ mac: ComputerDates, _ index: ComputerDateIndex) -> Bool {
            isNew(mac, in: index)
        }
        let newlyCounted = sortedByName(now.filter { isNew($0, in: priorIndex) })
        let nolongerCounted = sortedByName(before.filter { isNew($0, in: currentIndex) })
        joined = newlyCounted.filter { absent($0, wholePrior) }
        enteredScope = newlyCounted.filter { placed($0, wholePrior) }
        left = nolongerCounted.filter { absent($0, wholeCurrent) }
        leftScope = nolongerCounted.filter { placed($0, wholeCurrent) }
        ambiguous = now.filter { isAmbiguous($0, in: priorIndex) }.count
            + before.filter { isAmbiguous($0, in: currentIndex) }.count
            + newlyCounted.filter { isAmbiguous($0, in: wholePrior) }.count
            + nolongerCounted.filter { isAmbiguous($0, in: wholeCurrent) }.count
        func lacksDates(_ macs: [ComputerDates]) -> Bool {
            !macs.isEmpty && !macs.contains { $0.checkIn != nil || $0.inventory != nil }
        }
        staleNotCompared = lacksDates(current) || lacksDates(prior)

        func age(_ mac: ComputerDates, at date: Date) -> StaleAge? {
            rule.age(of: StaleInputs(
                checkIn: mac.checkIn, inventory: mac.inventory, contact: mac.contact,
                carriesDates: true), now: date)
        }
        func stale(_ age: StaleAge?) -> Bool { age.map { $0 > .days(rule.days) } ?? false }
        var osChanged: [(ComputerDates, ComputerDates)] = []
        var becameStale: [StaleChange] = [], noLongerStale: [StaleChange] = []
        var fileVaultOff: [(ComputerDates, ComputerDates)] = []
        var fileVaultStopped: [(ComputerDates, ComputerDates)] = []
        for mac in sortedByName(now) {
            guard let old = priorIndex.match(jamfID: mac.jamfID, serial: mac.serial)
            else { continue }
            switch Self.fileVaultChange(from: old, to: mac, policy: policy) {
            case .turnedOff?: fileVaultOff.append((old, mac))
            case .stoppedReporting?: fileVaultStopped.append((old, mac))
            case nil: break
            }
            let was = OSVersionName.normalized(old.osVersion ?? "")
            let isNow = OSVersionName.normalized(mac.osVersion ?? "")
            if OSVersionName.isMeasured(was), OSVersionName.isMeasured(isNow), was != isNow {
                osChanged.append((old, mac))
            }
            guard !staleNotCompared else { continue }
            let (oldAge, newAge) = (age(old, at: priorAt), age(mac, at: currentAt))
            let change = StaleChange(current: mac, priorAge: oldAge, currentAge: newAge)
            if !stale(oldAge) && stale(newAge) { becameStale.append(change) }
            if stale(oldAge) && !stale(newAge) { noLongerStale.append(change) }
        }
        self.osChanged = osChanged
        self.becameStale = becameStale
        self.noLongerStale = noLongerStale
        let compared = currentSnapshot.fileVaultReported && priorSnapshot.fileVaultReported
        self.fileVaultOff = compared ? fileVaultOff : nil
        self.fileVaultStoppedReporting = compared ? fileVaultStopped : nil
    }

    /// The rows a scope counts; every row with the switch off.
    static func kept(_ rows: [ComputerDates], _ scope: FleetScope) -> [ComputerDates] {
        rows.filter { scope.keeps(managedText: $0.managedFlag.text) }
    }

    /// The rows a scope counts of a snapshot read under it (`decode`): the summary's membership,
    /// so the drift, the drill-down and the summary count the same Macs. Without keys, by flag.
    static func kept(_ snapshot: ComputerSnapshot, _ scope: FleetScope) -> [ComputerDates] {
        guard let keys = snapshot.keys else { return kept(snapshot.rows, scope) }
        return snapshot.rows.filter {
            scope.keeps(jamfID: $0.jamfID, serial: $0.serial, keys: keys).isKept
        }
    }

    /// A `computers` file read for the drift. With the switch on it carries the keys the summary
    /// counts under, built from this file's rows and the newest `device-compliance` file stamped
    /// on the same local day: a collect saves each kind seconds apart, so the day pairs them.
    /// A day with no such file (or one that will not read) is keyed by the `computers` rows
    /// alone, the same on every day. A collect that crosses midnight leaves its two kinds on two
    /// days, so the day short of its compliance file is such a day; the Fleet Drift tab says so.
    /// Every read of a file for the drift goes through here, and parses the file once.
    static func decode(
        _ data: Data, at date: Date, dataDir: URL, scope: FleetScope
    ) -> ComputerSnapshot? {
        guard let rows = ReportEngine.snapshotRows(data, kinds: CoreDashboard.computersKinds)
        else { return nil }
        let plain = ComputerSnapshot(rows: ComputerDates.decodeSnapshot(rows: rows, security: true))
        guard scope.excludesUnmanaged else { return plain }
        let compliance = CoreDashboard.complianceKinds
            .flatMap { TrendStore.datedSnapshots(of: $0, in: dataDir) }
            .filter { Calendar.current.isDate($0.date, inSameDayAs: date) }
            .max { $0.date < $1.date }
            .flatMap { file -> [[String: Any]]? in
                switch SnapshotPair.read(
                    file.url, limit: BoundedFile.limit(forKind: "device-compliance"),
                    dataDir: dataDir) {
                case .success(let bytes):
                    if let rows = ReportEngine.snapshotRows(
                        bytes, kinds: CoreDashboard.complianceKinds) { return rows }
                    logUnreadableCompliance(SnapshotReadFailure(.undecodable, file: file.url))
                case .failure(let failure):
                    logUnreadableCompliance(failure)
                }
                return nil
            }
        let keys = scope.unmanagedKeys(computers: rows, compliance: compliance)
        return ComputerSnapshot(
            rows: plain.rows, fileVaultReported: plain.fileVaultReported, keys: keys)
    }

    /// A compliance file that is there but cannot be read keys the day by its `computers` rows
    /// alone, as a day with no file does; the log names the file, so the two are told apart.
    private static func logUnreadableCompliance(_ failure: SnapshotReadFailure) {
        AppLogger.event(.report, .error,
            "fleet drift: could not read \(failure.file ?? "a device-compliance snapshot") for the "
                + "left-out Macs (\(failure.text)); placed by the computers rows alone")
    }

    enum FileVaultChange: Equatable { case turnedOff, stoppedReporting }

    /// The spec's transition table: on or warning to a gap is turned off; a reported value
    /// (on, warning or gap) to no value at all is stopped reporting. A value present but
    /// unreadable (ENCRYPTING) is no change, and so is `ignore` on either side.
    static func fileVaultChange(
        from prior: ComputerDates, to current: ComputerDates, policy: SecurityControlPolicy
    ) -> FileVaultChange? {
        func verdict(_ mac: ComputerDates) -> SecurityVerdict {
            policy.verdict(for: .fileVault, value: mac.fileVault,
                           hardwareEncrypted: mac.hardwareEncrypted)
        }
        let (before, now) = (verdict(prior), verdict(current))
        guard before != .ignored, now != .ignored else { return nil }
        let reported: Set<SecurityVerdict> = [.pass, .warning, .fail]
        if current.fileVault == nil { return reported.contains(before) ? .stoppedReporting : nil }
        return (before == .pass || before == .warning) && now == .fail ? .turnedOff : nil
    }

    /// The days (`yyyy-MM-dd`, in the order given) whose Macs the unmanaged scope placed by the
    /// `computers` rows alone: the setting is on and the day has no readable device-compliance
    /// file. Every surface that shows a count taken under the scope names these days. A day is
    /// printed by `SummaryJSONParser.dateFormatter`, the one `ComputerChanges.isDay` checks with.
    static func daysPlacedByRowsAlone(
        _ days: [(date: Date, snapshot: ComputerSnapshot)], scope: FleetScope
    ) -> [String] {
        guard scope.excludesUnmanaged else { return [] }
        return days.filter { $0.snapshot.keys?.unreadable.contains(.compliance) == true }
            .map { SummaryJSONParser.dateFormatter.string(from: $0.date) }
    }

    /// The note for `days` (from `daysPlacedByRowsAlone`) in the app's language: the Devices
    /// banner, the Overview card and Present's "What changed" step. Nil with no day.
    static func rowsAloneNote(days: [String]) -> String? {
        guard !days.isEmpty else { return nil }
        return L("""
            Left-out Macs on \(Localization.joined(days)) were placed by the computers list alone: \
            no readable device-compliance file for that day
            """)
    }

    /// The same sentence and join in English, for the Fleet Drift tab and the digest, which stay
    /// English in a localized app. `rowsAloneNote` is the catalog's copy of this text.
    static func rowsAloneNoteEnglish(days: [String]) -> String? {
        guard !days.isEmpty else { return nil }
        let joined = Localization.english { Localization.joined(days) }
        return "Left-out Macs on \(joined) were placed by the computers list alone: "
            + "no readable device-compliance file for that day"
    }

    /// The newest `computers` snapshot stamped on a local day before `stamp`'s. Same-day
    /// collects are one day of history, and a future-stamped file is never a baseline.
    static func baseline(dataDir: URL, before stamp: Date) -> (url: URL, date: Date)? {
        SnapshotPair.earlierDay(of: "computers", in: dataDir, before: stamp)
    }
}

extension CoreDashboard {

    /// The two newest-day `computers` snapshots: the newest, and the newest stamped on an
    /// earlier local calendar day. Same-day collects are one day of history, not a baseline.
    private func driftSnapshots() ->
        (current: (url: URL, date: Date), prior: (url: URL, date: Date))? {
        guard let current = TrendStore.datedSnapshots(of: "computers", in: dataDir).last,
              let prior = SnapshotFleetDrift.baseline(dataDir: dataDir, before: current.date)
        else { return nil }
        return (current, prior)
    }

    func writeFleetDrift() throws {
        guard let pair = driftSnapshots() else {
            throw CoreDashboardError.noCachedData(names: ["computers (two different days)"])
        }
        // Read inside the data folder like every other change read; a file that is there but
        // cannot be read says so, never "not collected".
        func read(_ url: URL, at date: Date) throws -> ComputerSnapshot {
            let result = SnapshotPair.read(url, limit: BoundedFile.inventoryLimit, dataDir: dataDir)
                .flatMap { data in
                    SnapshotFleetDrift.decode(data, at: date, dataDir: dataDir, scope: fleetScope)
                        .map { .success($0) }
                        ?? .failure(SnapshotReadFailure(.undecodable, file: url))
                }
            switch result {
            case .success(let snapshot): return snapshot
            case .failure(let failure):
                throw CoreDashboardError.nothingToShow(
                    "\(failure.file ?? "a computers snapshot") could not be read (\(failure.text))")
            }
        }
        let current = try read(pair.current.url, at: pair.current.date)
        let prior = try read(pair.prior.url, at: pair.prior.date)
        let rule = config.staleRule
        let drift = SnapshotFleetDrift(
            current: current, currentAt: pair.current.date,
            prior: prior, priorAt: pair.prior.date, rule: rule,
            policy: config.resolvedSecurityPolicy, scope: fleetScope)

        let ws = workbook.addSheet("Fleet Drift")
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm"
        var row = ws.writeSheetHeader(
            title: "Fleet Drift",
            subtitle: "Collected \(stamp.string(from: pair.current.date)) vs "
                + "\(stamp.string(from: pair.prior.date)) | \(ruleSubtitle(rule)) | "
                + "Generated: \(ISO8601Time.string(now))",
            ncols: 6)
        ws.setColumnWidth(0, 0, 34)
        ws.setColumnWidth(1, 5, 22)
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        if let percent = drift.largeChangePercent {
            let warning = "Large change: \(drift.joined.count) joined and \(drift.left.count) left "
                + "since \(day.string(from: pair.prior.date)) (\(percent)% of the fleet). If this "
                + "was not a planned enrollment or retirement, check that the last collect "
                + "finished; a partial collect can make Macs look departed."
            // Row 2 is the header's blank row, so the sections keep their rows.
            ws.writeSiteScopeNote(row: row - 1, extra: warning)
            let line = "[warn] Fleet Drift: \(warning)"
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: line))
            } else {
                print("  " + line)
            }
            AttentionLog.raise(.fleetDriftLargeChange,
                               "Fleet Drift: \(drift.joined.count) joined and \(drift.left.count) "
                                   + "left (\(percent)% of the fleet)")
        } else {
            AttentionLog.clear(.fleetDriftLargeChange)
        }

        func section(
            _ title: String, note: String? = nil, empty: String = "No changes",
            _ headers: [String], _ cells: [[String]]
        ) {
            row = Self.writeSectionWithNote(
                ws: ws, row: row, title: title, note: note, headers: headers, dataRows: cells,
                empty: empty)
        }
        func listing(_ mac: ComputerDates) -> [String] {
            [mac.name ?? "", mac.serial ?? "", mac.osVersion ?? "",
             mac.checkIn.map(ISO8601Time.string) ?? ""]
        }
        func days(_ age: StaleAge?) -> String {
            switch age {
            case .days(let count)?: "\(count)"
            case .never?: "Never"
            case nil: ""
            }
        }
        let listHeaders = ["Name", "Serial", "OS", "Last Check-in"]
        let staleHeaders = ["Name", "Serial", "Prior Days Stale", "Current Days Stale"]
        // A day keyed by its `computers` rows alone can place a Mac with no flag of its own
        // differently from the summary, so a Mac may show under Left Scope or Back in Scope
        // for that reason only.
        let unkeyed = SnapshotFleetDrift.daysPlacedByRowsAlone(
            [(pair.current.date, current), (pair.prior.date, prior)], scope: fleetScope)
        let notes = [
            SnapshotFleetDrift.rowsAloneNoteEnglish(days: unkeyed),
            drift.unidentified > 0
                ? "\(drift.unidentified) Macs with no Jamf ID or serial left out" : nil,
            drift.ambiguous > 0
                ? "\(drift.ambiguous) Macs whose Jamf ID or serial more than one record holds "
                    + "left out" : nil,
        ].compactMap { $0 }
        section("New Enrollments", note: notes.isEmpty ? nil : notes.joined(separator: "; "),
                listHeaders, drift.joined.map(listing))
        section("Departed Devices", listHeaders, drift.left.map(listing))
        if fleetScope.excludesUnmanaged {
            // Not departures or enrollments: the Mac is still enrolled, and the setting leaves
            // unmanaged Macs out of every count.
            section("Left Scope (now unmanaged)", listHeaders, drift.leftScope.map(listing))
            section("Back in Scope", listHeaders, drift.enteredScope.map(listing))
        }
        let staleNote = drift.staleNotCompared
            ? "Not compared: a snapshot has no check-in or inventory dates" : nil
        let staleEmpty = drift.staleNotCompared ? "Not compared" : "No changes"
        func staleRow(_ change: SnapshotFleetDrift.StaleChange) -> [String] {
            [change.current.name ?? "", change.current.serial ?? "",
             days(change.priorAge), days(change.currentAge)]
        }
        section("New Stale", note: staleNote, empty: staleEmpty, staleHeaders,
                drift.becameStale.map(staleRow))
        section("Recovered Stale", note: staleNote, empty: staleEmpty, staleHeaders,
                drift.noLongerStale.map(staleRow))
        section("OS Changed", ["Name", "Serial", "Prior OS", "Current OS"], drift.osChanged.map {
            [$0.current.name ?? "", $0.current.serial ?? "",
             $0.prior.osVersion ?? "", $0.current.osVersion ?? ""]
        })
        let fileVaultRows = drift.fileVaultOff.flatMap { off in
            drift.fileVaultStoppedReporting.map { off + $0 }
        }
        section("FileVault changes",
                empty: fileVaultRows == nil
                    ? "Not compared (no FileVault data in one snapshot)" : "No changes",
                ["Computer", "Serial", "Jamf ID", "Before", "Now"],
                (fileVaultRows ?? []).map {
                    [$0.current.name ?? "", $0.current.serial ?? "", $0.current.jamfID ?? "",
                     Self.fileVaultCell($0.prior.fileVault ?? ""),
                     $0.current.fileVault.map(Self.fileVaultCell) ?? "Not reported"]
                })
        if let patch = patchFailureSection() {
            section("Patch policy failures since the last scan", note: patch.note,
                    empty: patch.empty,
                    ["Computer", "Jamf ID", "Policy", "Policy ID", "Change"], patch.rows)
        }
        if let benchmarks = benchmarkRuleSection() {
            section("Benchmark rules newly failing", note: benchmarks.note,
                    empty: benchmarks.empty,
                    ["Benchmark", "Rule ID", "Rule", "Failing devices"], benchmarks.rows)
        }
    }

    /// The patch section's rows; nil when the workspace has no `patch-device-failures` file.
    private func patchFailureSection() -> (note: String?, empty: String, rows: [[String]])? {
        guard let newest = TrendStore.datedSnapshots(of: PatchFailureDrift.kind, in: dataDir).last
        else { return nil }
        func notCompared(_ why: String) -> (String?, String, [[String]]) {
            (nil, "Not compared (\(why))", [])
        }
        guard let pair = PatchFailureDrift.pair(dataDir: dataDir, landedStamp: newest.date)
        else { return notCompared("one scan") }
        guard let computers = ReportEngine.patchComputerIndex(
            landed: nil, dataDir: dataDir, scanDate: newest.date)
        else { return notCompared("no computers snapshot") }
        let drift: PatchFailureDrift
        switch computers {
        case .failure(let failure):
            return notCompared("the computers snapshot could not be read: \(failure.text)")
        case .success(let index):
            switch PatchFailureDrift.load(
                current: pair.current, baseline: pair.baseline, dataDir: dataDir,
                computers: index.index) {
            case .success(let found): drift = found
            case .failure(let failure):
                return notCompared("a scan could not be read: \(failure.text)")
            }
        }
        let note = [
            drift.leftOut > 0
                ? "\(drift.leftOut) rows with no Jamf ID or policy ID left out" : nil,
            drift.notInComputers > 0
                ? "\(drift.notInComputers) Macs not in the computers snapshot" : nil,
        ].compactMap { $0 }
        func row(_ failure: PatchFailureRow, _ change: String) -> [String] {
            [failure.device, failure.deviceId, failure.policy, failure.policyId, change]
        }
        return (note.isEmpty ? nil : note.joined(separator: "; "), "No changes",
                drift.startedFailing.map { row($0, "Started failing") }
                    + drift.noLongerListed.map { row($0, "No longer listed as failed") })
    }

    /// The benchmark section's rows; nil when the workspace has no `compliance-rules` file.
    private func benchmarkRuleSection() -> (note: String?, empty: String, rows: [[String]])? {
        guard let newest = TrendStore.datedSnapshots(of: "compliance-rules", in: dataDir).last
        else { return nil }
        func notCompared(_ why: String) -> (String?, String, [[String]]) {
            (nil, "Not compared (\(why))", [])
        }
        guard let pair = BenchmarkRuleDrift.pair(dataDir: dataDir, landedStamp: newest.date)
        else { return notCompared("one compliance-rules day") }
        let drift: BenchmarkRuleDrift
        switch BenchmarkRuleDrift.load(
            current: pair.current, baseline: pair.baseline, dataDir: dataDir) {
        case .success(let found): drift = found
        case .failure(let failure):
            return notCompared("a compliance-rules file could not be read: \(failure.text)")
        }
        return (drift.notCompared > 0 ? "\(drift.notCompared) rules not compared" : nil,
                "No changes",
                drift.newlyFailing.map {
                    [$0.benchmark, $0.ruleId, $0.rule, $0.failed.map(String.init) ?? ""]
                })
    }

    @discardableResult
    private static func writeSectionWithNote(
        ws: Worksheet,
        row: Int,
        title: String,
        note: String?,
        headers: [String],
        dataRows: [[String]],
        empty: String
    ) -> Int {
        var r = row
        ws.write(title, row: r, col: 0, format: .header)
        if let note { ws.write(note, row: r, col: 1, format: .subtitle) }
        r += 1
        for (colIdx, header) in headers.enumerated() {
            ws.write(header, row: r, col: colIdx, format: .header)
        }
        r += 1
        if dataRows.isEmpty {
            ws.write(empty, row: r, col: 0, format: .cell)
            r += 1
        } else {
            for cells in dataRows {
                for (colIdx, cell) in cells.enumerated() {
                    ws.write(cell, row: r, col: colIdx, format: .cell)
                }
                r += 1
            }
        }
        r += 1  // blank separator row
        return r
    }
}
