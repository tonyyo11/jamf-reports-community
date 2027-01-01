import Foundation
import Observation

/// Which workspaces the Environment card offers to merge into the current one (R2, R4).
enum WorkspaceMergeCandidates {
    /// Workspaces that can merge into `target`: a folder, Jamf Pro, a Platform API profile, not
    /// `target`. Empty when `target` is itself a Platform API profile or a School workspace, or
    /// when its `platform` slot names a profile that is not one of these (remove it first).
    static func list(
        target: String, targetPlatformSlot: String?, profiles: [JamfCLIProfile],
        hasWorkspace: (String) -> Bool
    ) -> [String] {
        guard let own = profiles.first(where: { $0.name == target }),
              own.status != .error, own.product.canBeProWorkspace, own.auth != .platform
        else { return [] }
        let names = profiles.filter {
            $0.name != target && $0.status != .error && $0.product.canBeProWorkspace
                && $0.auth == .platform && hasWorkspace($0.name)
        }.map(\.name)
        guard let slot = targetPlatformSlot else { return names }
        return names.filter { $0 == slot }
    }
}

/// The merge sheet's state machine. Every effect is a dependency, so no test launches jamf-cli
/// or touches a workspace.
@MainActor
@Observable
final class WorkspaceMergeModel {
    enum Phase: Equatable {
        case choose
        case checking
        case refused(String)
        case ready(WorkspaceMergePlan)
        case running(done: Int, total: Int)
        case finished(mergedFolder: String)
        case failed(String)
    }

    struct Dependencies: Sendable {
        var hostVerdict: @Sendable (_ target: String, _ source: String) async
            -> PlatformHostCheck.Verdict
        var makePlan: @Sendable (_ source: String, _ target: String) async throws
            -> WorkspaceMergePlan
        var run: @Sendable (WorkspaceMergeJournal,
            @escaping @Sendable (Int, Int) -> Void) async throws -> Void
        /// The journal on disk now; a resume never trusts one read earlier.
        var pending: @Sendable (_ target: String) -> WorkspaceMergeJournal?
        /// What an older build's backup steps came to once the merge finished; nil for a plan
        /// with none, so a test with no folders needs no value.
        var olderBackups: @Sendable (WorkspaceMergePlan) -> WorkspaceMergeExecutor.OlderBackups? =
            { _ in nil }
        var leftBenchmarks: @Sendable (WorkspaceMergePlan) -> Bool = { _ in false }
        /// Whether `workspace`'s own settings keep account names.
        var keepsNames: @Sendable (_ workspace: String) -> Bool = { _ in false }

        /// `rewritePolicy` is the GUI's: it owns the stored `AutomationPolicy`.
        static func live(
            rewritePolicy: @escaping @Sendable (String, String, Bool) async -> Void
        ) -> Dependencies {
            Dependencies(
                hostVerdict: { target, source in
                    // jamf-cli blocks, so it runs off the main actor.
                    await Task.detached {
                        guard let binary = ExecutableLocator.locate("jamf-cli") else {
                            return PlatformHostCheck.Verdict.unknown
                        }
                        let urls = PlatformHostCheck.live(target, source, binary)
                        return PlatformHostCheck.verdict(
                            jamfProURL: urls.jamfPro, platformJamfProURL: urls.platform)
                    }.value
                },
                makePlan: { source, target in
                    try await Task.detached {
                        try WorkspaceMergePlan.make(source: source, target: target)
                    }.value
                },
                run: { journal, progress in
                    try await WorkspaceMergeExecutor.run(
                        journal, deps: .live(rewritePolicy: rewritePolicy), progress: progress)
                },
                pending: { WorkspaceMergeJournal.pending(target: $0) },
                olderBackups: { WorkspaceMergeExecutor.olderBackups(of: $0) },
                leftBenchmarks: { WorkspaceMergeExecutor.leftBenchmarks(of: $0) },
                keepsNames: {
                    SavedCopyFolders.keepsNames(
                        workspace: $0, root: ProfileService.workspacesRoot())
                })
        }
    }

    var phase: Phase = .choose
    /// Set with `.finished` when an older build's merge left backup folders to account for.
    var olderBackups: WorkspaceMergeExecutor.OlderBackups?
    /// Set with `.finished` when the source's benchmarks were not copied.
    var leftBenchmarks = false
    /// Set with `.ready` when the two workspaces differ on keeping account names.
    var namesNote: String?
    let target: String
    private let deps: Dependencies

    init(target: String, deps: Dependencies) {
        self.target = target
        self.deps = deps
    }

    /// True while the sheet must not close.
    var isBusy: Bool {
        switch phase {
        case .checking, .running: true
        default: false
        }
    }

    func choose(source: String) async {
        phase = .checking
        namesNote = nil
        switch await deps.hostVerdict(target, source) {
        case .same:
            break
        case .different(let jamfPro, let platform):
            phase = .refused(L("\(ConfigSchema.displayText(source)) reaches \(ConfigSchema.displayText(platform)), not this workspace's Jamf Pro (\(ConfigSchema.displayText(jamfPro))). Nothing was changed."))
            return
        case .unknown:
            phase = .refused(L("Could not confirm that \(ConfigSchema.displayText(source)) reaches the same Jamf Pro as \(ConfigSchema.displayText(target)). Nothing was changed. You can still add \(ConfigSchema.displayText(source)) as this workspace's Platform API profile from the Add sheet."))
            return
        }
        do {
            let plan = try await deps.makePlan(source, target)
            let keeps = deps.keepsNames, target = target
            let (sourceKeeps, targetKeeps) = await Task.detached {
                (keeps(source), keeps(target))
            }.value
            namesNote = Self.namesNote(
                source: source, sourceKeeps: sourceKeeps, targetKeeps: targetKeeps)
            phase = .ready(plan)
        } catch {
            phase = .refused(ConfigSchema.fullDisplayText(error.localizedDescription).text)
        }
    }

    /// What happens to account names, when only one of the two workspaces keeps them.
    static func namesNote(source: String, sourceKeeps: Bool, targetKeeps: Bool) -> String? {
        switch (sourceKeeps, targetKeeps) {
        case (true, false):
            L("""
                '\(ConfigSchema.displayText(source))' keeps account names, or may, \
                and this workspace does not. A later removal takes account names, contact \
                details and purchasing \
                details (on Macs, all but the PO date) out of the computer, mobile device, app \
                and profile status and enrollment snapshots and Device Lookup's saved copies \
                copied here, for good. The assigned user's username and email stay in the \
                computer and mobile device snapshots and in the lookups. The removal does not \
                change other copied files, such as other snapshots, reports, CSV files and run \
                logs. The moved source folder keeps the account names, contact details and \
                purchasing details.
                """)
        case (false, true):
            L("""
                This workspace keeps account names, or may, so names stay in what is \
                copied here and may stay in the moved source folder. Moving that folder to the \
                Trash later removes \
                the ones in it, for good once the Trash is emptied.
                """)
        default:
            nil
        }
    }

    func merge() async {
        guard case .ready(let plan) = phase else { return }
        await run(WorkspaceMergeJournal(plan: plan, done: 0))
    }

    func resume() async {
        phase = .checking
        let target = target, read = deps.pending
        guard let journal = await Task.detached(operation: { read(target) }).value else {
            phase = .failed(L("There is no unfinished merge to resume."))
            return
        }
        await run(journal)
    }

    private func run(_ journal: WorkspaceMergeJournal) async {
        let total = journal.plan.steps.count
        olderBackups = nil
        leftBenchmarks = false
        phase = .running(done: journal.done, total: total)
        do {
            try await deps.run(journal) { [weak self] done, total in
                Task { @MainActor in self?.progress(done, total) }
            }
            let plan = journal.plan, note = deps.olderBackups, left = deps.leftBenchmarks
            (olderBackups, leftBenchmarks) = await Task.detached { (note(plan), left(plan)) }.value
            phase = .finished(mergedFolder: plan.mergedFolder)
        } catch {
            let text = ConfigSchema.fullDisplayText(error.localizedDescription).text
            phase = Self.refusedBeforeWriting(error) ? .refused(text) : .failed(text)
        }
    }

    /// Refused before any step ran: there is no journal to resume, so the sheet must not
    /// offer Resume.
    static func refusedBeforeWriting(_ error: Error) -> Bool {
        if let bridge = error as? CLIBridgeError { return bridge.isCollectRefusal }
        switch error as? WorkspaceMergeExecutor.RunError {
        case .peerClaim, .pendingMerge, .unreadableJournal, .foreignJournal, .notStarted:
            return true
        default: return false
        }
    }

    private func progress(_ done: Int, _ total: Int) {
        // A late hop must not pull a finished or failed sheet back to running.
        if case .running = phase { phase = .running(done: done, total: total) }
    }
}
