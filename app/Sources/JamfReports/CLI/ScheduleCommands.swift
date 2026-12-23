import ArgumentParser
import Foundation

/// `jamf-reports schedules` — list, add, remove, or run hand-built schedules
/// stored in `ScheduleStore`. Managed schedules (from Automation) are not
/// stored records and are not editable here.
struct Schedules: AsyncParsableCommand {
    /// The stored schedules, or the command stops with the reason: a file that cannot be read
    /// must not read as "no schedules" and a label that is not there.
    static func storedRecords() -> [ScheduleRecord] {
        do { return try ScheduleStore().read() } catch { CLIRun.fail(error.englishDescription) }
    }

    /// A store write that fails stops the command with the error in English (and its domain and
    /// code for Foundation's own, which the Mac's language words): the same line as a failed read.
    /// The result is the copy of an invalid `schedules.json` the write made.
    static func writing(_ write: () throws -> URL?) -> URL? {
        do { return try write() } catch { CLIRun.fail(error.englishDescription) }
    }

    /// A write that copied an invalid `schedules.json` aside says so, with the copy's name.
    static func reportSetAside(_ aside: URL?) {
        guard let aside else { return }
        CLIRun.write("[warn] \(ScheduleStore.setAsideNotice(aside))\n", to: .standardError)
    }

    static let configuration = CommandConfiguration(
        abstract: "List, add, remove, or run hand-built schedules "
            + "(managed ones come from Automation).",
        subcommands: [List.self, Add.self, Remove.self, Run.self]
    )

    struct List: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List stored schedules.")
        func run() async throws {
            defer { TickerWakeCheck.report() }
            let records = Schedules.storedRecords()
            if records.isEmpty { print("no hand-built schedules"); return }
            let discovered = records.contains(where: \.allWorkspaces)
                ? ProfileService.discoverLocal() : []
            let lines = Self.lines(
                for: records, splitDay: TickState.load().splitDay,
                workspaces: { r in
                    r.allWorkspaces
                        ? ProfileService.runnableWorkspaces(
                            discovered, excluding: Set(r.excludedWorkspaces)).map(\.name)
                        : [r.workspace]
                },
                runs: { RunHistoryService.newestFinishedRuns(profile: $0) })
            lines.forEach { print($0) }
        }

        /// One row per record. A record's status is the worst of its workspaces', so an
        /// all-profiles schedule does not read as OK while one workspace's last run failed.
        static func lines(
            for records: [ScheduleRecord], splitDay: [String: SplitDay],
            workspaces: (ScheduleRecord) -> [String],
            runs: (String) -> [String: RunHistoryService.RunSummary]
        ) -> [String] {
            var runsByWorkspace: [String: [String: RunHistoryService.RunSummary]] = [:]
            return records.map { r in
                // An all-profiles record with nothing runnable falls back to its stored name.
                let runnable = workspaces(r)
                let names = runnable.isEmpty ? [r.workspace] : runnable
                let statuses = names.compactMap { workspace -> Schedule.LastStatus? in
                    let known = runsByWorkspace[workspace] ?? runs(workspace)
                    runsByWorkspace[workspace] = known
                    // The GUI's rule (In progress on an open split day), not a second one.
                    let status = WorkspaceStore.withLastRuns(
                        [r.toSchedule()], known, splitDay: splitDay, workspace: workspace)
                        .first?.lastStatus
                    return known[r.label] != nil || status == .inProgress ? status : nil
                }
                return line(for: r, status: statuses.max { severity($0) < severity($1) })
            }
        }

        private static func severity(_ status: Schedule.LastStatus) -> Int {
            switch status {
            case .fail: 4
            case .partial: 3
            case .warn: 2
            case .inProgress: 1
            case .ok: 0
            }
        }

        /// One row: label, target, mode, cadence, the last run's status (English, `-` with no
        /// finished run), and a disabled flag. An all-profiles record shows the worst status across
        /// its runnable workspaces.
        static func line(for r: ScheduleRecord, status: Schedule.LastStatus?) -> String {
            let target = r.allWorkspaces ? "all-profiles" : r.workspace
            let flag = r.enabled ? "" : " (disabled)"
            let state = status.map { $0 == .inProgress ? "IN-PROGRESS" : $0.rawValue.uppercased() } ?? "-"
            return "\(r.label)\t\(target)\t\(effectiveMode(of: r))\t\(r.schedule)\t\(state)\(flag)"
        }

        /// The mode a run uses: a pre-2.11 csv-assisted record runs as jamf-cli-full. An
        /// unknown future mode prints as stored.
        static func effectiveMode(of record: ScheduleRecord) -> String {
            guard let mode = Schedule.RunMode(stored: record.mode) else { return record.mode }
            return record.mode == Schedule.RunMode.retiredCSVAssistedRaw
                ? "\(mode.rawValue) (was \(record.mode))" : mode.rawValue
        }
    }

    struct Add: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Add or replace a schedule.")
        @Option(help: "Display name; the label slug derives from it.") var name: String
        @Option(help: "Workspace profile slug (the base profile when --all-profiles).")
        var profile: String
        @Flag(help: "Run for every local profile.") var allProfiles = false
        @Option(help: "Comma-separated profiles to skip (--all-profiles); %2C is ',', %25 is '%'.")
        var exclude: String?
        @Option(help: "snapshot-only | jamf-cli-only | jamf-cli-full | backup")
        var mode: String
        @Option(help: "Cadence: 'Daily 06:20', 'Mon 07:00', 'Weekdays 09:00', 'Day 15 06:20'.")
        var cadence: String
        @Option(help: "Comma-separated collect tiers (refresh,inventory,scan).") var tiers: String?
        @Flag(help: "Store disabled.") var disabled = false

        struct Invalid: Error, CustomStringConvertible { let description: String }

        static func record(
            name: String, profile: String, allProfiles: Bool, exclude: String?,
            mode: String, cadence: String, tiers: String?, disabled: Bool
        ) throws -> ScheduleRecord {
            // Before the product pre-check below reads config.yaml: a case variant's would be
            // another spelling's.
            if let refusal = CLIRun.profileRefusal(profile) {
                throw Invalid(description: refusal)
            }
            guard mode != Schedule.RunMode.retiredCSVAssistedRaw else {
                throw Invalid(description: "csv-assisted mode was retired in 2.11; use jamf-cli-full")
            }
            guard let runMode = Schedule.RunMode(rawValue: mode) else {
                throw Invalid(description: "unknown mode '\(mode)'")
            }
            _ = try LaunchAgentWriter.calendarIntervals(for: cadence)
            if !allProfiles, let refusal = ProfileService.connectedProfileRefusal(of: profile) {
                throw Invalid(description: refusal)
            }
            // A schedule for a base profile of another product would only ever be skipped.
            if !allProfiles, runMode != .jamfCLIOnly {
                let config: ReportConfig?
                do { config = try routingConfig(profile: profile) } catch {
                    throw Invalid(
                        description: CLIRun.undecodableConfigRefusal(error, profile: profile))
                }
                // A School workspace has nothing for `pro backup`; with Protect it backs up
                // Protect alone.
                let refusal = runMode == .backup
                    ? CollectRouter.backupRefusal(profile: profile, config: config)
                    : CollectRouter.runRefusal(
                        profile: profile, operation: "A \(runMode.rawValue) schedule",
                        config: config, beforeWorkspaceSetup: true)
                if let refusal { throw Invalid(description: refusal) }
            }
            // A list that names no tier stores none, as `--scheduled-run --tiers` reads it: the
            // schedule's mode then picks its tiers.
            let tierSet: Set<CollectionTier>? = try tiers.map(CLIRun.tierTokens)
                .flatMap { $0.isEmpty ? nil : $0 }
            let excluded = exclude?.split(separator: ",")
                .map(ProfileName.name(fromListElement:)).filter { !$0.isEmpty }
            let schedule = Schedule(
                name: name, profile: profile, schedule: cadence, cadence: "custom", mode: runMode,
                next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: !disabled,
                multiTarget: allProfiles ? MultiTarget(scope: .all, sequential: true) : nil,
                tiers: tierSet, excludedProfiles: allProfiles ? excluded : nil)
            guard let record = ScheduleRecord(schedule: schedule) else {
                throw Invalid(description: "'\(name)' does not make a valid, non-managed label")
            }
            return record
        }

        func run() async throws {
            let record: ScheduleRecord
            do {
                record = try Self.record(
                    name: name, profile: profile, allProfiles: allProfiles, exclude: exclude,
                    mode: mode, cadence: cadence, tiers: tiers, disabled: disabled)
            } catch let usage as ValidationError {
                // An unknown tier is usage, exit 64, as with `collect --tiers`; every other
                // refusal is exit 1.
                throw usage
            } catch { CLIRun.fail("\(error)") }
            let aside = Schedules.writing { try ScheduleStore().upsert(record) }
            // The launch-time bootstrap ran before this record existed, so on
            // a zero-schedule host the ticker isn't registered yet; this call
            // is idempotent and picks it up now instead of the next launch.
            JamfReportsCLI.bootstrapTicker()
            print("saved \(record.label)")
            Schedules.reportSetAside(aside)
            let status = LoginItemsCall.run { SMAppServiceRegistrar().status }
            CLIRun.write(
                (status.map(Self.statusLine) ?? "[warn] the background item did not answer")
                    + "\n", to: .standardError)
        }

        /// A wake is expected only from a registered, approved item.
        static func statusLine(_ status: TickerStatus) -> String {
            "[info] background item: \(status.rawValue)"
                + (status.isRunning ? "; first wake expected within 5 minutes" : "")
        }
    }

    struct Remove: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove a schedule by label.")
        @Argument(help: "Full label as printed by `schedules list`.") var label: String
        func run() async throws {
            guard Schedules.storedRecords().contains(where: { $0.label == label }) else {
                CLIRun.fail("no schedule with label '\(label)'")
            }
            let aside = Schedules.writing { try ScheduleStore().remove(label: label) }
            print("removed \(label)")
            Schedules.reportSetAside(aside)
        }
    }

    struct Run: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Run a schedule now and wait.")
        @Argument(help: "Full label (hand-built or managed).") var label: String
        func run() async throws {
            // Reject an unknown label here rather than spawning a tick that
            // would silently find nothing due and exit 0 — a typo must read as
            // a typo, not as a successful run.
            // An unreadable store would read as "no such label"; say why instead. A managed
            // schedule is not in the store, and the tick runs it either way.
            if !ManagedAutomation.owns(label) { _ = Schedules.storedRecords() }
            let profiles = ProfileService.discoverLocal()
            let baseProfile = ManagedAutomation.managedBaseProfile(
                profiles: profiles, policy: AutomationPolicy.current())
            let schedule = WorkspaceStore.loadSchedules(baseProfile: baseProfile)
                .first { $0.launchAgentLabel == label }
            guard let schedule else { CLIRun.fail("no schedule with label '\(label)'") }
            // The child exits with the label's outcome code (`runDue`).
            let code = await TickRunner.spawnNow(
                label: label, wait: true, onLine: CLIRun.printLogLine)
            try Self.end(code: code, label: label, mode: schedule.mode)
        }

        /// The child's code as this command's: 75 queued, 7 partial, any other non-zero failed.
        static func end(code: Int32, label: String, mode: Schedule.RunMode) throws {
            if code == TickRunner.queuedExitCode {
                print("queued — another run is in progress; it runs on the next wake")
                throw ExitCode(code)
            }
            if code == RunOutcome.partial.exitCode(passthrough: 0) {
                CLIRun.write(partialLine(label: label, mode: mode) + "\n", to: .standardError)
                throw ExitCode(code)
            }
            if code != 0 { CLIRun.fail("schedule exited \(code)", code: code) }
        }

        /// A backup's 7 is also jamf-cli's own partial export, which is recorded failed (Q5).
        static func partialLine(label: String, mode: Schedule.RunMode) -> String {
            guard mode == .backup else {
                return "[partial] schedule '\(label)' finished partial; its Run History names "
                    + "what is missing"
            }
            return "[partial] schedule '\(label)' exited 7: Jamf Protect fell short beside a "
                + "Jamf Pro backup, or jamf-cli's export was partial (failed); its Run History "
                + "says which"
        }
    }
}
