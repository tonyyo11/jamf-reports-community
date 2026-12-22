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

    /// A workspaces folder reached through a link: the planner writes a workspace's folders
    /// with the link resolved and the merged folder as the root is written, so one plan holds
    /// both forms. The moved folder is found from the resolved step paths all the same.
    func testStepsWrittenWithTheRootsLinkResolvedAreJudgedLikeTheOthers() throws {
        let link = fm.temporaryDirectory.appendingPathComponent("jrc-merge-link-\(UUID().uuidString)")
        try fm.createSymbolicLink(at: link, withDestinationURL: root)
        defer { try? fm.removeItem(at: link) }
        setenv("JRC_TEST_WORKSPACES_ROOT", link.path, 1)
        var plan = try olderPlan()
        let stamp = "link-form"
        plan.mergedFolder = link.appendingPathComponent("_merged/\(stamp)").path
        let realMerged = root.appendingPathComponent("_merged/\(stamp)", isDirectory: true)
        try fm.createDirectory(at: realMerged, withIntermediateDirectories: true)
        try fm.moveItem(
            at: root.appendingPathComponent(src),
            to: realMerged.appendingPathComponent("workspace", isDirectory: true))
        XCTAssertEqual(WorkspaceMergeExecutor.olderBackups(of: plan), .init(left: 2))
    }

    /// Something that is not a folder where the moved folder should be (a link) is not counted
    /// as left; the other folder, which is there, is.
    func testALinkInPlaceOfTheMovedFolderIsUncheckedNotLeft() throws {
        let plan = try finishedOlderPlan()
        try fm.removeItem(at: moved(plan, "backups/scheduled-2"))
        try fm.createSymbolicLink(
            at: moved(plan, "backups/scheduled-2"),
            withDestinationURL: moved(plan, "backups/scheduled-1"))
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: plan))
        XCTAssertEqual(note, .init(left: 1, unchecked: 1))
    }

    /// A target outside the target workspace (another folder under the workspaces root, or an
    /// empty path, which `requireConfined` lets through) is not listed or looked at.
    func testATargetOutsideTheTargetWorkspaceIsUnchecked() throws {
        let finished = try finishedOlderPlan()
        for outside in [root.appendingPathComponent("_merged/elsewhere").path, ""] {
            var plan = finished
            plan.steps[0].target = outside
            XCTAssertEqual(
                WorkspaceMergeExecutor.olderBackups(of: plan), .init(left: 1, unchecked: 1),
                "target \"\(outside)\"")
        }
    }

    /// An empty path is the working folder to `URL(fileURLWithPath:)`; a process started inside
    /// the target's backups folder must not read that as the target.
    func testAnEmptyTargetIsNotTheWorkingFolder() throws {
        let finished = try finishedOlderPlan()
        let backups = url(tgt, "backups")
        try fm.createDirectory(at: backups, withIntermediateDirectories: true)
        let before = fm.currentDirectoryPath
        XCTAssertTrue(fm.changeCurrentDirectoryPath(backups.path))
        defer { _ = fm.changeCurrentDirectoryPath(before) }
        var plan = finished
        plan.steps[0].target = ""
        XCTAssertEqual(
            WorkspaceMergeExecutor.olderBackups(of: plan), .init(left: 1, unchecked: 1))
    }

    /// An empty source cannot be placed in the moved folder.
    func testAnEmptySourceIsUnchecked() throws {
        var plan = try finishedOlderPlan()
        plan.steps[0].source = ""
        XCTAssertEqual(
            WorkspaceMergeExecutor.olderBackups(of: plan), .init(left: 1, unchecked: 1))
    }

    /// A path that cannot be looked at (a file where the moved folder's parent should be) is
    /// unknown, not missing.
    func testAMovedFolderThatCannotBeLookedAtIsUncheckedNotMissing() throws {
        let plan = try finishedOlderPlan()
        try fm.removeItem(at: moved(plan, "backups"))
        try "x".write(to: moved(plan, "backups"), atomically: true, encoding: .utf8)
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: plan))
        XCTAssertEqual(note, .init(unchecked: 2))
    }

    /// A step whose source is not under the source workspace cannot be placed in the moved
    /// folder: unchecked, while the other folder is judged as usual.
    func testAStepOutsideTheSourceWorkspaceIsUnchecked() throws {
        var plan = try olderPlan()
        plan.steps[0].source = url(tgt, "backups/scheduled-1").path
        let merged = URL(fileURLWithPath: plan.mergedFolder, isDirectory: true)
        try fm.createDirectory(at: merged, withIntermediateDirectories: true)
        try fm.moveItem(
            at: root.appendingPathComponent(src),
            to: merged.appendingPathComponent("workspace", isDirectory: true))
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: plan))
        XCTAssertEqual(note, .init(left: 1, unchecked: 1))
    }

    /// One note, every listed folder in exactly one bucket: held, unchecked, and a half-copy of
    /// the unchecked one still counted, since the listing of the target's backups worked.
    func testEveryListedFolderLandsInOneBucketAndHalfCopiesAreStillCounted() throws {
        try write("copied", tgt, "backups/scheduled-1/manifest.json")
        let plan = try finishedOlderPlan()
        try fm.removeItem(at: moved(plan, "backups/scheduled-1"))
        try fm.removeItem(at: moved(plan, "backups/scheduled-2"))
        try fm.createSymbolicLink(
            at: moved(plan, "backups/scheduled-2"), withDestinationURL: moved(plan, "backups"))
        try fm.createDirectory(at: staged("scheduled-2"), withIntermediateDirectories: true)
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: plan))
        XCTAssertEqual(note, .init(held: 1, halfCopies: 1, unchecked: 1))
        XCTAssertEqual(note.held + note.left + note.missing + note.unchecked, 2)
    }

    /// A link at the target's name is not a folder it holds, even when it leads to one.
    func testALinkAtTheTargetNameIsNotAHeldFolder() throws {
        let real = url(tgt, "real-folder")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createDirectory(
            at: url(tgt, "backups"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: url(tgt, "backups/scheduled-1"), withDestinationURL: real)
        let note = try XCTUnwrap(WorkspaceMergeExecutor.olderBackups(of: try finishedOlderPlan()))
        XCTAssertEqual(note, .init(left: 2))
    }

    /// The model's live dependency runs the same check: a plan that names a merged folder
    /// outside the workspaces folder is unchecked, not dropped.
    func testTheLiveDependencyReadsTheSameNote() throws {
        var plan = try olderPlan()
        plan.mergedFolder = fm.temporaryDirectory.appendingPathComponent("elsewhere").path
        let deps = WorkspaceMergeModel.Dependencies.live(rewritePolicy: { _, _, _ in })
        XCTAssertEqual(deps.olderBackups(plan), .init(unchecked: 2))
    }

    /// The sheet shows a line for every count the note holds, each only when it is above zero.
    /// The view's own state is not reachable, so the text holds it (as
    /// `ScopeNoteStateClearedTests` does): a field added to the note with no line fails here.
    func testTheSheetHasALineForEveryCount() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/WorkspaceMergeSheet.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        let start = try XCTUnwrap(text.range(of: "func olderBackupsNote"))
        let note = String(text[start.upperBound...]).components(separatedBy: ".font(.callout)")[0]
        let labels = Mirror(reflecting: WorkspaceMergeExecutor.OlderBackups()).children
            .compactMap(\.label)
        XCTAssertEqual(labels.count, 5)
        for label in labels {
            XCTAssertTrue(note.contains("older.\(label) > 0"), "no guarded line for \(label)")
            XCTAssertTrue(note.contains("\\(older.\(label))"), "no count shown for \(label)")
        }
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
