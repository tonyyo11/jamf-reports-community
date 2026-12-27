import os
import XCTest
@testable import JamfReports

final class ScheduleConsolidationTests: XCTestCase {
    private let prefix = LaunchAgentWriter.labelPrefix

    private func schedule(_ label: String, profile: String = "alpha") -> Schedule {
        Schedule(
            name: label.components(separatedBy: ".").last ?? label, profile: profile,
            schedule: "Daily 06:20", cadence: "custom", mode: .jamfCLIFull, next: "—",
            last: "—", lastStatus: .ok, artifacts: [], enabled: true, launchAgentLabel: label)
    }

    func testOnlyImportedPlistsStillOnDiskAreCandidates() {
        let imported = schedule("\(prefix).alpha.nightly")
        let notImported = schedule("\(prefix).alpha.weird")
        let managed = schedule("\(prefix).multi.managed-scan", profile: "")
        let out = ScheduleConsolidation.stillLoaded(
            installed: [imported, notImported, managed],
            storeLabels: ["\(prefix).alpha.nightly"],
            fileNames: ["\(prefix).alpha.nightly.plist", "\(prefix).alpha.weird.plist"])
        XCTAssertEqual(out.map(\.label), ["\(prefix).alpha.nightly"])
        XCTAssertEqual(out.first?.coveredBy, "the JamfReports background item")
    }

    /// With the background item off, the old files may be all that runs the schedules.
    func testRetireIsNotOfferedWhileTheBackgroundItemIsNotEnabled() throws {
        XCTAssertNil(ScheduleConsolidation.retireBlockedReason(.enabled))
        for status in [TickerStatus.requiresApproval, .notRegistered, .unavailable] {
            let reason = ScheduleConsolidation.retireBlockedReason(status)
            XCTAssertEqual(reason?.contains("Login Items"), true, "\(status): \(reason ?? "nil")")
        }
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/AutomationView.swift")
        let view = try String(contentsOf: source, encoding: .utf8)
        let blocked = #"let reason =\s+ScheduleConsolidation\.retireBlockedReason"#
            + #"\(workspace\.tickerStatus\) \{\s+RetireBlockedCard\("#
        XCTAssertNotNil(view.range(of: blocked, options: .regularExpression))
    }

    func testNoPlistsNoCandidates() {
        XCTAssertTrue(ScheduleConsolidation.stillLoaded(
            installed: [], storeLabels: ["x"], fileNames: []).isEmpty)
    }

    /// The card offers to retire a file only when the app runs that schedule at the file's times.
    func testOnlyAPlistTheRecordReproducesIsOffered() throws {
        let agents = FileManager.default.temporaryDirectory
            .appendingPathComponent("consolidate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: agents) }
        func record(
            _ name: String, _ time: String, fires: [String: Int], enabled: Bool = true
        ) throws -> ScheduleRecord {
            let label = "\(LaunchAgentWriter.labelPrefix).alpha.\(name)"
            try PropertyListSerialization.data(
                fromPropertyList: ["Label": label, "StartCalendarInterval": fires],
                format: .xml, options: 0)
                .write(to: agents.appendingPathComponent("\(label).plist"))
            return try XCTUnwrap(ScheduleRecord(schedule: Schedule(
                name: name, profile: "alpha", schedule: time, cadence: "custom",
                mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: enabled, launchAgentLabel: label)))
        }
        let six = ["Hour": 6, "Minute": 0]
        let records = try [
            record("two", "2× weekly · Mon 08:00", fires: six),
            record("hourly", "Daily 00:30", fires: ["Minute": 30]),
            record("day", "Daily 06:00", fires: six),
            record("off", "Daily 06:00", fires: six, enabled: false),
        ]
        XCTAssertEqual(ScheduleConsolidation.reproducedLabels(records, agentsDir: agents),
                       ["\(LaunchAgentWriter.labelPrefix).alpha.day"])
        // Asked again as the file is removed: one changed since the card listed it is kept.
        let day = agents.appendingPathComponent("\(LaunchAgentWriter.labelPrefix).alpha.day.plist")
        XCTAssertTrue(ScheduleConsolidation.reproduces(try Data(contentsOf: day), records: records))
        try PropertyListSerialization.data(
            fromPropertyList: ["Label": "\(LaunchAgentWriter.labelPrefix).alpha.day",
                               "StartCalendarInterval": ["Hour": 7, "Minute": 0]],
            format: .xml, options: 0).write(to: day)
        XCTAssertFalse(ScheduleConsolidation.reproduces(try Data(contentsOf: day), records: records))
        let card = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/AutomationView.swift")
        XCTAssertTrue(try String(contentsOf: card, encoding: .utf8)
            .contains("storeLabels: ScheduleConsolidation.reproducedLabels("))
        XCTAssertTrue(try String(contentsOf: card, encoding: .utf8)
            .contains("result.rejected.count + result.declined.count"))
        XCTAssertTrue(try String(contentsOf: card, encoding: .utf8)
            .contains("style: skipped == 0 ? .success : .danger"))
    }

    /// Two schedules at the same time, each with its record and its old file.
    private func twoScheduled() throws
        -> (labels: [String], agents: URL, store: ScheduleStore, records: [ScheduleRecord]) {
        let labels = ["\(prefix).alpha.first", "\(prefix).alpha.second"]
        let agents = FileManager.default.temporaryDirectory
            .appendingPathComponent("retire-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: agents) }
        let store = ScheduleStore(url: agents.appendingPathComponent("list.json"))
        var records: [ScheduleRecord] = []
        for label in labels {
            try PropertyListSerialization.data(
                fromPropertyList: ["Label": label,
                                   "StartCalendarInterval": ["Hour": 6, "Minute": 20]],
                format: .xml, options: 0)
                .write(to: agents.appendingPathComponent("\(label).plist"))
            records.append(try XCTUnwrap(ScheduleRecord(schedule: schedule(label))))
            _ = try store.upsert(records[records.count - 1])
        }
        return (labels, agents, store, records)
    }

    /// The list is read as each file's turn comes: a schedule turned off in the editor, which
    /// takes no tick lock, while an earlier job was being stopped keeps its own file.
    func testAScheduleTurnedOffDuringTheRemovalKeepsItsFile() throws {
        let (labels, agents, store, records) = try twoScheduled()
        var off = records[1]
        off.enabled = false
        let turnedOff = off

        let result = try ScheduleConsolidation.removeReproduced(
            labels, store: store, in: agents,
            archiveDir: agents.appendingPathComponent("archived", isDirectory: true),
            itemStatus: { .enabled },
            bootout: { _ in
                _ = try? store.upsert(turnedOff)
                return 0
            },
            loadedState: { _ in 113 })

        XCTAssertEqual(result.removed, [labels[0]])
        XCTAssertEqual(result.declined, [labels[1]])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: agents.appendingPathComponent("\(labels[1]).plist").path))
    }

    func testAListThatTurnsUnreadableDuringTheRemovalKeepsTheFilesLeft() throws {
        let (labels, agents, store, _) = try twoScheduled()
        let list = agents.appendingPathComponent("list.json")

        let result = try ScheduleConsolidation.removeReproduced(
            labels, store: store, in: agents,
            archiveDir: agents.appendingPathComponent("archived", isDirectory: true),
            itemStatus: { .enabled },
            bootout: { _ in
                try? Data("{".utf8).write(to: list)
                return 0
            },
            loadedState: { _ in 113 })

        XCTAssertEqual(result.removed, [labels[0]])
        XCTAssertEqual(result.declined, [labels[1]])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: agents.appendingPathComponent("\(labels[1]).plist").path))
    }

    /// The background item is asked at each file's turn too: with it off, nothing else runs them.
    func testTheItemTurnedOffDuringTheRemovalKeepsTheFilesLeft() throws {
        let (labels, agents, store, _) = try twoScheduled()
        let item = OSAllocatedUnfairLock(initialState: TickerStatus.enabled)

        let result = try ScheduleConsolidation.removeReproduced(
            labels, store: store, in: agents,
            archiveDir: agents.appendingPathComponent("archived", isDirectory: true),
            itemStatus: { item.withLock { $0 } },
            bootout: { _ in
                item.withLock { $0 = .requiresApproval }
                return 0
            },
            loadedState: { _ in 113 })

        XCTAssertEqual(result.removed, [labels[0]])
        XCTAssertEqual(result.declined, [labels[1]])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: agents.appendingPathComponent("\(labels[1]).plist").path))
    }

    /// The removal the card's Retire runs, on real files: the reproduced one goes, one changed
    /// since the listing stays, and a list that cannot be read removes nothing.
    func testTheRemovalTakesOnlyWhatTheRecordStillReproduces() throws {
        let kept = "\(LaunchAgentWriter.labelPrefix).alpha.changed"
        let gone = "\(LaunchAgentWriter.labelPrefix).alpha.same"
        let agents = FileManager.default.temporaryDirectory
            .appendingPathComponent("retire-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: agents) }
        let listURL = agents.appendingPathComponent("list.json")
        let store = ScheduleStore(url: listURL)
        for (label, hour) in [(gone, 6), (kept, 7)] {
            try PropertyListSerialization.data(
                fromPropertyList: ["Label": label,
                                   "StartCalendarInterval": ["Hour": hour, "Minute": 0]],
                format: .xml, options: 0)
                .write(to: agents.appendingPathComponent("\(label).plist"))
            let record = try XCTUnwrap(ScheduleRecord(schedule: Schedule(
                name: label, profile: "alpha", schedule: "Daily 06:00", cadence: "custom",
                mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok, artifacts: [],
                enabled: true, launchAgentLabel: label)))
            _ = try store.upsert(record)
        }
        let archive = agents.appendingPathComponent("archived", isDirectory: true)
        func remove(
            _ store: ScheduleStore, item: TickerStatus = .enabled
        ) throws -> LaunchAgentService.ConsolidationRemovalResult {
            try ScheduleConsolidation.removeReproduced(
                [gone, kept], store: store, in: agents, archiveDir: archive,
                itemStatus: { item }, bootout: { _ in 0 }, loadedState: { _ in 113 })
        }
        func there(_ label: String) -> Bool {
            FileManager.default.fileExists(
                atPath: agents.appendingPathComponent("\(label).plist").path)
        }

        let broken = agents.appendingPathComponent("broken.json")
        try Data("{".utf8).write(to: broken)
        XCTAssertThrowsError(try remove(ScheduleStore(url: broken)))
        XCTAssertTrue(there(gone) && there(kept))

        // Turned off after the card listed the files: the screen's status is stale by now.
        XCTAssertThrowsError(try remove(store, item: .requiresApproval)) {
            XCTAssertTrue($0.localizedDescription.contains("Login Items"), "\($0)")
        }
        XCTAssertTrue(there(gone) && there(kept))

        let result = try remove(store)

        XCTAssertEqual(result.removed, [gone])
        XCTAssertEqual(result.declined, [kept])
        XCTAssertTrue(!there(gone) && there(kept))
        // The card's Retire passes no closure of its own: it must reach this one.
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Services/ScheduleConsolidation.swift")
        XCTAssertTrue(try String(contentsOf: source, encoding: .utf8)
            .contains("= { try removeReproduced($0) }"))
    }

    /// The retire reads `<label>.plist` only, so a plist under another name is not offered
    /// (Config Doctor still names it).
    func testAPlistUnderAnotherFileNameIsNotOffered() {
        let label = "\(prefix).alpha.nightly"
        let out = ScheduleConsolidation.stillLoaded(
            installed: [schedule(label)], storeLabels: [label],
            fileNames: ["\(prefix).alpha.nightly-copy.plist"])
        XCTAssertEqual(out, [])
    }

    /// The card's Retire takes a hold of its own, so it never runs inside a report's hold.
    @MainActor
    func testRetireIsRefusedWhileAReportIsBeingGenerated() async throws {
        _ = useTemporaryTickLock()
        let removed = OSAllocatedUnfairLock(initialState: false)
        do {
            try await CLIBridge.holdingGenerate {
                _ = try await ScheduleConsolidation.retire(["x"]) { labels in
                    removed.withLock { $0 = true }
                    return LaunchAgentService.ConsolidationRemovalResult(
                        removed: labels, rejected: [], archiveDir: nil)
                }
            }
            XCTFail("the retire ran inside the report's hold")
        } catch let error as CLIBridgeError {
            XCTAssertEqual(error, .generateInProgress)
        }
        XCTAssertFalse(removed.withLock { $0 })
    }

    @MainActor
    func testRetireIsRefusedWhileACollectRunsOrATickHoldsTheLock() async throws {
        let lock = useTemporaryTickLock()
        let removed = OSAllocatedUnfairLock(initialState: false)
        let remove: @Sendable ([String]) -> LaunchAgentService.ConsolidationRemovalResult = {
            removed.withLock { $0 = true }
            return LaunchAgentService.ConsolidationRemovalResult(
                removed: $0, rejected: [], archiveDir: nil)
        }
        do {
            try await CLIBridge.holdingTickLock {
                _ = try await ScheduleConsolidation.retire(["x"], remove: remove)
            }
            XCTFail("the retire ran inside a collect's hold")
        } catch let error as CLIBridgeError {
            XCTAssertEqual(error, .collectInProgress)
        }
        guard case .acquired(let tick) = lock.claim(pid: 4242) else {
            return XCTFail("the test could not take the lock")
        }
        defer { tick.release() }
        do {
            _ = try await ScheduleConsolidation.retire(["x"], remove: remove)
            XCTFail("the retire ran while a tick held the lock")
        } catch let error as CLIBridgeError {
            XCTAssertEqual(error, .tickLockHeld)
        }
        XCTAssertFalse(removed.withLock { $0 })
    }
}
