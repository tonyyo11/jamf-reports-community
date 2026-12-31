import XCTest

@testable import JamfReports

final class WorkspaceMergeExecutorTests: XCTestCase {
    private var root: URL!
    private let src = "Cloud", tgt = "OnPrem"
    private let fm = FileManager.default
    private let snap = "jamf-cli-data/computers/"
    private let day = "snapshots/summaries/summary_2026-01-02.json"

    override func setUpWithError() throws {
        root = fm.temporaryDirectory
            .appendingPathComponent("jrc-merge-run-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        try write("", src, "config.yaml")
        try write("", tgt, "config.yaml")
        try write("a", src, snap + "c_2026-01-01_000000.json")
        try write("same", src, snap + "c_2026-01-03_000000.json")
        try write("same", tgt, snap + "c_2026-01-03_000000.json")
        try write("source", src, snap + "c_2026-01-04_000000.json")
        try write("target", tgt, snap + "c_2026-01-04_000000.json")
        try write(#"{"date":"2026-01-02","totalDevices":5,"source":"jamf-cli","#
                  + #""fileVaultPct":70,"sipPct":90}"#, src, day)
        try write(#"{"date":"2026-01-02","totalDevices":10,"source":"jamf-cli","fileVaultPct":50}"#,
                  tgt, day)
        try write("2026-02-01T00:00:00Z", src, "jamf-cli-data/state/overview.last")
        try write("2026-01-01T00:00:00Z", tgt, "jamf-cli-data/state/overview.last")
        try write("1 x", tgt, "jamf-cli-data/state/overview.fail")
        try write("l", src, "automation/logs/a.log")
        try write("1", src, "backups/scheduled-1/manifest.json")
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fm.removeItem(at: root)
    }

    // MARK: Helpers

    private func url(_ ws: String, _ rel: String) -> URL {
        root.appendingPathComponent(ws).appendingPathComponent(rel)
    }

    private func write(_ text: String, _ ws: String, _ rel: String) throws {
        let file = url(ws, rel)
        try fm.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func read(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        var all: [String] { lock.withLock { list } }
        func add(_ call: String) { lock.withLock { list.append(call) } }
    }

    private func deps(
        _ calls: Calls = Calls(),
        hold: @escaping @Sendable (_ body: @Sendable () async throws -> Void) async throws
            -> Void = { try await $0() },
        claims: Calls = Calls(),
        claim: @escaping @Sendable (String) -> SharedWorkspace.ClaimDecision = { _ in .acquire },
        forgotten: Calls = Calls()
    ) -> WorkspaceMergeExecutor.Dependencies {
        WorkspaceMergeExecutor.Dependencies(
            hold: hold,
            acquireClaim: { ws in
                let decision = claim(ws)
                if decision == .acquire { claims.add("acquire \(ws)") }
                return decision
            },
            releaseClaim: { claims.add("release \($0)") },
            writePlatformSlot: { calls.add("slot \($0)->\($1)") },
            copyBenchmarks: { calls.add("bench \($0)->\($1)") },
            retargetSchedules: { from, to, _ in calls.add("schedules \(from)->\(to)") },
            rewritePolicy: { from, to, _ in calls.add("policy \(from)->\(to)") },
            forgetTiming: { forgotten.add($0) },
            appSupport: root.appendingPathComponent(".app-support", isDirectory: true))
    }

    private var support: URL { root.appendingPathComponent(".app-support", isDirectory: true) }

    private func journal() throws -> WorkspaceMergeJournal {
        WorkspaceMergeJournal(
            plan: try WorkspaceMergePlan.make(source: src, target: tgt, root: root), done: 0)
    }

    private func merged(_ j: WorkspaceMergeJournal) -> URL {
        URL(fileURLWithPath: j.plan.mergedFolder, isDirectory: true)
    }

    /// Relative path to bytes for every regular file below the workspaces root.
    private func tree() throws -> [String: Data] {
        var result: [String: Data] = [:]
        let base = root.resolvingSymlinksInPath().path + "/"
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return result
        }
        for case let file as URL in walker {
            var info = stat()
            guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
            let path = file.resolvingSymlinksInPath().path
            let rel = path.hasPrefix(base) ? String(path.dropFirst(base.count)) : path
            // The merged folder's name carries the plan's stamp, which differs per plan.
            let stable = rel.replacingOccurrences(
                of: #"_merged/[^/]+/"#, with: "_merged/X/", options: .regularExpression)
            result[stable] = try Data(contentsOf: file)
        }
        // Both journal files carry the plan's stamp.
        return result.filter { !$0.key.contains("merge-journal") && !$0.key.contains("merge-plan") }
    }

    // MARK: Merged folders

    private static let namedRow = #"[{"id":"1","general":{"name":"Mac-A"},"#
        + #""userAndLocation":{"realname":"Placeholder Name"}}]"#

    private func reducePass() throws -> ReportEngine.AccountNameReduceRecord? {
        ReportEngine.reduceAccountNames(
            workspace: try WorkspaceID(validating: tgt), mode: .automatic,
            shouldStop: { false }, stillHolds: { true },
            gateProbes: .init(home: root.resolvingSymlinksInPath(), hasPin: { _ in false }),
            onLine: { _ in })
    }

    private func holders() throws -> [String] {
        try tree().filter { String(decoding: $0.value, as: UTF8.self).contains("Placeholder Name") }
            .keys.sorted()
    }

    /// Both workspaces keep nothing, and each holds snapshots with a name.
    private func writeNamedSnapshots() throws {
        for ws in [src, tgt] {
            try write("jamf_cli:\n  profile: \"\(ws)\"\n", ws, "config.yaml")
        }
        let other = Self.namedRow.replacingOccurrences(of: "Mac-A", with: "Mac-B")
        try write(Self.namedRow, src, snap + "computers_20260201T000000.json")
        try write(Self.namedRow, src, snap + "computers_20260202T000000.json")
        try write(other, tgt, snap + "computers_20260202T000000.json")
    }

    /// A finished merged folder made by hand, and the file in its archive that holds a name.
    @discardableResult
    private func plantMerged(_ name: String) throws -> URL {
        try write("jamf_cli:\n  profile: \"x\"\n", "_merged/\(name)", "workspace/config.yaml")
        let rel = "archive/snapshots/computers/computers_20260101T000000.json"
        try write(Self.namedRow, "_merged/\(name)", rel)
        return url("_merged/\(name)", rel)
    }

    private func plantJournal(naming mergedFolder: String) throws {
        try write(#"{"done":0,"planSHA256":"x","mergedFolder":"\#(mergedFolder)"}"#,
                  tgt, "automation/.merge-journal.json")
        try write("{}", tgt, "automation/.merge-plan.json")
    }

    private func isUnchanged(_ file: URL) -> Bool { read(file) == Self.namedRow }

    func testAMergedAwayWorkspacesSnapshotsAreReducedToo() async throws {
        try writeNamedSnapshots()
        try await WorkspaceMergeExecutor.run(try journal(), deps: deps())
        _ = try reducePass()
        XCTAssertEqual(try holders(), [])
    }

    func testAnUnfinishedMergesFolderIsLeftAloneAndResumeFinishes() async throws {
        try writeNamedSnapshots()
        let j = try journal()
        // Every file step, none of the tail; then the counts lag, so Resume repeats them.
        let files = j.plan.steps.filter { if case .tail = $0.action { false } else { true } }
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps(), stopAfter: files.count)
            XCTFail("expected the run to stop")
        } catch is CancellationError {}
        let progress = try WorkspaceMergeJournal.location(target: tgt)
        var lagging = try WorkspaceMergeJournal.readProgress(progress)
        lagging.done = 0
        try WorkspaceMergeJournal.write(lagging, to: progress)
        func mergedFiles() throws -> [String: Data] {
            try tree().filter { $0.key.hasPrefix("_merged/") }
        }
        let before = try mergedFiles()
        XCTAssertFalse(before.isEmpty)
        let record = try XCTUnwrap(try reducePass())
        XCTAssertEqual(try mergedFiles(), before, "an unfinished merge's folder is left alone")
        XCTAssertEqual(record.waiting, 1)
        XCTAssertFalse(record.complete)
        try await WorkspaceMergeExecutor.run(
            try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support)),
            deps: deps())
        XCTAssertEqual(try reducePass()?.complete, true)
        XCTAssertEqual(try holders(), [])
    }

    func testAnUnfinishedMergesConfigIsLeftForResume() async throws {
        let url = "https://hooks.slack.com/services/T0000/B0000/abcdefABCDEF1234"
        try write("notify:\n  url: \"\(url)\"\n", src, "config.yaml")
        let j = try journal()
        // Every step but the last: the source folder has moved and the merge is not finished.
        do {
            try await WorkspaceMergeExecutor.run(
                j, deps: deps(), stopAfter: j.plan.steps.count - 1)
            XCTFail("expected the run to stop")
        } catch is CancellationError {}
        let copy = merged(j).appendingPathComponent("archive/config/config.yaml")
        func scrub(_ day: Double) {
            ReportEngine.scrubCredentials(
                workspace: self.url(tgt, ""), dataDir: self.url(tgt, "jamf-cli-data"),
                now: Date(timeIntervalSince1970: 1_780_000_000 + day * 86_400),
                workspacesRoot: root, appSupport: support, stillHolds: { true }, onLine: { _ in })
        }

        scrub(0)
        XCTAssertEqual(read(copy)?.contains(url), true, "an unfinished merge's copy is left")

        try await WorkspaceMergeExecutor.run(
            try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support)),
            deps: deps())
        scrub(1)
        XCTAssertEqual(read(copy)?.contains(url), false)
    }

    func testAMergeStartedOnThisMacIsLeftAloneUntilItFinishes() async throws {
        try writeNamedSnapshots()
        let j = try journal()
        let files = j.plan.steps.filter { if case .tail = $0.action { false } else { true } }
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps(), stopAfter: files.count)
            XCTFail("expected the run to stop")
        } catch is CancellationError {}
        // The journal now names another folder; this Mac's note still names the merge's.
        try plantMerged("Other-20260101-000000")
        let progress = try WorkspaceMergeJournal.location(target: tgt)
        var changed = try WorkspaceMergeJournal.readProgress(progress)
        changed.mergedFolder = root.appendingPathComponent("_merged/Other-20260101-000000").path
        try WorkspaceMergeJournal.write(changed, to: progress)
        let mine = merged(j).appendingPathComponent(
            "archive/snapshots/computers/computers_20260202T000000.json")
        let record = try XCTUnwrap(try reducePass())
        XCTAssertEqual(read(mine), Self.namedRow, "the folder this Mac's note names")
        XCTAssertEqual(record.waiting, 2)
    }

    func testAMergeFromAnotherMountPointIsRecognized() throws {
        try write("jamf_cli:\n  profile: \"\(tgt)\"\n", tgt, "config.yaml")
        let named = try plantMerged("Old-20260101-000000")
        let other = try plantMerged("Else-20260101-000000")
        try plantJournal(naming: "/mnt/share/Jamf-Reports/_merged/Old-20260101-000000")
        XCTAssertEqual(try reducePass()?.waiting, 1)
        XCTAssertTrue(isUnchanged(named), "matched by the folder's name")
        XCTAssertFalse(isUnchanged(other))
        let third = try plantMerged("Third-20260101-000000")
        try plantJournal(naming: "/mnt/share/Jamf-Reports/_merged/Gone-20260101-000000")
        XCTAssertEqual(try reducePass()?.waiting, 3, "a journal that names nothing on disk")
        XCTAssertTrue(isUnchanged(named))
        XCTAssertTrue(isUnchanged(third))
    }

    func testAStartedOverMergesArchiveIsReduced() async throws {
        try writeNamedSnapshots()
        let now = Date()
        let first = WorkspaceMergeJournal(plan: try WorkspaceMergePlan.make(
            source: src, target: tgt, now: now, root: root), done: 0)
        let files = first.plan.steps.filter { if case .tail = $0.action { false } else { true } }
        do {
            try await WorkspaceMergeExecutor.run(first, deps: deps(), stopAfter: files.count)
            XCTFail("expected the run to stop")
        } catch is CancellationError {}
        try await WorkspaceMergeExecutor.startOver(target: tgt, deps: deps())
        let second = WorkspaceMergeJournal(plan: try WorkspaceMergePlan.make(
            source: src, target: tgt, now: now.addingTimeInterval(2), root: root), done: 0)
        XCTAssertNotEqual(first.plan.mergedFolder, second.plan.mergedFolder)
        try await WorkspaceMergeExecutor.run(second, deps: deps())
        let firstArchive = merged(first).appendingPathComponent(
            "archive/snapshots/computers/computers_20260202T000000.json")
        XCTAssertNotNil(read(firstArchive))
        XCTAssertEqual(try reducePass()?.complete, true)
        XCTAssertFalse(read(firstArchive)?.contains("Placeholder Name") ?? true)
        for file in try fm.subpathsOfDirectory(atPath: root.path)
        where file.hasSuffix(".json") {
            XCTAssertFalse(read(root.appendingPathComponent(file))?
                .contains("Placeholder Name") ?? false, file)
        }
    }

    // MARK: Clean-up records

    private let cleanUpRecord = "jamf-cli-data/state/account-names.result.json"
    private let checkedList = "jamf-cli-data/state/account-names.checked"

    func testAMergeStartsTheTargetsCleanUpAgain() async throws {
        try write("record", tgt, cleanUpRecord)
        try write("list", tgt, checkedList)
        let j = try journal()
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps(), stopAfter: 1)
            XCTFail("expected the run to stop")
        } catch is CancellationError {}
        XCTAssertNil(read(url(tgt, cleanUpRecord)), "after the merge starts")
        // A collect between the runs writes it again.
        try write("record", tgt, cleanUpRecord)
        try await WorkspaceMergeExecutor.run(
            try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support)),
            deps: deps())
        XCTAssertNil(read(url(tgt, cleanUpRecord)), "after Resume")
        XCTAssertEqual(read(url(tgt, checkedList)), "list")
    }

    func testStartOverStartsTheTargetsCleanUpAgain() async throws {
        try write("list", tgt, checkedList)
        let j = try journal()
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps(), stopAfter: 1)
            XCTFail("expected the run to stop")
        } catch is CancellationError {}
        try write("record", tgt, cleanUpRecord)
        try await WorkspaceMergeExecutor.startOver(target: tgt, deps: deps())
        XCTAssertFalse(fm.fileExists(atPath: merged(j).appendingPathComponent("archive").path))
        XCTAssertNil(read(url(tgt, cleanUpRecord)))
        XCTAssertEqual(read(url(tgt, checkedList)), "list")
    }

    func testACleanUpRecordThatCannotBeRemovedKeepsTheMerge() async throws {
        try write("record", tgt, cleanUpRecord)
        let state = url(tgt, "jamf-cli-data/state").path
        chmod(state, 0o500)
        defer { chmod(state, 0o700) }
        do {
            try await WorkspaceMergeExecutor.run(try journal(), deps: deps())
            XCTFail("expected the run to stop")
        } catch let error as WorkspaceMergeExecutor.RunError {
            guard case .step(index: 0, _) = error else { return XCTFail("\(error)") }
        }
        XCTAssertNotNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        do {
            try await WorkspaceMergeExecutor.startOver(target: tgt, deps: deps())
            XCTFail("expected Start over to stop")
        } catch {}
        XCTAssertNotNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        chmod(state, 0o700)
        try await WorkspaceMergeExecutor.startOver(target: tgt, deps: deps())
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertNil(read(url(tgt, cleanUpRecord)))
    }

    // MARK: Tests

    /// `_merged` sits beside the workspaces, outside every workspace's permission sweep, so a
    /// finished merge tightens the folders and files an earlier merge left there.
    func testAFinishedMergeTightensAnExistingMergedFolder() async throws {
        let mergedRoot = root.appendingPathComponent("_merged", isDirectory: true)
        let older = mergedRoot.appendingPathComponent("Old-20250101-000000/workspace/x.json")
        try fm.createDirectory(at: older.deletingLastPathComponent(),
                               withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o755])
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mergedRoot.path)
        try "old".write(to: older, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: older.path)
        try await WorkspaceMergeExecutor.run(try journal(), deps: deps()) { _, _ in }
        func mode(_ url: URL) throws -> Int? {
            try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        XCTAssertEqual(try mode(mergedRoot), 0o700)
        XCTAssertEqual(try mode(older.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try mode(older), 0o600)
    }

    func testFullRun() async throws {
        let calls = Calls()
        let j = try journal()
        let sourceFiles = try tree().keys.filter { $0.hasPrefix("\(src)/") }
        let seen = Calls()
        try await WorkspaceMergeExecutor.run(j, deps: deps(calls)) { done, total in
            seen.add("\(done)/\(total)")
        }
        XCTAssertEqual(seen.all.last, "\(j.plan.steps.count)/\(j.plan.steps.count)")
        for folder in [root.appendingPathComponent("_merged"), merged(j)] {
            XCTAssertEqual(try fm.attributesOfItem(atPath: folder.path)[.posixPermissions]
                as? Int, 0o700, "the merge's folders are owner-only: \(folder.lastPathComponent)")
        }

        XCTAssertEqual(read(url(tgt, snap + "c_2026-01-01_000000.json")), "a")
        XCTAssertEqual(read(url(tgt, snap + "c_2026-01-03_000000.json")), "same")
        XCTAssertEqual(read(url(tgt, snap + "c_2026-01-04_000000.json")), "target")
        let archived = merged(j).appendingPathComponent(
            "archive/snapshots/computers/c_2026-01-04_000000.json")
        XCTAssertEqual(read(archived), "source")

        let filled = try SummaryJSONParser.parse(url(tgt, day))
        XCTAssertEqual(filled.totalDevices, 10)
        XCTAssertEqual(filled.fileVaultPct, 50)
        XCTAssertEqual(filled.sipPct, 90)
        for side in ["target", "source"] {
            XCTAssertNotNil(read(merged(j).appendingPathComponent(
                "archive/summaries/\(side)/summary_2026-01-02.json")), side)
        }

        XCTAssertEqual(read(url(tgt, "jamf-cli-data/state/overview.last")), "2026-02-01T00:00:00Z")
        XCTAssertFalse(fm.fileExists(atPath: url(tgt, "jamf-cli-data/state/overview.fail").path))
        XCTAssertEqual(read(url(tgt, "automation/logs/a.log")), "l")
        XCTAssertNil(read(url(tgt, "backups/scheduled-1/manifest.json")),
                     "a backup stays with the moved source folder")
        XCTAssertNotNil(read(merged(j).appendingPathComponent("archive/config/config.yaml")))

        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(src).path))
        let moved = merged(j).appendingPathComponent("workspace")
        XCTAssertTrue(fm.fileExists(atPath: moved.appendingPathComponent("config.yaml").path))
        XCTAssertEqual(read(moved.appendingPathComponent("backups/scheduled-1/manifest.json")), "1")
        // Nothing the source held is deleted.
        for rel in sourceFiles {
            let inside = String(rel.dropFirst(src.count + 1))
            XCTAssertTrue(fm.fileExists(atPath: moved.appendingPathComponent(inside).path), rel)
        }
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertTrue(fm.fileExists(
            atPath: merged(j).appendingPathComponent("merge-journal.json").path))
        XCTAssertEqual(calls.all, [
            "slot \(src)->\(tgt)", "bench \(src)->\(tgt)", "schedules \(src)->\(tgt)",
            "policy \(src)->\(tgt)",
        ])
    }

    func testInterruptedRunResumesToTheSameTree() async throws {
        let plain = try journal()
        try await WorkspaceMergeExecutor.run(plain, deps: deps())
        let expected = try tree()

        try fm.removeItem(at: root)
        try setUpWithError()
        let j = try journal()
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps(), stopAfter: 3)
            XCTFail("stopAfter must stop the run")
        } catch is CancellationError {}
        guard let pending = WorkspaceMergeJournal.pending(target: tgt, appSupport: support) else {
            return XCTFail("no pending journal")
        }
        XCTAssertEqual(pending.done, 3)
        try await WorkspaceMergeExecutor.run(pending, deps: deps())
        XCTAssertEqual(try tree(), expected)
    }

    func testStepRunTwiceChangesNothing() async throws {
        let j = try journal()
        let fill = try XCTUnwrap(j.plan.steps.firstIndex {
            if case .fillSummary = $0.action { return true }
            return false
        })
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps(), stopAfter: fill + 1)
        } catch is CancellationError {}
        let before = try tree()
        var again = j
        again.done = fill
        do {
            try await WorkspaceMergeExecutor.run(again, deps: deps(), stopAfter: 1)
        } catch is CancellationError {}
        let after = try tree()
        XCTAssertEqual(after, before)
    }

    /// With both twins excluded the first run keeps the target; a rerun after a crash must too.
    func testExclusionStepRunTwiceKeepsTheTarget() async throws {
        let store = ScheduleStore(url: root.appendingPathComponent("schedules.json"))
        var record = try JSONDecoder().decode(ScheduleRecord.self, from: Data(
            #"{"label":"l.all","profile":"","allProfiles":true}"#.utf8))
        record.excludedWorkspaces = [src, tgt]
        try store.save([record])
        let plan = try WorkspaceMergePlan.make(
            source: src, target: tgt, root: root, schedules: try store.read(),
            policy: AutomationPolicy())
        XCTAssertEqual(plan.keepTargetExcludedInSchedules, ["l.all"])
        var d = deps()
        d.retargetSchedules = { try store.retarget(from: $0, to: $1, keepTargetIn: $2) }
        let index = try XCTUnwrap(plan.steps.firstIndex { $0.action == .tail(.retargetSchedules) })
        let j = WorkspaceMergeJournal(plan: plan, done: 0)
        do { try await WorkspaceMergeExecutor.run(j, deps: d, stopAfter: index + 1) }
        catch is CancellationError {}
        XCTAssertEqual(try store.read().first?.excludedWorkspaces, [tgt])
        var again = j
        again.done = index
        do { try await WorkspaceMergeExecutor.run(again, deps: d, stopAfter: 1) }
        catch is CancellationError {}
        XCTAssertEqual(try store.read().first?.excludedWorkspaces, [tgt])
    }

    func testCopiedStatusFileCarriesNoAttentionItems() async throws {
        try write(#"{"exit_code":0,"attention":[{"code":"x"}],"attention_at":"2026-01-01T00:00:00Z"}"#,
                  src, "automation/l.one_status.json")
        let j = try journal()
        try await WorkspaceMergeExecutor.run(j, deps: deps())
        let copied = try XCTUnwrap(read(url(tgt, "automation/l.one_status.json")))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(copied.utf8)) as? [String: Any])
        XCTAssertEqual(object["exit_code"] as? Int, 0)
        XCTAssertNil(object["attention"])
        XCTAssertNil(object["attention_at"])
    }

    func testRefusedHoldWritesNothing() async throws {
        let before = try tree()
        do {
            try await WorkspaceMergeExecutor.run(
                try journal(), deps: deps(hold: { _ in throw CLIBridgeError.tickLockHeld }))
            XCTFail("the hold must refuse")
        } catch {
            XCTAssertEqual(error as? CLIBridgeError, .tickLockHeld)
        }
        XCTAssertEqual(try tree(), before)
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
    }

    func testPeerClaimWritesNothing() async throws {
        let before = try tree()
        let peer = SharedWorkspace.Claim(
            host: .init(id: "peer", name: "Peer Mac"), operation: "collect",
            startedAt: Date(), expiresAt: Date().addingTimeInterval(600), pid: 1,
            appVersion: "x")
        let target = tgt
        let claims = Calls()
        do {
            try await WorkspaceMergeExecutor.run(try journal(), deps: deps(
                claims: claims, claim: { $0 == target ? .blocked(peer) : .acquire }))
            XCTFail("a peer claim must refuse")
        } catch {
            XCTAssertEqual(error as? WorkspaceMergeExecutor.RunError,
                           .peerClaim(workspace: tgt, host: "Peer Mac"))
        }
        XCTAssertEqual(try tree(), before)
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        // The source's claim, taken before the target refused, is given back.
        XCTAssertEqual(claims.all, ["acquire \(src)", "release \(src)"])
    }

    func testClaimsHeldForTheRunAndReleased() async throws {
        let claims = Calls()
        try write("{}", src, "automation/\(SharedWorkspace.claimFilename)")
        let full = try journal()
        try await WorkspaceMergeExecutor.run(full, deps: deps(claims: claims))
        XCTAssertEqual(claims.all.prefix(2), ["acquire \(src)", "acquire \(tgt)"])
        // Renewed every `claimRenewal`, not every step (each renewal is a synced write); the
        // moved source is not released at its old name.
        XCTAssertGreaterThan(full.plan.steps.count, 1)
        XCTAssertEqual(claims.all.filter { $0 == "acquire \(tgt)" }.count, 1)
        XCTAssertEqual(claims.all.filter { $0.hasPrefix("release") }, ["release \(tgt)"])
        XCTAssertFalse(fm.fileExists(atPath: merged(full).appendingPathComponent(
            "workspace/automation/\(SharedWorkspace.claimFilename)").path))

        try fm.removeItem(at: root)
        try setUpWithError()
        let thrown = Calls()
        let j = try journal()
        // Other bytes at an archive path the plan named: the archive copy refuses.
        let archived = merged(j).appendingPathComponent(
            "archive/snapshots/computers/c_2026-01-04_000000.json")
        try fm.createDirectory(at: archived.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
        try "planted".write(to: archived, atomically: true, encoding: .utf8)
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps(claims: thrown))
            XCTFail("the planted file must stop the run")
        } catch WorkspaceMergeExecutor.RunError.step {}
        XCTAssertEqual(Set(thrown.all), ["acquire \(src)", "acquire \(tgt)",
                                         "release \(src)", "release \(tgt)"])
    }

    /// The target gained the file after planning: R7 keeps it and archives the source's.
    func testCopyDestinationTheTargetGainedFallsBackToTheArchive() async throws {
        let j = try journal()
        try write("planted", tgt, snap + "c_2026-01-01_000000.json")
        try await WorkspaceMergeExecutor.run(j, deps: deps())
        XCTAssertEqual(read(url(tgt, snap + "c_2026-01-01_000000.json")), "planted")
        XCTAssertEqual(read(merged(j).appendingPathComponent(
            "archive/snapshots/computers/c_2026-01-01_000000.json")), "a")
    }

    func testSourcePinRemovedTargetPinKept() async throws {
        let support = root.appendingPathComponent(".app-support", isDirectory: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        let pins = try [src, tgt].map {
            try XCTUnwrap(SharedConfigPin.storeURL(workspace: $0, appSupport: support))
        }
        for pin in pins { try Data("{}".utf8).write(to: pin) }
        try await WorkspaceMergeExecutor.run(try journal(), deps: deps())
        XCTAssertFalse(fm.fileExists(atPath: pins[0].path))
        XCTAssertTrue(fm.fileExists(atPath: pins[1].path))
    }

    /// The result is keyed by workspace name; the source's name stops naming a workspace here.
    func testTheMergedAwaySourcesSavedSourceTimingIsForgottenAndTheTargetsIsNot() async throws {
        let forgotten = Calls()
        try await WorkspaceMergeExecutor.run(try journal(), deps: deps(forgotten: forgotten))
        XCTAssertEqual(forgotten.all, [src])
    }

    /// A removal that fails fails its step: the journal stays there and a Resume removes the
    /// result, instead of a finished merge that leaves a retired name's result behind.
    func testAFailedRemovalOfTheSourcesSavedSourceTimingKeepsTheStepOpen() async throws {
        struct Refused: Error {}
        let plain = try journal()
        let removal = try XCTUnwrap(plain.plan.steps.firstIndex {
            $0.action == .tail(.removeSourcePin)
        })
        var failing = deps()
        failing.forgetTiming = { _ in throw Refused() }
        do {
            try await WorkspaceMergeExecutor.run(plain, deps: failing)
            XCTFail("a removal that fails must fail its step")
        } catch WorkspaceMergeExecutor.RunError.step(let at, _) {
            XCTAssertEqual(at, removal)
        }
        let pending = try XCTUnwrap(
            WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertEqual(pending.done, removal, "the journal stays at the step that failed")
        let forgotten = Calls()
        try await WorkspaceMergeExecutor.run(pending, deps: deps(forgotten: forgotten))
        XCTAssertEqual(forgotten.all, [src], "a Resume removes it")
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
    }

    func testScheduleRetarget() throws {
        let store = ScheduleStore(url: root.appendingPathComponent("schedules.json"))
        let json = """
            [{"label":"l.one","profile":"\(src)","allProfiles":false,"excludedProfiles":[]},
             {"label":"l.all","profile":"","allProfiles":true,
              "excludedProfiles":["\(src)","\(tgt)","Other"]}]
            """
        try store.save(JSONDecoder().decode([ScheduleRecord].self, from: Data(json.utf8)))
        try store.retarget(from: src, to: tgt, keepTargetIn: ["l.all"])
        let records = try store.read()
        let one = try XCTUnwrap(records.first { $0.label == "l.one" })
        XCTAssertEqual(one.workspace, tgt)
        let all = try XCTUnwrap(records.first { $0.label == "l.all" })
        XCTAssertEqual(all.excludedWorkspaces, [tgt, "Other"])
    }

    func testPolicyReplacingWorkspace() {
        var policy = AutomationPolicy()
        policy.excludedWorkspaces = [src, "Other", tgt]
        policy.reportGroups = [ReportGroup(name: "fleet", workspaces: [tgt, src, "Other"]),
                               ReportGroup(name: "two", workspaces: [src])]
        let next = policy.replacingWorkspace(src, with: tgt, keepTargetExcluded: true)
        XCTAssertEqual(next.excludedWorkspaces, ["Other", tgt])
        XCTAssertEqual(next.reportGroups.map(\.workspaces), [[tgt, "Other"], [tgt]])
    }

    /// The target stays excluded only when both twins were (earlier hints named either one).
    private var exclusionCases: [(before: [String], after: [String])] {
        [([tgt, "Other"], ["Other"]), ([src, "Other"], ["Other"]),
         ([src, tgt, "Other"], [tgt, "Other"]), (["Other"], ["Other"])]
    }

    func testPolicyExclusionsAfterMerge() {
        for (before, after) in exclusionCases {
            var policy = AutomationPolicy()
            policy.excludedWorkspaces = before
            XCTAssertEqual(policy.replacingWorkspace(
                src, with: tgt, keepTargetExcluded: before.excludesBoth(src, tgt))
                .excludedWorkspaces, after, "\(before)")
        }
    }

    func testScheduleExclusionsAfterMerge() throws {
        let store = ScheduleStore(url: root.appendingPathComponent("schedules.json"))
        for (before, after) in exclusionCases {
            var record = try JSONDecoder().decode(ScheduleRecord.self, from: Data(
                #"{"label":"l.all","profile":"","allProfiles":true}"#.utf8))
            record.excludedWorkspaces = before
            try store.save([record])
            try store.retarget(
                from: src, to: tgt,
                keepTargetIn: before.excludesBoth(src, tgt) ? ["l.all"] : [])
            XCTAssertEqual(try store.read().first?.excludedWorkspaces, after, "\(before)")
        }
    }

    @MainActor
    func testMergeHoldRefusesACollect() async throws {
        XCTAssertTrue(CLIBridgeError.mergeInProgress.isCollectRefusal)
        _ = useTemporaryTickLock()
        let started = TestFlag(), finish = TestFlag()
        defer { finish.set() }
        let merge = Task { @MainActor in
            try await CLIBridge.holdingTickLock(purpose: .merge) {
                started.set()
                try await finish.wait()
            }
        }
        try await started.wait()
        do {
            try await CLIBridge.holdingTickLock { }
            XCTFail("a collect must be refused")
        } catch {
            XCTAssertEqual(error as? CLIBridgeError, .mergeInProgress)
        }
        finish.set()
        try await merge.value
    }
}

extension WorkspaceMergeExecutorTests {
    func testCopyBenchmarksOnlyIntoATargetWithNone() throws {
        try write("platform:\n  compliance_benchmarks:\n    - \"CIS L1\"\n", src, "config.yaml")
        try WorkspaceMergeExecutor.copyBenchmarks(src, tgt)
        let copied = try ConfigLoader.rawMapping(
            fromYAML: ConfigLoader.readText(at: url(tgt, "config.yaml")))
        let platform = try XCTUnwrap(copied["platform"] as? [String: Any])
        XCTAssertEqual(platform["compliance_benchmarks"] as? [String], ["CIS L1"])

        try write("platform:\n  compliance_benchmarks:\n    - \"Mine\"\n", tgt, "config.yaml")
        try WorkspaceMergeExecutor.copyBenchmarks(src, tgt)
        XCTAssertEqual(read(url(tgt, "config.yaml")),
                       "platform:\n  compliance_benchmarks:\n    - \"Mine\"\n")
    }

    /// What the target holds there is left as typed, a list or not; only nothing is filled in.
    func testCopyBenchmarksLeavesWhatTheTargetHolds() throws {
        try write("platform:\n  compliance_benchmarks:\n    - \"CIS L1\"\n", src, "config.yaml")
        let typed = [
            "platform:\n  compliance_benchmarks: \"Mine\"\n",
            "platform:\n  compliance_benchmarks: |\n    Mine\n",
            "platform:\n  compliance_benchmarks: [\n    Mine,\n  ]\n",
            "platform:\n  compliance_benchmarks: {name: Mine}\n",
            "platform:\n  compliance_benchmarks:\n    [Mine, Yours]\n",
            "platform:\n  compliance_benchmarks:\n\t- Mine\n  enabled: true\n",
            "platform:\n  compliance_benchmarks:\n\t- Mine\ncharts:\n  enabled: true\n",
            "platform:\n\tcompliance_benchmarks:\n\t\t- Mine\n",
            "\u{A0}platform:\n  compliance_benchmarks:\n\t- Mine\n",
            "platform:\n  compliance_benchmarks\n    - Mine\n",
            "platform: Mine\n",
            "platform: []\n",
            "platform:\n  - Mine\n",
            "\"platform\":\n  compliance_benchmarks:\n    - Mine\n",
            "'platform':\n  compliance_benchmarks:\n    - Mine\n",
            "charts:\n  enabled: true\n platform:\n  compliance_benchmarks:\n    - Mine\n",
            "charts: x\n  platform:\n    compliance_benchmarks:\n      - Mine\n",
            "platform\n  compliance_benchmarks:\n    - Mine\n",
        ]
        for text in typed {
            try write(text, tgt, "config.yaml")
            try WorkspaceMergeExecutor.copyBenchmarks(src, tgt)
            XCTAssertEqual(read(url(tgt, "config.yaml")), text)
        }
        // A line that was not read under another key does not hold this one back, and neither does
        // the login slot of the same name.
        for empty in [
            "", " null", " []", "  # - Old", "\ncharts:\n\t- Mine", "\nprofiles:\n  platform: Cloud",
        ] {
            try write("platform:\n  compliance_benchmarks:\(empty)\n", tgt, "config.yaml")
            try WorkspaceMergeExecutor.copyBenchmarks(src, tgt)
            XCTAssertTrue(read(url(tgt, "config.yaml"))?.contains("CIS L1") == true, empty)
        }
    }

    func testCopyBenchmarksLogsAListItCouldNotRead() throws {
        let listed = "platform:\n  compliance_benchmarks:\n    - \"CIS L1\"\n"
        let unread = "platform:\n  compliance_benchmarks:\n\t- Mine\n"
        let text = "platform:\n  compliance_benchmarks: Mine\n"
        for (source, target, side) in [
            (unread, "platform:\n  enabled: true\n", src), (text, "", src), (listed, unread, tgt),
            ("platform: Mine\n", "", src), (listed, "platform: Mine\n", tgt),
            (listed, "\"platform\":\n  compliance_benchmarks:\n    - Mine\n", tgt),
        ] {
            try write(source, src, "config.yaml")
            try write(target, tgt, "config.yaml")
            LogBuffer.shared.clear()
            try WorkspaceMergeExecutor.copyBenchmarks(src, tgt)
            XCTAssertEqual(read(url(tgt, "config.yaml")), target)
            XCTAssertTrue(
                LogBuffer.shared.snapshot().contains {
                    $0.message.contains("compliance_benchmarks") && $0.message.contains(side)
                }, "\(side): \(source)")
        }
    }

    /// The merge goes past benchmarks it left as typed, and its finished sheet can say so.
    func testAMergeFinishesPastBenchmarksItLeftAndSaysSo() async throws {
        let listed = "platform:\n  compliance_benchmarks:\n    - \"CIS L1\"\n"
        let partly = listed + "\t- \"CIS L2\"\n"
        for (source, target, left) in [
            (listed, "platform:\n  compliance_benchmarks:\n\t- Mine\n", true),
            // The lines that were read were copied: the log names the rest.
            (partly, "platform:\n  enabled: true\n", false),
            (listed, "platform:\n  enabled: true\n", false),
            (listed, "platform:\n  compliance_benchmarks:\n    - Mine\n", false),
            ("platform:\n  enabled: true\n", "", false),
        ] {
            try tearDownWithError()
            try setUpWithError()
            try write(source, src, "config.yaml")
            try write(target, tgt, "config.yaml")
            let merge = try journal()
            var live = deps()
            live.copyBenchmarks = { try WorkspaceMergeExecutor.copyBenchmarks($0, $1) }
            try await WorkspaceMergeExecutor.run(merge, deps: live) { _, _ in }
            XCTAssertEqual(
                WorkspaceMergeExecutor.leftBenchmarks(of: merge.plan), left, source + target)
        }
    }

    /// `deps` with the writers of config.yaml a merge runs in the app.
    private func depsWithRealWriters(
        _ calls: Calls = Calls()
    ) -> WorkspaceMergeExecutor.Dependencies {
        var live = deps(calls)
        let support = support
        live.writePlatformSlot = { profile, workspace in
            calls.add("slot \(profile)->\(workspace)")
            try ProfilesConfigWriter.save(
                .platform, to: profile, workspace: workspace, appSupport: support,
                workspaceAuth: { _ in nil })
        }
        live.copyBenchmarks = { try WorkspaceMergeExecutor.copyBenchmarks($0, $1) }
        return live
    }

    /// Targets the merge cannot write its settings into. Two of them name the source already, so
    /// the merge writes no slot there and only the benchmarks step writes the file.
    private static let unreadTargets: [(typed: String, names: String)] = [
        ("platform: Mine\n", "platform"),
        ("jamf_cli: 5\n", "jamf_cli"),
        ("profiles:\nplatform\n  compliance_benchmarks:\n    - Mine\n", "profiles"),
        ("profiles:\n  platform:\n    compliance_benchmarks:\n      - Mine\n", "platform"),
        ("profiles:\n  jamf_pro: OnPrem\n  protect pr\n", "profiles.protect"),
        ("profiles:\n  jamf_pro: OnPrem\n  platform: Cloud\nplatform: Mine\n", "platform"),
        ("profiles:\n  jamf_pro: OnPrem\n  platform: Cloud\nhtml: 5\n", "html"),
        ("platform:\n  enabled: true\n  client_secret: x\n", "client_secret"),
    ]

    func testAMergeDoesNotStartOnATargetItCannotWriteItsSettingsInto() async throws {
        let listed = "platform:\n  compliance_benchmarks:\n    - \"CIS L1\"\n"
        for (typed, names) in Self.unreadTargets {
            try tearDownWithError()
            try setUpWithError()
            try write(listed, src, "config.yaml")
            let merge = try journal()
            try write(typed, tgt, "config.yaml")
            let before = try tree()
            let calls = Calls()
            do {
                try await WorkspaceMergeExecutor.run(merge, deps: depsWithRealWriters(calls))
                XCTFail("started on \(typed)")
            } catch WorkspaceMergeExecutor.RunError.notStarted(let reason) {
                XCTAssertTrue(reason.contains(names), reason)
                XCTAssertTrue(
                    reason.hasSuffix("Nothing was changed. Once that is fixed, merge again."),
                    reason)
            } catch {
                XCTFail("\(typed): \(error)")
            }
            XCTAssertEqual(try tree(), before, typed)
            XCTAssertEqual(calls.all, [], typed)
        }
    }

    func testAResumeStopsOnATargetItCannotWriteItsSettingsIntoAndGoesOnOnceFixed() async throws {
        let listed = "platform:\n  compliance_benchmarks:\n    - \"CIS L1\"\n"
        for (typed, names) in Self.unreadTargets {
            try tearDownWithError()
            try setUpWithError()
            try write(listed, src, "config.yaml")
            do {
                try await WorkspaceMergeExecutor.run(
                    try journal(), deps: depsWithRealWriters(), stopAfter: 2)
                XCTFail("stopAfter must stop the run")
            } catch is CancellationError {}
            try write(typed, tgt, "config.yaml")
            let pending = try XCTUnwrap(
                WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
            let before = try tree()
            let calls = Calls()
            do {
                try await WorkspaceMergeExecutor.run(pending, deps: depsWithRealWriters(calls))
                XCTFail("went on over \(typed)")
            } catch WorkspaceMergeExecutor.RunError.step(let index, let reason) {
                XCTAssertEqual(index, 2, typed)
                XCTAssertTrue(reason.contains(names), reason)
                XCTAssertTrue(reason.hasSuffix(
                    "nothing more was changed. Once that is fixed, resume the merge."), reason)
            } catch {
                XCTFail("\(typed): \(error)")
            }
            XCTAssertEqual(try tree(), before, typed)
            XCTAssertEqual(calls.all, [], typed)

            try write("", tgt, "config.yaml")
            try await WorkspaceMergeExecutor.run(
                try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support)),
                deps: depsWithRealWriters())
            let text = try XCTUnwrap(read(url(tgt, "config.yaml")))
            XCTAssertTrue(text.contains("platform: \(src)"), text)
            XCTAssertTrue(text.contains("- \"CIS L1\"") || text.contains("- CIS L1"), text)
        }
    }

    /// The slot names the source already, so the merge has nothing to write in `profiles`.
    func testALineTheMergeDoesNotRewriteAroundStopsNothing() async throws {
        let typed = "profiles:\n  jamf_pro: OnPrem\n  platform: Cloud\n  words\n"
        try write(typed, tgt, "config.yaml")
        let j = try journal()
        try await WorkspaceMergeExecutor.run(j, deps: depsWithRealWriters())
        XCTAssertEqual(read(url(tgt, "config.yaml")), typed)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(src).path))
        XCTAssertNotNil(read(merged(j).appendingPathComponent("workspace/config.yaml")))
    }

    /// A link at the source's config.yaml would copy another file's list into the target.
    func testCopyBenchmarksRefusesALinkedSourceConfig() throws {
        try write("platform:\n  compliance_benchmarks:\n    - \"Elsewhere\"\n", src, "other.yaml")
        try? FileManager.default.removeItem(at: url(src, "config.yaml"))
        try FileManager.default.createSymbolicLink(
            at: url(src, "config.yaml"), withDestinationURL: url(src, "other.yaml"))
        try? FileManager.default.removeItem(at: url(tgt, "config.yaml"))

        XCTAssertThrowsError(try WorkspaceMergeExecutor.copyBenchmarks(src, tgt)) {
            guard case ConfigLoader.LoadError.linked = $0 else {
                return XCTFail("expected linked, got \($0)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url(tgt, "config.yaml").path))
    }
}

// MARK: - Fix round 1

extension WorkspaceMergeExecutorTests {
    private func stopped(_ j: WorkspaceMergeJournal, after count: Int) async throws {
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps(), stopAfter: count)
            XCTFail("stopAfter must stop the run")
        } catch is CancellationError {}
    }

    private func index(of match: (WorkspaceMergePlan.Action) -> Bool,
                       in j: WorkspaceMergeJournal) throws -> Int {
        try XCTUnwrap(j.plan.steps.firstIndex { match($0.action) })
    }

    func testResumeRefusesAStateFileChangedAfterTheCrash() async throws {
        let j = try journal()
        let state = try index(of: { $0 == .replaceState }, in: j)
        // Archive copy made, then the crash before the install: simulate by running up to the
        // step, archiving by hand as the step would.
        try await stopped(j, after: state)
        let step = j.plan.steps[state]
        let archive = URL(fileURLWithPath: try XCTUnwrap(step.archive))
        try fm.createDirectory(at: archive.deletingLastPathComponent(),
                               withIntermediateDirectories: true)
        try fm.copyItem(at: URL(fileURLWithPath: step.target), to: archive)
        try "changed".write(toFile: step.target, atomically: true, encoding: .utf8)
        guard let pending = WorkspaceMergeJournal.pending(target: tgt, appSupport: support) else {
            return XCTFail("no pending journal")
        }
        do {
            try await WorkspaceMergeExecutor.run(pending, deps: deps())
            XCTFail("a changed target must stop the resume")
        } catch WorkspaceMergeExecutor.RunError.step(let at, _) {
            XCTAssertEqual(at, state)
        }
        XCTAssertEqual(read(URL(fileURLWithPath: step.target)), "changed")
    }

    func testResumeRefusesASummaryChangedAfterTheCrash() async throws {
        let j = try journal()
        let fill = try index(of: {
            if case .fillSummary = $0 { return true }
            return false
        }, in: j)
        try await stopped(j, after: fill + 1)
        try write(#"{"date":"2026-01-02","totalDevices":99,"source":"jamf-cli"}"#, tgt, day)
        var again = j
        again.done = fill
        do {
            try await WorkspaceMergeExecutor.run(again, deps: deps())
            XCTFail("a changed summary must stop the resume")
        } catch WorkspaceMergeExecutor.RunError.step(let at, _) {
            XCTAssertEqual(at, fill)
        }
        XCTAssertEqual(try SummaryJSONParser.parse(url(tgt, day)).totalDevices, 99)
    }

    func testExclusiveInstallLeavesAnExistingEntry() throws {
        let staged = root.appendingPathComponent(".x.tmp")
        let final = root.appendingPathComponent("x")
        try "new".write(to: staged, atomically: true, encoding: .utf8)
        try "old".write(to: final, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AtomicInstall.installExclusive(staged, at: final)) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .EEXIST)
        }
        XCTAssertEqual(read(final), "old")
        XCTAssertEqual(read(staged), "new")
        try fm.removeItem(at: final)
        try AtomicInstall.installExclusive(staged, at: final)
        XCTAssertEqual(read(final), "new")
    }

    func testCrashBeforeTheLastStepResumes() async throws {
        let plain = try journal()
        try await WorkspaceMergeExecutor.run(plain, deps: deps())
        let expected = try tree()

        try fm.removeItem(at: root)
        try setUpWithError()
        let j = try journal()
        try await stopped(j, after: j.plan.steps.count - 1)
        guard let pending = WorkspaceMergeJournal.pending(target: tgt, appSupport: support) else {
            return XCTFail("no pending journal")
        }
        try await WorkspaceMergeExecutor.run(pending, deps: deps())
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertTrue(fm.fileExists(
            atPath: merged(j).appendingPathComponent("merge-journal.json").path))
        XCTAssertEqual(try tree(), expected)
    }

    func testResumeWhoseJournalWasMovedAsideIsRefused() async throws {
        let j = try journal()
        try await stopped(j, after: 2)
        guard let pending = WorkspaceMergeJournal.pending(target: tgt, appSupport: support) else {
            return XCTFail("no pending journal")
        }
        for name in [".merge-journal.json", ".merge-plan.json"] {
            let file = url(tgt, "automation/\(name)")
            if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
        }
        do {
            try await WorkspaceMergeExecutor.run(pending, deps: deps())
            XCTFail("a resume with no journal on disk must not start")
        } catch WorkspaceMergeExecutor.RunError.notStarted {
        }
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
    }

    func testResumeAtMoveSourceAfterTheFolderMoved() async throws {
        let j = try journal()
        try await stopped(j, after: j.plan.steps.count - 2)
        let moved = merged(j).appendingPathComponent("workspace")
        try fm.moveItem(at: root.appendingPathComponent(src), to: moved)
        guard let pending = WorkspaceMergeJournal.pending(target: tgt, appSupport: support) else {
            return XCTFail("no pending journal")
        }
        let claims = Calls()
        try await WorkspaceMergeExecutor.run(pending, deps: deps(claims: claims))
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(src).path))
        XCTAssertTrue(fm.fileExists(atPath: moved.appendingPathComponent("config.yaml").path))
        XCTAssertFalse(claims.all.contains("acquire \(src)"), "no claim at the moved name")
    }

    func testMoveSourceRefusesASourceFolderSwappedForALink() async throws {
        let j = try journal()
        try await stopped(j, after: j.plan.steps.count - 2)
        let ws = root.appendingPathComponent(src)
        let elsewhere = root.appendingPathComponent("elsewhere-ws", isDirectory: true)
        try fm.moveItem(at: ws, to: elsewhere)
        try fm.createSymbolicLink(at: ws, withDestinationURL: elsewhere)
        guard let pending = WorkspaceMergeJournal.pending(target: tgt, appSupport: support) else {
            return XCTFail("no pending journal")
        }
        do {
            try await WorkspaceMergeExecutor.run(pending, deps: deps())
            XCTFail("a linked source workspace must not be moved")
        } catch WorkspaceMergeExecutor.RunError.step {}
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: ws.path))
        XCTAssertFalse(fm.fileExists(atPath: merged(j).appendingPathComponent("workspace").path))
    }

    /// A journal written by v2.12.0 plans a `.copyFolder` step for a backup; it must still run, and
    /// it leaves the backup in the source folder that the merge then moves.
    func testAnOlderJournalsBackupStepLeavesTheBackupWhereItIs() async throws {
        var j = try journal()
        j.plan.steps.insert(
            WorkspaceMergePlan.Step(
                area: .backups, action: .copyFolder,
                source: url(src, "backups/scheduled-1").path,
                target: url(tgt, "backups/scheduled-1").path, archive: nil),
            at: 0)
        try await WorkspaceMergeExecutor.run(j, deps: deps())
        XCTAssertFalse(fm.fileExists(atPath: url(tgt, "backups").path))
        XCTAssertEqual(
            read(merged(j).appendingPathComponent("workspace/backups/scheduled-1/manifest.json")),
            "1")
    }

    /// The log line for an older journal's backup step, with `prepare` run on the target's name
    /// first. The name is unique, so the line is found among other tests' events.
    private func olderBackupNotice(
        prepare: (URL) throws -> Void
    ) async throws -> String {
        let name = "scheduled-notice-\(UUID().uuidString.prefix(8))"
        var j = try journal()
        j.plan.steps.insert(
            WorkspaceMergePlan.Step(
                area: .backups, action: .copyFolder,
                source: url(src, "backups/\(name)").path,
                target: url(tgt, "backups/\(name)").path, archive: nil),
            at: 0)
        let target = url(tgt, "backups/\(name)")
        try fm.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try prepare(target)
        try await WorkspaceMergeExecutor.run(j, deps: deps())
        let message = try XCTUnwrap(
            LogBuffer.shared.snapshot().first { $0.message.contains(name) }?.message)
        XCTAssertTrue(message.contains("stays in the moved source folder"), message)
        return message
    }

    func testTheOlderBackupNoticeSaysTheWorkspaceHoldsAFolderOnlyWhereItDoes() async throws {
        let notice = try await olderBackupNotice { try FileManager.default.createDirectory(
            at: $0, withIntermediateDirectories: true) }
        XCTAssertTrue(notice.contains("already holds a folder of that name"), notice)
    }

    /// A link above the target's name is not followed for the notice either.
    func testTheOlderBackupNoticeIsSilentWhereTheBackupsFolderIsALink() async throws {
        let notice = try await olderBackupNotice {
            let real = url(tgt, "real-backups")
            try FileManager.default.createDirectory(
                at: real.appendingPathComponent($0.lastPathComponent),
                withIntermediateDirectories: true)
            let backups = $0.deletingLastPathComponent()
            try FileManager.default.removeItem(at: backups)
            try FileManager.default.createSymbolicLink(at: backups, withDestinationURL: real)
        }
        XCTAssertFalse(notice.contains("holds a folder"), notice)
    }

    func testTheOlderBackupNoticeIsSilentAboutAFileAtThatName() async throws {
        let notice = try await olderBackupNotice { try "x".write(
            to: $0, atomically: true, encoding: .utf8) }
        XCTAssertFalse(notice.contains("holds a folder"), notice)
    }

    /// A link is not a folder this workspace holds, even when it leads to one.
    func testTheOlderBackupNoticeIsSilentAboutALinkToAFolderAtThatName() async throws {
        let notice = try await olderBackupNotice {
            let real = url(tgt, "real-folder")
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: $0, withDestinationURL: real)
        }
        XCTAssertFalse(notice.contains("holds a folder"), notice)
    }

    func testTheOlderBackupNoticeIsSilentAboutADanglingLinkAtThatName() async throws {
        let notice = try await olderBackupNotice {
            try FileManager.default.createSymbolicLink(
                at: $0, withDestinationURL: url(tgt, "nowhere"))
        }
        XCTAssertFalse(notice.contains("holds a folder"), notice)
    }
}

// MARK: - Fix round 2

extension WorkspaceMergeExecutorTests {
    func testRenewalBlockedMidRunStopsBeforeThatStep() async throws {
        let j = try journal()
        let calls = Counter()
        let peer = SharedWorkspace.Claim(
            host: .init(id: "peer", name: "Peer Mac"), operation: "collect",
            startedAt: Date(), expiresAt: Date().addingTimeInterval(600), pid: 1,
            appVersion: "x")
        // 2 initial claims, then 2 renewals per step: the 9th call is step 3's first renewal.
        let blockAt = 9
        var renewing = deps(claim: { _ in calls.next() >= blockAt ? .blocked(peer) : .acquire })
        renewing.claimRenewal = 0
        do {
            try await WorkspaceMergeExecutor.run(j, deps: renewing)
            XCTFail("a peer taking the claim must stop the run")
        } catch {
            XCTAssertEqual(error as? WorkspaceMergeExecutor.RunError,
                           .peerClaim(workspace: src, host: "Peer Mac"))
        }
        let pending = try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertEqual(pending.done, 3)
        XCTAssertEqual(calls.value, blockAt)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func next() -> Int { lock.withLock { count += 1; return count } }
}

// MARK: - Final review

extension WorkspaceMergeExecutorTests {
    func testSummaryTheTargetGainedIsFilled() async throws {
        let name = "snapshots/summaries/summary_2026-01-05.json"
        try write(#"{"date":"2026-01-05","totalDevices":5,"source":"jamf-cli","sipPct":90}"#,
                  src, name)
        let j = try journal()
        try write(#"{"date":"2026-01-05","totalDevices":7,"source":"jamf-cli"}"#, tgt, name)
        try await WorkspaceMergeExecutor.run(j, deps: deps())
        let filled = try SummaryJSONParser.parse(url(tgt, name))
        XCTAssertEqual(filled.totalDevices, 7)
        XCTAssertEqual(filled.sipPct, 90)
        for side in ["target", "source"] {
            XCTAssertNotNil(read(merged(j).appendingPathComponent(
                "archive/summaries/\(side)/summary_2026-01-05.json")), side)
        }
    }

    /// The merge keeps the source's match shares only for a day that left out the same devices
    /// (`RecordedFleetScope.sameDevicesLeftOut`), the rule `emitSummaryJSON` applies to a rebuilt
    /// day: a differing count of Macs or devices with no flag, or of mobile devices (Security
    /// Cloud's share counts them, Protect's does not), or an unreadable source, drops the share.
    func testTheMergeKeepsAMatchShareOnlyFromADayThatLeftOutTheSameDevices() async throws {
        func scope(_ extra: String = "") -> String {
            #""fleetScope":{"key":"unmanaged-out","macsKey":"k","mobileKey":"m","macsLeftOut":4,"#
                + #""mobileLeftOut":2\#(extra)}"#
        }
        let cases: [(date: String, target: String, protect: Bool, securityCloud: Bool)] = [
            ("2026-01-06", scope(), true, true),
            ("2026-01-07", scope(#","macsUnknown":1"#), false, false),
            ("2026-01-08", scope(#","mobileUnknown":1"#), true, false),
            ("2026-01-09", scope(#","unreadableSources":["compliance"]"#), false, false),
        ]
        func name(_ date: String) -> String { "snapshots/summaries/summary_\(date).json" }
        for item in cases {
            try write(#"{"date":"\#(item.date)","totalDevices":5,"source":"jamf-cli","#
                + #""protectMatched":{"met":4,"of":5},"securityCloudMatched":{"met":2,"of":3},"#
                + #""matchesCarried":{"protect":true,"securityCloud":true},"#
                + scope() + "}", src, name(item.date))
        }
        let j = try journal()
        for item in cases {
            try write(#"{"date":"\#(item.date)","totalDevices":7,"source":"jamf-cli","#
                + item.target + "}", tgt, name(item.date))
        }
        try await WorkspaceMergeExecutor.run(j, deps: deps())
        for item in cases {
            let filled = try SummaryJSONParser.parse(url(tgt, name(item.date)))
            XCTAssertEqual(filled.totalDevices, 7, item.date)
            XCTAssertEqual(filled.protectMatched, item.protect ? .init(met: 4, of: 5) : nil,
                           "Protect \(item.date)")
            XCTAssertEqual(
                filled.securityCloudMatched, item.securityCloud ? .init(met: 2, of: 3) : nil,
                "Security Cloud \(item.date)")
            XCTAssertEqual(
                filled.matchesCarried,
                item.protect || item.securityCloud
                    ? CarriedMatches(protect: item.protect, securityCloud: item.securityCloud)
                    : nil,
                "the mark follows the share it describes, \(item.date)")
        }
    }

    /// The source's shares were measured and carry no mark; the merge takes them without a run of
    /// its own to measure them, so the merged day marks both.
    func testTheMergeMarksAShareItTakesFromASourceThatDidNotMarkIt() async throws {
        let scope = #""fleetScope":{"key":"unmanaged-out","macsKey":"k","mobileKey":"m","#
            + #""macsLeftOut":4,"mobileLeftOut":2}"#
        let name = "snapshots/summaries/summary_2026-01-10.json"
        try write(#"{"date":"2026-01-10","totalDevices":5,"source":"jamf-cli","#
            + #""protectMatched":{"met":4,"of":5},"securityCloudMatched":{"met":2,"of":3},"#
            + scope + "}", src, name)
        let j = try journal()
        try write(#"{"date":"2026-01-10","totalDevices":7,"source":"jamf-cli","# + scope + "}",
                  tgt, name)
        try await WorkspaceMergeExecutor.run(j, deps: deps())
        let filled = try SummaryJSONParser.parse(url(tgt, name))
        XCTAssertEqual(filled.protectMatched, .init(met: 4, of: 5), "set up: the share is taken")
        XCTAssertEqual(
            filled.matchesCarried, CarriedMatches(protect: true, securityCloud: true))
    }

    func testReplaceStateArchivesATargetFileThatAppeared() async throws {
        try write("3", src, "jamf-cli-data/state/overview.timeouts")
        let j = try journal()
        try write("9", tgt, "jamf-cli-data/state/overview.timeouts")
        try await WorkspaceMergeExecutor.run(j, deps: deps())
        XCTAssertEqual(read(url(tgt, "jamf-cli-data/state/overview.timeouts")), "3")
        XCTAssertEqual(read(merged(j).appendingPathComponent(
            "archive/state/overview.timeouts")), "9")
    }

    func testSourceFolderSwappedForALinkStopsTheStep() async throws {
        let j = try journal()
        let kind = url(src, "jamf-cli-data/computers")
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.moveItem(at: kind, to: elsewhere)
        try fm.createSymbolicLink(at: kind, withDestinationURL: elsewhere)
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps())
            XCTFail("a linked source folder must stop the run")
        } catch WorkspaceMergeExecutor.RunError.step(_, let reason) {
            XCTAssertEqual(reason, "\(src)/jamf-cli-data/computers is a link")
        }
        XCTAssertFalse(fm.fileExists(atPath: url(tgt, snap + "c_2026-01-01_000000.json").path))
        XCTAssertFalse(fm.fileExists(atPath: merged(j).appendingPathComponent("archive").path))
    }

    private func laterJournal() throws -> WorkspaceMergeJournal {
        WorkspaceMergeJournal(plan: try WorkspaceMergePlan.make(
            source: src, target: tgt, now: Date().addingTimeInterval(3600), root: root), done: 0)
    }

    func testAFreshMergeDoesNotOverwriteAPendingJournal() async throws {
        let first = try journal()
        try await stopped(first, after: 1)
        do {
            try await WorkspaceMergeExecutor.run(try laterJournal(), deps: deps())
            XCTFail("a pending journal must refuse a fresh merge")
        } catch {
            XCTAssertEqual(error as? WorkspaceMergeExecutor.RunError,
                           .pendingMerge(source: src))
        }
        XCTAssertEqual(WorkspaceMergeJournal.pending(target: tgt, appSupport: support), WorkspaceMergeJournal(
            plan: first.plan, done: 1))
    }

    func testStartOverKeepsTheRecordAndAllowsANewMerge() async throws {
        let first = try journal()
        try await stopped(first, after: 1)
        try await WorkspaceMergeExecutor.startOver(target: tgt, deps: deps())
        XCTAssertEqual(WorkspaceMergeJournal.state(target: tgt, appSupport: support), .none)
        XCTAssertEqual(try WorkspaceMergeJournal.readProgress(
            merged(first).appendingPathComponent("merge-journal.json")).done, 1)
        XCTAssertTrue(fm.fileExists(
            atPath: merged(first).appendingPathComponent("merge-plan.json").path))
        let next = try laterJournal()
        try await WorkspaceMergeExecutor.run(next, deps: deps())
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
    }

    /// Writes both pending files as a run would; `own` records this Mac's start of the plan.
    private func writePending(_ j: WorkspaceMergeJournal, own: Bool = true) throws {
        let hash = try WorkspaceMergeJournal.write(
            planData: WorkspaceMergeJournal.encodedPlan(j.plan),
            to: WorkspaceMergeJournal.planLocation(target: tgt))
        try WorkspaceMergeJournal.write(
            .init(done: j.done, planSHA256: hash, mergedFolder: j.plan.mergedFolder),
            to: WorkspaceMergeJournal.location(target: tgt))
        if own {
            try WorkspaceMergeJournal.markStarted(
                planSHA256: hash, target: tgt, mergedFolder: j.plan.mergedFolder, done: j.done,
                appSupport: support)
        }
    }

    func testAFinishedPendingJournalIsRetired() throws {
        var finished = try journal()
        finished.done = finished.plan.steps.count
        try writePending(finished)
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertFalse(fm.fileExists(atPath: try WorkspaceMergeJournal.location(target: tgt).path))
        XCTAssertFalse(fm.fileExists(
            atPath: try WorkspaceMergeJournal.planLocation(target: tgt).path))
        XCTAssertTrue(fm.fileExists(atPath: finished.recordURL.path))
        XCTAssertTrue(fm.fileExists(atPath: finished.recordPlanURL.path))
    }

    /// A production plan passes the 1 MB document limit; the plan file has its own.
    func testAPlanAboveOneMegabyteIsPendingAndResumes() async throws {
        var j = try journal()
        j.plan.differingConfigKeys.append(String(repeating: "k", count: 1_200_000))
        try await stopped(j, after: 2)
        let planFile = try WorkspaceMergeJournal.planLocation(target: tgt)
        let size = try XCTUnwrap(fm.attributesOfItem(atPath: planFile.path)[.size] as? Int)
        XCTAssertGreaterThan(size, BoundedFile.documentLimit)
        let pending = try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertEqual(pending, WorkspaceMergeJournal(plan: j.plan, done: 2))
        try await WorkspaceMergeExecutor.run(pending, deps: deps())
        XCTAssertEqual(WorkspaceMergeJournal.state(target: tgt, appSupport: support), .none)
        XCTAssertEqual(read(url(tgt, snap + "c_2026-01-01_000000.json")), "a")
    }

    func testAnUnreadablePlanBlocksAFreshRunUntilStartOver() async throws {
        let first = try journal()
        try await stopped(first, after: 1)
        let planFile = try WorkspaceMergeJournal.planLocation(target: tgt)
        try "not json".write(to: planFile, atomically: true, encoding: .utf8)
        XCTAssertTrue(WorkspaceMergeJournal.state(target: tgt, appSupport: support).isUnreadable)
        do {
            try await WorkspaceMergeExecutor.run(try laterJournal(), deps: deps())
            XCTFail("an unreadable journal must refuse a fresh merge")
        } catch {
            XCTAssertEqual(error as? WorkspaceMergeExecutor.RunError, .unreadableJournal)
        }
        XCTAssertEqual(read(planFile), "not json")
        // The journal still names its merged folder, so Start over moves both files there.
        try await WorkspaceMergeExecutor.startOver(target: tgt, deps: deps())
        XCTAssertEqual(WorkspaceMergeJournal.state(target: tgt, appSupport: support), .none)
        XCTAssertEqual(read(merged(first).appendingPathComponent("merge-plan.json")), "not json")
        try await WorkspaceMergeExecutor.run(try laterJournal(), deps: deps())
    }

    func testStartOverRefusesWhileAPeerHoldsTheTarget() async throws {
        try await stopped(try journal(), after: 1)
        let peer = SharedWorkspace.Claim(
            host: .init(id: "peer", name: "Peer Mac"), operation: "merge",
            startedAt: Date(), expiresAt: Date().addingTimeInterval(600), pid: 1,
            appVersion: "x")
        do {
            try await WorkspaceMergeExecutor.startOver(
                target: tgt, deps: deps(claim: { _ in .blocked(peer) }))
            XCTFail("a peer's claim must refuse Start over")
        } catch {
            XCTAssertEqual(error as? WorkspaceMergeExecutor.RunError,
                           .peerClaim(workspace: tgt, host: "Peer Mac"))
        }
        XCTAssertNotNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
    }

    func testARefusedJournalFolderIsAPreWriteRefusal() async throws {
        let j = try journal()
        let automation = url(tgt, "automation")
        try fm.createDirectory(at: root.appendingPathComponent("elsewhere"),
                               withIntermediateDirectories: true)
        try? fm.removeItem(at: automation)
        try fm.createSymbolicLink(at: automation,
                                  withDestinationURL: root.appendingPathComponent("elsewhere"))
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps())
            XCTFail("a linked automation folder must refuse")
        } catch WorkspaceMergeExecutor.RunError.notStarted {}
    }

    // MARK: Peer-written plans

    private func started() -> WorkspaceMergeJournal.Started? {
        WorkspaceMergeJournal.started(target: tgt, appSupport: support)
    }

    func testAPlantedPlanIsForeignAndNeverRuns() async throws {
        var j = try journal()
        let victim = root.appendingPathComponent("victim.txt")
        try "keep".write(to: victim, atomically: true, encoding: .utf8)
        j.plan.steps[0].target = victim.path
        try writePending(j, own: false)
        XCTAssertTrue(WorkspaceMergeJournal.state(target: tgt, appSupport: support).isForeign)
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps())
            XCTFail("a foreign journal must refuse")
        } catch {
            XCTAssertEqual(error as? WorkspaceMergeExecutor.RunError, .foreignJournal)
        }
        XCTAssertEqual(read(victim), "keep")
    }

    func testAForgedFinishedJournalIsNotRetired() throws {
        var finished = try journal()
        finished.done = finished.plan.steps.count
        try writePending(finished, own: false)
        XCTAssertTrue(WorkspaceMergeJournal.state(target: tgt, appSupport: support).isForeign)
        XCTAssertTrue(fm.fileExists(atPath: try WorkspaceMergeJournal.location(target: tgt).path))
        XCTAssertFalse(fm.fileExists(atPath: finished.mergedFolder.path))
    }

    func testAnOwnPlanWithAPathOutsideTheRootRefusesBeforeAnyStep() async throws {
        let outside = fm.temporaryDirectory.appendingPathComponent("jrc-out-\(UUID().uuidString)")
        let evilSibling = root.deletingLastPathComponent()
            .appendingPathComponent(root.lastPathComponent + "-evil/x")
        for bad in [outside.path, root.path + "/../escape", evilSibling.path, "relative/x"] {
            var j = try journal()
            let last = try XCTUnwrap(j.plan.steps.firstIndex {
                if case .copy = $0.action { return true }
                return false
            })
            j.plan.steps[last].target = bad
            let before = try tree()
            do {
                try await WorkspaceMergeExecutor.run(j, deps: deps())
                XCTFail("\(bad) must be refused")
            } catch {
                XCTAssertEqual((error as? WorkspaceMergeExecutor.RunError).map {
                    if case .notStarted = $0 { return true } else { return false }
                }, true, bad)
            }
            XCTAssertEqual(try tree(), before, bad)
            XCTAssertNil(started())
        }
        XCTAssertFalse(fm.fileExists(atPath: outside.path))
    }

    /// A plan the reader would refuse is not written: its merge could never be resumed.
    func testAPlanThatWouldNotReadBackIsNotWritten() throws {
        let url = root.appendingPathComponent("plan-\(UUID().uuidString)")
        XCTAssertThrowsError(
            try WorkspaceMergeJournal.write(planData: Data(count: 11), to: url, limit: 10)) {
            XCTAssertTrue($0.localizedDescription.hasSuffix("nothing was changed"))
        }
        XCTAssertFalse(fm.fileExists(atPath: url.path))
        try WorkspaceMergeJournal.write(planData: Data(count: 10), to: url, limit: 10)
        XCTAssertTrue(fm.fileExists(atPath: url.path))
    }

    func testRetireRefusesAMergedFolderOutsideTheRoot() throws {
        var j = try journal()
        j.done = j.plan.steps.count
        j.plan.mergedFolder = root.deletingLastPathComponent().path + "/jrc-retire-\(UUID().uuidString)"
        let data = try WorkspaceMergeJournal.encodedPlan(j.plan)
        XCTAssertThrowsError(try j.retire(
            planData: data, appSupport: support))
        XCTAssertFalse(fm.fileExists(atPath: j.mergedFolder.path))
        j.plan.mergedFolder = root.path + "/../elsewhere"
        XCTAssertThrowsError(try j.retire(
            planData: data, appSupport: support))
    }

    func testRetireRefusesALinkedMergedRootAndWritesNothingOutside() throws {
        var j = try journal()
        j.done = j.plan.steps.count
        let outside = fm.temporaryDirectory.appendingPathComponent("jrc-out-\(UUID().uuidString)")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: outside) }
        try fm.createSymbolicLink(at: root.appendingPathComponent("_merged"),
                                  withDestinationURL: outside)
        let data = try WorkspaceMergeJournal.encodedPlan(j.plan)
        XCTAssertThrowsError(try j.retire(
            planData: data, appSupport: support))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
    }

    func testStartOverOfAForeignPlanMovesOnlyTheJournalFiles() async throws {
        var j = try journal()
        // A folder the old direct-child-of-_merged check would have accepted.
        let other = root.appendingPathComponent("_merged/Other-20250101-000000")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        j.plan.mergedFolder = other.path
        try writePending(j, own: false)
        let before = try tree()
        try await WorkspaceMergeExecutor.startOver(target: tgt, deps: deps())
        XCTAssertEqual(WorkspaceMergeJournal.state(target: tgt, appSupport: support), .none)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: other.path), [])
        XCTAssertEqual(try tree(), before)
        let kept = try fm.contentsOfDirectory(atPath: root.appendingPathComponent("_merged").path)
        XCTAssertEqual(kept.filter { $0.contains("-unfinished-") }.count, 1)
    }

    func testStartOverUsesTheRecordedFolderNotTheJournals() async throws {
        let j = try journal()
        try await stopped(j, after: 1)
        let progressURL = try WorkspaceMergeJournal.location(target: tgt)
        var progress = try WorkspaceMergeJournal.readProgress(progressURL)
        let other = root.appendingPathComponent("_merged/Other-20250101-000000")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        progress.mergedFolder = other.path
        try WorkspaceMergeJournal.write(progress, to: progressURL)
        try await WorkspaceMergeExecutor.startOver(target: tgt, deps: deps())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: other.path), [])
        XCTAssertTrue(fm.fileExists(
            atPath: merged(j).appendingPathComponent("merge-journal.json").path))
    }

    func testAPeerRaisedJournalCountStartsAtTheRecordsCount() async throws {
        let plain = try journal()
        try await WorkspaceMergeExecutor.run(plain, deps: deps())
        let expected = try tree()
        try fm.removeItem(at: root)
        try setUpWithError()
        try await stopped(try journal(), after: 1)
        let progressURL = try WorkspaceMergeJournal.location(target: tgt)
        var progress = try WorkspaceMergeJournal.readProgress(progressURL)
        progress.done = try journal().plan.steps.count - 1
        try WorkspaceMergeJournal.write(progress, to: progressURL)
        let pending = try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertEqual(pending.done, 1)
        // Handed in with the peer's count, the run still starts at the record's.
        var raised = pending
        raised.done = progress.done
        try await WorkspaceMergeExecutor.run(raised, deps: deps())
        XCTAssertEqual(try tree(), expected)
    }

    func testAJournalCountingEveryStepWithALowerRecordIsNotRetired() throws {
        let j = try journal()
        try writePending(j)
        let progressURL = try WorkspaceMergeJournal.location(target: tgt)
        var progress = try WorkspaceMergeJournal.readProgress(progressURL)
        progress.done = j.plan.steps.count
        try WorkspaceMergeJournal.write(progress, to: progressURL)
        guard case .pending(let read) = WorkspaceMergeJournal.state(
            target: tgt, appSupport: support) else { return XCTFail("must stay pending") }
        XCTAssertEqual(read.done, 0)
        XCTAssertTrue(fm.fileExists(atPath: progressURL.path))
        XCTAssertFalse(fm.fileExists(atPath: j.recordURL.path))
    }

    func testTheStartNoteIsClearedWhenTheStartFails() async throws {
        let automation = url(tgt, "automation")
        try fm.createDirectory(at: automation, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: automation.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: automation.path) }
        do {
            try await WorkspaceMergeExecutor.run(try journal(), deps: deps())
            XCTFail("an unwritable automation folder must refuse")
        } catch WorkspaceMergeExecutor.RunError.notStarted {}
        XCTAssertNil(started())
    }

    func testTheStartNoteIsRecordedAndRemovedAfterRetire() async throws {
        let j = try journal()
        try await stopped(j, after: 1)
        XCTAssertEqual(started()?.target, tgt)
        XCTAssertEqual(started()?.planSHA256, WorkspaceMergeJournal.sha256Hex(
            try WorkspaceMergeJournal.encodedPlan(j.plan)))
        try await WorkspaceMergeExecutor.run(
            try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support)),
            deps: deps())
        XCTAssertNil(started())
    }

    func testStartOverRemovesTheStartNote() async throws {
        try await stopped(try journal(), after: 1)
        try await WorkspaceMergeExecutor.startOver(target: tgt, deps: deps())
        XCTAssertNil(started())
    }
}

// MARK: - Checked copies

extension WorkspaceMergeExecutorTests {
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func first() -> Bool { lock.withLock { defer { fired = true }; return !fired } }
    }

    private func linkSecondName(_ ws: String, _ rel: String) throws {
        let file = url(ws, rel)
        try fm.linkItem(
            at: file, to: file.deletingLastPathComponent().appendingPathComponent("zz-second-name"))
    }

    /// The reason the refused step gives, for a test that pins its words.
    @discardableResult
    private func assertStepRefuses(
        _ j: WorkspaceMergeJournal, line: UInt = #line
    ) async throws -> String {
        do {
            try await WorkspaceMergeExecutor.run(j, deps: deps())
            XCTFail("the step must refuse", line: line)
        } catch WorkspaceMergeExecutor.RunError.step(_, let reason) { return reason }
        return ""
    }

    /// The plan checks the link count, but a file can gain a name after it; the copy checks again.
    func testAFileThatGainedAHardLinkAfterPlanningIsNotCopied() async throws {
        let rel = snap + "c_2026-01-01_000000.json"
        let j = try journal()
        try linkSecondName(src, rel)
        let reason = try await assertStepRefuses(j)
        XCTAssertEqual(
            reason, "\(src)/\(rel) has another hard link",
            "named by its path from the workspace's folder: both workspaces hold the same name")
        XCTAssertFalse(fm.fileExists(atPath: url(tgt, rel).path))
    }

    func testAReplacingStateFileThatGainedAHardLinkAfterPlanningIsNotInstalled() async throws {
        let rel = "jamf-cli-data/state/overview.last"
        let j = try journal()
        try linkSecondName(src, rel)
        try await assertStepRefuses(j)
        XCTAssertEqual(read(url(tgt, rel)), "2026-01-01T00:00:00Z")
    }

    /// A status file that cannot be read ends the step; it is not copied as a plain file.
    func testAHardLinkedStatusFileIsRefusedAndNeverCopiedUnstripped() async throws {
        let rel = "automation/l.one_status.json"
        try write(#"{"exit_code":0,"attention":[{"code":"x"}]}"#, src, rel)
        let j = try journal()
        try linkSecondName(src, rel)
        try await assertStepRefuses(j)
        XCTAssertFalse(fm.fileExists(atPath: url(tgt, rel).path))
    }

    /// Its attention items cannot be taken out, and another reader may still read them.
    func testAStatusFileThatDoesNotParseIsLeftOut() async throws {
        let odd = #"{"exit_code":0,"odd":1e999,"attention_at":1,"attention":[{"code":"x"}]}"#
        try write(odd, src, "automation/l.one_status.json")
        try write("not json", src, "automation/l.two_status.json")
        let merge = try journal()
        // As an earlier build left it: copied, and the merge then resumed.
        try write(odd, tgt, "automation/l.one_status.json")
        try await WorkspaceMergeExecutor.run(merge, deps: deps())
        let moved = URL(fileURLWithPath: merge.plan.mergedFolder)
            .appendingPathComponent("workspace/automation")
        for (name, text) in [("l.one_status.json", odd), ("l.two_status.json", "not json")] {
            XCTAssertFalse(fm.fileExists(atPath: url(tgt, "automation/\(name)").path), name)
            XCTAssertEqual(
                read(moved.appendingPathComponent(name)), text, "it stays with the source folder")
        }
    }

    /// The target's own record, written since the plan was made, is no copy of the source's: it
    /// stays as it is, and nothing goes to the archive.
    func testTheTargetsOwnStatusFileStaysWhenTheSourcesDoesNotParse() async throws {
        let name = "automation/l.one_status.json"
        try write("not json", src, name)
        let merge = try journal()
        let own = #"{"exit_code":0,"label":"l.one"}"#
        try write(own, tgt, name)
        let step = try XCTUnwrap(merge.plan.steps.first { $0.target == url(tgt, name).path })
        try await WorkspaceMergeExecutor.run(merge, deps: deps())
        XCTAssertEqual(read(url(tgt, name)), own)
        XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(step.archive)))
        XCTAssertEqual(
            read(URL(fileURLWithPath: merge.plan.mergedFolder)
                .appendingPathComponent("workspace/\(name)")), "not json")
    }

    /// Neither the archive's file nor the copy in the target is replaced or removed.
    func testAnEarlierCopyOfAStatusFileThatDoesNotParseStaysWhenTheArchiveHoldsOne() async throws {
        let name = "automation/l.one_status.json"
        try write("not json", src, name)
        let merge = try journal()
        try write("not json", tgt, name)
        let step = try XCTUnwrap(merge.plan.steps.first { $0.target == url(tgt, name).path })
        let archive = URL(fileURLWithPath: try XCTUnwrap(step.archive))
        try fm.createDirectory(
            at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "archived before".write(to: archive, atomically: true, encoding: .utf8)
        try await WorkspaceMergeExecutor.run(merge, deps: deps())
        XCTAssertEqual(read(archive), "archived before")
        XCTAssertEqual(read(url(tgt, name)), "not json")
    }

    /// The source folder is swapped for a link after every earlier check, between the step's
    /// checks and its copy: the checked open refuses it.
    func testASourceFolderSwappedForALinkJustBeforeTheCopyIsRefused() async throws {
        let j = try journal()
        let kind = url(src, "jamf-cli-data/computers")
        let elsewhere = fm.temporaryDirectory
            .appendingPathComponent("jrc-outside-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: elsewhere) }
        let once = Once()
        do {
            try await WorkspaceMergeExecutor.$beforeCopy.withValue({ _ in
                guard once.first() else { return }
                try? FileManager.default.moveItem(at: kind, to: elsewhere)
                try? FileManager.default.createSymbolicLink(at: kind, withDestinationURL: elsewhere)
            }) { try await WorkspaceMergeExecutor.run(j, deps: deps()) }
            XCTFail("a folder swapped for a link must stop the copy")
        } catch WorkspaceMergeExecutor.RunError.step(_, let reason) {
            // The link is the folder above the file, so the text is about the path.
            XCTAssertEqual(
                reason, "The path \(src)/\(snap)c_2026-01-01_000000.json contains a link")
        }
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: kind.path))
        XCTAssertFalse(fm.fileExists(atPath: url(tgt, snap + "c_2026-01-01_000000.json").path))
    }

    /// One file is swapped for a link to a file outside the workspaces folder between the
    /// step's checks and its copy; its bytes must not reach the target.
    func testASourceFileSwappedForALinkOutsideJustBeforeTheCopyIsRefused() async throws {
        let outside = fm.temporaryDirectory
            .appendingPathComponent("jrc-outside-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        let secret = outside.appendingPathComponent("secret")
        try "outside secret".write(to: secret, atomically: true, encoding: .utf8)
        let j = try journal()
        let once = Once()
        do {
            try await WorkspaceMergeExecutor.$beforeCopy.withValue({ file in
                guard once.first() else { return }
                try? FileManager.default.removeItem(at: file)
                try? FileManager.default.createSymbolicLink(at: file, withDestinationURL: secret)
            }) { try await WorkspaceMergeExecutor.run(j, deps: deps()) }
            XCTFail("a file swapped for a link must stop the copy")
        } catch WorkspaceMergeExecutor.RunError.step {}
        XCTAssertFalse(try tree().values.contains(Data("outside secret".utf8)))
    }

    private final class FileBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: URL?
        var file: URL? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// The reason a step failed with, with the catalog's text marked (`isPseudo`) so a reason
    /// that fell to the log's English shows unmarked.
    private func failureReason(whileCopying disturb: @escaping @Sendable (URL) -> Void) async throws
        -> String
    {
        let j = try journal()
        let box = FileBox()
        let once = Once()
        do {
            try await Localization.$isPseudo.withValue(true) {
                try await WorkspaceMergeExecutor.$beforeCopy.withValue({ file in
                    guard once.first() else { return }
                    box.file = file
                    disturb(file)
                }) { try await WorkspaceMergeExecutor.run(j, deps: deps()) }
            }
        } catch WorkspaceMergeExecutor.RunError.step(_, let reason) {
            return reason
        }
        XCTFail("the step must stop")
        return ""
    }

    /// A source that grows after it was opened: the step says so in the app's language.
    func testASourceThatChangesWhileItIsCopiedIsNamedThroughTheCatalog() async throws {
        let box = FileBox()
        let once = Once()
        let j = try journal()
        var reason = ""
        do {
            try await Localization.$isPseudo.withValue(true) {
                try await WorkspaceMergeExecutor.$beforeCopy.withValue({ file in
                    box.file = file
                }) {
                    try await BoundedFile.$afterCopyOpen.withValue({
                        guard once.first(), let file = box.file,
                              let handle = try? FileHandle(forWritingTo: file) else { return }
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: Data("more".utf8))
                        try? handle.close()
                    }) { try await WorkspaceMergeExecutor.run(j, deps: deps()) }
                }
            }
            return XCTFail("a source that changed while it was copied must stop the step")
        } catch WorkspaceMergeExecutor.RunError.step(_, let text) {
            reason = text
        }
        XCTAssertTrue(reason.hasPrefix("\u{27E6}"), "not through the catalog: \(reason)")
        XCTAssertTrue(reason.hasSuffix("changed while it was being copied\u{27E7}"), reason)
        XCTAssertFalse(reason.contains(root.lastPathComponent), "no path: \(reason)")
    }

    /// A source that vanished between the checks and the copy: the reason is the catalog's too.
    func testASourceThatVanishesBeforeTheCopyIsNamedThroughTheCatalog() async throws {
        let reason = try await failureReason { try? FileManager.default.removeItem(at: $0) }
        XCTAssertTrue(reason.hasPrefix("\u{27E6}"), "not through the catalog: \(reason)")
        XCTAssertTrue(reason.contains("could not be read"), reason)
        XCTAssertFalse(reason.contains(root.lastPathComponent), "no path: \(reason)")
    }

    func testACopiedLogKeepsTheSourcesModificationTime() async throws {
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: url(src, "automation/logs/a.log").path)
        try await WorkspaceMergeExecutor.run(try journal(), deps: deps())
        let copied = try fm.attributesOfItem(atPath: url(tgt, "automation/logs/a.log").path)
        XCTAssertEqual((copied[.modificationDate] as? Date)?.timeIntervalSince1970, 1_700_000_000)
        XCTAssertEqual(copied[.posixPermissions] as? Int, 0o600)
    }

    /// The workspaces folder itself is a link (a synced folder repointed by the settings): the
    /// plan's workspace paths have it resolved and its merged and archive paths do not, so one
    /// step can hold both forms and each must still open below the root.
    func testAMergeUnderALinkedWorkspacesFolderCompletes() async throws {
        let linked = fm.temporaryDirectory
            .appendingPathComponent("jrc-linked-root-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: linked, withDestinationURL: root)
        addTeardownBlock { try? FileManager.default.removeItem(at: linked) }
        XCTAssertNotEqual(linked.path, linked.resolvingSymlinksInPath().path)
        setenv("JRC_TEST_WORKSPACES_ROOT", linked.path, 1)
        let j = WorkspaceMergeJournal(
            plan: try WorkspaceMergePlan.make(source: src, target: tgt, root: linked), done: 0)
        XCTAssertTrue(j.plan.steps.contains { $0.action == .archiveSource })
        try await WorkspaceMergeExecutor.run(j, deps: deps())
        XCTAssertEqual(read(url(tgt, snap + "c_2026-01-01_000000.json")), "a")
        XCTAssertEqual(read(merged(j).appendingPathComponent(
            "archive/snapshots/computers/c_2026-01-04_000000.json")), "source")
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
    }
}
