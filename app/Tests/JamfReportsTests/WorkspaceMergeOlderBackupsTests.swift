import XCTest
import os

@testable import JamfReports

/// A merge journal written by 2.12.0 lists a `copyFolder` step per backup, and that build
/// copied the folder into the target's backups folder. This build leaves backups in the moved
/// source folder, so a resumed older merge ends with some folders in the target and the rest
/// left behind; the finished sheet says how many of each, and how many hidden half-copies the
/// older build left in the target's backups folder.
final class WorkspaceMergeOlderBackupsTests: XCTestCase {
    private var root: URL!
    private let src = "Cloud", tgt = "OnPrem"
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory
            .appendingPathComponent("jrc-merge-older-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        try write("", src, "config.yaml")
        try write("", tgt, "config.yaml")
        try write("1", src, "backups/scheduled-1/manifest.json")
        try write("2", src, "backups/scheduled-2/manifest.json")
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fm.removeItem(at: root)
    }

    private func url(_ ws: String, _ rel: String) -> URL {
        root.appendingPathComponent(ws).appendingPathComponent(rel)
    }

    private func write(_ text: String, _ ws: String, _ rel: String) throws {
        let file = url(ws, rel)
        try fm.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func backupStep(_ name: String) -> WorkspaceMergePlan.Step {
        .init(area: .backups, action: .copyFolder, source: url(src, "backups/\(name)").path,
              target: url(tgt, "backups/\(name)").path, archive: nil)
    }

    /// A plan as 2.12.0 wrote it: both backups listed as `copyFolder` steps.
    private func olderPlan() throws -> WorkspaceMergePlan {
        var plan = try WorkspaceMergePlan.make(source: src, target: tgt, root: root)
        plan.steps.insert(contentsOf: [backupStep("scheduled-1"), backupStep("scheduled-2")], at: 0)
        return plan
    }

    /// A plan and the folders a finished merge leaves: the source workspace moved into the
    /// merged folder, which is where the note looks for a backup that was not copied.
    private func finishedOlderPlan() throws -> WorkspaceMergePlan {
        let plan = try olderPlan()
        let merged = URL(fileURLWithPath: plan.mergedFolder, isDirectory: true)
        try fm.createDirectory(at: merged, withIntermediateDirectories: true)
        try fm.moveItem(
            at: root.appendingPathComponent(src),
            to: merged.appendingPathComponent("workspace", isDirectory: true))
        return plan
    }

    private func moved(_ plan: WorkspaceMergePlan, _ rel: String) -> URL {
        URL(fileURLWithPath: plan.mergedFolder, isDirectory: true)
            .appendingPathComponent("workspace").appendingPathComponent(rel)
    }

    private func staged(_ name: String, _ marker: String = UUID().uuidString) -> URL {
        url(tgt, "backups/.\(name).tmp-\(marker)")
    }

    private func deps() -> WorkspaceMergeExecutor.Dependencies {
        WorkspaceMergeExecutor.Dependencies(
            hold: { try await $0() }, acquireClaim: { _ in .acquire }, releaseClaim: { _ in },
            writePlatformSlot: { _, _ in }, copyBenchmarks: { _, _ in },
            retargetSchedules: { _, _, _ in }, rewritePolicy: { _, _, _ in },
            forgetTiming: { _ in },
            appSupport: root.appendingPathComponent(".app-support", isDirectory: true))
    }

    func testOneFolderHeldAndOneLeftAreCounted() throws {
        try write("copied", tgt, "backups/scheduled-1/manifest.json")
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: try finishedOlderPlan()))
        XCTAssertEqual(note, .init(held: 1, left: 1, halfCopies: 0))
    }

    /// A folder neither held nor still in the moved folder was removed since (or never there):
    /// it is not "left in the moved folder".
    func testAFolderGoneFromTheMovedFolderIsMissingNotLeft() throws {
        try write("copied", tgt, "backups/scheduled-1/manifest.json")
        let plan = try finishedOlderPlan()
        try fm.removeItem(at: moved(plan, "backups/scheduled-2"))
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: plan))
        XCTAssertEqual(note, .init(held: 1, left: 0, missing: 1, halfCopies: 0))
    }

    /// A file at the target's name holds no copy; the folder is judged by the moved folder.
    func testAFileAtTheTargetNameDoesNotMakeAFolderHeld() throws {
        try write("x", tgt, "backups/scheduled-1")
        let plan = try finishedOlderPlan()
        try fm.removeItem(at: moved(plan, "backups/scheduled-1"))
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: plan))
        XCTAssertEqual(note, .init(held: 0, left: 1, missing: 1, halfCopies: 0))
    }

    /// A link on the way to the moved folder is not followed: the folder is unchecked.
    func testALinkedMovedFolderIsUncheckedNotLeft() throws {
        let plan = try finishedOlderPlan()
        let merged = URL(fileURLWithPath: plan.mergedFolder, isDirectory: true)
        let real = merged.appendingPathComponent("real")
        try fm.moveItem(at: merged.appendingPathComponent("workspace"), to: real)
        try fm.createSymbolicLink(
            at: merged.appendingPathComponent("workspace"), withDestinationURL: real)
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: plan))
        XCTAssertEqual(note, .init(unchecked: 2))
    }

    func testAPlanWithNoBackupStepHasNoNote() throws {
        let fresh = try WorkspaceMergePlan.make(source: src, target: tgt, root: root)
        XCTAssertNil(WorkspaceMergeExecutor.olderBackups(of: fresh))
    }

    func testOnlyAHiddenRealFolderWithAUUIDMarkerIsAHalfCopy() throws {
        try fm.createDirectory(at: staged("scheduled-2"), withIntermediateDirectories: true)
        try fm.createDirectory(
            at: staged("scheduled-2", "not-a-uuid"), withIntermediateDirectories: true)
        // A link at a staging name is never counted or followed.
        try fm.createSymbolicLink(
            at: staged("scheduled-1"), withDestinationURL: url(src, "backups"))
        // A file at a staging name is not a folder copy.
        try write("x", tgt, "backups/.scheduled-2.tmp-\(UUID().uuidString)")
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: try finishedOlderPlan()))
        XCTAssertEqual(note.halfCopies, 1)
        XCTAssertEqual(note.held, 0)
        XCTAssertEqual(note.left, 2)
    }

    /// A plan that names a path outside the workspaces folder is not judged at all: both
    /// folders are unchecked, not none.
    func testAStepOutsideTheWorkspacesFolderLeavesBothFoldersUnchecked() throws {
        var plan = try finishedOlderPlan()
        plan.steps[0].target = fm.temporaryDirectory.appendingPathComponent("elsewhere/x").path
        XCTAssertEqual(WorkspaceMergeExecutor.olderBackups(of: plan), .init(unchecked: 2))
    }

    func testAnUnlistableBackupsFolderIsUnknownNotNone() throws {
        let backups = url(tgt, "backups")
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: backups.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backups.path) }
        // Unreadable folder: the held and left counts cannot be told, so both are unchecked.
        XCTAssertEqual(
            WorkspaceMergeExecutor.olderBackups(of: try finishedOlderPlan()), .init(unchecked: 2))
    }

    /// The resumed merge runs through the executor from files on disk, and the note reads the
    /// plan that came back from them.
    /// The parent that is a link is not listed: `stagedFolders` says "unknown" on its own, not
    /// only because a caller checked the ancestors first.
    func testALinkedBackupsFolderIsNotListed() throws {
        let real = url(tgt, "real-backups")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createDirectory(
            at: real.appendingPathComponent(".scheduled-1.tmp-\(UUID().uuidString)"),
            withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: url(tgt, "backups"), withDestinationURL: real)
        XCTAssertNil(AtomicInstall.stagedFolders(for: url(tgt, "backups/scheduled-1")))
        XCTAssertEqual(
            WorkspaceMergeExecutor.olderBackups(of: try finishedOlderPlan()), .init(unchecked: 2))
    }

    /// More hidden names than a sweep reads: the count would be partial, so both are unchecked.
    func testMoreHiddenNamesThanASweepReadsLeaveBothFoldersUnchecked() throws {
        let backups = url(tgt, "backups")
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        for n in 0...AtomicInstall.maxStagingEntriesRead {
            fm.createFile(atPath: backups.appendingPathComponent(".other-\(n)").path, contents: nil)
        }
        XCTAssertEqual(
            WorkspaceMergeExecutor.olderBackups(of: try finishedOlderPlan()), .init(unchecked: 2))
    }

    func testAResumedOlderMergeEndsWithTheFoldersWhereTheNoteSaysAndCopiesNone() async throws {
        let plan = try olderPlan()
        try write("copied", tgt, "backups/scheduled-1/manifest.json")
        let first = WorkspaceMergeJournal(plan: plan, done: 0)
        do {
            try await WorkspaceMergeExecutor.run(first, deps: deps(), stopAfter: 1)
            XCTFail("stopAfter must stop the run")
        } catch is CancellationError {}
        let pending = try XCTUnwrap(WorkspaceMergeJournal.pending(
            target: tgt,
            appSupport: root.appendingPathComponent(".app-support", isDirectory: true)))
        XCTAssertEqual(pending.done, 1)
        try await WorkspaceMergeExecutor.run(pending, deps: deps())
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: pending.plan))
        XCTAssertEqual(note, .init(held: 1, left: 1, halfCopies: 0))
        XCTAssertFalse(fm.fileExists(atPath: url(tgt, "backups/scheduled-2").path))
    }
}

@MainActor
final class WorkspaceMergeModelOlderBackupsTests: XCTestCase {
    private let plan = WorkspaceMergePlan(
        source: "Acme-P", target: "Acme", stamp: "20261105-120000",
        mergedFolder: "/tmp/_merged/Acme-P-20261105-120000",
        steps: [.init(
            area: .config, action: .tail(.moveSource), source: "a", target: "b", archive: nil)],
        differingConfigKeys: [], outsideSourceFolder: [])

    private func model(
        note: WorkspaceMergeExecutor.OlderBackups?, fail: Bool = false
    ) -> WorkspaceMergeModel {
        let plan = plan
        return WorkspaceMergeModel(target: "Acme", deps: .init(
            hostVerdict: { _, _ in .same }, makePlan: { _, _ in plan },
            run: { _, _ in
                if fail { throw WorkspaceMergeExecutor.RunError.step(index: 0, reason: "x") }
            },
            pending: { _ in WorkspaceMergeJournal(plan: plan, done: 0) },
            olderBackups: { _ in note }))
    }

    func testAFinishedMergeCarriesTheNoteTheDependencyGives() async {
        let note = WorkspaceMergeExecutor.OlderBackups(held: 2, left: 1, halfCopies: 1)
        let finished = model(note: note)
        await finished.resume()
        XCTAssertEqual(finished.phase, .finished(mergedFolder: plan.mergedFolder))
        XCTAssertEqual(finished.olderBackups, note)
    }

    /// The note is asked about the journal's own plan: the one a 2.12.0 build wrote, with its
    /// `copyFolder` steps, not a plan this build would make for the same two workspaces.
    func testResumeAsksTheNoteAboutTheJournalsPlan() async {
        var legacy = plan
        legacy.steps.insert(
            .init(area: .backups, action: .copyFolder, source: "s", target: "t", archive: nil),
            at: 0)
        let older = legacy, seen = OSAllocatedUnfairLock<[WorkspaceMergePlan]>(initialState: [])
        let resumed = WorkspaceMergeModel(target: "Acme", deps: .init(
            hostVerdict: { _, _ in .same },
            makePlan: { _, _ in XCTFail("made a plan"); return older },
            run: { _, _ in }, pending: { _ in WorkspaceMergeJournal(plan: older, done: 1) },
            olderBackups: { plan in seen.withLock { $0.append(plan) }; return nil }))
        await resumed.resume()
        XCTAssertEqual(seen.withLock { $0 }, [older])
    }

    func testAMergeThatStoppedHasNoNote() async {
        let failed = model(note: .init(held: 1, left: 0, halfCopies: 0), fail: true)
        await failed.resume()
        guard case .failed = failed.phase else { return XCTFail("not failed") }
        XCTAssertNil(failed.olderBackups)
    }
}
