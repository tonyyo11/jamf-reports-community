import XCTest

@testable import JamfReports

/// The merge's last steps save config.yaml through `ConfigService`, which refuses a workspaces
/// folder reached through a link that sits in or leads to shared storage. The merge judges the same folder with the same
/// function before it writes anything, so it never installs files and advances its journal only
/// to stop at the config step. The folder here is reached through a path the storage check reads
/// as a sync provider's, a link to the folder the workspaces are really in.
final class WorkspaceMergeLinkedRootTests: XCTestCase {
    private let src = "Cloud", tgt = "OnPrem"
    private let fm = FileManager.default
    private var base: URL!
    private var real: URL!
    private var linked: URL!
    private var support: URL!

    override func setUpWithError() throws {
        base = fm.temporaryDirectory
            .appendingPathComponent("jrc-merge-linked-\(UUID().uuidString)", isDirectory: true)
        real = base.appendingPathComponent("real-root", isDirectory: true)
        support = base.appendingPathComponent("app-support", isDirectory: true)
        let mount = base.appendingPathComponent("Library/CloudStorage/OneDrive-JRCTest")
        try fm.createDirectory(at: mount, withIntermediateDirectories: true)
        linked = mount.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linked, withDestinationURL: real)
        useRoot(real)
        for (workspace, files) in [
            (src, ["jamf-cli-data/computers/c_2026-01-01_000000.json": "a",
                   "jamf-cli-data/computers/c_2026-01-02_000000.json": "b",
                   "jamf-cli-data/computers/c_2026-01-03_000000.json": "c"]),
            (tgt, ["jamf-cli-data/computers/c_2026-01-04_000000.json": "d"]),
        ] {
            try write("", workspace, "config.yaml")
            for (path, text) in files { try write(text, workspace, path) }
        }
        let base = base!
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: base)
        }
    }

    // MARK: Helpers

    private func useRoot(_ root: URL) { setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1) }

    private func write(_ text: String, _ workspace: String, _ rel: String) throws {
        let file = real.appendingPathComponent(workspace).appendingPathComponent(rel)
        try fm.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        var all: [String] { lock.withLock { list } }
        func add(_ call: String) { lock.withLock { list.append(call) } }
    }

    private func deps(claims: Calls, calls: Calls) -> WorkspaceMergeExecutor.Dependencies {
        WorkspaceMergeExecutor.Dependencies(
            hold: { try await $0() },
            acquireClaim: { claims.add("acquire \($0)"); return .acquire },
            releaseClaim: { claims.add("release \($0)") },
            writePlatformSlot: { calls.add("slot \($0)->\($1)") },
            copyBenchmarks: { calls.add("bench \($0)->\($1)") },
            retargetSchedules: { from, to, _ in calls.add("schedules \(from)->\(to)") },
            rewritePolicy: { from, to, _ in calls.add("policy \(from)->\(to)") },
            forgetTiming: { calls.add("timing \($0)") },
            appSupport: support)
    }

    private func journal(root: URL) throws -> WorkspaceMergeJournal {
        WorkspaceMergeJournal(
            plan: try WorkspaceMergePlan.make(source: src, target: tgt, root: root), done: 0)
    }

    /// Every file and folder below the workspaces' real folder: a path to its bytes, a folder's
    /// path (ending in a slash) to none. A new folder, a changed journal or a moved workspace
    /// shows as a difference.
    private func tree() throws -> [String: Data] {
        var result: [String: Data] = [:]
        let prefix = real.resolvingSymlinksInPath().path + "/"
        let walker = try XCTUnwrap(fm.enumerator(
            at: real.resolvingSymlinksInPath(), includingPropertiesForKeys: nil))
        for case let url as URL in walker {
            var isDirectory: ObjCBool = false
            fm.fileExists(atPath: url.path, isDirectory: &isDirectory)
            let path = String(url.path.dropFirst(prefix.count))
            result[isDirectory.boolValue ? path + "/" : path] =
                isDirectory.boolValue ? Data() : try Data(contentsOf: url)
        }
        return result
    }

    private func supportFiles() -> [String] {
        ((try? fm.contentsOfDirectory(atPath: support.path)) ?? []).sorted()
    }

    /// The save's folder advice with the merge's own ending, not "nothing was saved ... save
    /// again".
    private func assertMergeWording(
        _ reason: String, endsWith ending: String, says consequence: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertTrue(reason.hasSuffix(ending), reason, file: file, line: line)
        XCTAssertTrue(reason.contains(consequence), reason, file: file, line: line)
        XCTAssertTrue(reason.contains("choose it again in Settings, under Workspace location"),
                      reason, file: file, line: line)
        XCTAssertFalse(reason.contains("saved") || reason.contains("save again"),
                       reason, file: file, line: line)
    }

    // MARK: Tests

    /// What Settings shows for the same refusal is the save's sentence, as it was, and a log
    /// that must not name a path gets the merge's sentence without one.
    func testTheSavesOwnSentenceIsUnchangedAndAnEnglishLogNamesNoPath() {
        let error = ConfigService.ConfigError.linkedWorkspacesFolder(link: linked, target: real)
        let save = error.localizedDescription
        XCTAssertTrue(save.contains("so nothing was saved"), save)
        XCTAssertTrue(save.hasSuffix("Then save again."), save)
        for stepsDone in [false, true] {
            let log = Localization.english { error.mergeDescription(stepsDone: stepsDone) }
            XCTAssertEqual(log?.contains(base.path), false, log ?? "nil")
            XCTAssertEqual(log?.contains("Jamf-Reports"), false, log ?? "nil")
            XCTAssertEqual(log?.contains("saved"), false, log ?? "nil")
        }
        XCTAssertNil(ConfigService.ConfigError.changedOnDisk.mergeDescription(stepsDone: false))
    }

    /// Nothing is claimed, journaled, noted, copied or moved, and no step's writer is called.
    func testAMergeOnALinkedSharedRootWritesNothingAndLeavesNoJournal() async throws {
        useRoot(linked)
        let planned = try journal(root: linked)
        let before = try tree()
        let claims = Calls(), calls = Calls()

        do {
            try await WorkspaceMergeExecutor.run(planned, deps: deps(claims: claims, calls: calls))
            XCTFail("a linked shared root must refuse the merge")
        } catch WorkspaceMergeExecutor.RunError.notStarted(let reason) {
            XCTAssertTrue(reason.contains("symbolic link"), reason)
            XCTAssertTrue(reason.contains("Jamf-Reports"), "names the location: \(reason)")
            assertMergeWording(
                reason, endsWith: "Then merge again.", says: "so nothing was changed")
        }

        XCTAssertEqual(try tree(), before, "no file or folder was made, changed or moved")
        XCTAssertEqual(claims.all, [], "no claim was written")
        XCTAssertEqual(calls.all, [], "no config, schedule or policy step ran")
        XCTAssertEqual(WorkspaceMergeJournal.state(target: tgt, appSupport: support), .none)
        XCTAssertNil(WorkspaceMergeJournal.started(target: tgt, appSupport: support))
        XCTAssertEqual(supportFiles(), [], "this Mac's own state was not written either")
    }

    /// A merge started before the root was linked (or on an older build): the Resume stops with
    /// the save's message as a failed step, its journal and files stay as they were, and the
    /// next Resume, once the link is gone, finishes the merge.
    func testAJournalWithStepsDoneOnALinkedSharedRootStopsBeforeTheNextStep() async throws {
        let planned = try journal(root: real)
        let calls = Calls()
        do {
            try await WorkspaceMergeExecutor.run(
                planned, deps: deps(claims: Calls(), calls: calls), stopAfter: 2)
            XCTFail("stopAfter must stop the run")
        } catch is CancellationError {}
        let pending = try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertEqual(pending.done, 2, "set up: two steps are done")
        let before = try tree()
        let noted = WorkspaceMergeJournal.started(target: tgt, appSupport: support)
        let supportBefore = supportFiles()
        let claims = Calls(), later = Calls()

        useRoot(linked)
        do {
            try await WorkspaceMergeExecutor.run(pending, deps: deps(claims: claims, calls: later))
            XCTFail("a linked shared root must stop the Resume")
        } catch WorkspaceMergeExecutor.RunError.step(let index, let reason) {
            XCTAssertEqual(index, 2, "the next step is the one that did not run")
            XCTAssertTrue(reason.contains("symbolic link"), reason)
            assertMergeWording(
                reason, endsWith: "Then resume the merge.",
                says: "this step did not run and nothing more was changed")
        }
        useRoot(real)

        XCTAssertEqual(try tree(), before, "the files and the journal are as they were")
        XCTAssertEqual(claims.all, [])
        XCTAssertEqual(later.all, [])
        XCTAssertEqual(WorkspaceMergeJournal.pending(target: tgt, appSupport: support)?.done, 2)
        XCTAssertEqual(WorkspaceMergeJournal.started(target: tgt, appSupport: support), noted)
        XCTAssertEqual(supportFiles(), supportBefore)

        let resumed = try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        try await WorkspaceMergeExecutor.run(resumed, deps: deps(claims: Calls(), calls: later))
        XCTAssertNil(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertEqual(
            try String(contentsOf: real.appendingPathComponent(
                "\(tgt)/jamf-cli-data/computers/c_2026-01-01_000000.json"), encoding: .utf8), "a")
        XCTAssertTrue(
            later.all.contains("slot \(src)->\(tgt)"), "the config step ran: \(later.all)")
    }

    /// A journal on disk with no step counted is not proof that nothing ran: the count is saved
    /// after the step, so it can lag a placed file by one. It stops as a failed step, with the
    /// Resume kept, and says only that nothing more was changed.
    func testAJournalWithNoStepCountedOnALinkedSharedRootStopsAsAFailedStep() async throws {
        useRoot(linked)
        let planned = try journal(root: linked)
        let hash = try WorkspaceMergeJournal.write(
            planData: WorkspaceMergeJournal.encodedPlan(planned.plan),
            to: WorkspaceMergeJournal.planLocation(target: tgt))
        try WorkspaceMergeJournal.write(
            .init(done: 0, planSHA256: hash, mergedFolder: planned.plan.mergedFolder),
            to: WorkspaceMergeJournal.location(target: tgt))
        try WorkspaceMergeJournal.markStarted(
            planSHA256: hash, target: tgt, mergedFolder: planned.plan.mergedFolder, done: 0,
            appSupport: support)
        let pending = try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertEqual(pending.done, 0, "set up: no step is counted")
        let before = try tree()
        let noted = WorkspaceMergeJournal.started(target: tgt, appSupport: support)
        let supportBefore = supportFiles()

        do {
            try await WorkspaceMergeExecutor.run(
                pending, deps: deps(claims: Calls(), calls: Calls()))
            XCTFail("a linked shared root must stop the run")
        } catch WorkspaceMergeExecutor.RunError.step(let index, let reason) {
            XCTAssertEqual(index, 0, "the first step is the one that did not run")
            XCTAssertTrue(reason.contains("symbolic link"), reason)
            assertMergeWording(
                reason, endsWith: "Then resume the merge.",
                says: "this step did not run and nothing more was changed")
        }
        useRoot(real)

        XCTAssertEqual(try tree(), before)
        XCTAssertEqual(WorkspaceMergeJournal.pending(target: tgt, appSupport: support)?.done, 0)
        XCTAssertEqual(WorkspaceMergeJournal.started(target: tgt, appSupport: support), noted)
        XCTAssertEqual(supportFiles(), supportBefore)
    }

    /// A journal file this Mac never noted is a peer's (or an older build's): it cannot turn the
    /// merge's message into a failed step, so a merge that changed nothing says so.
    func testAJournalFileThisMacNeverNotedStillSaysNothingWasChanged() async throws {
        useRoot(linked)
        let planned = try journal(root: linked)
        let hash = try WorkspaceMergeJournal.write(
            planData: WorkspaceMergeJournal.encodedPlan(planned.plan),
            to: WorkspaceMergeJournal.planLocation(target: tgt))
        try WorkspaceMergeJournal.write(
            .init(done: 0, planSHA256: hash, mergedFolder: planned.plan.mergedFolder),
            to: WorkspaceMergeJournal.location(target: tgt))
        XCTAssertNil(WorkspaceMergeJournal.started(target: tgt, appSupport: support),
                     "set up: this Mac never began it")
        let before = try tree()

        do {
            try await WorkspaceMergeExecutor.run(
                planned, deps: deps(claims: Calls(), calls: Calls()))
            XCTFail("a linked shared root must refuse the run")
        } catch WorkspaceMergeExecutor.RunError.notStarted(let reason) {
            assertMergeWording(
                reason, endsWith: "Then merge again.", says: "so nothing was changed")
        }
        useRoot(real)
        XCTAssertEqual(try tree(), before)
    }

    /// A note this Mac wrote with no journal behind it (a crash between the two writes, or a
    /// failed clean-up) does not make a fresh merge a resumable one: the sheet would point at a
    /// Resume that is not there. The merge changed nothing and says so.
    func testANoteWithNoJournalBehindItStillSaysNothingWasChanged() async throws {
        useRoot(linked)
        let planned = try journal(root: linked)
        let hash = WorkspaceMergeJournal.sha256Hex(
            try WorkspaceMergeJournal.encodedPlan(planned.plan))
        try WorkspaceMergeJournal.markStarted(
            planSHA256: hash, target: tgt, mergedFolder: planned.plan.mergedFolder, done: 0,
            appSupport: support)
        XCTAssertNotNil(WorkspaceMergeJournal.started(target: tgt, appSupport: support),
                        "set up: this Mac noted it")
        let before = try tree()

        do {
            try await WorkspaceMergeExecutor.run(
                planned, deps: deps(claims: Calls(), calls: Calls()))
            XCTFail("a linked shared root must refuse the run")
        } catch WorkspaceMergeExecutor.RunError.notStarted(let reason) {
            assertMergeWording(
                reason, endsWith: "Then merge again.", says: "so nothing was changed")
        }
        useRoot(real)
        XCTAssertEqual(try tree(), before)
    }

    /// Steps counted with no note of this Mac's (a journal an older build or a peer left) are
    /// still steps: the run stops as a failed step at the count, whatever the note says.
    func testACountedJournalWithNoNoteStopsAsAFailedStep() async throws {
        useRoot(linked)
        let planned = try journal(root: linked)
        let counted = WorkspaceMergeJournal(plan: planned.plan, done: 2)
        XCTAssertNil(WorkspaceMergeJournal.started(target: tgt, appSupport: support),
                     "set up: this Mac never noted it")
        let before = try tree()

        do {
            try await WorkspaceMergeExecutor.run(
                counted, deps: deps(claims: Calls(), calls: Calls()))
            XCTFail("a linked shared root must stop the run")
        } catch WorkspaceMergeExecutor.RunError.step(let index, let reason) {
            XCTAssertEqual(index, 2)
            assertMergeWording(
                reason, endsWith: "Then resume the merge.",
                says: "this step did not run and nothing more was changed")
        }
        useRoot(real)
        XCTAssertEqual(try tree(), before)
    }

    /// The case the count can get wrong: a step placed its file and the run died before the
    /// count was saved. The merge must not report "nothing was changed" over that file.
    func testAJournalThatLagsAPlacedFileIsNotReportedAsNothingChanged() async throws {
        let planned = try journal(root: real)
        let untouched = try tree()
        do {
            try await WorkspaceMergeExecutor.run(
                planned, deps: deps(claims: Calls(), calls: Calls()), stopAfter: 1)
            XCTFail("stopAfter must stop the run")
        } catch is CancellationError {}
        let (_, planData) = WorkspaceMergeJournal.read(target: tgt, appSupport: support)
        let hash = WorkspaceMergeJournal.sha256Hex(try XCTUnwrap(planData))
        try WorkspaceMergeJournal.write(
            .init(done: 0, planSHA256: hash, mergedFolder: planned.plan.mergedFolder),
            to: WorkspaceMergeJournal.location(target: tgt))
        try WorkspaceMergeJournal.markStarted(
            planSHA256: hash, target: tgt, mergedFolder: planned.plan.mergedFolder, done: 0,
            appSupport: support)
        let pending = try XCTUnwrap(WorkspaceMergeJournal.pending(target: tgt, appSupport: support))
        XCTAssertEqual(pending.done, 0, "set up: the count lags the step that ran")
        let before = try tree()
        XCTAssertTrue(
            before.keys.contains { !untouched.keys.contains($0) && !$0.contains("automation/") },
            "set up: the first step placed a file outside the journal's own folder")

        useRoot(linked)
        do {
            try await WorkspaceMergeExecutor.run(
                pending, deps: deps(claims: Calls(), calls: Calls()))
            XCTFail("a linked shared root must stop the run")
        } catch WorkspaceMergeExecutor.RunError.step(let index, let reason) {
            XCTAssertEqual(index, 0)
            XCTAssertFalse(reason.contains("so nothing was changed"), reason)
        }
        useRoot(real)

        XCTAssertEqual(try tree(), before, "the placed file and the journal are as they were")
    }
}
