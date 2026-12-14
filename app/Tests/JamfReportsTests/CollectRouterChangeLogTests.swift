import Foundation
import os
import XCTest
@testable import JamfReports

/// Today's device changes after each collect (change log step 8-i): `CollectRouter.run` writes
/// the newest day's comparison for each source once the run is done and holds the tick lock,
/// and writes nothing for a failed run, a live peer, a Protect-only workspace or a run without
/// the lock. Day files are the captured jamf-cli rows (`computers-macos27`) copied under dated
/// names with one value changed; School rows are `SchoolRows`. The log is read back through
/// `ChangeLogStore` in the test root `JRC_TEST_WORKSPACES_ROOT` names.
@MainActor
final class CollectRouterChangeLogTests: XCTestCase {

    private nonisolated(unsafe) var root: URL!
    private nonisolated(unsafe) let fm = FileManager.default
    private let dayOne = "2026-12-10"
    private let dayTwo = "2026-12-11"
    private let dayThree = "2026-12-12"

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-changelog-router-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        root = root.resolvingSymlinksInPath()
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fm.removeItem(at: root)
    }

    // MARK: - Workspaces and day files

    private struct Space {
        let profile: String
        let workspace: URL
        let dataDir: URL
    }

    private func makeSpace(_ config: String? = nil) throws -> Space {
        let profile = "chg\(Int.random(in: 10_000...99_999))"
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try fm.createDirectory(
            at: workspace.appendingPathComponent("jamf-cli-data"),
            withIntermediateDirectories: true)
        try (config ?? "jamf_cli:\n  profile: \"\(profile)\"\n").write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        return Space(profile: profile, workspace: workspace,
                     dataDir: try WorkspacePaths.dataDir(for: profile))
    }

    private func stamp(_ day: String, _ time: String = "060000") -> String {
        day.replacingOccurrences(of: "-", with: "") + "T" + time
    }

    @discardableResult
    private func place(
        _ rows: [[String: Any]], kind: String, day: String, time: String = "060000", in space: Space
    ) throws -> URL {
        let folder = space.dataDir.appendingPathComponent(kind, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(kind)_\(stamp(day, time)).json")
        try JSONSerialization.data(withJSONObject: rows).write(to: file)
        return file
    }

    /// `count` copies of the one captured Mac row, ids and UDIDs `first...`, OS `os`.
    private func macRows(_ ids: ClosedRange<Int>, os: String = "27.3") throws -> [[String: Any]] {
        let file = TestFixtures.dir("jamf-cli-data")
            .appendingPathComponent("computers-macos27/computers-macos27.json")
        guard let base = try JSONSerialization.jsonObject(
            with: Data(contentsOf: file)) as? [[String: Any]], let first = base.first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return ids.map { id in
            var row = first
            row["id"] = "\(id)"
            row["udid"] = "00008112-FIXTURE\(String(format: "%08d", id))"
            var general = row["general"] as? [String: Any] ?? [:]
            general["name"] = "Lab-Mac-\(id)"
            row["general"] = general
            var system = row["operatingSystem"] as? [String: Any] ?? [:]
            system["version"] = os
            row["operatingSystem"] = system
            return row
        }
    }

    private func key(_ id: Int) -> String {
        "udid:00008112-fixture\(String(format: "%08d", id))"
    }

    private func macDay(
        _ day: String, _ rows: [[String: Any]], time: String = "060000", compliance: Bool = true,
        in space: Space
    ) throws {
        try place(rows, kind: "computers", day: day, time: time, in: space)
        if compliance { try place([], kind: "device-compliance", day: day, time: time, in: space) }
    }

    // MARK: - Running and reading

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func append(_ text: String) { lock.withLock { all.append(text) } }
        var texts: [String] { lock.withLock { all } }
    }

    @discardableResult
    private func route(
        _ space: Space, config: String? = nil, tiers: Set<CollectionTier> = [.refresh],
        force: Bool = false, lock: Bool = true, throwing: Error? = nil
    ) async throws -> [String] {
        let lines = Lines()
        let yaml = config ?? "jamf_cli:\n  profile: \"\(space.profile)\"\n"
        let hold = lock ? try temporaryTickLockHold() : nil
        defer { hold?.release() }
        try await TickLock.$bodyHold.withValue(hold) {
            try await CollectRouter.run(
                workspace: try WorkspaceID(validating: space.profile), tiers: tiers, force: force,
                config: try ConfigLoader.loadFromString(yaml),
                workspacePaths: WorkspacePaths.self,
                proCollect: { _, _, _, _, _, _, _ in
                    if let throwing { throw throwing }
                    return .collected
                },
                schoolCollect: { _, _, _, _, _, _ in },
                protectCollect: { _, _, _, _ in ["protect-alerts"] },
                resolved: { _ in nil },
                gate: { _, _, _, _, _, _ in .proceed(holdsClaim: false, coordinating: false) },
                locateJamfCLI: { nil },
                onLine: { lines.append($0.text) })
        }
        return lines.texts
    }

    private func store(_ space: Space) -> ChangeLogStore {
        ChangeLogStore(dataDir: space.dataDir, workspace: space.profile)
    }

    private func logRoot() -> URL {
        AppSupport.directory().appendingPathComponent("change-log", isDirectory: true)
    }

    private func log(_ space: Space) throws -> [ChangeLogLine] {
        let store = store(space)
        return try store.months().get().flatMap { try store.lines(month: $0).get().lines }
    }

    private func dayLines(_ space: Space, _ source: DeviceSource = .jamfProComputer)
        throws -> [DayLine] {
        try log(space).compactMap {
            if case .day(let line) = $0, line.s == source { line } else { nil }
        }.sorted { $0.d < $1.d }
    }

    private func changes(_ space: Space, _ source: DeviceSource = .jamfProComputer)
        throws -> [ChangeLine] {
        try log(space).compactMap {
            if case .change(let line) = $0, line.s == source { line } else { nil }
        }
    }

    private func noLogFolder(_ space: Space, file: StaticString = #filePath, line: UInt = #line) {
        let folder = logRoot().appendingPathComponent(
            PerMacStoreKey.forDataDir(space.dataDir), isDirectory: true)
        XCTAssertFalse(fm.fileExists(atPath: folder.path), "a log folder was made",
                       file: file, line: line)
    }

    // MARK: - When nothing is written

    func testFailedCollectWritesNothing() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...3), in: space)
        do {
            try await route(
                space,
                throwing: ReportEngineError.collectDead(profile: space.profile, failedCount: 1))
            XCTFail("the collect should have thrown")
        } catch {}
        noLogFolder(space)
    }

    func testWithoutTheTickLockNothingIsWritten() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...3), in: space)
        try await route(space, lock: false)
        noLogFolder(space)
    }

    func testProtectOnlyWorkspaceWritesNothing() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...3), in: space)
        try await route(space, config: "profiles:\n  protect: \(space.profile)\n")
        noLogFolder(space)
    }

    func testLivePeerClaimSkipsAndNamesTheChangeLog() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...3), in: space)
        let automation = space.workspace.appendingPathComponent("automation", isDirectory: true)
        try fm.createDirectory(at: automation, withIntermediateDirectories: true)
        let claim = SharedWorkspace.Claim(
            host: .init(id: "other-mac-id", name: "Other Mac"), operation: "merge",
            startedAt: Date(), expiresAt: Date().addingTimeInterval(1800), pid: 1,
            appVersion: "test")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(claim).write(
            to: automation.appendingPathComponent(SharedWorkspace.claimFilename))

        let lines = try await route(space, force: true)

        noLogFolder(space)
        XCTAssertEqual(lines.filter {
            $0.hasPrefix("[info] credential scrub, account-name, stale history and change log "
                         + "passes skipped")
        }.count, 1, "\(lines)")
    }

    // MARK: - Today's comparison

    func testTodayOnlyOnEveryCollectPath() async throws {
        // Collect now, catch-up, remediation and a background refresh differ in the tiers and
        // force they pass; none of them builds history, so only the newest day has a line.
        for tiers in [Set<CollectionTier>([.refresh]), [.scan], Set(CollectionTier.allCases)] {
            let space = try makeSpace()
            try macDay(dayOne, try macRows(1...3), in: space)
            try macDay(dayTwo, try macRows(1...3), in: space)
            try macDay(dayThree, try macRows(1...3, os: "27.4"), in: space)
            try await route(space, tiers: tiers)

            let days = try dayLines(space)
            XCTAssertEqual(days.map(\.d), [dayThree], "\(tiers)")
            XCTAssertEqual(days.first?.by, .collect)
            XCTAssertEqual(days.first?.st, .compared)
            XCTAssertEqual(days.first?.prior, dayTwo)
            XCTAssertEqual(try changes(space).count, 3)
        }
    }

    func testSecondCollectSameDayReplacesThatDaysLines() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), in: space)
        try macDay(dayTwo, try macRows(1...2, os: "27.4"), in: space)
        try await route(space)
        XCTAssertEqual(try changes(space).map(\.b), ["27.4", "27.4"])

        try macDay(dayTwo, try macRows(1...2, os: "27.5"), time: "090000", in: space)
        try await route(space)

        XCTAssertEqual(try dayLines(space).filter { $0.d == dayTwo }.count, 1)
        XCTAssertEqual(try changes(space).map(\.b), ["27.5", "27.5"])
        XCTAssertEqual(try dayLines(space).last?.file, "computers_\(stamp(dayTwo, "090000")).json")
    }

    func testUnchangedFilesAreNotComparedAgain() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), in: space)
        try macDay(dayTwo, try macRows(1...2, os: "27.4"), in: space)
        try await route(space)
        let month = store(space).months()
        let file = logRoot().appendingPathComponent(PerMacStoreKey.forDataDir(space.dataDir))
            .appendingPathComponent("\(try month.get()[0]).jsonl")
        let before = try fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date

        try await route(space)

        XCTAssertEqual(try fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date,
                       before, "a day compared with the same files is left as it is")
    }

    func testNoComplianceDayIsComparedAgainOnceASameDayComplianceFileExists() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), compliance: false, in: space)
        try await route(space)
        var days = try dayLines(space)
        XCTAssertEqual(days.map(\.st), [.notCompared])
        XCTAssertEqual(days.first?.why, "noCompliance")
        XCTAssertEqual(days.first?.file, "computers_\(stamp(dayOne)).json")
        XCTAssertNil(days.first?.cfile)

        try await route(space)
        XCTAssertEqual(try dayLines(space), days, "not compared again before a file exists")

        try place([], kind: "device-compliance", day: dayOne, in: space)
        try await route(space)
        days = try dayLines(space)
        XCTAssertEqual(days.map(\.st), [.baseline])
        XCTAssertEqual(days.first?.cfile, "device-compliance_\(stamp(dayOne)).json")
    }

    func testSchoolWorkspaceWritesSchoolLines() async throws {
        let space = try makeSpace("school_cli:\n  enabled: true\n")
        let first = (1...3).map { SchoolRows.device($0) }
        let second = (1...3).map { SchoolRows.device($0, ["os": "iPadOS 27.1"]) }
        try place(first, kind: "school-devices", day: dayOne, in: space)
        try place(second, kind: "school-devices", day: dayTwo, in: space)

        try await route(space, config: "school_cli:\n  enabled: true\n")

        let days = try dayLines(space, .jamfSchool)
        XCTAssertEqual(days.map(\.d), [dayTwo])
        XCTAssertEqual(days.first?.st, .compared)
        XCTAssertEqual(try changes(space, .jamfSchool).map(\.f), [.os, .os, .os])
        XCTAssertTrue(try dayLines(space, .jamfProComputer).isEmpty)
        XCTAssertTrue(try dayLines(space, .jamfProMobile).isEmpty)
    }

    func testRunLogLineHoldsNoDeviceNameOrKey() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...3), in: space)
        try macDay(dayTwo, try macRows(1...3, os: "27.4"), in: space)

        let lines = try await route(space)

        let mine = lines.filter { $0.contains("change log") }
        XCTAssertEqual(mine.count, 1, "\(lines)")
        XCTAssertTrue(mine[0].contains("1 compared"), mine[0])
        XCTAssertTrue(mine[0].contains("3 changes"), mine[0])
        XCTAssertFalse(lines.contains {
            $0.contains("Lab-Mac") || $0.lowercased().contains("fixture")
        })
    }

    func testNoSummariesFolderWritesTodaysComparisonWithStaleLinesUnderTodaysRule() async throws {
        // The collect writer judges under today's config rule, with or without a summaries
        // folder. The captured row's Last Contact is 2026-11-27: 12 whole days before day one and
        // 13 before day two, so a rule of 12 days turns it stale between them.
        let yaml = "jamf_cli:\n  profile: \"x\"\nthresholds:\n  stale_device_days: 12\n"
            + "  stale_basis: [contact]\n"
        let space = try makeSpace(yaml)
        XCTAssertFalse(fm.fileExists(
            atPath: space.workspace.appendingPathComponent("snapshots").path))
        try macDay(dayOne, try macRows(1...2), in: space)
        try macDay(dayTwo, try macRows(1...2), in: space)

        try await route(space, config: yaml)

        let day = try XCTUnwrap(try dayLines(space).last)
        XCTAssertEqual(day.st, .compared)
        XCTAssertNotNil(day.rule, "today's rule is recorded on the day line")
        let stale = try changes(space).filter { $0.f == .stale }
        XCTAssertEqual(stale.map(\.a), ["fresh", "fresh"])
        XCTAssertEqual(stale.map(\.b), ["stale", "stale"])
    }

    // MARK: - Removal of departed devices

    private func seed(_ lines: [ChangeLogLine], in space: Space) throws {
        var edits = ChangeLogEdits()
        for line in lines {
            guard case .change(let change) = line else { continue }
            edits.add[change.d, default: []].append(line)
        }
        try store(space).apply(edits)
    }

    private func departed(_ day: String) -> ChangeLogLine {
        .change(ChangeLine(
            d: day, s: .jamfProComputer, k: "udid:departed", f: .os, a: "27.1", b: "27.2"))
    }

    func testAKeepFromTwoComparedDaysRemovesADepartedDevicesLines() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...3), in: space)
        try await route(space)
        try macDay(dayTwo, try macRows(1...3), in: space)
        try await route(space)
        try seed([departed(dayTwo)], in: space)
        try macDay(dayThree, try macRows(1...3, os: "27.4"), in: space)

        try await route(space)

        XCTAssertFalse(try changes(space).contains { $0.k == "udid:departed" })
        XCTAssertEqual(try changes(space).filter { $0.d == dayThree }.count, 3)
    }

    func testLargeChangeDayRemovesNothing() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...30), in: space)
        try await route(space)
        try seed([departed(dayOne)], in: space)
        // 30 Macs left and 30 joined: more than a quarter of the fleet.
        try macDay(dayTwo, try macRows(31...60), in: space)

        try await route(space)

        let day = try XCTUnwrap(try dayLines(space).last)
        XCTAssertEqual(day.large, true)
        XCTAssertTrue(try changes(space).contains { $0.k == "udid:departed" },
                      "a large day is no ground to remove a device's history")
    }

    // MARK: - Pairs

    func testAPairedDevicesOlderLinesAreRewrittenToTheNewerKey() async throws {
        let space = try makeSpace()
        // Day one knows the Mac only by its Jamf ID (a captured list row), day two by its UDID.
        let list = TestFixtures.dir("jamf-cli-data")
            .appendingPathComponent("computers-list/computers-list.json")
        let rows = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: Data(contentsOf: list)) as? [[String: Any]])
        try macDay(dayOne, [rows[0]], in: space)
        var paired = try macRows(1...1)
        paired[0]["id"] = "101"
        try macDay(dayTwo, paired, in: space)
        try seed([.change(ChangeLine(
            d: dayOne, s: .jamfProComputer, k: "id:jamfProComputer:101", f: .os, a: "27.1",
            b: "27.2"))], in: space)

        try await route(space)

        XCTAssertEqual(try changes(space).map(\.k), [key(1)],
                       "the older key's history now sits under the UDID key")
    }

    // MARK: - Direct passes

    private func record(
        _ space: Space, sources: [DeviceSource] = [.jamfProComputer], now: Date,
        skipAboveBytes: Int? = nil, lines: Lines = Lines()
    ) -> ChangeLogPass {
        ReportEngine.recordChangeLog(
            workspace: space.profile, dataDir: space.dataDir, sources: sources, policy: .default,
            staleRule: StaleRule(days: 30), maxCacheAgeHours: 168, skipAboveBytes: skipAboveBytes,
            now: now, onLine: { lines.append($0.text) })
    }

    private func flush(_ pass: inout ChangeLogPass, _ space: Space) throws {
        try pass.flush(store(space))
    }

    private var noon: Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12))
            ?? Date()
    }

    private func unreadableComputers(_ space: Space, day: String) throws {
        let real = space.dataDir.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: real)
        let folder = space.dataDir.appendingPathComponent("computers", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.createSymbolicLink(
            at: folder.appendingPathComponent("computers_\(stamp(day)).json"),
            withDestinationURL: real)
        try place([], kind: "device-compliance", day: day, in: space)
    }

    func testReadErrorDayIsRetriedOncePerLocalDay() throws {
        let space = try makeSpace()
        try unreadableComputers(space, day: dayOne)

        var first = record(space, now: noon)
        try flush(&first, space)
        XCTAssertEqual(try dayLines(space).first?.why, "read_error")
        XCTAssertEqual(store(space).mark?.retryDay, ChangeLogLine.dayString(noon))

        let second = record(space, now: noon.addingTimeInterval(3_600))
        XCTAssertTrue(second.edits.add.isEmpty, "a second pass the same local day leaves it alone")

        var next = record(space, now: noon.addingTimeInterval(86_400))
        XCTAssertEqual(next.edits.add[dayOne]?.count, 1, "the next local day tries again")
        try flush(&next, space)
        XCTAssertEqual(store(space).mark?.retryDay,
                       ChangeLogLine.dayString(noon.addingTimeInterval(86_400)))
    }

    func testGuiPassReadsNoMonthItDoesNotRewrite() throws {
        let space = try makeSpace()
        try macDay("2026-11-29", try macRows(1...2), in: space)
        try macDay("2026-11-30", try macRows(1...2, os: "27.4"), in: space)
        var pass = record(space, now: noon)
        try flush(&pass, space)
        // A later month no pass of these days has a reason to open: unreadable if it were.
        let folder = logRoot().appendingPathComponent(PerMacStoreKey.forDataDir(space.dataDir))
        let later = folder.appendingPathComponent("2026-12.jsonl")
        try Data("not a line\n".utf8).write(to: later)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: later.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: later.path) }
        let lines = Lines()

        var again = record(space, now: noon, lines: lines)
        XCTAssertNoThrow(try flush(&again, space))

        XCTAssertFalse(lines.texts.contains { $0.hasPrefix("[warn]") }, "\(lines.texts)")
    }

    func testGuiAndCLIPassesLeaveScanDayAlone() async throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), in: space)
        try store(space).write(ChangeLogMark(
            workspace: space.profile, dataDir: PerMacStoreKey.resolvedPath(space.dataDir),
            scanDay: "2026-12-01"))
        var pass = record(space, now: noon)
        try flush(&pass, space)
        XCTAssertEqual(store(space).mark?.scanDay, "2026-12-01")
        XCTAssertFalse(pass.edits.scanAllMonths)

        // The included CLI's collect compares today and sets no scan day either.
        try macDay(dayTwo, try macRows(1...2, os: "27.4"), in: space)
        let lock = TickLock(url: root.appendingPathComponent(".tick.lock"))
        let profile = space.profile
        let config = collectRoutingConfig(profile: profile)
        try await CLIRun.exclusively(profile: profile, lock: lock) { @Sendable in
            try await Collect.perform(
                profile: profile, tiers: [.refresh], force: true, config: config,
                proCollect: { _, _, _, _, _, _, _ in .collected })
        }
        XCTAssertEqual(try dayLines(space).map(\.d), [dayOne, dayTwo])
        XCTAssertEqual(store(space).mark?.scanDay, "2026-12-01")
    }

    func testWorkspaceFolderRemovedMidPassStopsAndLeavesNoLog() throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), in: space)
        var pass = record(space, now: noon)
        XCTAssertFalse(pass.edits.add.isEmpty)
        try fm.removeItem(at: space.workspace)
        let lines = Lines()

        ReportEngine.flushChangeLog(
            &pass, workspace: space.profile, dataDir: space.dataDir,
            onLine: { lines.append($0.text) })

        noLogFolder(space)
        XCTAssertEqual(lines.texts.filter {
            $0.hasPrefix("[info] change log: the workspace folder")
        }.count, 1, "\(lines.texts)")
    }

    func testSkipAboveBytesSkipsAndTheNextScheduledPassCompares() throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), in: space)
        try macDay(dayTwo, try macRows(1...2, os: "27.4"), in: space)
        let lines = Lines()

        var skipped = record(space, now: noon, skipAboveBytes: 10, lines: lines)
        XCTAssertTrue(skipped.edits.add.isEmpty, "no day line for a day not compared")
        XCTAssertTrue(lines.texts.contains { $0.contains("not compared") }, "\(lines.texts)")
        try flush(&skipped, space)
        XCTAssertTrue(try log(space).isEmpty)

        var scheduled = record(space, now: noon, skipAboveBytes: nil)
        try flush(&scheduled, space)
        XCTAssertEqual(try dayLines(space).map(\.d), [dayTwo])
    }

    func testPassCarriesTheNewestDayAndItsServerIDs() throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), in: space)
        let pass = record(space, now: noon)
        XCTAssertEqual(pass.newest[.jamfProComputer]?.day, dayOne)
        XCTAssertEqual(pass.serverIDs[.jamfProComputer], ["1": key(1), "2": key(2)])
    }

    // MARK: - The prune step

    func testUnlistableKindFolderPrunesNothing() throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), in: space)
        // A link is not a listable kind folder: the pass cannot say which days are kept.
        let real = space.dataDir.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.removeItem(at: space.dataDir.appendingPathComponent("computers"))
        try fm.createSymbolicLink(
            at: space.dataDir.appendingPathComponent("computers"), withDestinationURL: real)
        try seed([departed("2026-11-01")], in: space)
        let lines = Lines()

        var pass = record(space, now: noon, lines: lines)
        try flush(&pass, space)

        XCTAssertNil(pass.edits.horizon[.jamfProComputer])
        XCTAssertTrue(try changes(space).contains { $0.k == "udid:departed" })
        XCTAssertEqual(lines.texts.filter { $0.contains("could not be listed") }.count, 1)
    }

    func testListableEmptyKindFolderPrunesNothing() throws {
        let space = try makeSpace()
        try fm.createDirectory(
            at: space.dataDir.appendingPathComponent("computers"),
            withIntermediateDirectories: true)
        try seed([departed("2026-11-01")], in: space)
        let lines = Lines()

        var pass = record(space, now: noon, lines: lines)
        try flush(&pass, space)

        XCTAssertNil(pass.edits.horizon[.jamfProComputer])
        XCTAssertTrue(try changes(space).contains { $0.k == "udid:departed" })
        XCTAssertTrue(lines.texts.filter { $0.contains("could not be listed") }.isEmpty)
    }

    func testAMacOnlyWorkspaceIsPrunedAndLogsNothingAboutMobile() throws {
        let space = try makeSpace()
        try macDay(dayTwo, try macRows(1...2), in: space)
        try seed([departed("2026-11-01"), departed("2026-12-12")], in: space)
        let lines = Lines()

        var pass = record(
            space, sources: [.jamfProComputer, .jamfProMobile], now: noon, lines: lines)
        try flush(&pass, space)

        XCTAssertEqual(try changes(space).map(\.d), ["2026-12-12"],
                       "a line before the oldest kept day goes")
        XCTAssertFalse(lines.texts.contains { $0.contains("could not be listed") })
    }

    func testLogWhoseMarkNamesTheWorkspaceAndAnotherDataFolderIsRemoved() throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), in: space)
        let other = root.appendingPathComponent("other-data", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let moved = ChangeLogStore(dataDir: other, workspace: space.profile)
        try moved.write(ChangeLogMark(
            workspace: space.profile, dataDir: PerMacStoreKey.resolvedPath(other)))
        XCTAssertNotNil(moved.mark)

        var pass = record(space, now: noon)
        try flush(&pass, space)

        XCTAssertNil(moved.mark, "the moved folder's log is removed")
    }

    func testLogWhoseMarkNamesAnotherWorkspaceIsKept() throws {
        let space = try makeSpace()
        try macDay(dayOne, try macRows(1...2), in: space)
        let other = root.appendingPathComponent("other-data", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let theirs = ChangeLogStore(dataDir: other, workspace: "another-workspace")
        try theirs.write(ChangeLogMark(
            workspace: "another-workspace", dataDir: PerMacStoreKey.resolvedPath(other)))

        var pass = record(space, now: noon)
        try flush(&pass, space)

        XCTAssertNotNil(theirs.mark)
    }

    // MARK: - Jamf School: today is written before the scan

    private func schoolSpace() throws -> Space {
        let space = try makeSpace("school_cli:\n  enabled: true\n")
        try place((1...2).map { SchoolRows.device($0) }, kind: "school-devices", day: dayOne,
                  in: space)
        try place((1...2).map { SchoolRows.device($0, ["os": "iPadOS 27.1"]) },
                  kind: "school-devices", day: dayTwo, in: space)
        return space
    }

    func testSchoolWritesTodayBeforeTheScanSoAScanThatStopsTheRunLosesNothing() async throws {
        let schoolConfig = "school_cli:\n  enabled: true\n"
        // The early return at a due scan: the run is already told to stop.
        let early = try schoolSpace()
        try await ReportEngine.$runStop.withValue({ () -> ReportEngine.RunStop? in
            .budgetUsed(minutes: 1)
        }) {
            try await route(early, config: schoolConfig, tiers: [.scan])
        }
        XCTAssertEqual(try dayLines(early, .jamfSchool).map(\.d), [dayTwo], "due, then stopped")

        // A scan that stops the run: not stopped at the due check, stopped once it runs.
        let stopped = try schoolSpace()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        try await ReportEngine.$runStop.withValue({ () -> ReportEngine.RunStop? in
            calls.withLock { count -> ReportEngine.RunStop? in
                count += 1
                return count > 1 ? .budgetUsed(minutes: 1) : nil
            }
        }) {
            try await route(stopped, config: schoolConfig, tiers: [.scan])
        }
        XCTAssertEqual(try dayLines(stopped, .jamfSchool).map(\.d), [dayTwo], "scan stopped")

        // A scan with no jamf-cli to run it: the step reports and the day is still written.
        let failing = try schoolSpace()
        let lines = try await route(failing, config: schoolConfig, tiers: [.scan])
        XCTAssertEqual(try dayLines(failing, .jamfSchool).map(\.d), [dayTwo], "\(lines)")
    }
}
