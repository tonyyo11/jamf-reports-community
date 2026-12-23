import Foundation
import os
import XCTest
@testable import JamfReports

/// The change log's history build (step 8-ii): a scheduled run compares the kept days before
/// today's, newest first, until its budget is used, and resumes on the next run. The included
/// CLI's collect and every in-app collect compare today only. Day files are the captured rows
/// copied under dated names with one value changed (`CollectRouterChangeLogTests`' harness).
@MainActor
final class ChangeLogBuildTests: XCTestCase {

    private nonisolated(unsafe) var root: URL!
    private nonisolated var fm: FileManager { .default }

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("jrc-changelog-build-\(UUID().uuidString)", isDirectory: true)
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
        let profile = "bld\(Int.random(in: 10_000...99_999))"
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

    private func fixtureRows(_ path: String) throws -> [[String: Any]] {
        let file = TestFixtures.dir("jamf-cli-data").appendingPathComponent(path)
        guard let rows = try JSONSerialization.jsonObject(
            with: Data(contentsOf: file)) as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return rows
    }

    /// The one captured Mac row, ids and UDIDs `ids`, OS `os`.
    private func macRows(_ ids: ClosedRange<Int>, os: String = "27.3") throws -> [[String: Any]] {
        guard let first = try fixtureRows("computers-macos27/computers-macos27.json").first else {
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
        _ day: String, _ rows: [[String: Any]], in space: Space
    ) throws {
        try place(rows, kind: "computers", day: day, in: space)
        try place([], kind: "device-compliance", day: day, in: space)
    }

    /// The first `count` captured mobile rows with the OS `os`, as the inventory-details file.
    private func mobileRows(count: Int = 3, os: String) throws -> [[String: Any]] {
        try fixtureRows("mobile-device-inventory-details/mobile-device-inventory-details.json")
            .prefix(count).map { row in
                var copy = row
                var general = copy["general"] as? [String: Any] ?? [:]
                general["osVersion"] = os
                copy["general"] = general
                return copy
            }
    }

    private func mobileList(count: Int = 3) throws -> [[String: Any]] {
        Array(try fixtureRows("mobile-devices-list/mobile-devices-list.json").prefix(count))
    }

    private func richMobileDay(_ day: String, os: String, in space: Space) throws {
        try place(try mobileRows(os: os), kind: "mobile-device-inventory-details", day: day,
                  in: space)
        try place(try mobileList(), kind: "mobile-devices-list", day: day, in: space)
    }

    // MARK: - Running and reading

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func append(_ text: String) { lock.withLock { all.append(text) } }
        var texts: [String] { lock.withLock { all } }
    }

    /// One `CollectRouter.run` with a held tick lock; `scheduled` binds `scheduledRun` as the
    /// headless entry does.
    @discardableResult
    private func route(
        _ space: Space, config: String? = nil, tiers: Set<CollectionTier> = [.refresh],
        scheduled: Bool = true, now: Date = Date(),
        scanLimits: ReportEngine.SchoolDeviceScanLimits = .init(),
        stop: (@Sendable () -> ReportEngine.RunStop?)? = nil
    ) async throws -> [String] {
        let lines = Lines()
        let yaml = config ?? "jamf_cli:\n  profile: \"\(space.profile)\"\n"
        let hold = try temporaryTickLockHold()
        defer { hold.release() }
        let body: @Sendable () async throws -> Void = { [self] in
            try await TickLock.$bodyHold.withValue(hold) {
                try await ReportEngine.$runStop.withValue(stop) {
                    try await CollectRouter.run(
                        workspace: try WorkspaceID(validating: space.profile), tiers: tiers,
                        force: false, config: try ConfigLoader.loadFromString(yaml),
                        workspacePaths: WorkspacePaths.self, now: now,
                        proCollect: { _, _, _, _, _, _, _ in .collected },
                        schoolCollect: { _, _, _, _, _, _, _ in },
                        protectCollect: { _, _, _, _ in ["protect-alerts"] },
                        resolved: { _ in nil },
                        gate: { _, _, _, _, _, _ in
                            .proceed(holdsClaim: false, coordinating: false)
                        },
                        locateJamfCLI: { nil }, schoolScanLimits: scanLimits,
                        onLine: { lines.append($0.text) })
                }
            }
        }
        if scheduled { try await ReportEngine.asScheduledRun(body) } else { try await body() }
        return lines.texts
    }

    private func store(_ space: Space) -> ChangeLogStore {
        ChangeLogStore(dataDir: space.dataDir, workspace: space.profile)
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

    /// The lines that say what happened to which device, without which pass wrote them.
    private func shape(_ space: Space) throws -> [String] {
        try dayLines(space).map {
            "\($0.d) \($0.st) \($0.prior ?? "-") \($0.n ?? -1) \($0.joined ?? -1) "
                + "\($0.left ?? -1)"
        } + changes(space).map { "\($0.d) \($0.k) \($0.f.rawValue) \($0.a) \($0.b)" }.sorted()
    }

    // MARK: - Summaries

    private func writeSummary(
        _ day: String, stale: Int? = nil, rule: StaleRule? = nil, mobile: MobileSummary? = nil,
        in space: Space
    ) throws {
        let dir = try WorkspacePaths.summariesDir(for: space.profile)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertTrue(ReportEngine.writeSummaryFile(
            DailySummary(
                date: day, totalDevices: 2, fileVaultPct: 50, compliancePct: nil,
                staleCount: stale, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli", mobile: mobile, staleRule: rule.map(RecordedStaleRule.init)),
            to: dir.appendingPathComponent("summary_\(day).json"), onLine: nil))
    }

    // MARK: - Direct passes

    private func record(
        _ space: Space, sources: [DeviceSource] = [.jamfProComputer], now: Date = Date()
    ) throws -> ChangeLogPass {
        var pass = ReportEngine.recordChangeLog(
            workspace: space.profile, dataDir: space.dataDir, sources: sources, policy: .default,
            staleRule: StaleRule(days: 30), maxCacheAgeHours: 168, skipAboveBytes: nil,
            now: now, onLine: { _ in })
        try pass.flush(store(space))
        return pass
    }

    private func build(
        _ pass: inout ChangeLogPass, _ space: Space, sources: [DeviceSource] = [.jamfProComputer],
        now: Date = Date(), backfill: ReportEngine.StaleBackfillResult? = nil,
        lines: Lines = Lines(), stop: @escaping () -> Bool = { false }
    ) throws {
        ReportEngine.buildChangeLogHistory(
            &pass, workspace: space.profile, dataDir: space.dataDir,
            summariesDir: try? WorkspacePaths.summariesDir(for: space.profile),
            sources: sources, policy: .default, maxCacheAgeHours: 168, now: now,
            staleBackfill: backfill, shouldStop: stop, onLine: { lines.append($0.text) })
    }

    private let days = ["2026-12-06", "2026-12-07", "2026-12-08", "2026-12-09", "2026-12-10"]

    private func fiveMacDays(_ space: Space) throws {
        for (index, day) in days.enumerated() {
            try macDay(day, try macRows(1...3, os: "27.\(index)"), in: space)
        }
    }

    // MARK: - Which run builds

    func testAsScheduledRunBindsInsideAndNotOutside() async {
        XCTAssertFalse(ReportEngine.scheduledRun)
        let inside = await ReportEngine.asScheduledRun { ReportEngine.scheduledRun }
        XCTAssertTrue(inside)
        XCTAssertFalse(ReportEngine.scheduledRun)
    }

    func testIncludedCLICollectWritesTodayAndNoBuildDay() async throws {
        let space = try makeSpace()
        try fiveMacDays(space)
        let lock = TickLock(url: root.appendingPathComponent(".tick.lock"))
        let profile = space.profile
        let config = try routingConfig(profile: profile)
        let seen = OSAllocatedUnfairLock(initialState: [Bool]())
        try await CLIRun.exclusively(profile: profile, lock: lock) { @Sendable in
            try await Collect.perform(
                profile: profile, tiers: [.refresh], force: true, config: config,
                proCollect: { _, _, _, _, _, _, _ in
                    seen.withLock { $0.append(ReportEngine.scheduledRun) }
                    return .collected
                })
        }
        XCTAssertEqual(seen.withLock { $0 }, [false], "the CLI's collect is not a scheduled run")
        XCTAssertEqual(try dayLines(space).map(\.d), [days[4]])
        XCTAssertFalse(try dayLines(space).contains { $0.by == .build })
    }

    func testInAppCollectPathsBuildNothing() async throws {
        let space = try makeSpace()
        try fiveMacDays(space)
        try await route(space, scheduled: false)
        XCTAssertEqual(try dayLines(space).map(\.d), [days[4]])
    }

    // MARK: - The build

    func testScheduledRunWritesTodayAndBuildsEveryOlderDay() async throws {
        let space = try makeSpace()
        try fiveMacDays(space)

        let lines = try await route(space)

        let written = try dayLines(space)
        XCTAssertEqual(written.map(\.d), days)
        XCTAssertEqual(written.map(\.by), [.build, .build, .build, .build, .collect])
        XCTAssertEqual(written.map(\.st), [.baseline, .compared, .compared, .compared, .compared])
        XCTAssertEqual(written[1].prior, days[0])
        XCTAssertEqual(try changes(space).count, 12, "3 Macs on 4 comparisons")
        XCTAssertTrue(lines.contains { $0.hasPrefix("[info] change log history:") }, "\(lines)")
    }

    func testStopMidBuildResumesAndEveryKeptDayEndsWithADayLine() throws {
        let space = try makeSpace()
        try fiveMacDays(space)
        var pass = try record(space)
        let checks = OSAllocatedUnfairLock(initialState: 0)

        try build(&pass, space, stop: { checks.withLock { $0 += 1; return $0 > 3 } })
        try pass.flush(store(space))
        let first = try dayLines(space).map(\.d)
        XCTAssertGreaterThan(first.count, 1, "today's day and at least one built day")
        XCTAssertLessThan(first.count, days.count, "the stop left days for the next run")
        XCTAssertEqual(first.last, days[4])
        XCTAssertEqual(first, Array(days.suffix(first.count)), "newest first")

        var next = ChangeLogPass()
        try build(&next, space)
        try next.flush(store(space))
        XCTAssertEqual(try dayLines(space).map(\.d), days)
    }

    func testBuildOrderDoesNotChangeVisibleLinesOfDevicesThatHaveNotLeft() async throws {
        // Collect day by day, as a workspace that runs every day does.
        let daily = try makeSpace()
        for (index, day) in days.enumerated() {
            try macDay(day, try macRows(1...3, os: "27.\(index)"), in: daily)
            try await route(daily, scheduled: false)
        }
        // History built in one scheduled pass.
        let built = try makeSpace()
        try fiveMacDays(built)
        try await route(built)
        // Built first, then today's collect arrives.
        let late = try makeSpace()
        for (index, day) in days.prefix(4).enumerated() {
            try macDay(day, try macRows(1...3, os: "27.\(index)"), in: late)
        }
        try await route(late)
        try macDay(days[4], try macRows(1...3, os: "27.4"), in: late)
        try await route(late, scheduled: false)

        let expected = try shape(daily)
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(try shape(built), expected)
        XCTAssertEqual(try shape(late), expected)
    }

    func testRunBudgetFullyUsedWritesTodayAndSkipsBuildWithALine() async throws {
        let space = try makeSpace()
        try fiveMacDays(space)

        let lines = try await route(space, stop: { .budgetUsed(minutes: 45) })

        XCTAssertEqual(try dayLines(space).map(\.d), [days[4]])
        XCTAssertEqual(lines.filter { $0 == "[info] history build skipped: run budget used" }.count,
                       1, "\(lines)")
    }

    func testSkipReasonNamesTheBudgetThatRanOut() {
        let start = Date(timeIntervalSince1970: 1_000)
        func reason(elapsed: TimeInterval, stop: ReportEngine.RunStop? = nil) -> String? {
            ReportEngine.changeLogBuildSkipReason(
                passStart: start, now: start.addingTimeInterval(elapsed), budget: 1_800,
                runStop: { stop })
        }
        XCTAssertNil(reason(elapsed: 10))
        XCTAssertEqual(reason(elapsed: 10, stop: .budgetUsed(minutes: 45)), "run budget used")
        XCTAssertEqual(reason(elapsed: 1_800), "scan budget used")
        XCTAssertNotNil(reason(elapsed: 10, stop: .manualRefresh(sameWorkspaceFull: true)))
    }

    func testFailedWriteOfTodayLeavesTheBuildAlone() async throws {
        let space = try makeSpace()
        try fiveMacDays(space)
        // A plain file where the log folder belongs: every write is refused.
        let blocker = AppSupport.directory().appendingPathComponent("change-log")
        try? fm.removeItem(at: blocker)
        try Data().write(to: blocker)
        defer { try? fm.removeItem(at: blocker) }

        let lines = try await route(space)

        XCTAssertEqual(lines.filter { $0.hasPrefix("[warn] change log not written") }.count, 1,
                       "the build must not retry the failed write: \(lines)")
    }

    // MARK: - Removal of departed devices

    private func seedDeparted(_ day: String, in space: Space) throws {
        var edits = ChangeLogEdits()
        edits.add[day] = [.change(ChangeLine(
            d: day, s: .jamfProComputer, k: "udid:departed", f: .os, a: "27.1", b: "27.2"))]
        try store(space).apply(edits)
    }

    private func departedStays(_ space: Space) throws -> Bool {
        try changes(space).contains { $0.k == "udid:departed" }
    }

    func testDeviceAbsentFromDAndPIsGoneAfterTheFirstScheduledPassWithAValidKeep() async throws {
        let space = try makeSpace()
        try fiveMacDays(space)
        try seedDeparted(days[2], in: space)
        XCTAssertTrue(try departedStays(space))

        // One instant for the pass and for the day it is compared with: a clock read after the
        // pass would name the next day when a run straddled midnight.
        let now = Date()
        try await route(space, now: now)

        XCTAssertFalse(try departedStays(space))
        XCTAssertEqual(store(space).mark?.scanDay, ChangeLogLine.dayString(now))
    }

    func testSecondPassSameLocalDayReadsNoMonthItDoesNotRewrite() async throws {
        let space = try makeSpace()
        try macDay("2026-11-29", try macRows(1...2), in: space)
        try macDay("2026-11-30", try macRows(1...2, os: "27.4"), in: space)
        try macDay("2026-12-01", try macRows(1...2, os: "27.5"), in: space)
        let now = Date()
        try await route(space, now: now)
        XCTAssertEqual(store(space).mark?.scanDay, ChangeLogLine.dayString(now))
        // A Mac that left, in a month the later passes do not rewrite: only the whole-log
        // removal scan reaches it.
        try seedDeparted("2026-11-30", in: space)

        try await route(space, now: now)
        XCTAssertTrue(try departedStays(space), "the scan ran once today already")

        let tomorrow = now.addingTimeInterval(86_400)
        try await route(space, now: tomorrow)
        XCTAssertFalse(try departedStays(space), "the next local day scans every month again")
        XCTAssertEqual(store(space).mark?.scanDay, ChangeLogLine.dayString(tomorrow))
    }

    func testBuildUnderNoValidKeepThenAValidPassLeavesNoLineForTheDepartedDevice() async throws {
        let space = try makeSpace()
        try macDay("2026-12-01", try macRows(1...30), in: space)
        try macDay("2026-12-02", try macRows(1...30, os: "27.4"), in: space)
        // Thirty Macs left and thirty joined: a large day, so no keep.
        try macDay("2026-12-03", try macRows(31...60), in: space)
        try await route(space)
        XCTAssertTrue(try changes(space).contains { $0.k == key(1) },
                      "a build under no valid keep writes lines for a Mac that has left")
        XCTAssertNil(store(space).mark?.scanDay)

        try macDay("2026-12-04", try macRows(31...60, os: "27.4"), in: space)
        try macDay("2026-12-05", try macRows(31...60, os: "27.5"), in: space)
        // The writer found no line for day four, so no keep; the build wrote it, then scanned.
        try await route(space)

        XCTAssertFalse(try changes(space).contains { $0.k == key(1) })
        XCTAssertNotNil(store(space).mark?.scanDay)
    }

    // MARK: - Mobile

    func testMobileOnlyWorkspaceBuildsAtOnce() async throws {
        let space = try makeSpace()
        try richMobileDay(days[0], os: "27.0", in: space)
        try richMobileDay(days[1], os: "27.1", in: space)
        try richMobileDay(days[2], os: "27.2", in: space)

        try await route(space)

        let written = try dayLines(space, .jamfProMobile)
        XCTAssertEqual(written.map(\.d), Array(days.prefix(3)))
        XCTAssertEqual(written.map(\.st), [.baseline, .compared, .compared])
        XCTAssertEqual(written.map(\.by), [.build, .build, .collect])
        XCTAssertEqual(try changes(space, .jamfProMobile).count, 6)
    }

    func testTwoLightListMobileDaysAfterFullDaysLeaveEarlierHistory() async throws {
        let space = try makeSpace()
        try richMobileDay(days[0], os: "27.0", in: space)
        try richMobileDay(days[1], os: "27.1", in: space)
        try place(try mobileList(), kind: "mobile-devices-list", day: days[2], in: space)
        try place(try mobileList(), kind: "mobile-devices-list", day: days[3], in: space)

        try await route(space)

        let written = try dayLines(space, .jamfProMobile)
        XCTAssertEqual(written.map(\.d), Array(days.prefix(4)))
        XCTAssertEqual(written.map(\.why), [nil, nil, "lightList", "lightList"])
        let kept = try changes(space, .jamfProMobile).map(\.d).filter { $0 == days[1] }
        XCTAssertEqual(kept.count, 3, "the full days' history stays")
    }

    // MARK: - An empty devices file between two full days

    /// A Mac day whose devices file holds `answer` (`[]` or a damaged `null`) and an empty
    /// compliance list.
    private func emptyMacDay(_ day: String, answer: String, in space: Space) throws {
        let folder = space.dataDir.appendingPathComponent("computers", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(answer.utf8).write(
            to: folder.appendingPathComponent("computers_\(stamp(day)).json"))
        try place([], kind: "device-compliance", day: day, in: space)
    }

    /// Three Macs, a day whose devices file is `[]`, the same three Macs. An empty file is also
    /// what a partial collect or a site-limited login writes, and a fleet of 3 is under the large
    /// change rule's thresholds, so the day the Macs leave and the day they return are marked
    /// large like any partial collect, and the Changed filter does not read the return as new.
    func testAnEmptyMacFileBetweenTwoFullDaysIsALargeChangeAndNoMacIsNew() async throws {
        let space = try makeSpace()
        try macDay(days[0], try macRows(1...3), in: space)
        try emptyMacDay(days[1], answer: "[]", in: space)
        try macDay(days[2], try macRows(1...3), in: space)

        try await route(space)

        let written = try dayLines(space)
        XCTAssertEqual(written.map(\.st), [.baseline, .compared, .compared])
        XCTAssertEqual(written[1].left, 3)
        XCTAssertEqual(written[2].joined, 3)
        XCTAssertEqual(written.dropFirst().map(\.large), [true, true])
        XCTAssertEqual(
            ChangeLogView.filterEligible(ChangeLogView.visible(try log(space)).lines).count, 0,
            "the Macs that come back are not new")
    }

    /// jamf-cli prints `[]` for no Macs, so a devices file of `null` is a damaged one: its day is
    /// not compared, the Macs are not recorded as gone and back, and the Changed filter has no
    /// new Macs to show.
    func testANullMacFileBetweenTwoFullDaysIsNotComparedAndNoMacLeaves() async throws {
        let space = try makeSpace()
        try macDay(days[0], try macRows(1...3), in: space)
        try emptyMacDay(days[1], answer: "null", in: space)
        try macDay(days[2], try macRows(1...3), in: space)

        try await route(space)

        let written = try dayLines(space)
        XCTAssertEqual(written[1].st, .notCompared)
        XCTAssertEqual(written[1].why, "undecodable")
        XCTAssertEqual(written.map(\.left).compactMap { $0 }.reduce(0, +), 0, "no Mac left")
        XCTAssertEqual(written.map(\.joined).compactMap { $0 }.reduce(0, +), 0, "no Mac joined")
        XCTAssertEqual(try changes(space).count, 0)
        XCTAssertEqual(
            ChangeLogView.filterEligible(ChangeLogView.visible(try log(space)).lines).count, 0)
    }

    /// The compliance list still names the Macs on the day the devices file is `[]`: the file is
    /// the day's whole list, so the day is the same large departure and return as with an empty
    /// compliance list, not a day of compliance-only Macs the days cannot be compared across.
    func testAnEmptyMacFileWithComplianceRowsIsStillADayWithNoMacs() async throws {
        let compliance: [[String: Any]] = (1...3).map {
            ["id": "\($0)", "name": "Lab-Mac-\($0)", "managed": true]
        }
        let space = try makeSpace()
        try macDay(days[0], try macRows(1...3), in: space)
        try emptyMacDay(days[1], answer: "[]", in: space)
        try place(compliance, kind: "device-compliance", day: days[1], in: space)
        try macDay(days[2], try macRows(1...3), in: space)

        try await route(space)

        let written = try dayLines(space)
        XCTAssertEqual(written.map(\.st), [.baseline, .compared, .compared])
        XCTAssertEqual(written[1].left, 3)
        XCTAssertEqual(written[2].joined, 3)
        XCTAssertEqual(written.dropFirst().map(\.large), [true, true])
    }

    /// The day's Macs are the ones its devices file lists: compliance rows that name other Macs
    /// bring none into the day, so one listed Mac and three compliance-only ones on the middle day
    /// is the same day as the days around it, not three Macs that joined and left.
    func testComplianceOnlyMacsOnOneDayAreNotMacsOfThatDay() async throws {
        let space = try makeSpace()
        try macDay(days[0], try macRows(1...1), in: space)
        try place(try macRows(1...1), kind: "computers", day: days[1], in: space)
        try place((7...9).map { ["id": "\($0)", "name": "Other-Mac-\($0)", "managed": true] },
                  kind: "device-compliance", day: days[1], in: space)
        try macDay(days[2], try macRows(1...1), in: space)

        try await route(space)

        let written = try dayLines(space)
        XCTAssertEqual(written.map(\.st), [.baseline, .compared, .compared])
        XCTAssertEqual(written.dropFirst().map(\.left), [0, 0])
        XCTAssertEqual(written.dropFirst().map(\.joined), [0, 0])
        XCTAssertEqual(written.dropFirst().map(\.large), [false, false])
    }

    /// A source whose list is empty every day has nothing to compare and nothing to flag.
    func testAMacFileThatIsEmptyEveryDayIsNeverALargeChange() async throws {
        let space = try makeSpace()
        for day in days.prefix(3) { try emptyMacDay(day, answer: "[]", in: space) }

        try await route(space)

        let written = try dayLines(space)
        XCTAssertEqual(written.map(\.st), [.baseline, .compared, .compared])
        XCTAssertEqual(written.dropFirst().map(\.large), [false, false])
        XCTAssertEqual(try changes(space).count, 0)
    }

    // MARK: - Stale rules per day

    func testNoSummariesFolderBuildsAtOnceWithNoStaleLines() async throws {
        let space = try makeSpace()
        try fiveMacDays(space)

        try await route(space)

        let written = try dayLines(space)
        XCTAssertEqual(written.map(\.d), days)
        XCTAssertEqual(written.dropLast().map(\.rule), [nil, nil, nil, nil], "no rule recorded")
        XCTAssertNotNil(written.last?.rule, "today's comparison is judged under today's rule")
        XCTAssertFalse(try changes(space).contains { $0.d != days[4] && $0.f == .stale })
    }

    func testLegacyMacDayWaitsForTheMarkerWhileTheBackfillCanFillIt() throws {
        let space = try makeSpace()
        for day in days { try macDay(day, try macRows(1...2), in: space) }
        try writeSummary(days[2], stale: 2, in: space)
        var pass = try record(space)

        try build(&pass, space, backfill: .init(finished: false))
        try pass.flush(store(space))
        XCTAssertEqual(try dayLines(space).map(\.d), days.filter { $0 != days[2] },
                       "the legacy day waits, every other day is built")

        var later = ChangeLogPass()
        try build(&later, space, backfill: nil)
        try later.flush(store(space))
        let built = try XCTUnwrap(try dayLines(space).first { $0.d == days[2] })
        XCTAssertNil(built.rule, "the backfill never recorded a rule for it")
    }

    func testADaysRecordedRuleJudgesItsStaleLines() throws {
        // The captured Mac's Last Contact is 2026-11-27: 10 whole days before 2026-12-08 and 11
        // before the 9th, so a rule of 10 days on contact turns it stale between them.
        let space = try makeSpace()
        for day in days { try macDay(day, try macRows(1...2), in: space) }
        let rule = StaleRule(days: 10, basis: [.contact])
        try writeSummary(days[3], stale: 2, rule: rule, in: space)
        var pass = try record(space)

        try build(&pass, space)
        try pass.flush(store(space))

        let built = try XCTUnwrap(try dayLines(space).first { $0.d == days[3] })
        XCTAssertEqual(built.rule, RecordedStaleRule(rule).key)
        let stale = try changes(space).filter { $0.f == .stale && $0.d == days[3] }
        XCTAssertEqual(stale.map(\.b), ["stale", "stale"])
    }

    func testIPadOnlySchoolFixtureGetsStaleLinesFromMobileStaleDays() throws {
        let space = try makeSpace("school_cli:\n  enabled: true\n")
        let lastSeen = "2026-11-09 09:00:00"
        try place((1...2).map { SchoolRows.device($0, ["lastCheckin": lastSeen]) },
                  kind: "school-devices", day: days[0], in: space)
        try place((1...2).map { SchoolRows.device($0, ["lastCheckin": lastSeen]) },
                  kind: "school-devices", day: days[1], in: space)
        try place((1...2).map { SchoolRows.device($0, ["lastCheckin": lastSeen]) },
                  kind: "school-devices", day: days[2], in: space)
        // No Macs, so no staleRule: the day's mobile.staleDays is the rule.
        try writeSummary(days[1], mobile: MobileSummary(
            managed: 2, unmanaged: 0, stale: 0, staleDays: 26), in: space)
        var pass = try record(space, sources: [.jamfSchool])

        try build(&pass, space, sources: [.jamfSchool])
        try pass.flush(store(space))

        let built = try XCTUnwrap(try dayLines(space, .jamfSchool).first { $0.d == days[1] })
        XCTAssertEqual(built.rule, "26d")
        let stale = try changes(space, .jamfSchool).filter { $0.f == .stale }
        XCTAssertEqual(stale.map(\.d), [days[1], days[1]])
        XCTAssertEqual(stale.map(\.b), ["stale", "stale"])
    }

    // MARK: - Jamf School: the build comes after the scan

    private func schoolSpace() throws -> Space {
        let space = try makeSpace("school_cli:\n  enabled: true\n")
        for (index, day) in days.prefix(3).enumerated() {
            try place((1...2).map { SchoolRows.device($0, ["os": "iPadOS 27.\(index)"]) },
                      kind: "school-devices", day: day, in: space)
        }
        return space
    }

    private let schoolConfig = "school_cli:\n  enabled: true\n"

    func testSchoolRunWithDueScanRunsTheScanAndRecordsNoRunStop() async throws {
        let space = try schoolSpace()
        let progress = ReportEngine.RunProgress()

        let lines = try await ReportEngine.$runProgress.withValue(progress) {
            try await route(space, config: schoolConfig, tiers: [.scan])
        }

        XCTAssertTrue(lines.contains { $0.contains("school-devices did not land") },
                      "the scan step ran: \(lines)")
        XCTAssertNil(progress.stop, "the build is not a source and never records a stop")
        XCTAssertEqual(try dayLines(space, .jamfSchool).map(\.d), Array(days.prefix(3)))
    }

    func testSchoolScanThatStoppedTheRunBuildsNothing() async throws {
        let space = try schoolSpace()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        // Not stopped at the due check, stopped from the scan on.
        try await route(space, config: schoolConfig, tiers: [.scan], stop: {
            calls.withLock { count -> ReportEngine.RunStop? in
                count += 1
                return count > 1 ? .budgetUsed(minutes: 1) : nil
            }
        })

        XCTAssertEqual(try dayLines(space, .jamfSchool).map(\.d), [days[2]], "today only")
    }

    func testPeerClaimDuringTheSchoolScanSkipsTheBuild() async throws {
        let space = try schoolSpace()
        // A peer claims the workspace after today's comparison is written and before the scan
        // step is done: the pre-scan peer check found none.
        let claimFile = space.workspace.appendingPathComponent("automation", isDirectory: true)
            .appendingPathComponent(SharedWorkspace.claimFilename)
        let probe = ChangeLogStore(dataDir: space.dataDir, workspace: space.profile)
        try await route(space, config: schoolConfig, tiers: [.scan], stop: {
            if (try? probe.months().get().isEmpty) == false { Self.plantClaim(at: claimFile) }
            return nil
        })

        XCTAssertEqual(try dayLines(space, .jamfSchool).map(\.d), [days[2]], "today only")
    }

    private nonisolated static func plantClaim(at file: URL) {
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let claim = SharedWorkspace.Claim(
            host: .init(id: "other-mac-id", name: "Other Mac"), operation: "merge",
            startedAt: Date(), expiresAt: Date().addingTimeInterval(1800), pid: 1,
            appVersion: "test")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(claim).write(to: file)
    }

    func testSchoolScanThatUsedTheScanBudgetSkipsTheBuildWithOneInfoLine() async throws {
        let space = try schoolSpace()

        let lines = try await route(
            space, config: schoolConfig, tiers: [.scan], scanLimits: .init(budget: 0))

        XCTAssertEqual(lines.filter { $0 == "[info] history build skipped: scan budget used" }.count,
                       1, "\(lines)")
        XCTAssertEqual(try dayLines(space, .jamfSchool).map(\.d), [days[2]], "today only")
        XCTAssertFalse(try dayLines(space, .jamfSchool).contains { $0.by == .build })
    }

    func testSchoolScanThatDidNotStopTheRunBuildsAfterItWithTheLockHeldAndNoPeer() async throws {
        let space = try schoolSpace()

        try await route(space, config: schoolConfig, tiers: [.scan])

        let written = try dayLines(space, .jamfSchool)
        XCTAssertEqual(written.map(\.d), Array(days.prefix(3)))
        XCTAssertEqual(written.map(\.by), [.build, .build, .collect])
    }
}
