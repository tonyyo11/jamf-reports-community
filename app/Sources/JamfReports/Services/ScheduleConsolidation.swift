import Foundation

/// Detects imported hand-built LaunchAgent plists that are still loaded by
/// launchd after the schedule has moved into the `ScheduleStore` — either
/// runs twice per fire (launchd's own trigger AND the tick), until the
/// operator retires the old plist.
///
/// Pure and side-effect-free: the UI passes what `LaunchAgentService`
/// discovers on disk plus the store's own labels; removal is a separate,
/// explicitly-confirmed step. A reserved managed label is NEVER a candidate —
/// those are owned by `ManagedAutomation` and the first launch already
/// removed them.
enum ScheduleConsolidation {

    /// An imported plist that is still loaded by launchd.
    struct Candidate: Identifiable, Sendable, Equatable {
        let label: String
        let displayName: String
        let mode: Schedule.RunMode
        /// Human label of what now runs this schedule.
        let coveredBy: String
        var id: String { label }
    }

    /// Labels whose `<label>.plist` runs at the times the app's record does. Retiring any other
    /// would change when that schedule runs, so it is left to Config Doctor.
    static func reproducedLabels(_ records: [ScheduleRecord], agentsDir: URL) -> Set<String> {
        Set(records.filter { record in
            guard LaunchAgentWriter.isValidLabel(record.label),
                  let bytes = try? BoundedFile.read(
                      agentsDir.appendingPathComponent("\(record.label).plist"),
                      limit: BoundedFile.documentLimit, followSymlinks: false, inside: agentsDir)
            else { return false }
            return reproduces(bytes, records: records)
        }.map(\.label))
    }

    /// Whether the app runs this plist's schedule at the plist's times. A schedule that is off
    /// is not run at all, so its file is all that runs it.
    static func reproduces(_ plist: Data, records: [ScheduleRecord]) -> Bool {
        let dict = try? PropertyListSerialization.propertyList(from: plist, format: nil)
        let label = (dict as? [String: Any])?["Label"] as? String
        return records.contains {
            $0.label == label && $0.enabled && LegacyResidueCleanup.runsAt($0.schedule, plist)
        }
    }

    /// Imported hand-built plists that are still loaded by launchd. Until the
    /// operator retires them, each fires twice: once from launchd, once from
    /// the tick. Managed plists never appear here — the first launch removed them.
    static func stillLoaded(
        installed: [Schedule], storeLabels: Set<String>, fileNames: Set<String>
    ) -> [Candidate] {
        installed.compactMap { s in
            // The retire reads `<label>.plist` only; another file name is left to Config Doctor.
            guard let label = s.launchAgentLabel, storeLabels.contains(label),
                  !ManagedAutomation.owns(label), fileNames.contains("\(label).plist")
            else { return nil }
            return Candidate(label: label, displayName: s.name, mode: s.mode,
                             coveredBy: "the JamfReports background item")
        }
    }

    struct RetireBlocked: LocalizedError {
        let errorDescription: String?
    }

    /// Why Retire is not offered, nil when it is: with the background item not enabled, the old
    /// files may be all that runs these schedules.
    static func retireBlockedReason(_ status: TickerStatus) -> String? {
        status.isRunning ? nil
            : L("To retire these old schedule files, first turn the app's background item on under Login Items › Allow in the Background.")
    }

    /// Asked again as each file's turn comes, since neither the editor nor Login Items takes the
    /// tick lock: the file, its record and the background item. A schedule list that cannot be
    /// read at the start removes nothing and says why; one that fails later keeps the files left.
    static func removeReproduced(
        _ labels: [String], store: ScheduleStore = ScheduleStore(),
        in agents: URL = LaunchAgentService.agentsDir,
        archiveDir: URL = LaunchAgentService.archivedAgentsDir(),
        itemStatus: () -> TickerStatus = {
            LoginItemsCall.run { SMAppServiceRegistrar().status } ?? .unavailable
        },
        bootout: LaunchAgentService.LaunchctlCall = { LaunchAgentService.launchctl("bootout", $0) },
        loadedState: LaunchAgentService.LaunchctlCall = {
            LaunchAgentService.launchctl("print", $0)
        }
    ) throws -> LaunchAgentService.ConsolidationRemovalResult {
        // Asked here too: the item can be turned off after the card listed the files.
        if let reason = retireBlockedReason(itemStatus()) {
            throw RetireBlocked(errorDescription: reason)
        }
        _ = try store.read()
        return LaunchAgentService.archiveAndRemove(
            labels: labels, in: agents, archiveDir: archiveDir, bootout: bootout,
            loadedState: loadedState,
            accept: { plist in
                // A list that turned unreadable keeps the file.
                guard itemStatus().isRunning, let now = store.readLogged() else { return false }
                return reproduces(plist, records: now)
            })
    }

    /// The card's Retire: `remove` under a tick-lock hold of its own, so no job is booted out
    /// while a collect, a report or a scheduled run holds the lock (refused instead).
    static func retire(
        _ labels: [String],
        remove: @escaping @Sendable ([String]) throws -> LaunchAgentService.ConsolidationRemovalResult
            = { try removeReproduced($0) }
    ) async throws -> LaunchAgentService.ConsolidationRemovalResult {
        try await CLIBridge.holdingTickLock(purpose: .retire) {
            try await Task.detached { try remove(labels) }.value
        }
    }
}
