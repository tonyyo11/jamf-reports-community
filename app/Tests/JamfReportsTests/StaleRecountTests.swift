import XCTest
@testable import JamfReports

/// A changed `stale_device_days` or `stale_basis` reaches past days: the summary records the
/// rule and the Macs by stale age, and `TrendStore.resolvingStale` recounts every day it can.
final class StaleRecountTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-03-01T12:00:00Z")!
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    private func isoDays(_ days: Int) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(Double(days) * 86_400))
    }

    /// Ages 3, 20, 31, 46, 61 and 1500 days, one never inventoried Mac, one with no day count
    /// that jamf-cli flags stale and one it does not.
    private var complianceRows: [[String: Any]] {
        let days = [3, 20, 31, 46, 61, 1500]
        var rows: [[String: Any]] = days.enumerated().map { index, age in
            ["name": "Mac-\(index)", "serial": "S\(index)", "id": "\(index + 1)", "managed": true,
             "stale": false, "days_since_contact": "\(age)", "os_version": "26.0",
             "last_contact": isoDays(-age)]
        }
        rows.append(["name": "Never", "serial": "SN", "managed": true, "stale": false,
                     "os_version": "", "last_contact": ""])
        rows.append(["name": "Flagged", "serial": "SF", "managed": true, "stale": true])
        rows.append(["name": "Unflagged", "serial": "SU", "managed": true, "stale": false])
        return rows
    }

    private func computersRows() -> [[String: Any]] {
        // Inventory lags check-in by 30 days on every Mac.
        [3, 20, 31, 46, 61, 1500].enumerated().map { index, age in
            ["id": String(index + 1),
             "general": ["name": "Mac-\(index)", "lastCheckIn": isoDays(-age),
                         "reportDate": isoDays(-(age + 30)), "lastContact": isoDays(-age)],
             "hardware": ["serialNumber": "S\(index)"]]
        }
    }

    /// A data folder with one snapshot of each kind, stamped an hour before `now`.
    /// `computersText` saves a computers file holding exactly that text (`null`, a cut-off file).
    private func dataDir(computers: Bool = false, computersText: String? = nil) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-stale-recount-\(UUID().uuidString)", isDirectory: true)
        roots.append(dir)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd'T'HHmmss"
        let stamp = format.string(from: now.addingTimeInterval(-3_600))
        func put(_ kind: String, _ payload: Any) throws {
            let folder = dir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: payload)
                .write(to: folder.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        try put("security", [["section": "summary", "data": [
            "total_devices": 9, "filevault_encrypted": 9, "sip_enabled": 9,
            "firewall_enabled": 9, "gatekeeper_enabled": 9]]])
        try put("device-compliance", complianceRows)
        if computers { try put("computers", computersRows()) }
        if let computersText {
            let folder = dir.appendingPathComponent("computers", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(computersText.utf8).write(
                to: folder.appendingPathComponent("computers_\(stamp).json"))
        }
        return dir
    }

    private func written(_ yaml: String, dataDir: URL) throws -> DailySummary {
        let summaries = dataDir.appendingPathComponent("summaries", isDirectory: true)
        ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
            .emitSummaryJSON(summariesDir: summaries, day: now)
        return try XCTUnwrap(SummaryJSONParser.parseDirectory(summaries).first)
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { stored.append(line.text) } }
        var all: [String] { lock.withLock { stored } }
    }

    /// The day's summary and the lines the writer logged for it.
    private func writtenWithLog(
        _ yaml: String, dataDir: URL
    ) throws -> (summary: DailySummary, lines: [String]) {
        let summaries = dataDir.appendingPathComponent("summaries", isDirectory: true)
        let lines = Lines()
        ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
            .emitSummaryJSON(summariesDir: summaries, day: now, onLine: { lines.add($0) })
        return (try XCTUnwrap(SummaryJSONParser.parseDirectory(summaries).first), lines.all)
    }

    /// The summary as a build before 2.13 wrote it: the same count, no rule or ages.
    private func legacy(_ summary: DailySummary) throws -> DailySummary {
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any])
        object["staleRule"] = nil
        object["staleAges"] = nil
        return try JSONDecoder().decode(
            DailySummary.self, from: JSONSerialization.data(withJSONObject: object))
    }

    func testAgesCountWhatTheRuleCountsAtEveryThreshold() throws {
        let rows = try JSONDecoder().decode(
            [DeviceComplianceRow].self,
            from: JSONSerialization.data(withJSONObject: complianceRows))
        let rule = StaleRule(days: 30)
        let ages = StaleAgeCounts.measure(rows, rule: rule, computers: nil, now: now).ages
        for days in [0, 3, 19, 20, 30, 31, 45, 60, 61, 999, 1000] {
            XCTAssertEqual(
                ages.count(atDays: days),
                rows.filter { $0.isStale(rule.with(days: days), computers: nil, now: now) }.count,
                "at \(days) days")
        }
        XCTAssertNil(ages.count(atDays: 1001), "past the buckets")
    }

    /// The recount reads a day's file saved in its envelope as the same rows saved bare.
    func testARecountReadsTheRowsOfAnEnvelope() throws {
        func ages(enveloped: Bool) throws -> StaleAgeCounts? {
            let dir = try dataDir()
            if enveloped {
                let folder = dir.appendingPathComponent("device-compliance", isDirectory: true)
                let file = try XCTUnwrap(try FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: nil).first)
                try JSONSerialization.data(withJSONObject: ["results": complianceRows])
                    .write(to: file)
            }
            return TrendStore.snapshotStaleAges(
                days: ["2026-03-01"], rule: StaleRule(days: 30), dataDir: dir)["2026-03-01"]
        }
        let bare = try XCTUnwrap(try ages(enveloped: false))
        XCTAssertEqual(try ages(enveloped: true), bare)
    }

    /// Past the buckets (`stale_device_days` above 1000) the writer counts the rows itself, under
    /// the rule it measured with: the check-in alone when the basis needs a `computers` snapshot
    /// there is not. 1500 days, never inventoried and flagged are stale; the configured contact
    /// basis would age no row and count the flagged one alone.
    func testAThresholdPastTheBucketsCountsUnderTheAppliedRule() throws {
        let summary = try written(
            "thresholds:\n  stale_device_days: 1001\n  stale_basis: [contact]\n",
            dataDir: try dataDir())
        XCTAssertNil(summary.staleAges?.count(atDays: 1001), "the buckets cannot answer it")
        XCTAssertEqual(summary.staleCount, 3)
    }

    func testTheWriterRecordsTheRuleAndAgesBehindItsCount() throws {
        let summary = try written("", dataDir: try dataDir())
        XCTAssertEqual(summary.staleCount, 6, "31, 46, 61, 1500, never, flagged")
        XCTAssertEqual(summary.staleRule, RecordedStaleRule(StaleRule(days: 30)))
        XCTAssertEqual(summary.staleAges?.count(atDays: 30), summary.staleCount)
    }

    /// The upgrade must not move anyone's history: a day recounted under the rule it was
    /// written with reads what the writer recorded.
    func testRecountUnderTheUnchangedRuleEqualsWhatTheWriterRecorded() throws {
        for (yaml, computers) in [
            ("", false),
            ("thresholds:\n  stale_device_days: 45\n", false),
            ("thresholds:\n  stale_basis: [check_in, inventory]\n", true),
        ] {
            let dir = try dataDir(computers: computers)
            let summary = try written(yaml, dataDir: dir)
            let rule = try ConfigLoader.loadFromString(yaml).staleRule
            let fromAges = TrendStore.resolvingStale([summary], rule: rule, dataDir: nil)
            let fromSnapshot = TrendStore.snapshotStaleAges(
                days: [summary.date], rule: rule, dataDir: dir)[summary.date]
            XCTAssertEqual(fromAges.first?.staleCount, summary.staleCount, yaml)
            XCTAssertEqual(fromSnapshot?.count(atDays: rule.days), summary.staleCount, yaml)
            // A day from before 2.13 is left as recorded while the rule has not changed.
            let unchanged = TrendStore.resolvingStale([try legacy(summary)], rule: rule, dataDir: dir)
            XCTAssertEqual(unchanged.first?.staleCount, summary.staleCount, yaml)
            XCTAssertNil(unchanged.first?.staleRule, yaml)
        }
    }

    func testAThresholdChangeRecountsTheDayFromItsAges() throws {
        let summary = try written("", dataDir: try dataDir())
        let resolved = try XCTUnwrap(
            TrendStore.resolvingStale([summary], rule: StaleRule(days: 45), dataDir: nil).first)
        XCTAssertEqual(resolved.staleCount, 5, "46, 61, 1500, never, flagged")
        XCTAssertEqual(resolved.staleRule, RecordedStaleRule(StaleRule(days: 45)))
    }

    func testALegacyDayIsMeasuredAgainFromItsOwnSnapshotOnceTheRuleChanges() throws {
        let dir = try dataDir()
        let summary = try legacy(try written("", dataDir: dir))
        XCTAssertNil(summary.staleRule)
        // A later day records the rule in force at the upgrade, 30 days.
        let upgraded = day("2026-03-02", stale: 6, rule: StaleRule(days: 30))
        let resolved = try XCTUnwrap(
            TrendStore.resolvingStale(
                [summary, upgraded], rule: StaleRule(days: 60), dataDir: dir, budget: 10)
                .first)
        XCTAssertEqual(resolved.staleCount, 4, "61, 1500, never, flagged")
        XCTAssertEqual(resolved.staleRule, RecordedStaleRule(StaleRule(days: 60)))
    }

    func testADayThatCannotBeCountedAgainKeepsWhatItRecorded() throws {
        let summary = try written("", dataDir: try dataDir())
        // Another basis needs the snapshots, which are gone.
        let basis = StaleRule(days: 30, basis: [.checkIn, .inventory])
        let resolved = try XCTUnwrap(
            TrendStore.resolvingStale([summary], rule: basis, dataDir: nil).first)
        XCTAssertEqual(resolved.staleCount, summary.staleCount)
        XCTAssertEqual(resolved.staleRule, summary.staleRule)
        let unknown = try legacy(summary)
        XCTAssertEqual(
            TrendStore.resolvingStale([unknown], rule: StaleRule(days: 45), dataDir: nil)
                .first?.staleCount,
            summary.staleCount)
        // Beside a day that records the upgrade rule, it takes that rule and is marked.
        let upgraded = day("2026-03-02", stale: 6, rule: StaleRule(days: 30))
        let resolvedPair = TrendStore.resolvingStale(
            [unknown, upgraded], rule: basis, dataDir: nil)
        XCTAssertEqual(resolvedPair.first?.staleRule, RecordedStaleRule(StaleRule(days: 30)))
    }

    /// A day that left unmanaged devices out is never measured from a snapshot, which holds
    /// every Mac: its recorded count stays, and its own ages still answer a new threshold.
    func testADayThatRecordsAFleetScopeIsNotMeasuredFromASnapshot() throws {
        let dir = try dataDir(computers: true)
        let whole = try written("", dataDir: dir)
        let marked = try whole.recording(RecordedFleetScope(macsKey: "unmanaged-out"))
        let basis = StaleRule(days: 30, basis: [.checkIn, .inventory])
        let plain = try XCTUnwrap(
            TrendStore.resolvingStale([whole], rule: basis, dataDir: dir, budget: 10).first)
        XCTAssertEqual(plain.staleCount, 8, "the unmarked day is measured again")
        let kept = try XCTUnwrap(
            TrendStore.resolvingStale([marked], rule: basis, dataDir: dir, budget: 10).first)
        XCTAssertEqual(kept.staleCount, marked.staleCount)
        XCTAssertEqual(kept.staleRule, marked.staleRule)
        XCTAssertNotNil(kept.fleetScope)
        // Another threshold on the same basis still reads the day's own ages.
        let longer = try XCTUnwrap(
            TrendStore.resolvingStale(
                [marked], rule: StaleRule(days: 60), dataDir: dir, budget: 10).first)
        XCTAssertEqual(longer.staleCount, 4, "61, 1500, never, flagged")
    }

    func testAnotherBasisIsMeasuredAgainWithTheComputersSnapshot() throws {
        let dir = try dataDir(computers: true)
        let summary = try written("", dataDir: dir)
        let basis = StaleRule(days: 30, basis: [.checkIn, .inventory])
        let resolved = try XCTUnwrap(
            TrendStore.resolvingStale([summary], rule: basis, dataDir: dir, budget: 10).first)
        // Inventory 30 days behind puts every Mac with a date past 30 days, plus never and
        // flagged.
        XCTAssertEqual(resolved.staleCount, 8)
        XCTAssertEqual(resolved.staleRule, RecordedStaleRule(basis))
    }

    func testMobileStaleRecountsFromItsAges() throws {
        let seen = [2, 40, 70].map { now.addingTimeInterval(Double(-$0) * 86_400) }
        let devices = seen.map { date -> MobileSummary.Device in
            var device = MobileSummary.Device()
            device.managed = true
            device.lastSeen = date
            return device
        }
        let mobile = try XCTUnwrap(
            MobileSummary.build(devices, latestByFeed: [:], staleDays: 30, now: now))
        XCTAssertEqual(mobile.stale, 2)
        let summary = DailySummary(
            date: "2026-03-01", totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", mobile: mobile)
        let resolved = TrendStore.resolvingStale([summary], rule: StaleRule(days: 60), dataDir: nil)
        XCTAssertEqual(resolved.first?.mobile?.stale, 1)
        XCTAssertEqual(resolved.first?.mobile?.staleDays, 60)
    }

    func testTheRuleTravelsWithTheCountWhenADayIsFilled() throws {
        let earlier = try written("", dataDir: try dataDir())
        let later = DailySummary(
            date: earlier.date, totalDevices: 9, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        let filled = later.filling(from: earlier)
        XCTAssertEqual(filled.staleCount, earlier.staleCount)
        XCTAssertEqual(filled.staleRule, earlier.staleRule)
        XCTAssertEqual(filled.staleAges, earlier.staleAges)
    }

    func testDamagedAgesCostTheRecountNotTheDay() throws {
        let summary = try written("", dataDir: try dataDir())
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(summary)) as? [String: Any])
        object["staleAges"] = ["days": "nonsense", "older": -4]
        let decoded = try JSONDecoder().decode(
            DailySummary.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(decoded.staleCount, summary.staleCount)
        XCTAssertTrue(decoded.numbersAreInRange)
        XCTAssertEqual(decoded.staleAges?.count(atDays: 30), 0)
        XCTAssertGreaterThan(try XCTUnwrap(summary.staleCount), 0)
        XCTAssertNil(decoded.recountingStale(under: StaleRule(days: 60)),
                     "damaged ages must not recount a stale fleet to 0")
    }

    func testMobileAgesThatDoNotGiveBackTheRecordedCountAreNotRecounted() {
        let now = Date()
        var mobile = MobileSummary(managed: 5, unmanaged: 0, stale: 3)
        mobile.staleDays = 30
        mobile.staleAges = StaleAgeCounts(lastSeen: Array(repeating: now, count: 3), now: now)
        XCTAssertNil(mobile.recountingStale(atDays: 60), "ages say 0 stale, the day said 3")
        mobile.staleAges = StaleAgeCounts(
            lastSeen: Array(repeating: now.addingTimeInterval(-40 * 86_400), count: 3), now: now)
        XCTAssertEqual(mobile.recountingStale(atDays: 60)?.stale, 0)
    }

    private func day(_ date: String, stale: Int, rule: StaleRule?) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", staleRule: rule.map(RecordedStaleRule.init))
    }

    func testAnUnknownRuleIsNeverADefinitionChange() {
        let days = [day("2026-02-01", stale: 4, rule: nil),
                    day("2026-02-02", stale: 4, rule: StaleRule(days: 30))]
        XCTAssertTrue(TrendStore.definitionChangeDates(of: .stale, in: days).isEmpty)
        XCTAssertTrue(DailySummary.staleComparable(days[0], days[1]))
    }

    func testDaysCountedUnderDifferentRulesAreMarkedAndExplained() throws {
        let days = [day("2026-02-01", stale: 4, rule: StaleRule(days: 30)),
                    day("2026-02-02", stale: 2, rule: StaleRule(days: 45, basis: [.checkIn, .inventory]))]
        XCTAssertEqual(TrendStore.definitionChangeDates(of: .stale, in: days).count, 1)
        XCTAssertEqual(TrendStore.definitionChangeDates(of: .activeDevices, in: days).count, 1)
        let reason = try XCTUnwrap(TrendStore.definitionChangeReason(of: .stale, in: days))
        XCTAssertTrue(reason.contains("45 days") && reason.contains("30 days"), reason)
        XCTAssertTrue(reason.contains("check-in or inventory update"), reason)
        XCTAssertFalse(DailySummary.staleComparable(days[0], days[1]))
    }

    /// An older build recorded the typed days uncapped. `StaleRule` holds them to the bound, so a
    /// day recorded at 5000 and one at 3650 read as the same rule: the counts compare when they
    /// were taken under different definitions.
    func testADayRecordedPastTheBoundDoesNotCompareWithTheBoundedRule() {
        var past = RecordedStaleRule(StaleRule(days: 30))
        past.days = StaleRule.maxDays + 1_350
        let before = DailySummary(
            date: "2026-02-01", totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: 4, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", staleRule: past)
        let bounded = day("2026-02-02", stale: 4, rule: StaleRule(days: StaleRule.maxDays))
        XCTAssertFalse(DailySummary.staleRuleComparable(before, bounded))
        XCTAssertFalse(DailySummary.staleRuleComparable(bounded, before))
        XCTAssertTrue(DailySummary.staleRuleComparable(bounded, bounded))
        XCTAssertTrue(DailySummary.staleRuleComparable(before, before))
    }

    /// Days alone are not the rule: the same days over a different basis count other devices, and
    /// two days both past the bound are two rules though `StaleRule` holds both to one. A basis
    /// word this build does not know has no `StaleRule` and compares as the word it is.
    func testRulesCompareOnTheirDaysAndBasisAsWellAsTheBoundedRule() throws {
        func recorded(_ rule: RecordedStaleRule) -> DailySummary {
            DailySummary(
                date: "2026-02-01", totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
                staleCount: 4, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli", staleRule: rule)
        }
        func comparable(_ one: RecordedStaleRule, _ two: RecordedStaleRule) -> Bool {
            DailySummary.staleRuleComparable(recorded(one), recorded(two))
        }
        let contactOnly = RecordedStaleRule(StaleRule(days: 30, basis: [.contact]))
        let checkInOnly = RecordedStaleRule(StaleRule(days: 30, basis: [.checkIn]))
        XCTAssertFalse(comparable(contactOnly, checkInOnly))
        var five = RecordedStaleRule(StaleRule(days: 30)), six = five
        five.days = StaleRule.maxDays + 1_350
        six.days = StaleRule.maxDays + 2_350
        XCTAssertFalse(comparable(five, six), "both past the bound, two different typed values")
        let future = try XCTUnwrap(RecordedStaleRule(key: "30d:futureword"))
        let other = try XCTUnwrap(RecordedStaleRule(key: "30d:otherword"))
        XCTAssertTrue(comparable(future, future))
        XCTAssertFalse(comparable(future, other))
    }

    func testTheRecordedRuleRoundTripsThroughItsKey() {
        let rule = RecordedStaleRule(StaleRule(days: 45, basis: [.contact, .checkIn]))
        XCTAssertEqual(RecordedStaleRule(key: rule.key), rule)
        XCTAssertNil(RecordedStaleRule(key: "nonsense"))
    }

    func testNoTimeLeftMeasuresNothingNew() throws {
        let dir = try dataDir()
        let ages = TrendStore.snapshotStaleAges(
            days: ["2026-03-01"], rule: StaleRule(days: 30),
            dataDir: dir, budget: 0)
        XCTAssertTrue(ages.isEmpty)
    }

    /// The one device-compliance snapshot in `dir`, and the day it counts for.
    private func onlySnapshot(in dir: URL) throws -> (file: URL, day: String) {
        let folder = dir.appendingPathComponent("device-compliance", isDirectory: true)
        let name = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: folder.path).first)
        return (folder.appendingPathComponent(name),
                SummaryJSONParser.dateFormatter.string(from: now.addingTimeInterval(-3_600)))
    }

    /// A day saved under another spelling, or flat in the data folder, is measured as the report
    /// reads it: the recount listed the kind's own folder only and left such a day unmeasured.
    func testTheRecountMeasuresADaySavedUnderAnotherSpellingOrFlat() throws {
        let fm = FileManager.default
        let rule = StaleRule(days: 30)
        for flat in [false, true] {
            let dir = try dataDir()
            let (file, day) = try onlySnapshot(in: dir)
            let stamp = file.lastPathComponent
                .replacingOccurrences(of: "device-compliance_", with: "")
            let moved = flat
                ? dir.appendingPathComponent("device-compliance_\(stamp)")
                : dir.appendingPathComponent("device_compliance/device_compliance_\(stamp)")
            try fm.createDirectory(
                at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: file, to: moved)
            try fm.removeItem(at: file.deletingLastPathComponent())
            XCTAssertNotNil(
                TrendStore.snapshotStaleAges(days: [day], rule: rule, dataDir: dir)[day],
                flat ? "flat in the data folder" : "device_compliance")
        }
        let basis = try ConfigLoader.loadFromString("thresholds:\n  stale_basis: [check_in, inventory]\n")
            .staleRule
        let dir = try dataDir(computers: true)
        let (_, day) = try onlySnapshot(in: dir)
        try fm.moveItem(
            at: dir.appendingPathComponent("computers"),
            to: dir.appendingPathComponent("computers-list"))
        try fm.contentsOfDirectory(atPath: dir.appendingPathComponent("computers-list").path)
            .forEach {
                try fm.moveItem(
                    at: dir.appendingPathComponent("computers-list/\($0)"),
                    to: dir.appendingPathComponent(
                        "computers-list/\($0.replacingOccurrences(of: "computers_", with: "computers-list_"))"))
            }
        XCTAssertNotNil(
            TrendStore.snapshotStaleAges(days: [day], rule: basis, dataDir: dir)[day],
            "the computers read for a check-in basis comes from computers-list")
    }

    /// A plain file where one spelling's folder belongs takes that spelling out of today's pick,
    /// not out of history: the dated flat files beside it still remeasure their day.
    func testAPlainFileAtASpellingKeepsItsDatedFlatFilesForTheRecount() throws {
        let basis = try ConfigLoader.loadFromString(
            "thresholds:\n  stale_basis: [check_in, inventory]\n").staleRule
        let fm = FileManager.default
        let dir = try dataDir(computers: true)
        let (_, day) = try onlySnapshot(in: dir)
        let folder = dir.appendingPathComponent("computers", isDirectory: true)
        let name = try XCTUnwrap(fm.contentsOfDirectory(atPath: folder.path).first)
        let flat = name.replacingOccurrences(of: "computers_", with: "computers-list_")
        try fm.moveItem(at: folder.appendingPathComponent(name), to: dir.appendingPathComponent(flat))
        try fm.removeItem(at: folder)
        // An old spelling, so today's pick passes over its flat files.
        try Data("x".utf8).write(to: dir.appendingPathComponent("computers-list"))
        XCTAssertNil(CoreDashboard.newestSnapshot(
            names: CoreDashboard.spellings(of: "computers"), dataDir: dir))
        XCTAssertNotNil(
            TrendStore.snapshotStaleAges(days: [day], rule: basis, dataDir: dir)[day])
    }

    /// A `null` newest compliance snapshot is passed over for the newest earlier one that has
    /// rows, as one that does not decode is, and never pins the day to zero stale Macs.
    func testANullNewestSnapshotDoesNotPinTheDayToZero() throws {
        let dir = try dataDir()
        let (file, day) = try onlySnapshot(in: dir)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd'T'HHmmss"
        let earlier = file.deletingLastPathComponent().appendingPathComponent(
            "device-compliance_\(format.string(from: now.addingTimeInterval(-7_200))).json")
        try Data(contentsOf: file).write(to: earlier)
        try Data("null".utf8).write(to: file)
        let rule = StaleRule(days: 30)
        let ages = try XCTUnwrap(
            TrendStore.snapshotStaleAges(days: [day], rule: rule, dataDir: dir)[day])
        XCTAssertGreaterThan(ages.count(atDays: rule.days) ?? 0, 0)
    }

    /// A snapshot holding `[]` is measured as zero stale, as it always was, so a changed
    /// threshold recounts its day to 0 and not to no figure: only a `null` file is passed over.
    func testAnEmptyListIsStillMeasuredAsZeroStale() throws {
        let dir = try dataDir()
        let (file, day) = try onlySnapshot(in: dir)
        try Data("[]".utf8).write(to: file)
        let rule = StaleRule(days: 30)
        let ages = try XCTUnwrap(
            TrendStore.snapshotStaleAges(days: [day], rule: rule, dataDir: dir)[day])
        XCTAssertEqual(ages.count(atDays: rule.days), 0)
    }

    /// A read that fails once (a file evicted or busy) records nothing, so the next load
    /// measures the day instead of keeping its old-rule count for good.
    func testASnapshotThatWasUnreadableOnceIsMeasuredOnTheNextLoad() throws {
        let dir = try dataDir()
        let (file, day) = try onlySnapshot(in: dir)
        let rule = StaleRule(days: 45)
        chmod(file.path, 0o000)
        defer { chmod(file.path, 0o644) }
        try XCTSkipIf(access(file.path, R_OK) == 0, "the file is readable whatever its mode")
        XCTAssertNil(TrendStore.snapshotStaleAges(days: [day], rule: rule, dataDir: dir)[day])
        chmod(file.path, 0o644)
        XCTAssertNotNil(TrendStore.snapshotStaleAges(days: [day], rule: rule, dataDir: dir)[day])
    }

    /// A file that does not decode fails the same way every time, so it is recorded and not
    /// read again while its name and size stay.
    func testASnapshotThatDoesNotDecodeIsNotReadAgain() throws {
        let dir = try dataDir()
        let (file, day) = try onlySnapshot(in: dir)
        let good = try Data(contentsOf: file)
        try Data(repeating: 0x78, count: good.count).write(to: file)
        let rule = StaleRule(days: 45)
        XCTAssertNil(TrendStore.snapshotStaleAges(days: [day], rule: rule, dataDir: dir)[day])
        try good.write(to: file)
        XCTAssertNil(TrendStore.snapshotStaleAges(days: [day], rule: rule, dataDir: dir)[day],
                     "the unusable record for this name and size stands")
    }

    /// A load that began before another saved still keeps what the other measured.
    func testOverlappingLoadsKeepEachOthersMeasurements() throws {
        let dir = try dataDir()
        let (_, today) = try onlySnapshot(in: dir)
        let earlier = now.addingTimeInterval(-10 * 86_400)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd'T'HHmmss"
        let folder = dir.appendingPathComponent("device-compliance", isDirectory: true)
        try JSONSerialization.data(withJSONObject: complianceRows).write(
            to: folder.appendingPathComponent("device-compliance_\(format.string(from: earlier)).json"))
        let before = SummaryJSONParser.dateFormatter.string(from: earlier)
        let rule = StaleRule(days: 45)
        var interleaved = false
        let first = TrendStore.measureStaleDays(
            days: [today], rule: rule, dataDir: dir, shouldStop: {
                if !interleaved {
                    interleaved = true
                    _ = TrendStore.snapshotStaleAges(days: [before], rule: rule, dataDir: dir)
                }
                return false
            })
        XCTAssertNotNil(first.ages[today])
        let cached = TrendStore.snapshotStaleAges(
            days: [today, before], rule: rule, dataDir: dir, budget: 0)
        XCTAssertNotNil(cached[today])
        XCTAssertNotNil(cached[before], "the overlapping load's entry survived this load's save")
    }

    func testAnInventorySnapshotPastTheCacheAgeIsNotRead() throws {
        let dir = try dataDir(computers: true)
        let summary = try written("", dataDir: dir)
        let basis = StaleRule(days: 30, basis: [.checkIn, .inventory])
        // Both snapshots carry one stamp, so any limit keeps the pair; a negative one is no limit.
        XCTAssertNotNil(TrendStore.snapshotStaleAges(
            days: [summary.date], rule: basis, dataDir: dir, computersMaxAgeHours: -1)[summary.date])
        let other = try dataDir(computers: false)
        XCTAssertNil(TrendStore.snapshotStaleAges(
            days: [summary.date], rule: basis, dataDir: other)[summary.date])
    }

    func testAPeriodReportRowAcrossARuleChangeExplainsItself() {
        XCTAssertNotNil(PeriodReportModel.definitionNote(for: "staleCount"))
    }

    func testOnTheMainThreadOnlyAgesAlreadyMeasuredAreUsed() throws {
        let dir = try dataDir(computers: true)
        let summary = try written("", dataDir: dir)
        let basis = StaleRule(days: 30, basis: [.checkIn, .inventory])
        XCTAssertTrue(Thread.isMainThread)
        XCTAssertEqual(
            TrendStore.resolvingStale([summary], rule: basis, dataDir: dir).first?.staleCount,
            summary.staleCount, "nothing measured yet, so the day keeps its count")
        _ = TrendStore.resolvingStale([summary], rule: basis, dataDir: dir, budget: 10)
        XCTAssertEqual(
            TrendStore.resolvingStale([summary], rule: basis, dataDir: dir).first?.staleCount, 8,
            "measured once, so the main thread reads it")
    }

    func testAConfigThatDoesNotLoadLeavesEveryDayAsRecorded() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-StaleConfig-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let workspace = workspaces.appendingPathComponent("staleconfigprof", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let summary = try written("thresholds:\n  stale_device_days: 45\n", dataDir: try dataDir())
        XCTAssertEqual(summary.staleCount, 5)
        let file = workspace.appendingPathComponent("config.yaml")
        try "thresholds: [not, a, mapping\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ConfigLoader.loadIfPresent(from: file),
                             "the fixture must not load, or this proves nothing")
        let resolved = TrendStore.resolvingStale([summary], profile: "staleconfigprof")
        XCTAssertEqual(resolved.first?.staleCount, 5, "not recounted at the default 30 days")
        // A dangling link is a config.yaml that does not load: also left as recorded.
        try FileManager.default.removeItem(at: workspace.appendingPathComponent("config.yaml"))
        try FileManager.default.createSymbolicLink(
            atPath: workspace.appendingPathComponent("config.yaml").path,
            withDestinationPath: root.appendingPathComponent("gone.yaml").path)
        XCTAssertThrowsError(try ConfigLoader.loadIfPresent(from: file), "the link must not load")
        XCTAssertEqual(TrendStore.resolvingStale([summary], profile: "staleconfigprof")
            .first?.staleCount, 5, "a dangling link is not the default rule")
        // No config.yaml at all: the default rule applies.
        try FileManager.default.removeItem(at: workspace.appendingPathComponent("config.yaml"))
        XCTAssertEqual(TrendStore.resolvingStale([summary], profile: "staleconfigprof")
            .first?.staleCount, 6)
    }

    func testTheStaleLabelNamesTheWorkspaceThreshold() {
        XCTAssertEqual(TrendSeries.Metric.stale.displayLabel(benchmarkLabel: nil, staleDays: 45),
                       "Stale Computers (>45d)")
        XCTAssertEqual(TrendSeries.Metric.stale.displayLabel(benchmarkLabel: nil),
                       "Stale Computers (>30d)")
    }

    // MARK: Days without a snapshot of their own

    /// A data folder with the fixture's `device-compliance` rows stamped at noon on each of
    /// `days` (yyyy-MM-dd).
    private func snapshots(on days: [String], computers: Bool = false) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-stale-days-\(UUID().uuidString)", isDirectory: true)
        roots.append(dir)
        for kind in ["device-compliance"] + (computers ? ["computers"] : []) {
            let folder = dir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for day in days {
                let stamp = day.replacingOccurrences(of: "-", with: "") + "T120000"
                let rows: Any = kind == "computers" ? computersRows() : complianceRows
                try JSONSerialization.data(withJSONObject: rows)
                    .write(to: folder.appendingPathComponent("\(kind)_\(stamp).json"))
            }
        }
        return dir
    }

    private func legacyDay(_ date: String, stale: Int?) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
            staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
    }

    private func resolved(
        _ days: [DailySummary], rule: StaleRule, dir: URL, cacheHours: Int = 168
    ) -> [DailySummary] {
        TrendStore.resolvingStale(
            days, rule: rule, dataDir: dir, computersMaxAgeHours: cacheHours, budget: 60)
            .sorted { $0.date < $1.date }
    }

    /// The fixture counts 6 stale at 30 days and 5 at 45.
    private let fiveDays = ["2026-02-24", "2026-02-25", "2026-02-26", "2026-02-27", "2026-02-28"]

    func testADayWithoutItsOwnSnapshotIsCountedFromTheOneItsSummaryRead() throws {
        // Snapshots every few days, summaries daily: the days between read the last snapshot.
        let dir = try snapshots(on: ["2026-02-24", "2026-02-27", "2026-02-28"])
        let days = fiveDays.dropLast().map { legacyDay($0, stale: 6) }
            + [day("2026-02-28", stale: 6, rule: StaleRule(days: 30))]
        let out = resolved(days, rule: StaleRule(days: 45), dir: dir)
        XCTAssertEqual(out.map(\.staleCount), [5, 5, 5, 5, 5])
        XCTAssertTrue(TrendStore.definitionChangeDates(of: .stale, in: out).isEmpty)
    }

    func testTheFirstDayThatCannotBeCountedAgainKeepsEveryOlderDay() throws {
        // 02-25 to 02-27 have nothing inside a 48 h cache age; 02-24 could be counted again
        // from its own snapshot but stays as recorded, so the definition changes once.
        let dir = try snapshots(on: ["2026-02-24", "2026-02-28"])
        let days = fiveDays.map { legacyDay($0, stale: 6) }
            + [day("2026-03-01", stale: 6, rule: StaleRule(days: 30))]
        let out = resolved(days, rule: StaleRule(days: 45), dir: dir, cacheHours: 48)
        XCTAssertEqual(out.map(\.staleCount), [6, 6, 6, 6, 5, 5])
        XCTAssertEqual(out.prefix(4).map { $0.staleRule?.rule }, Array(repeating: StaleRule(days: 30), count: 4))
        XCTAssertEqual(TrendStore.definitionChangeDates(of: .stale, in: out).count, 1)
    }

    func testASnapshotThatDoesNotGiveTheRecordedCountIsNotUsed() throws {
        // 02-27 recorded 9, which the snapshot it would borrow does not give at 30 days: the
        // summary read something else, so it and every older day stay as recorded.
        let dir = try snapshots(on: ["2026-02-24", "2026-02-26", "2026-02-28"])
        let days = [legacyDay("2026-02-24", stale: 6), legacyDay("2026-02-25", stale: 6),
                    legacyDay("2026-02-26", stale: 6), legacyDay("2026-02-27", stale: 9),
                    day("2026-02-28", stale: 6, rule: StaleRule(days: 30))]
        let out = resolved(days, rule: StaleRule(days: 45), dir: dir)
        XCTAssertEqual(out.map(\.staleCount), [6, 6, 6, 9, 5])
        XCTAssertEqual(TrendStore.definitionChangeDates(of: .stale, in: out).count, 1)
    }

    func testARuleThatCountsInventoryTakesOnlyTheDaysOwnSnapshot() throws {
        // The inventory date was aged against the summary's write time, which no summary
        // records, so 02-27 does not borrow 02-26's snapshot.
        let dir = try snapshots(on: ["2026-02-26", "2026-02-28"], computers: true)
        let days = [legacyDay("2026-02-26", stale: 6), legacyDay("2026-02-27", stale: 6),
                    day("2026-02-28", stale: 6, rule: StaleRule(days: 30))]
        let rule = StaleRule(days: 30, basis: [.checkIn, .inventory])
        let out = resolved(days, rule: rule, dir: dir)
        XCTAssertNotEqual(out[2].staleRule?.rule, StaleRule(days: 30))
        XCTAssertEqual(out[1].staleRule?.rule, StaleRule(days: 30))
        XCTAssertEqual(out[0].staleRule?.rule, StaleRule(days: 30), "kept: 02-27 stopped the run")
        XCTAssertEqual(TrendStore.definitionChangeDates(of: .stale, in: out).count, 1)
    }

    func testADayWithNoStaleCountDoesNotStopTheRun() throws {
        let dir = try snapshots(on: ["2026-02-26", "2026-02-28"])
        let days = [legacyDay("2026-02-26", stale: 6), legacyDay("2026-02-27", stale: nil),
                    day("2026-02-28", stale: 6, rule: StaleRule(days: 30))]
        let out = resolved(days, rule: StaleRule(days: 45), dir: dir)
        XCTAssertEqual(out.map(\.staleCount), [5, nil, 5])
        XCTAssertTrue(TrendStore.definitionChangeDates(of: .stale, in: out).isEmpty)
    }

    func testAnOlderMobileStaleCountKeepsTheThresholdItWasCountedAt() throws {
        let rows = try JSONDecoder().decode(
            [DeviceComplianceRow].self,
            from: JSONSerialization.data(withJSONObject: complianceRows))
        var legacyMobile = MobileSummary(managed: 9, unmanaged: 0)
        legacyMobile.stale = 6
        var recorded = legacyMobile
        recorded.staleDays = 30
        recorded.staleAges = StaleAgeCounts.measure(
            rows, rule: StaleRule(days: 30), computers: nil, now: now).ages
        let older = legacyDay("2026-02-27", stale: nil).withBackfilledMobile(legacyMobile)
        let newer = legacyDay("2026-02-28", stale: nil).withBackfilledMobile(recorded)
        let out = TrendStore.resolvingStale([older, newer], rule: StaleRule(days: 45), dataDir: nil)
            .sorted { $0.date < $1.date }
        XCTAssertEqual(out.map { $0.mobile?.stale }, [6, 5])
        XCTAssertEqual(out.map { $0.mobile?.staleDays }, [30, 45])
        XCTAssertFalse(DailySummary.mobileStaleComparable(out[0], out[1]))
        XCTAssertEqual(TrendStore.definitionChangeDates(of: .mobileStale, in: out).count, 1)
    }

    // MARK: - A computers file the basis needs and cannot read

    private let contactBasis = "thresholds:\n  stale_basis: [contact]\n"

    /// A basis that counts the inventory or contact date reads those dates from the computers
    /// snapshot. A file there that is `null` or cut off gives none, and a count taken from the
    /// check-in alone under it would be stored as that day's figure, saying nothing. The day
    /// carries no stale count, ages, rule or source, and the run log says why once.
    func testABasisThatNeedsComputersLeavesTheStaleFiguresOutWhenTheFileCannotBeRead() throws {
        for text in ["null", #"{"cut off":"#] {
            let (summary, lines) = try writtenWithLog(
                contactBasis, dataDir: try dataDir(computersText: text))
            XCTAssertNil(summary.staleCount, text)
            XCTAssertNil(summary.staleRule, text)
            XCTAssertNil(summary.staleAges, text)
            XCTAssertNil(summary.staleSource, text)
            let warns = lines.filter { $0.hasPrefix("[warn]") && $0.contains("stale") }
            XCTAssertEqual(warns.count, 1, "\(text): \(lines)")
            XCTAssertTrue(warns.first?.contains("computers snapshot") == true, "\(warns)")
        }
    }

    /// The same basis with the file read, a basis that needs no computers file, and no file at
    /// all (the check-in alone, as before) each measure the day and warn of nothing.
    func testTheStaleFiguresAreMeasuredWhenTheFileReadsOrTheBasisNeedsNoneOrThereIsNone() throws {
        let cases: [(String, URL)] = [
            ("read", try dataDir(computers: true)),
            ("check-in basis, null file", try dataDir(computersText: "null")),
            ("no file", try dataDir())]
        for (name, dir) in cases {
            let yaml = name == "check-in basis, null file" ? "" : contactBasis
            let (summary, lines) = try writtenWithLog(yaml, dataDir: dir)
            XCTAssertNotNil(summary.staleCount, name)
            XCTAssertNotNil(summary.staleRule, name)
            XCTAssertNotNil(summary.staleAges, name)
            XCTAssertNotNil(summary.staleSource, name)
            XCTAssertTrue(lines.filter { $0.hasPrefix("[warn]") }.isEmpty, "\(name): \(lines)")
        }
    }

    /// The gap is the day's own: the recount that follows a rule change leaves it empty and does
    /// not take a count for it from the check-in dates of the snapshot it could not read from.
    func testAnUnmeasuredDayStaysAGapWhenTheRuleChanges() throws {
        let dir = try dataDir(computersText: "null")
        let gap = try writtenWithLog(contactBasis, dataDir: dir).summary
        XCTAssertNil(gap.staleCount)
        let resolved = TrendStore.resolvingStale(
            [gap], rule: StaleRule(days: 45, basis: [.contact]), dataDir: dir, budget: 10)
        XCTAssertNil(resolved.first?.staleCount)
        XCTAssertNil(resolved.first?.staleRule)
    }

    /// A rebuild of the same day that cannot read the computers file records no stale figures, and
    /// `filling` keeps the count an earlier run of that day measured from a file that read.
    func testASameDayRebuildThatCannotReadComputersKeepsTheEarlierRunsCount() throws {
        let morning = try written(contactBasis, dataDir: try dataDir(computers: true))
        XCTAssertNotNil(morning.staleCount)
        let evening = try writtenWithLog(
            contactBasis, dataDir: try dataDir(computersText: "null")).summary
        XCTAssertNil(evening.staleCount)
        let merged = evening.filling(from: morning)
        XCTAssertEqual(merged.staleCount, morning.staleCount)
        XCTAssertEqual(merged.staleRule, morning.staleRule)
        XCTAssertEqual(merged.staleAges, morning.staleAges)
    }

    /// A computers file the app refuses to read (a folder where the newest file should be, or a
    /// kind folder that is a plain file) is a file that is there, not a missing one: the day
    /// records no check-in-only count under a basis that counts more, as for a `null` file.
    func testARefusedComputersFileLeavesTheStaleFiguresOutLikeAnUnreadableOne() throws {
        let stamp = "20260301T060000"
        let layouts: [(String, (URL) throws -> Void)] = [
            ("newest file is a folder", { dir in
                try FileManager.default.createDirectory(
                    at: dir.appendingPathComponent("computers/computers_\(stamp).json"),
                    withIntermediateDirectories: true)
            }),
            ("kind folder is a plain file", { dir in
                try Data("x".utf8).write(to: dir.appendingPathComponent("computers"))
            })]
        for (name, stage) in layouts {
            let dir = try dataDir()
            try stage(dir)
            let (summary, lines) = try writtenWithLog(contactBasis, dataDir: dir)
            XCTAssertNil(summary.staleCount, name)
            XCTAssertNil(summary.staleRule, name)
            XCTAssertNil(summary.staleSource, name)
            let warns = lines.filter { $0.hasPrefix("[warn]") && $0.contains("stale count") }
            XCTAssertEqual(warns.count, 1, "\(name): \(lines)")
            let checkIn = try writtenWithLog("", dataDir: dir).summary
            XCTAssertNotNil(checkIn.staleCount, "\(name): a check-in-only basis never reads it")
        }
    }

    /// A plain file named like another spelling of the computers kind beside a healthy `computers`
    /// folder takes nothing from the day: its figures are measured, as before the file was there
    /// (it had stopped every pick of the kind, and the alert rules on those figures with them).
    func testAStrayPlainFileUnderAnotherComputersSpellingKeepsTheDaysFigures() throws {
        let dir = try dataDir(computers: true)
        try Data("x".utf8).write(to: dir.appendingPathComponent("computers_list"))
        let written = try writtenWithLog(contactBasis, dataDir: dir)
        XCTAssertNotNil(written.summary.staleCount)
        XCTAssertTrue(written.lines.filter { $0.hasPrefix("[warn]") }.isEmpty, "\(written.lines)")
    }

    /// `[]` is a computers snapshot of no Macs, so the day is measured and nothing is warned; a
    /// JSON object with no list in it is a file that holds no list, as `null` is.
    func testAnEmptyComputersListIsMeasuredAndAnObjectWithNoListIsNot() throws {
        let empty = try writtenWithLog(contactBasis, dataDir: try dataDir(computersText: "[]"))
        XCTAssertNotNil(empty.summary.staleCount)
        XCTAssertTrue(empty.lines.filter { $0.hasPrefix("[warn]") }.isEmpty, "\(empty.lines)")
        let object = try writtenWithLog(
            contactBasis, dataDir: try dataDir(computersText: #"{"x": 1}"#))
        XCTAssertNil(object.summary.staleCount)
        XCTAssertEqual(object.lines.filter { $0.hasPrefix("[warn]") && $0.contains("stale") }.count, 1)
    }

    /// Through the real writer: a morning run measured the day from a readable computers file, the
    /// file is then damaged and the evening run rebuilds the day. The day keeps the morning's
    /// stale count, rule, ages and source, and the evening run says why it measured none.
    func testAnEveningRunOverADamagedComputersFileKeepsTheMorningsFigures() throws {
        let dir = try dataDir(computers: true)
        let summaries = dir.appendingPathComponent("summaries", isDirectory: true)
        let config = try ConfigLoader.loadFromString(contactBasis)
        ReportEngine(config: config, dataDir: dir).emitSummaryJSON(summariesDir: summaries, day: now)
        let morning = try XCTUnwrap(SummaryJSONParser.parseDirectory(summaries).first)
        XCTAssertNotNil(morning.staleCount)

        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: dir.appendingPathComponent("computers"), includingPropertiesForKeys: nil).first)
        try Data("null".utf8).write(to: file)
        let lines = Lines()
        ReportEngine(config: config, dataDir: dir).emitSummaryJSON(
            summariesDir: summaries, day: now, onLine: { lines.add($0) })
        let evening = try XCTUnwrap(SummaryJSONParser.parseDirectory(summaries).first)
        XCTAssertEqual(evening.staleCount, morning.staleCount)
        XCTAssertEqual(evening.staleRule, morning.staleRule)
        XCTAssertEqual(evening.staleAges, morning.staleAges)
        XCTAssertEqual(evening.staleSource, morning.staleSource)
        XCTAssertTrue(lines.all.contains { $0.hasPrefix("[warn] stale count not measured") },
                      "\(lines.all)")
    }
}
