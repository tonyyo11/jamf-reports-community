import Foundation

/// Whether a backup includes Jamf Pro on storage other Macs reach. `pro backup` writes
/// configuration that can hold secrets (LDAP, SMTP and API-client settings, scripts with
/// embedded values), so on a sync provider, a network volume or a shared workspace the operator
/// decides once per workspace (`backup.pro_on_synced_storage`), as for Jamf Protect. Local
/// storage is unchanged and needs no key.
enum ProBackup {
    /// `backup.pro_on_synced_storage` as this Mac may use it.
    enum Setting: Sendable, Equatable {
        /// Absent: the operator has not chosen.
        case notChosen
        /// false (or anything the app could not read as a boolean): the operator's no.
        case declined
        case allowed
        /// true in config.yaml, but not confirmed on this Mac yet (`SharedConfigPin`).
        case awaitingConfirmation
        /// config.yaml cannot be read, so the choice is unknown and Jamf Pro is skipped.
        case configUnreadable
    }

    /// config.yaml as the backup and the Backups screen both read it: the one reader. A file
    /// that exists but does not decode has a `failure` (redacted) and no config.
    struct ConfigRead: Sendable {
        let config: ReportConfig?
        let failure: String?
    }

    static func readConfig(profile: String) -> ConfigRead {
        guard let workspace = ProfileService.workspaceURL(for: profile) else {
            return ConfigRead(config: nil, failure: nil)
        }
        do {
            return ConfigRead(
                config: try ConfigLoader.loadIfPresent(
                    from: workspace.appendingPathComponent("config.yaml")),
                failure: nil)
        } catch {
            return ConfigRead(
                config: nil, failure: LogRedactor.redact(ConfigLoader.unreadableText(for: error)))
        }
    }

    /// Why a skipped Jamf Pro part is skipped, which decides what the run says about it.
    enum SkipKind: Sendable, Equatable {
        /// The operator said no: a decision, so the run is not Partial and nothing needs
        /// attention.
        case declined
        /// Not chosen yet: Partial, with a Needs-attention item.
        case asking
        /// The operator wants it but this Mac has not confirmed it: Partial.
        case awaitingConfirmation
        /// config.yaml cannot be read, so there is no choice to follow: not a decision, so
        /// Partial with a Needs-attention item that names the file, until it reads again.
        case unreadable

        var makesRunPartial: Bool {
            switch self {
            case .declined: false
            case .asking, .awaitingConfirmation, .unreadable: true
            }
        }

        /// The fixed English a webhook card carries for a held Jamf Pro part, nil for the
        /// operator's no. Never a path, a workspace name or the decode error.
        var cardText: String? {
            switch self {
            case .declined: nil
            case .asking: "Held back: no choice made yet"
            case .awaitingConfirmation: "Held back: waiting for confirmation on this Mac"
            case .unreadable: "Held back: config.yaml could not be read"
            }
        }
    }

    enum Plan: Equatable {
        /// Local storage: back up as always.
        case run
        /// The operator opted in: back up, and log it.
        case runOnSyncedStorage(place: String)
        /// No choice yet, but scheduled backups already ran here: keep going for a few runs
        /// while the operator is asked, so an upgrade never stops them silently.
        case runWhileAsking(place: String, runsLeft: Int)
        case skip(reason: String, kind: SkipKind)
    }

    /// `place` is `BackupMaintenance.sharedStorageDescription`; nil means local storage.
    /// `decodeFailure` is set when config.yaml cannot be read: the choice is then unknown, and
    /// unknown never sends Jamf Pro configuration to shared storage. `scheduleListUnreadable`
    /// is asked only when the workspace's backup history could have decided: an unreadable
    /// schedule list reads as no history, and the skip then says so.
    static func plan(
        setting: Setting,
        place: String?,
        decodeFailure: String? = nil,
        hasScheduledHistory: () -> Bool,
        scheduleListUnreadable: () -> Bool = { false },
        graceRunsUsed: () -> Int
    ) -> Plan {
        guard let place else { return .run }
        switch decodeFailure == nil ? setting : .configUnreadable {
        case .configUnreadable:
            // Fixed text: the decode error carries a path, so it goes in the log line only.
            return .skip(
                reason: "this workspace is \(place), and config.yaml could not be read, so the "
                    + "Jamf Pro backup choice is unknown",
                kind: .unreadable)
        case .allowed:
            return .runOnSyncedStorage(place: place)
        case .declined:
            return .skip(reason: syncedStorageReason(place: place), kind: .declined)
        case .awaitingConfirmation:
            return .skip(
                reason: "\(SharedConfigPin.Key.proBackupOnSyncedStorage.rawValue) is on in config.yaml and waiting for confirmation on this Mac (Config Doctor)",
                kind: .awaitingConfirmation)
        case .notChosen:
            let left = BackupMaintenance.graceRunsBeforeAsking - graceRunsUsed()
            if left > 0 {
                if hasScheduledHistory() {
                    return .runWhileAsking(place: place, runsLeft: left)
                }
                // Held either way: nothing goes to shared storage on a guess. The line says
                // why, since the choice asked for is not what would have let this run.
                if scheduleListUnreadable() {
                    return .skip(
                        reason: "schedules.json could not be read, so the backups that ran on "
                            + "this Mac are not known; " + syncedStorageReason(place: place),
                        kind: .asking)
                }
            }
            return .skip(reason: syncedStorageReason(place: place), kind: .asking)
        }
    }

    /// The concern and how to allow it; the organization's storage policy decides, not the app.
    static func syncedStorageReason(place: String) -> String {
        "this workspace is \(place), and a Jamf Pro backup contains LDAP, SMTP and API-client configuration and scripts that can hold secrets. From jamf-cli 1.40 it also holds the action log, with names. If your organization's storage policy allows it, turn on Jamf Pro backups for this folder in Backups (\(SharedConfigPin.Key.proBackupOnSyncedStorage.rawValue))"
    }

    /// The `[warn]` line for a skipped Jamf Pro part.
    static func skipLine(reason: String) -> String {
        "[warn] Jamf Pro not backed up: \(reason)"
    }

    /// The `[partial]` line that makes the run Partial (a skip is not a failure: no `[error]`,
    /// no failure record, and a skip is no failure a retry could fix).
    static func partialLine(for kind: SkipKind) -> String {
        kind == .unreadable
            ? "[partial] Jamf Pro configuration is not backed up; config.yaml could not be read"
            : "[partial] Jamf Pro configuration is not backed up; the choice is set in Backups"
    }

    /// The Needs-attention text while config.yaml cannot be read. Fixed: the error names a path,
    /// and stays in the log line.
    static let unreadableChoiceMessage =
        "Jamf Pro backups are held back: config.yaml could not be read, so the backup choice "
        + "is unknown. Repair the file, or run Config Doctor"

    static func choiceNeededMessage(place: String, runsLeft: Int?) -> String {
        // Short: the attention item cuts the sentence at `AttentionItem.maxMessageLength`.
        let tail = switch runsLeft ?? 0 {
        case ...0: "; Jamf Pro backups are stopped until it is made"
        case 1: "; 1 more backup runs first (scheduled or by command)"
        case let left: "; \(left) more backups run first (scheduled or by command)"
        }
        return "Jamf Pro backups on this workspace (\(place)) need a choice in Backups\(tail)"
    }

    /// Where a Jamf Pro workspace's backups sit on storage other Macs reach, and whether this
    /// Mac backs Jamf Pro up there. Nil when the storage is local or the profile is not Jamf
    /// Pro. Probes the volume, so call it off the main actor.
    struct SyncedStorageChoice: Sendable, Equatable {
        /// English, for logs and run reasons.
        let place: String
        let setting: Setting
        /// The place in the reader's language, for a sentence on screen.
        let screenPlace: String

        init(place: String, setting: Setting, screenPlace: String? = nil) {
            self.place = place
            self.setting = setting
            self.screenPlace = screenPlace ?? place
        }
    }

    /// What a backup of `profile` would do with Jamf Pro right now, read from the inputs the
    /// backup itself reads (`readConfig`, `syncedStorageChoice`, `plan`) and writing nothing: the
    /// skip, or nil when Jamf Pro would run, or the workspace holds none to back up. The Needs
    /// attention item cannot answer this (it clears for `.awaitingConfirmation`) and a backup's
    /// manifest cannot (it records the operator's no as skipped too, and is as old as its run).
    static func currentSkipKind(profile: String) -> SkipKind? {
        let read = readConfig(profile: profile)
        guard let choice = syncedStorageChoice(
                profile: profile, config: read.config, decodeFailure: read.failure,
                persist: false),
              case .skip(_, let kind) = plan(
                setting: choice.setting, place: choice.place, decodeFailure: read.failure,
                hasScheduledHistory: {
                    BackupMaintenance.hasScheduledJamfProBackup(profile: profile)
                },
                graceRunsUsed: { ProBackupGrace.used(profile: profile) })
        else { return nil }
        return kind
    }

    /// The "Jamf Pro backup" fact of the heartbeat and success cards: nil when nothing is held.
    static func cardValue(profile: String) -> String? {
        currentSkipKind(profile: profile)?.cardText
    }

    /// `persist` false reads the pins without writing a first or upgraded one, for a screen or
    /// card that only describes what a backup would do.
    static func syncedStorageChoice(
        profile: String, config: ReportConfig?, decodeFailure: String? = nil,
        appSupport: URL = AppSupport.directory(), persist: Bool = true
    ) -> SyncedStorageChoice? {
        let detected = ProfileProductType.detect(
            from: config, profile: profile, appSupport: appSupport)
        guard detected.type == .jamfPro,
              !EnvironmentProfiles.resolve(
                config: config, workspace: profile, appSupport: appSupport)
                .isConfirmedProtectOnly(
                    workspace: profile, appSupport: appSupport, persist: persist),
              let workspace = ProfileService.workspaceURL(for: profile),
              let place = BackupMaintenance.sharedStoragePlace(
                workspace.appendingPathComponent("backups", isDirectory: true),
                profile: profile, volumeIsLocal: CloudStorage.isOnLocalVolume,
                pinnedIsShared: true, appSupport: appSupport)
        else { return nil }
        return SyncedStorageChoice(
            place: place.log,
            setting: decodeFailure != nil ? .configUnreadable
                : SharedConfigPin.proBackupSetting(
                config?.backup?.proOnSyncedStorage, profile: profile, appSupport: appSupport,
                persist: persist),
            screenPlace: place.screen)
    }
}

/// How many scheduled Jamf Pro backups ran on this Mac while the choice was still open. Per
/// Mac, in Application Support, never in a workspace that other Macs write.
enum ProBackupGrace {
    /// Named by `WorkspaceID.pathComponent`; nil for a name that is no workspace ID.
    static func url(profile: String, appSupport: URL) -> URL? {
        WorkspaceID(profile).map {
            appSupport.appendingPathComponent("pro-backup-grace-\($0.pathComponent).json")
        }
    }

    /// Runs counted so far. An unreadable record reads as used up: failing toward a skip keeps
    /// secrets off shared storage, and keeping them there is the direction that cannot be undone.
    static func used(profile: String, appSupport: URL = AppSupport.directory()) -> Int {
        guard let url = url(profile: profile, appSupport: appSupport) else {
            return BackupMaintenance.graceRunsBeforeAsking
        }
        guard AtomicInstall.isEntry(url) else { return 0 }
        return min(stored(at: url)?.runs ?? BackupMaintenance.graceRunsBeforeAsking,
                   BackupMaintenance.graceRunsBeforeAsking)
    }

    /// The record as it stands: nil when there is none or it cannot be read. `run` names the run
    /// counted last, until its turn is given back or a choice closes the count.
    private static func stored(at url: URL) -> (runs: Int, run: String?)? {
        guard let data = try? BoundedFile.read(url, limit: 512, followSymlinks: false),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let runs = object["runs"] as? Int, runs >= 0
        else { return nil }
        return (runs, object["run"] as? String)
    }

    /// Uses up the grace: this Mac has seen an explicit value, so a peer deleting the key later
    /// cannot buy more runs. Best effort; the count read fails toward skipping anyway.
    static func exhaust(profile: String, appSupport: URL = AppSupport.directory()) {
        let all = BackupMaintenance.graceRunsBeforeAsking
        // The last run may still be going: its name comes off too, so it cannot take a turn back.
        guard let url = url(profile: profile, appSupport: appSupport),
              used(profile: profile, appSupport: appSupport) < all || stored(at: url)?.run != nil
        else { return }
        do { try save(all, run: nil, profile: profile, appSupport: appSupport) } catch {
            AppLogger.collect.warning("ProBackupGrace: could not record the explicit choice")
        }
    }

    /// Counts one run and returns the name `giveBack` takes. Throws when the count cannot be
    /// saved; the caller then skips.
    @discardableResult
    static func record(
        profile: String, appSupport: URL = AppSupport.directory()
    ) throws -> String {
        let run = UUID().uuidString
        try save(used(profile: profile, appSupport: appSupport) + 1, run: run, profile: profile,
                 appSupport: appSupport)
        return run
    }

    /// Takes back the count of a run that put nothing on the storage. False, with the record left
    /// as it is, unless `run` is still the last one counted: it may have become unreadable, been
    /// closed by a choice, or counted another run since.
    /// shortcut: the count can be off by one when two backups start in the same instant; add a
    /// lock if scheduled runs of one workspace ever overlap.
    static func giveBack(
        _ run: String, profile: String, appSupport: URL = AppSupport.directory()
    ) throws -> Bool {
        guard let url = url(profile: profile, appSupport: appSupport),
              let now = stored(at: url), now.run == run else { return false }
        try save(max(0, now.runs - 1), run: nil, profile: profile, appSupport: appSupport)
        return true
    }

    private static func save(
        _ runs: Int, run: String?, profile: String, appSupport: URL
    ) throws {
        guard let url = url(profile: profile, appSupport: appSupport) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        var record: [String: Any] = ["runs": runs]
        record["run"] = run
        let data = try JSONSerialization.checkedData(withJSONObject: record)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Scoped write of one backup choice, the Backups screen's switches:
/// `protect.backup_on_synced_storage` or `backup.pro_on_synced_storage`. Like
/// `NotifyConfigWriter` it rewrites only the block it names (a dropped comment is copied out
/// first) and confirms the value it wrote on this Mac, since the switch is the operator's act.
enum BackupChoiceConfigWriter {
    enum Choice: Sendable {
        case protect, pro

        var block: String { self == .protect ? "protect" : "backup" }
        var key: String {
            self == .protect ? "backup_on_synced_storage" : "pro_on_synced_storage"
        }
        var pinKey: SharedConfigPin.Key {
            self == .protect ? .protectBackupOnSyncedStorage : .proBackupOnSyncedStorage
        }
    }

    enum WriteError: Error, LocalizedError {
        case invalidProfile(String)

        var errorDescription: String? {
            switch self {
            case .invalidProfile(let profile): ProfileName.invalidMessage(profile)
            }
        }
    }

    static func apply(_ choice: Choice, on: Bool, to root: inout YAMLCodec.YAMLMapping) {
        var block = root.value(for: choice.block)?.mapping ?? .init(entries: [])
        block.set(choice.key, value: .scalar(.bool(on)))
        root.set(choice.block, value: .mapping(block))
    }

    @discardableResult
    static func save(
        _ choice: Choice, on: Bool, profile: String, appSupport: URL = AppSupport.directory()
    ) throws -> ConfigSaveReport {
        guard ProfileService.isValid(profile) else { throw WriteError.invalidProfile(profile) }
        let report = try ConfigService.saveBlock(key: choice.block, profile: profile) {
            apply(choice, on: on, to: &$0)
        }.report
        SharedConfigPin.confirmWritten(
            String(on), key: choice.pinKey, profile: profile, appSupport: appSupport)
        if let code = attentionSettled(by: choice, on: on) {
            // The next backup would clear it; the banner should not wait for that run.
            let log = AttentionLog(profile: profile, usesAppRecord: true)
            AttentionLog.$current.withValue(log) { AttentionLog.clear(code) }
            log.commit()
        }
        return report
    }

    /// The attention item a saved choice settles, as the next backup run would decide it: any
    /// Jamf Pro choice ends `proBackupChoiceNeeded`; Protect allowed ends `protectBackupSkipped`,
    /// while Protect declined is still not backed up, so its item stays.
    static func attentionSettled(by choice: Choice, on: Bool) -> AttentionCode? {
        switch choice {
        case .pro: .proBackupChoiceNeeded
        case .protect: on ? .protectBackupSkipped : nil
        }
    }
}
