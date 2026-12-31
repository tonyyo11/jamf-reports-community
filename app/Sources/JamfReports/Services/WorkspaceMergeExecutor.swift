import CryptoKit
import Foundation

/// Applies a `WorkspaceMergePlan` to disk under the tick lock. Every step can run twice: a copy
/// never overwrites other bytes, an archive copy is made once, and the tail checks what is
/// already done. Nothing the user can see is deleted; replaced files go to the archive first.
enum WorkspaceMergeExecutor {
    struct Dependencies: Sendable {
        var hold: @Sendable (_ body: @Sendable () async throws -> Void) async throws -> Void
        /// Takes the shared-workspace claim for the merge; `.blocked` names the peer.
        var acquireClaim: @Sendable (_ workspace: String) -> SharedWorkspace.ClaimDecision
        /// Drops this Mac's claim; never another host's.
        var releaseClaim: @Sendable (_ workspace: String) -> Void
        var writePlatformSlot: @Sendable (_ profile: String, _ workspace: String) throws -> Void
        var copyBenchmarks: @Sendable (_ source: String, _ target: String) throws -> Void
        var retargetSchedules: @Sendable (_ from: String, _ to: String, _ keepTargetIn: Set<String>)
            throws -> Void
        var rewritePolicy: @Sendable (_ from: String, _ to: String, _ keepTargetExcluded: Bool)
            async -> Void
        /// Drops the saved Source timing result of the merged-away workspace. A failure fails
        /// the step, so a Resume runs it again.
        var forgetTiming: @Sendable (_ workspace: String) throws -> Void
        var appSupport: URL
        /// How often the run renews its claims; a test renews before every step.
        var claimRenewal: TimeInterval = WorkspaceMergeExecutor.claimRenewal

        /// `holdingTickLock(purpose: .merge)`, the shared-workspace claim, the real writers.
        /// `rewritePolicy` is supplied by the caller (the GUI owns the policy).
        static func live(rewritePolicy: @escaping @Sendable (String, String, Bool) async -> Void)
            -> Dependencies {
            Dependencies(
                hold: { body in try await CLIBridge.holdingTickLock(purpose: .merge, body) },
                acquireClaim: {
                    SharedWorkspace.acquire(profile: $0, operation: "merge", ttl: claimTTL)
                },
                releaseClaim: { SharedWorkspace.release(profile: $0) },
                writePlatformSlot: { profile, workspace in
                    try ProfilesConfigWriter.save(.platform, to: profile, workspace: workspace)
                },
                copyBenchmarks: { try WorkspaceMergeExecutor.copyBenchmarks($0, $1) },
                retargetSchedules: { try ScheduleStore().retarget(from: $0, to: $1, keepTargetIn: $2) },
                rewritePolicy: rewritePolicy,
                forgetTiming: { try SourceTimingService.remove(profile: $0) },
                appSupport: AppSupport.directory())
        }
    }

    /// Long enough for a large merge; a crashed one stops blocking peers after this, and this
    /// Mac's own resume takes its claim back at once.
    static let claimTTL: TimeInterval = 2 * 3600
    /// Well inside `claimTTL`, so a renewal is never late.
    static let claimRenewal: TimeInterval = SharedWorkspace.claimRenewal

    enum RunError: Error, LocalizedError, Equatable {
        case peerClaim(workspace: String, host: String)
        /// Another merge's journal is pending for the target: resume it or start over first.
        case pendingMerge(source: String)
        /// The target holds a merge journal that cannot be read; Start over moves it aside.
        case unreadableJournal
        /// The target's merge files were not started on this Mac; only Start over clears them.
        case foreignJournal
        /// Refused before the journal was written: nothing changed.
        case notStarted(reason: String)
        case step(index: Int, reason: String)

        var errorDescription: String? {
            switch self {
            case .peerClaim(let workspace, let host):
                L("\(ConfigSchema.displayText(host)) is working in \(workspace) — try the merge again when it finishes.")
            case .pendingMerge(let source):
                L("A merge of \(ConfigSchema.displayText(source)) into this workspace did not finish. Resume it or start over before merging another workspace.")
            case .unreadableJournal:
                L("A merge into this workspace did not finish and its record can't be read. Choose Start over on the Environment card before merging again.")
            case .foreignJournal:
                L("A merge into this workspace was started on another Mac, or its files changed. Choose Start over on the Environment card before merging again.")
            case .notStarted(let reason):
                L("The merge did not start: \(reason)")
            case .step(let index, let reason):
                L("Merge step \(index + 1) did not finish: \(reason)")
            }
        }
    }

    /// Runs `journal.plan` from `journal.done`, saving the journal after each step. Test seam:
    /// `stopAfter` throws `CancellationError` once that many steps have run in this call.
    static func run(
        _ journal: WorkspaceMergeJournal, deps: Dependencies, stopAfter: Int? = nil,
        progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }
    ) async throws {
        try await deps.hold {
            try await runHeld(journal, deps: deps, stopAfter: stopAfter, progress: progress)
        }
    }

    /// The merge's last steps save config.yaml through `ConfigService`, which refuses a
    /// workspaces folder reached through a link that sits in or leads to shared storage. Judged here, by the same function
    /// and with its folder advice (the ending is the merge's own), before a claim, the journal or a file is written, so such a merge
    /// changes nothing. Every Resume comes through here too: a journal with steps done stops
    /// with its files and journal as they are, and goes on once the link is fixed. With no
    /// journal and no step done the run is refused (the sheet offers no Resume); with steps
    /// done, or a run this Mac began (its own note of it, which a peer's file cannot make) with
    /// its journal still on disk (a note alone has no Resume behind it), it is a failed step,
    /// so the sheet keeps its Resume. A begun run counts even at zero: its count is saved after
    /// the step, so it can lag a file the last run placed. The check is made here, between
    /// runs, and not between the steps of one. `requireWritableTarget` is judged with it, for
    /// the same reason and with the same two endings.
    private static func requireSavableRoot(
        _ start: WorkspaceMergeJournal, appSupport: URL
    ) throws {
        guard !start.isFinished else { return }
        do {
            try ConfigService.rejectLinkedWorkspacesFolder(for: "workspace merge")
            try requireWritableTarget(start.plan)
        } catch {
            let begun = WorkspaceMergeJournal.started(
                target: start.plan.target, appSupport: appSupport) != nil
                && ((try? WorkspaceMergeJournal.location(target: start.plan.target))
                    .map(exists) ?? false)
            let stepsDone = start.done > 0 || begun
            let reason = reasonText(error, stepsDone: stepsDone)
            throw stepsDone
                ? RunError.step(index: start.done, reason: reason)
                : RunError.notStarted(reason: reason)
        }
    }

    /// The target's config.yaml loads, and `profiles` can take the source's name when the slot
    /// does not hold it yet: what the steps that write the file ask once the others are done.
    private static func requireWritableTarget(_ plan: WorkspaceMergePlan) throws {
        let namesSource = platformSlot(of: plan.target) == plan.source
        do {
            try ConfigService.requireNoneHeld(namesSource ? [] : [("profiles", { root in
                var block = root.value(for: "profiles")?.mapping ?? .init(entries: [])
                block.set("platform", value: .scalar(.string(plan.source)))
                root.set("profiles", value: .mapping(block))
            })], profile: plan.target)
        } catch let error as ConfigLoader.LoadError {
            throw ConfigService.ConfigError.doesNotLoad(ConfigLoader.screenText(for: error))
        }
    }

    /// A refusal as the sheet reads it: the linked-folder one keeps the config save's folder
    /// advice and ends as a merge does (`ConfigError.mergeDescription`).
    private static func reasonText(_ error: Error, stepsDone: Bool) -> String {
        (error as? ConfigService.ConfigError)?.mergeDescription(stepsDone: stepsDone)
            ?? error.localizedDescription
    }

    private static func runHeld(
        _ start: WorkspaceMergeJournal, deps: Dependencies, stopAfter: Int?,
        progress: @Sendable (Int, Int) -> Void
    ) async throws {
        let plan = start.plan
        try requireSavableRoot(start, appSupport: deps.appSupport)
        do { try plan.requireConfined() } catch {
            throw RunError.notStarted(reason: error.localizedDescription)
        }
        var held: [String] = []
        defer { held.forEach(deps.releaseClaim) }
        // A source already moved (a resumed merge) has no folder to claim; claiming it would
        // create one at its old name.
        for workspace in [plan.source, plan.target]
        where ProfileService.workspaceURL(for: workspace).map(exists) ?? false {
            try claim(workspace, deps: deps)
            held.append(workspace)
        }
        // A finished journal handed in again (read before `state` retired it): nothing to do.
        if start.isFinished { return }
        let files = try startFiles(start, deps: deps)
        var journal = start
        journal.done = files.done
        do { try clearAccountNameRecord(target: plan.target) } catch {
            let reason = Self.reasonText(error, stepsDone: true)
            throw RunError.step(index: journal.done, reason: reason)
        }
        let total = plan.steps.count
        AppLogger.event(
            .collect, .notice,
            "workspace merge started: \(total - journal.done) of \(total) steps to run")
        var ran = 0
        var renewed = Date()
        while journal.done < total {
            let index = journal.done
            // The claim has no heartbeat: renewing it pushes its expiry, so a merge longer than
            // `claimTTL` is never taken over by a peer mid-run. Each renewal is a write a sync
            // provider uploads, so it happens every `claimRenewal`, not every step.
            if Date().timeIntervalSince(renewed) >= deps.claimRenewal {
                for workspace in held { try claim(workspace, deps: deps) }
                renewed = Date()
            }
            let step = plan.steps[index]
            do {
                try await perform(step, plan: plan, deps: deps)
            } catch {
                throw RunError.step(index: index, reason: Self.reasonText(error, stepsDone: true))
            }
            // The source's folder is gone; nothing is claimed or released at its old name.
            if step.action == .tail(.moveSource) { held.removeAll { $0 == plan.source } }
            journal.done += 1
            // Before the journal file, so this Mac's count can lag a crash but never lead it.
            try WorkspaceMergeJournal.markStarted(
                planSHA256: files.planSHA256, target: plan.target, mergedFolder: plan.mergedFolder,
                done: journal.done, appSupport: deps.appSupport)
            if journal.done == total {
                do {
                    try journal.retire(planData: files.planData, appSupport: deps.appSupport)
                } catch {
                    // The next Resume reruns the last step, then retires.
                    AppLogger.event(.collect, .error,
                                    "merge journal not retired: \(error.englishDescription)")
                }
            } else {
                try WorkspaceMergeJournal.write(
                    .init(done: journal.done, planSHA256: files.planSHA256,
                          mergedFolder: plan.mergedFolder),
                    to: try WorkspaceMergeJournal.location(target: plan.target))
            }
            progress(journal.done, total)
            ran += 1
            if let stopAfter, ran >= stopAfter, journal.done < total { throw CancellationError() }
        }
        AppLogger.event(.collect, .notice, "workspace merge finished: \(total) steps")
        tightenMergedFolder()
    }

    /// `_merged` sits beside the workspaces, outside every workspace's permission sweep, so a
    /// finished merge tightens it (0700 folders, 0600 files) itself. A link there is refused.
    private static func tightenMergedFolder() {
        guard let merged = try? WorkspacePaths.confinedFolder(
                  ["_merged"], under: ProfileService.workspacesRoot()),
              FileManager.default.fileExists(atPath: merged.path) else { return }
        do { try WorkspacePaths.makeOwnerOnlyFolder(merged) } catch {
            AppLogger.collect.warning(
                "merged folder not tightened: \(error.englishDescription, privacy: .private)")
        }
        let swept = WorkspacePermissionHardener.tighten(
            directory: merged, followingRootLink: false)
        if !swept.enumerated || swept.failed > 0 {
            AppLogger.collect.warning(
                "merged folder sweep incomplete: \(swept.failed) entries kept their mode")
        }
    }

    /// Start over: the unfinished merge's files move into its merged folder as
    /// `merge-plan.json` and `merge-journal.json`, the record of how far it got; nothing is
    /// deleted. Runs under the merge hold and the target's claim, so it never moves a journal
    /// a run is using. A journal that cannot be read goes to `_merged/<target>-unfinished-<now>`.
    static func startOver(target: String, deps: Dependencies, now: Date = Date()) async throws {
        try await deps.hold {
            let holds = ProfileService.workspaceURL(for: target).map(exists) ?? false
            if holds { try claim(target, deps: deps) }
            defer { if holds { deps.releaseClaim(target) } }
            // Before the journal moves, so a failure here can be tried again.
            if holds { try clearAccountNameRecord(target: target) }
            try moveJournalAside(target: target, appSupport: deps.appSupport, now: now)
            WorkspaceMergeJournal.clearStarted(target: target, appSupport: deps.appSupport)
        }
    }

    /// Removes the target's account-name record; the next pass writes a new one. The checked
    /// list stays.
    private static func clearAccountNameRecord(target: String) throws {
        let record = try WorkspacePaths.stateDir(for: target)
            .appendingPathComponent(ReportEngine.accountNamesResultFile)
        if ConfigLoader.isPresent(record) { try FileManager.default.removeItem(at: record) }
    }

    private static func moveJournalAside(target: String, appSupport: URL, now: Date) throws {
        let progressURL = try WorkspaceMergeJournal.location(target: target)
        let planURL = try WorkspaceMergeJournal.planLocation(target: target)
        let moves = [(progressURL, WorkspaceMergeJournal.recordName),
                     (planURL, WorkspaceMergeJournal.recordPlanName)].filter { exists($0.0) }
        guard !moves.isEmpty else { return }
        let folder = try startOverFolder(target: target, appSupport: appSupport, now: now)
        for (file, name) in moves {
            let destination = folder.appendingPathComponent(name)
            try prepareParent(of: destination)
            // moveItem refuses a taken name, so an earlier record is never replaced.
            try FileManager.default.moveItem(at: file, to: destination)
        }
    }

    /// The merged folder this Mac recorded for the merge, when it is one under `<root>/_merged`
    /// with no record files yet; the journal's own copy is peer-writable and never read.
    private static func startOverFolder(
        target: String, appSupport: URL, now: Date
    ) throws -> URL {
        let mergedRoot = ProfileService.workspacesRoot()
            .appendingPathComponent("_merged", isDirectory: true)
        if let note = WorkspaceMergeJournal.started(target: target, appSupport: appSupport),
           let url = WorkspaceMergePlan.confined(note.mergedFolder, under: mergedRoot),
           url.deletingLastPathComponent().path == mergedRoot.standardizedFileURL.path,
           !url.lastPathComponent.hasPrefix("."),
           ![WorkspaceMergeJournal.recordName, WorkspaceMergeJournal.recordPlanName].contains(
            where: { exists(url.appendingPathComponent($0)) }) {
            return url
        }
        guard let id = WorkspaceID(target) else { throw StepError("\(ConfigSchema.displayText(target)) is not a workspace") }
        let stamp = WorkspaceMergePlan.stampFormatter.string(from: now)
        return mergedRoot.appendingPathComponent("\(id.pathComponent)-unfinished-\(stamp)",
                                                 isDirectory: true)
    }

    private struct JournalFiles {
        let progress: URL
        let plan: URL
        let planData: Data
        /// Steps to skip: the journal's count capped by this Mac's record.
        var done = 0
        var planSHA256: String { WorkspaceMergeJournal.sha256Hex(planData) }
    }

    /// The journal's two files for this run. A fresh run writes them; a resume of the pending
    /// merge reads its plan file back. Every refusal here comes before any write.
    private static func startFiles(
        _ start: WorkspaceMergeJournal, deps: Dependencies
    ) throws -> JournalFiles {
        let plan = start.plan
        let progressURL: URL, planURL: URL
        do {
            progressURL = try WorkspaceMergeJournal.location(target: plan.target)
            planURL = try WorkspaceMergeJournal.planLocation(target: plan.target)
        } catch {
            throw RunError.notStarted(reason: error.localizedDescription)
        }
        // Never overwrite another merge's journal, nor one that cannot be read.
        let (state, readPlan) = WorkspaceMergeJournal.read(
            target: plan.target, appSupport: deps.appSupport)
        switch state {
        case .unreadable:
            throw RunError.unreadableJournal
        case .foreign:
            throw RunError.foreignJournal
        case .pending(let other) where other.plan != plan:
            throw RunError.pendingMerge(source: other.plan.source)
        case .pending(let other):
            guard let readPlan else { throw RunError.unreadableJournal }
            return JournalFiles(progress: progressURL, plan: planURL, planData: readPlan,
                                done: min(start.done, other.done))
        case .none:
            // A resume whose journal was moved aside (Start over elsewhere) must not restart
            // as a fresh merge and later replace the record Start over kept.
            guard start.done == 0 else {
                throw RunError.notStarted(reason: "the unfinished merge's journal is gone")
            }
        }
        let data: Data
        do {
            data = try WorkspaceMergeJournal.encodedPlan(plan)
            // Noted first: a plan file with no note would read as a peer's.
            try WorkspaceMergeJournal.markStarted(
                planSHA256: WorkspaceMergeJournal.sha256Hex(data), target: plan.target,
                mergedFolder: plan.mergedFolder, done: 0, appSupport: deps.appSupport)
            try WorkspaceMergeJournal.write(planData: data, to: planURL)
        } catch {
            WorkspaceMergeJournal.clearStarted(target: plan.target, appSupport: deps.appSupport)
            throw RunError.notStarted(reason: error.localizedDescription)
        }
        let files = JournalFiles(progress: progressURL, plan: planURL, planData: data)
        do {
            try WorkspaceMergeJournal.write(
                .init(done: start.done, planSHA256: files.planSHA256,
                      mergedFolder: plan.mergedFolder),
                to: progressURL)
        } catch {
            WorkspaceMergeJournal.clearStarted(target: plan.target, appSupport: deps.appSupport)
            // The plan file alone would read as unreadable; it is this run's own, just written.
            do { try FileManager.default.removeItem(at: planURL) } catch {
                AppLogger.event(.collect, .error,
                                "merge plan not removed: \(error.englishDescription)")
            }
            throw RunError.notStarted(reason: error.localizedDescription)
        }
        return files
    }

    private static func claim(_ workspace: String, deps: Dependencies) throws {
        if case .blocked(let claim) = deps.acquireClaim(workspace) {
            throw RunError.peerClaim(workspace: workspace, host: claim.host.display)
        }
    }

    // MARK: - Steps

    private static func perform(
        _ step: WorkspaceMergePlan.Step, plan: WorkspaceMergePlan, deps: Dependencies
    ) async throws {
        let source = URL(fileURLWithPath: step.source)
        let target = URL(fileURLWithPath: step.target)
        let archive = step.archive.map { URL(fileURLWithPath: $0) }
        switch step.action {
        case .copy:
            // Asked here too: a saved plan may list a record as a file to copy.
            if step.area == .state,
               WorkspaceMergePlan.isCleanUpRecord(target.lastPathComponent) {
                AppLogger.event(.collect, .notice,
                    "merge: clean-up record \(ConfigSchema.displayText(target.lastPathComponent)) "
                        + "stays in the moved source folder")
                break
            }
            let isStatus = step.area == .runHistory && target.lastPathComponent.hasSuffix("_status.json")
            if isStatus {
                guard let stripped = try strippedStatus(source) else {
                    // It would bring the alerts it may hold along: they cannot be taken out.
                    AppLogger.event(.collect, .notice,
                        "merge: \(shown(source)) does not parse and stays in the moved source "
                            + "folder")
                    // An earlier build's copy, before the merge was resumed. Moved, never removed:
                    // another Mac may write it meanwhile.
                    if exists(target), sameBytes(target, source) {
                        let archive = try required(archive)
                        guard !exists(archive) else {
                            AppLogger.event(.collect, .notice,
                                "merge: \(shown(target)) is a copy of it that stays, since the "
                                    + "archive holds one already")
                            break
                        }
                        try requireNoLinkedAncestor(target)
                        try prepareParent(of: archive)
                        try FileManager.default.moveItem(at: target, to: archive)
                    }
                    break
                }
                if exists(target), !isRegular(target) || hash(target) != Self.sha256(stripped) {
                    try copyFallback(step, source: source, target: target, plan: plan)
                } else if !exists(target) {
                    try place(stripped, at: target, mode: 0o600)
                }
            } else if exists(target), !sameBytes(target, source) {
                try copyFallback(step, source: source, target: target, plan: plan)
            } else {
                try place(source, at: target)
            }
        case .skipIdentical:
            break
        case .archiveSource:
            try place(source, at: try required(archive))
        case .fillSummary(let sourceArchive):
            try fillSummary(source: source, target: target, targetArchive: try required(archive),
                            sourceArchive: URL(fileURLWithPath: sourceArchive))
        case .replaceState:
            // A target file the source's would replace goes to the archive first; one that
            // already holds the source's bytes was installed by an earlier run.
            if exists(target), !sameBytes(target, source) {
                let archive = try required(archive)
                if !exists(archive) {
                    try place(target, at: archive)
                } else if !sameBytes(target, archive) {
                    // Changed since the archive copy (after a crash): never replace it unseen.
                    throw StepError("\(shown(target)) changed since the merge began")
                }
            }
            try install(source, over: target)
        case .archiveTarget:
            guard exists(target) else { break }
            let archive = try required(archive)
            guard !exists(archive) else {
                throw StepError("the archive already holds \(shown(target))")
            }
            try requireNoLinkedAncestor(target)
            try requireRegular(target)
            try prepareParent(of: archive)
            try FileManager.default.moveItem(at: target, to: archive)
        case .copyFolder:
            // A plan from before backups stayed with the moved source folder: this one stays too.
            AppLogger.event(.collect, .notice,
                "merge: backup folder \(ConfigSchema.displayText(source.lastPathComponent)) "
                    + "stays in the moved source folder"
                    + ((try? requireNoLinkedAncestor(target)) != nil && entry(at: target) == .folder
                        ? " (this workspace already holds a folder of that name)" : ""))
        case .tail(let tail):
            try await perform(tail, plan: plan, deps: deps)
        }
    }

    private static func perform(
        _ tail: WorkspaceMergePlan.Tail, plan: WorkspaceMergePlan, deps: Dependencies
    ) async throws {
        let merged = URL(fileURLWithPath: plan.mergedFolder, isDirectory: true)
        let sourceWS = try workspace(plan.source)
        switch tail {
        case .archiveSourceConfig:
            let config = sourceWS.appendingPathComponent("config.yaml")
            let copy = merged.appendingPathComponent("archive/config/config.yaml")
            // Resumed after the move: the config travelled with the folder and was archived.
            if exists(config) { try place(config, at: copy) }
        case .writePlatformSlot:
            if platformSlot(of: plan.target) != plan.source {
                try deps.writePlatformSlot(plan.source, plan.target)
            }
        case .copyBenchmarks:
            try deps.copyBenchmarks(plan.source, plan.target)
        case .retargetSchedules:
            try deps.retargetSchedules(
                plan.source, plan.target, Set(plan.keepTargetExcludedInSchedules))
        case .rewritePolicy:
            await deps.rewritePolicy(
                plan.source, plan.target, plan.keepTargetExcludedInPolicy)
        case .removeSourcePin:
            // App state, not workspace data: the files a merge removes outright. Both are keyed
            // by the source's name, which no longer names a workspace.
            if let pin = SharedConfigPin.storeURL(
                workspace: plan.source, appSupport: deps.appSupport), exists(pin) {
                try FileManager.default.removeItem(at: pin)
            }
            try deps.forgetTiming(plan.source)
        case .moveSource:
            let destination = merged.appendingPathComponent("workspace", isDirectory: true)
            if exists(destination), !exists(sourceWS) { return }
            guard !exists(destination) else {
                throw StepError("the merged folder already holds a workspace")
            }
            try prepareParent(of: destination)
            try requireNoLinkedAncestor(sourceWS)
            guard !FileManager.isLink(sourceWS) else {
                throw StepError("\(shown(sourceWS)) is a link")
            }
            // Moved while still claimed; this Mac's claim then leaves the merged folder.
            try FileManager.default.moveItem(at: sourceWS, to: destination)
            let claimFile = (try? WorkspacePaths.confinedFolder(["automation"], under: destination))?
                .appendingPathComponent(SharedWorkspace.claimFilename)
            if let claimFile, isRegular(claimFile) {
                do { try FileManager.default.removeItem(at: claimFile) } catch {
                    AppLogger.event(.collect, .error,
                                    "merge claim not removed: \(error.englishDescription)")
                }
            }
        }
    }

    /// The target gained `target` after planning (a scheduled collect before Merge, or between
    /// a crash and Resume): R7 keeps the target's file and archives the source's, and a daily
    /// summary is filled as if both had held it when the plan was made.
    private static func copyFallback(
        _ step: WorkspaceMergePlan.Step, source: URL, target: URL, plan: WorkspaceMergePlan
    ) throws {
        let name = target.lastPathComponent
        if step.area == .summaries, CloudStorage.isCanonicalSummaryFilename(name) {
            func archived(_ side: String) -> URL {
                WorkspaceMergePlan.summaryArchive(
                    mergedFolder: plan.mergedFolder, side: side, name: name)
            }
            try fillSummary(source: source, target: target, targetArchive: archived("target"),
                            sourceArchive: archived("source"))
        } else {
            try place(source, at: try required(step.archive.map { URL(fileURLWithPath: $0) }))
        }
    }

    private static func fillSummary(
        source: URL, target: URL, targetArchive: URL, sourceArchive: URL
    ) throws {
        if !exists(targetArchive) { try place(target, at: targetArchive) }
        if !exists(sourceArchive) { try place(source, at: sourceArchive) }
        // From the two originals, so a second run writes the same file.
        func summary(_ url: URL) throws -> DailySummary {
            let workspaces = try root(for: url)
            let data: Data
            do {
                data = try BoundedFile.read(
                    url, limit: SummaryJSONParser.maxSummaryFileBytes, followSymlinks: false,
                    inside: workspaces)
            } catch { throw StepError(reason(of: error, reading: url)) }
            return try SummaryJSONParser.decode(data)
        }
        let filled = try summary(targetArchive).filling(from: summary(sourceArchive))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]  // as `writeSummaryFile`
        let data = try encoder.encode(filled)
        // The target is the original (first run) or this output (a rerun); anything else
        // changed after a crash and is not replaced unseen.
        guard isRegular(target), let current = hash(target) else {
            throw StepError(L("\(shown(target)) could not be read"))
        }
        guard current == hash(targetArchive)
                || current == SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
        else { throw StepError("\(shown(target)) changed since the merge began") }
        try requireNoLinkedAncestor(target)
        try AtomicInstall.write(data, to: target)
    }

    // MARK: - Config tail

    /// The target's `profiles.platform`, nil when it has none or the file does not read.
    /// Internal for tests: a linked workspace folder on shared storage reads as no file.
    static func platformSlot(of workspace: String) -> String? {
        guard let url = ProfileService.workspaceURL(for: workspace)?
            .appendingPathComponent("config.yaml"),
            (try? ConfigService.rejectLinkedWorkspaceFolder(url)) != nil,
            let text = try? ConfigLoader.readText(at: url, followSymlinks: false),
            let root = try? ConfigLoader.rawMapping(fromYAML: text),
            let slots = root["profiles"] as? [String: Any] else { return nil }
        return (slots["platform"] as? String)?.trimmingCharacters(in: .whitespaces)
    }

    /// `platform.compliance_benchmarks` from the source, when the target holds nothing there. A
    /// value the target holds in any other shape stays as typed, and so does a block with a line
    /// that was not read, since a list can be why it reads as empty.
    static func copyBenchmarks(_ source: String, _ target: String) throws {
        func log(_ message: String) {
            AppLogger.event(.collect, .notice, "merge: platform.compliance_benchmarks \(message)")
        }
        let from = try benchmarks(in: workspace(source))
        let into = try benchmarks(in: workspace(target))
        guard holdsNothing(into.value) else { return }
        if !from.read || (from.value?.sequence == nil && !holdsNothing(from.value)) {
            log("of \(ConfigSchema.displayText(source)) could not be read in full")
        }
        guard let list = from.value, list.sequence?.isEmpty == false else { return }
        guard into.read else {
            log("of \(ConfigSchema.displayText(target)) could not be read, so none was copied")
            return
        }
        do {
            let saved = try ConfigService.saveBlock(key: "platform", profile: target) { root in
                var block = root.value(for: "platform")?.mapping ?? .init(entries: [])
                block.set("compliance_benchmarks", value: list)
                root.set("platform", value: .mapping(block))
            }
            if let backup = saved.report.backupName {
                log("copied; the file as it was is at \(ConfigSchema.displayText(backup))")
            }
        } catch ConfigService.ConfigError.heldBlock(let held) {
            log("not copied. \(held.logText)")
        }
    }

    /// `platform.compliance_benchmarks` of the config.yaml in `folder`. Not `read` when a line
    /// of the block was not, or when `platform` holds something other than settings.
    private static func benchmarks(
        in folder: URL
    ) throws -> (value: YAMLCodec.YAMLValue?, read: Bool) {
        let url = folder.appendingPathComponent("config.yaml")
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, true) }
        try ConfigService.rejectLinkedWorkspaceFolder(url)
        // The list is copied into the target, so a link at the name is refused, not followed.
        let document = try YAMLCodec.decode(ConfigLoader.readText(at: url, followSymlinks: false))
        let block = document.root.mapping?.value(for: "platform") ?? .scalar(.null)
        return (block.mapping?.value(for: "compliance_benchmarks"),
                ConfigService.heldBlocks(["platform"], in: document).isEmpty
                    && !ConfigService.hasMisplacedLine(for: "platform", in: document))
    }

    private static func holdsNothing(_ value: YAMLCodec.YAMLValue?) -> Bool {
        value == nil || value == .scalar(.null) || value == .sequence([])
    }

    /// Whether a finished merge left the source's benchmarks out of a target that shows none:
    /// one of the two could not be read. The source's config.yaml is the archived one by then.
    static func leftBenchmarks(of plan: WorkspaceMergePlan) -> Bool {
        let archive = URL(fileURLWithPath: plan.mergedFolder, isDirectory: true)
            .appendingPathComponent("archive/config")
        guard (try? plan.requireConfined()) != nil,
              let from = try? benchmarks(in: archive),
              let folder = try? workspace(plan.target),
              let into = try? benchmarks(in: folder) else { return false }
        return holdsNothing(into.value) && !(from.read && holdsNothing(from.value))
    }

    // MARK: - Files

    private struct StepError: Error, LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static func workspace(_ name: String) throws -> URL {
        guard let url = ProfileService.workspaceURL(for: name) else {
            throw StepError("\(ConfigSchema.displayText(name)) is not a workspace name")
        }
        return url
    }

    private static func required(_ archive: URL?) throws -> URL {
        guard let archive else { throw StepError("the plan names no archive for this step") }
        return archive
    }

    private static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) || FileManager.isLink(url)
    }

    private static func isRegular(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func requireRegular(_ url: URL) throws {
        guard isRegular(url) else {
            throw StepError("\(shown(url)) is not a regular file")
        }
    }

    /// Both are regular files with the same SHA-256.
    private static func sameBytes(_ a: URL, _ b: URL) -> Bool {
        guard isRegular(a), isRegular(b), let digest = hash(a) else { return false }
        return digest == hash(b)
    }

    /// Copies `source` to `destination` when nothing is there; the same bytes there is done.
    /// Anything else at `destination` is never overwritten.
    private static func place(_ source: URL, at destination: URL) throws {
        try requireNoLinkedAncestor(source)
        try requireRegular(source)
        if exists(destination) {
            guard sameBytes(destination, source) else {
                throw StepError("\(shown(destination)) already holds other content")
            }
            return
        }
        try prepareParent(of: destination)
        let staged = AtomicInstall.stagedURL(for: destination)
        do {
            try copyFile(source, to: staged)
            try AtomicInstall.installExclusive(staged, at: destination)
        } catch {
            AtomicInstall.discard(staged)
            throw error
        }
    }

    /// The source's status file without the open attention items: `AttentionLog` reads the
    /// newest file's set, so a copied one would replace the target's. Nil when the file is not a
    /// JSON object (it is then left out); a refusal to read it ends the step.
    private static func strippedStatus(_ source: URL) throws -> Data? {
        try requireNoLinkedAncestor(source)
        try requireRegular(source)
        let workspaces = try root(for: source)
        let data: Data
        do {
            data = try BoundedFile.read(
                source, limit: BoundedFile.documentLimit, followSymlinks: false,
                inside: workspaces)
        } catch {
            throw StepError(reason(of: error, reading: source))
        }
        guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        object["attention"] = nil
        object["attention_at"] = nil
        return try JSONSerialization.checkedData(withJSONObject: object, options: [.sortedKeys])
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// `data` written to `destination` when nothing is there, like `place`.
    private static func place(_ data: Data, at destination: URL, mode: Int) throws {
        try prepareParent(of: destination)
        let staged = AtomicInstall.stagedURL(for: destination)
        do {
            try data.write(to: staged, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: staged.path)
            try AtomicInstall.installExclusive(staged, at: destination)
        } catch {
            AtomicInstall.discard(staged)
            throw error
        }
    }

    /// A copy of `source` staged beside `destination`, then installed: a link at the name is
    /// replaced, never written through.
    private static func install(_ source: URL, over destination: URL) throws {
        try requireNoLinkedAncestor(source)
        try requireRegular(source)
        if exists(destination) { try requireRegular(destination) }
        try prepareParent(of: destination)
        let staged = AtomicInstall.stagedURL(for: destination)
        do {
            try copyFile(source, to: staged)
            try AtomicInstall.install(staged, at: destination)
        } catch {
            AtomicInstall.discard(staged, after: error)
            throw error
        }
    }

    /// Runs once the checks on a file have passed and before it is opened to be copied; a test
    /// swaps the file or its folder here, and the open must still refuse the swap.
    @TaskLocal static var beforeCopy: @Sendable (URL) -> Void = { _ in }

    /// `BoundedFile.copy` of `source` to `staged`, a refusal turned into a step reason.
    private static func copyFile(_ source: URL, to staged: URL) throws {
        let workspaces = try root(for: source)
        beforeCopy(source)
        do { try BoundedFile.copy(from: source, to: staged, inside: workspaces) } catch {
            throw StepError(reason(of: error, reading: source))
        }
    }

    /// `url` as a refusal names it: the path from its workspace's folder, as
    /// `PlanError.hardLinked` does, because the same file name sits in both workspaces and in
    /// every kind folder. The last component when `url` is below no workspaces root; whole,
    /// since `displayText` would cut the file name off a long path.
    private static func shown(_ url: URL) -> String {
        ConfigSchema.fullDisplayText(
            WorkspaceMergePlan.pathBelowRoot(url) ?? url.lastPathComponent).text
    }

    /// Why a checked read or copy of `url` refused, naming the file by its path. A link refusal
    /// can come from a folder above the file (`openBelow` refuses a link at any level), so it
    /// speaks of the path.
    static func reason(of error: Error, reading url: URL) -> String {
        let name = shown(url)
        switch error {
        case BoundedFile.Failure.unreadable(ELOOP): return L("The path \(name) contains a link")
        case BoundedFile.Failure.unreadable(EMLINK): return L("\(name) has another hard link")
        case BoundedFile.Failure.notRegular: return L("\(name) is not a regular file")
        case BoundedFile.Failure.tooLarge: return L("\(name) is larger than the merge reads")
        case BoundedFile.Failure.unreadable(let code):
            return L("\(name) could not be read: \(String(cString: strerror(code)))")
        case BoundedFile.CopyFailure.changedWhileCopying:
            return L("\(name) changed while it was being copied")
        case BoundedFile.CopyFailure.cannotWrite(let code):
            return L("a copy of \(name) could not be written: \(String(cString: strerror(code)))")
        default: return "\(name) \(error.englishDescription)"
        }
    }

    /// What a merge that an older build planned ended with. That build copied each backup folder
    /// into the target (a `copyFolder` step); this one leaves them in the moved source folder.
    struct OlderBackups: Equatable, Sendable {
        /// Listed folders the target now holds: copied by the older build, or its own.
        var held = 0
        /// Listed folders that stayed in the moved source folder.
        var left = 0
        /// Listed folders that are in neither place: removed from the moved folder since, or
        /// never there.
        var missing = 0
        /// Hidden half-copies (`.<name>.tmp-<uuid>`) a crash left in the target's backups folder.
        var halfCopies = 0
        /// Listed folders that could not be judged: a link or an unreadable folder on the way,
        /// or more hidden names than a sweep reads. Unknown, not none.
        var unchecked = 0
    }

    /// Nil only when the plan lists no backup folder (every plan this build writes). A folder
    /// the checks cannot judge is counted in `unchecked`, so the sheet does not read its absence
    /// from the counts as none.
    static func olderBackups(of plan: WorkspaceMergePlan) -> OlderBackups? {
        let steps = plan.steps.filter { $0.action == .copyFolder }
        guard !steps.isEmpty else { return nil }
        guard (try? plan.requireConfined()) != nil else {
            return OlderBackups(unchecked: steps.count)
        }
        var note = OlderBackups()
        for step in steps {
            let target = URL(fileURLWithPath: step.target)
            guard belowWorkspace(step.target, of: plan.target) != nil,
                  (try? requireNoLinkedAncestor(target)) != nil,
                  let staged = AtomicInstall.stagedFolders(for: target) else {
                note.unchecked += 1
                continue
            }
            // The listing worked, so the half-copies are counted whatever the folder itself is.
            note.halfCopies += staged.count
            switch entry(at: target) {
            case .folder:
                note.held += 1
            case .unknown:
                note.unchecked += 1
            case .absent, .other:
                // Not held: it stayed in the moved folder only if it is still there.
                switch movedEntry(of: step, in: plan) {
                case .folder: note.left += 1
                case .absent: note.missing += 1
                case .other, .unknown: note.unchecked += 1
                }
            }
        }
        return note
    }

    private enum Entry { case folder, other, absent, unknown }

    /// The components of `path` below `workspace`'s folder, nil when it is not an absolute path
    /// inside that folder or is the folder itself. A plan's workspace folders are written with
    /// the links of the workspaces root resolved and its merged folder is not, so the path is
    /// read below whichever form of the root it uses.
    private static func belowWorkspace(_ path: String, of workspace: String) -> [Substring]? {
        guard path.hasPrefix("/"), let folder = ProfileService.workspaceURL(for: workspace),
              let below = WorkspaceMergePlan.pathBelowRoot(URL(fileURLWithPath: path))
        else { return nil }
        let parts = below.split(separator: "/")
        return parts.count > 1 && parts[0] == folder.lastPathComponent
            ? Array(parts.dropFirst()) : nil
    }

    /// What `url` is, looked at without following a link at its last name.
    private static func entry(at url: URL) -> Entry {
        var info = stat()
        if lstat(url.path, &info) == 0 {
            return (info.st_mode & S_IFMT) == S_IFDIR ? .folder : .other
        }
        return errno == ENOENT ? .absent : .unknown
    }

    /// What is at `step`'s source once the merge moved the source workspace into the merged
    /// folder: unknown where the step's path is not under that workspace or a link sits on
    /// the way.
    private static func movedEntry(
        of step: WorkspaceMergePlan.Step, in plan: WorkspaceMergePlan
    ) -> Entry {
        guard let parts = belowWorkspace(step.source, of: plan.source) else { return .unknown }
        let moved = URL(fileURLWithPath: plan.mergedFolder, isDirectory: true)
            .appendingPathComponent("workspace", isDirectory: true)
            .appendingPathComponent(parts.joined(separator: "/"))
        guard (try? requireNoLinkedAncestor(moved)) != nil else { return .unknown }
        return entry(at: moved)
    }

    /// The workspaces root in the form `url` is written in, for `inside:`.
    private static func root(for url: URL) throws -> URL {
        guard let root = WorkspaceMergePlan.workspacesRoot(containing: url) else {
            throw StepError(L("\(shown(url)) is not in the workspaces folder"))
        }
        return root
    }

    /// SHA-256 of the regular file at `url`, read below the workspaces root; nil when it is
    /// unreadable or refused (a link below the root, a second hard link, not a regular file).
    private static func hash(_ url: URL) -> String? {
        WorkspaceMergePlan.workspacesRoot(containing: url)
            .flatMap { BoundedFile.fingerprint(url, inside: $0)?.sha256 }
    }

    private static func prepareParent(of url: URL) throws {
        try requireNoLinkedAncestor(url)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }

    /// Refuses a link on the way to `url`, checked up to the workspaces root or the home folder
    /// (both may be links themselves: a synced root, `/var` in tests), so no write goes through
    /// a folder a peer swapped for a link after the plan was made.
    static func requireNoLinkedAncestor(_ url: URL) throws {
        let workspaces = ProfileService.workspacesRoot()
        let home = FileManager.default.homeDirectoryForCurrentUser
        let stops = Set([workspaces, home].flatMap {
            [$0.standardizedFileURL.path, $0.resolvingSymlinksInPath().standardizedFileURL.path]
        } + ["/"])
        var current = url.deletingLastPathComponent().standardizedFileURL
        while !stops.contains(current.path) {
            if FileManager.isLink(current) {
                throw StepError("\(shown(current)) is a link")
            }
            current = current.deletingLastPathComponent()
        }
    }
}
