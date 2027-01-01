import Foundation

extension ConfigDoctorService {

    /// One `.suggest` row on the Jamf Pro workspace whose Protect slot names a Protect (or
    /// Security Cloud) login that also has a workspace folder. 2.9.0 listed that login as a
    /// workspace, so a catch-up, a scheduled run or a click may have made a folder for it. The
    /// app reads nothing in it (the Protect data is in this workspace), and removes nothing.
    static func protectProfileFolderRows(
        profile: String,
        config: ReportConfig,
        discovered: () -> [JamfCLIProfile],
        folderExists: (String) -> Bool = { ProfileService.hasWorkspace($0) }
    ) -> [DoctorRow] {
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        guard let named = environment.protect, named != profile,
              // As the profile list asks, so a Protect-only workspace it keeps is not called unlisted.
              discovered().contains(where: {
                  $0.name == named && ProfileService.neverAWorkspace($0, confirmedOnly: false)
              }),
              folderExists(named) else { return [] }
        let shown = ConfigSchema.displayText(named)
        return [DoctorRow(
            id: "protect.profile_folder",
            severity: .suggest,
            title: L("The Jamf Protect login has a workspace folder it does not need"),
            detail: L("\(environment.protectKey) names '\(shown)', a Jamf Protect login. It is not a Jamf Pro workspace, so the app no longer lists or runs it, and its Protect data is collected into this workspace. A folder named for it under the workspace root, made by an earlier version, is not read."),
            hint: L("Remove the '\(ProfileName.pathComponent(named))' folder from the workspace root when you no longer need its history. The app never deletes it.")
        )]
    }

    /// `protectProfileFolderRows` for the live `config list`; it asks jamf-cli only for a
    /// workspace that names a Protect profile.
    static func protectProfileFolderRows(profile: String, config: ReportConfig) -> [DoctorRow] {
        protectProfileFolderRows(
            profile: profile, config: config,
            discovered: { ProfileService.discoverJamfCLIProfiles(scheduleCounts: [:]) })
    }

    /// One `.warn` row when the Protect slot names a login jamf-cli knows to be another product
    /// (a Jamf Pro or School profile, say): collect, backup and the dashboard skip Protect for it
    /// rather than send Protect commands to the wrong API. Nothing is asked when `resolved`
    /// cannot tell.
    static func protectProfileProductRows(
        config: ReportConfig,
        workspace: String,
        resolved: (String) -> ProfileAuthMethod.Resolved?
    ) -> [DoctorRow] {
        let environment = EnvironmentProfiles.resolve(config: config, workspace: workspace)
        guard let named = environment.protect, let auth = resolved(named),
              auth.protectRefusal(profile: named) != nil else { return [] }
        let product = auth.product
        let shown = ConfigSchema.displayText(named)
        let key = environment.protectKey
        return [DoctorRow(
            id: "protect.profile_product",
            severity: .warn,
            title: L("\(key) is not a Jamf Protect login"),
            detail: L("\(key) names '\(shown)', a \(product.displayName) profile. Protect commands would go to the wrong API, so Jamf Protect is not collected, backed up or added to the dashboard until it names a Jamf Protect login."),
            hint: environment.source == .profilesBlock
                ? L("Set profiles.protect to the profile `jamf-cli protect setup` created, or clear it.")
                : L("Set protect.profile to the profile `jamf-cli protect setup` created, or turn protect.enabled off.")
        )]
    }

    /// The same `.warn` row for `profiles.security_cloud` naming a login of another known product.
    static func securityCloudProfileProductRows(
        config: ReportConfig,
        workspace: String,
        resolved: (String) -> ProfileAuthMethod.Resolved?
    ) -> [DoctorRow] {
        guard let named = EnvironmentProfiles.resolve(config: config, workspace: workspace)
            .securityCloud,
              let auth = resolved(named),
              auth.securityCloudRefusal(profile: named) != nil else { return [] }
        let product = auth.product
        return [DoctorRow(
            id: "security_cloud.profile_product",
            severity: .warn,
            title: L("profiles.security_cloud is not a Jamf Security Cloud login"),
            detail: L("profiles.security_cloud names '\(ConfigSchema.displayText(named))', a \(product.displayName) profile. Security Cloud commands would go to the wrong API, so Jamf Security Cloud is not collected until it names a Jamf Security Cloud login."),
            hint: L("Set profiles.security_cloud to the profile `jamf-cli security setup` created, or clear it.")
        )]
    }

    /// `protectProfileProductRows` for the live `config list`; it asks jamf-cli only for a
    /// workspace that has Protect on.
    static func protectProfileProductRows(config: ReportConfig, workspace: String) -> [DoctorRow] {
        protectProfileProductRows(
            config: config, workspace: workspace,
            resolved: { ProfileAuthMethod.resolve(profile: $0) })
    }

    /// One `.suggest` row while backups leave Jamf Protect out because the workspace is on
    /// storage other Macs reach. Whether that storage may hold Protect's configuration is the
    /// organization's call, so this points at the setting rather than warns.
    static func protectSyncedBackupRows(
        _ choice: ProtectBackup.SyncedStorageChoice?
    ) -> [DoctorRow] {
        guard let choice, !choice.allowed else { return [] }
        let key = SharedConfigPin.Key.protectBackupOnSyncedStorage.rawValue
        return [DoctorRow(
            id: "protect.backup_synced_storage",
            severity: .suggest,
            title: L("Backups leave Jamf Protect out on this storage"),
            detail: L("This workspace is \(choice.screenPlace). A Protect backup contains action configurations with request headers and data-forwarding settings, so backups here hold Jamf Pro only."),
            hint: L("If your organization's storage and access policy allows it, turn on \"Back up Jamf Protect in this folder\" in Backups (\(key)).")
        )]
    }

    /// What the account-name pass (R1, R15) has done for the workspace, for `accountNameRows`.
    struct AccountNamePass: Equatable, Sendable {
        var setting: ConfigLoader.KeepAccountNamesSetting
        var record: ReportEngine.AccountNameReduceRecord?
        /// `AccountNameReduceGate` calls the workspace local, so the next collect runs the pass.
        var gateLocal: Bool
        /// A Mac below 2.12, or one whose version cannot be read, that collected here since the
        /// newest complete pass started.
        var olderPeer: String?
        /// Why another workspace holds the pass back, so it refuses; nil when none does.
        var heldBy: ReportEngine.AccountNameReduceVeto?
        /// The merged folders as they are now: which are ready, kept or waiting.
        var merged = SavedCopyFolders.Found()
        /// A merged or earlier folder the last finished removal has yet to check.
        var newFolder = false
    }

    /// The `snapshots.account_names` row: which applies to account names in new snapshots, and
    /// whether the pass that removes them from snapshots saved before 2.12 is done; a `.warn`
    /// when this Mac keeps them on storage other Macs reach. `configured` is what config.yaml
    /// says, `effective` what this Mac does after the pin (`SharedConfigPin`). Then the row for
    /// merged folders whose names are kept.
    static func accountNameRows(
        profile: String, configured: Bool, effective: Bool, pass: AccountNamePass,
        onSharedStorage: () -> Bool
    ) -> [DoctorRow] {
        accountNamePassRows(
            profile: profile, configured: configured, effective: effective, pass: pass,
            onSharedStorage: onSharedStorage) + keptMergedRows(pass.merged)
    }

    private static func accountNamePassRows(
        profile: String, configured: Bool, effective: Bool, pass: AccountNamePass,
        onSharedStorage: () -> Bool
    ) -> [DoctorRow] {
        let key = SharedConfigPin.Key.keepAccountNames.rawValue
        if effective {
            let earlier = L("Snapshots saved before 2.12 are not changed while it is true.")
            var rows = [DoctorRow(
                id: "snapshots.account_names", severity: .suggest,
                title: L("Names no report reads are kept in new snapshots"),
                detail: L("""
                    \(key) is true, so new snapshots hold the account names jamf-cli returns. \
                    \(earlier)
                    """)
                    + keptMergedSentences(pass, onSharedStorage: onSharedStorage),
                hint: L("Set it to false to remove them from new snapshots."))]
            if onSharedStorage() {
                rows.append(DoctorRow(
                    id: "snapshots.account_names_shared", severity: .warn,
                    title: L("Names no report reads are kept on shared storage"),
                    detail: L("This workspace's data folder is reachable by other Macs or a sync provider, and \(key) keeps account names in snapshots saved there."),
                    hint: L("Set \(key) to false unless your organization's storage policy allows it.")))
            }
            return rows
        }
        switch pass.setting {
        case .keep, .notBoolean:
            let waiting = configured && pass.setting == .keep
                ? L(" \(key) is true in config.yaml but not confirmed on this Mac, so names are still removed.")
                : ""
            let earlier = pass.setting == .keep
                ? L("The pass that removes them from snapshots saved before 2.12 is off while it is true.")
                : keepValueNotToldText()
            return [DoctorRow(
                id: "snapshots.account_names", severity: .suggest,
                title: L("Names no report reads are removed from new snapshots"),
                detail: L("""
                    New computer, mobile and enrollment snapshots leave out account names, \
                    FileVault users, real name, phone, position, room and the enrollment contact \
                    fields. The username and email under user and location stay (Offline \
                    Outreach reads them), as do the username columns of the patch and update \
                    failure reports.\(waiting) \(earlier)
                    """)
                    + keptMergedSentences(pass, onSharedStorage: onSharedStorage),
                hint: L("Set \(key) to true only if your own tools read those fields."))]
        case .absent, .notKept:
            break
        }
        if let veto = pass.heldBy {
            // No hint: the key the text names is the other workspace's.
            return [DoctorRow(
                id: "snapshots.account_names", severity: .suggest,
                title: L("Earlier snapshots may still hold account names"),
                detail: heldBackReason(veto), hint: nil,
                names: veto.workspace.map { [ConfigSchema.displayText($0)] } ?? [])]
        }
        let finished = pass.record?.finished == true
        // Files the pass can never use (a link, a hard link, oversize, not JSON) let it complete.
        let unusable = finished ? pass.record?.skipped.permanent ?? 0 : 0
        let unusableDetail = L("The last pass finished, but \(unusable) files it cannot use (a link, a second hard link, over the size limit or not JSON) may still hold account names and purchasing details. Delete or replace them; the pass does not change them.")
        let local = !onSharedStorage() && pass.gateLocal
        let detail: String?
        if finished && pass.newFolder {
            detail = newFolderText(local: local)
        } else if local {
            if finished {
                detail = unusable > 0 ? unusableDetail : nil
            } else if let record = pass.record, record.saysWhatIsLeft {
                detail = L("Snapshots saved before 2.12 kept account names and purchasing details. The pass that removes them on this Mac has not finished (\(record.reduced) reduced, \(record.left) left, \(record.retries) not checked); the next collect continues it, or choose Remove account names to finish it now. The removal cannot be undone and does not reach a sync provider's history or a backup.")
            } else if pass.record != nil {
                detail = L("Snapshots saved before 2.12 kept account names and purchasing details. The pass that removes them on this Mac has not finished; the next collect continues it, or choose Remove account names to finish it now. The removal cannot be undone and does not reach a sync provider's history or a backup.")
            } else {
                detail = L("Snapshots saved before 2.12 kept account names and purchasing details. The pass that removes them on this Mac has not run yet; the next collect runs it, or choose Remove account names to run it now. The removal cannot be undone and does not reach a sync provider's history or a backup.")
            }
        } else if !finished {
            let unfinished = pass.record.map {
                !$0.saysWhatIsLeft
                    ? L(" This Mac has no record of a removal here that finished.")
                    : L(" The last removal did not finish (\($0.reduced) reduced, \($0.left) left, \($0.retries) not checked).")
            } ?? ""
            detail = L("Other Macs or a sync provider may be able to reach this workspace, so snapshots saved before 2.12 here may hold account names and purchasing details, and this Mac does not remove them on its own. Choose Remove account names once every Mac that collects here runs 2.12 or later. The removal changes files other Macs may read, cannot be undone and does not reach the provider's history.") + unfinished
        } else if let peer = pass.olderPeer {
            detail = L("'\(peer)' collected here after the last removal on a version before 2.12, or one that does not say, so snapshots it saved may hold account names and purchasing details. Choose Remove account names again once it runs 2.12 or later. The removal changes files other Macs may read, cannot be undone and does not reach the provider's history.")
        } else if unusable > 0 {
            detail = unusableDetail
        } else {
            detail = nil
        }
        return accountNameWarning(
            profile: profile, detail: detail, pass: pass, runs: detail != unusableDetail)
    }

    /// Why this workspace's own keep value holds the removal back, for the row and the refusal.
    static func keepValueNotToldText() -> String {
        let key = SharedConfigPin.Key.keepAccountNames.rawValue
        return L("The pass that removes account names from snapshots saved before 2.12 is off while the app cannot tell from config.yaml whether \(key) is true or false.")
    }

    /// Why another workspace holds the removal back, as the row and the refusal show it. No
    /// `default`, so a new `Why` does not compile until it has a text.
    static func heldBackReason(_ veto: ReportEngine.AccountNameReduceVeto) -> String {
        let key = SharedConfigPin.Key.keepAccountNames.rawValue
        let name = veto.workspace.map { ConfigSchema.displayText($0) } ?? ""
        let reason: String = switch veto.why {
        case .keeps:
            L("Workspace '\(name)' shares a snapshot folder with this workspace, and \(key) is true in its config.yaml. If that is set to false, the app can remove the names from the saved snapshots of both workspaces.")
        case .notBoolean:
            L("Workspace '\(name)' shares a snapshot folder with this workspace, and the app cannot tell from its config.yaml whether \(key) is true or false. Correct that file, including any line the app cannot read: true keeps the names, false or a missing key lets the app remove them.")
        case .unreadable:
            L("The app cannot use the config.yaml of workspace '\(name)', so it cannot tell whether that workspace keeps account names in the same folders. Repair that file. If its names must stay, set \(key) to true in the repaired file.")
        case .noDataFolder:
            L("The app cannot use the data folder of workspace '\(name)', so it cannot tell whether that workspace uses the same folders. Check that folder and jamf_cli.data_dir in its config.yaml.")
        case .mistypedArchive:
            L("Workspace '\(name)' may keep account names, and the app cannot read retention.archive_dir in its config.yaml, so it does not know where that workspace archives snapshots. Correct that setting.")
        case .rootUnlistable:
            L("The app cannot list the workspaces folder, so it cannot check whether another workspace keeps account names in the same folders. Check that your account can read that folder.")
        }
        return reason + " " + L("Until that changes, the pass that removes account names from snapshots saved before 2.12 removes nothing here. A removal cannot be undone.")
    }

    /// `AccountNamePass` read from disk: the keep value as typed, the newest result record, the
    /// gate the automatic pass applies, and an older peer since the newest complete pass.
    static func accountNamePass(profile: String, workspaceRoot: URL? = nil) -> AccountNamePass {
        let text = (try? ConfigService.configURL(for: profile, workspaceRoot: workspaceRoot))
            .flatMap { try? ConfigLoader.readText(at: $0) }
        let root = workspaceRoot ?? ProfileService.workspacesRoot()
        let workspace = (try? WorkspaceID(validating: profile)).map {
            WorkspacePaths.workspaceURL(for: $0, under: root)
                .resolvingSymlinksInPath().standardizedFileURL
        }
        let record = workspace.flatMap { try? WorkspacePaths.dataDir(workspace: $0) }
            .flatMap { ReportEngine.accountNameReduceRecord(dataDir: $0) }
        let folders = (try? WorkspaceID(validating: profile)).flatMap {
            ReportEngine.accountNameFolders(workspace: $0, workspacesRoot: root)
        }
        var gateLocal = true
        if case .shared? = folders?.storage { gateLocal = false }
        let hosts = workspace.flatMap {
            try? WorkspacePaths.confinedFolder(["automation", "hosts"], under: $0)
        }
        // On storage peers write, a complete record counts only beside this Mac's own copy.
        let trusted = gateLocal ? record : ReportEngine.trustedAccountNameRecord(
            record, own: ReportEngine.ownAccountNameRecord(workspace: profile))
        // Files are counted only where no collect lists them again.
        let newFolder = trusted.map { record in
            record.finished && ReportEngine.hasNewFolder(
                folders?.ids(!gateLocal) ?? [], seen: record.seen ?? [])
        }
        return AccountNamePass(
            setting: text.map(ConfigLoader.keepAccountNamesSetting(text:)) ?? .notBoolean,
            record: trusted, gateLocal: gateLocal,
            olderPeer: trusted.flatMap {
                $0.finished ? accountNamesOlderPeer(hostsDir: hosts, since: $0.startedAt) : nil
            },
            heldBy: folders?.heldBy,
            merged: folders?.merged ?? .init(), newFolder: newFolder ?? false)
    }

    /// The first Mac other than this one whose host record (`automation/hosts`, a folder peers
    /// write) shows a collect after `since` with a version below 2.12 or none that reads: its
    /// files may hold names again. Read leniently, since `HostActivity` drops a file without
    /// `appVersion`; bounded per file, every file read; the name only through `Host.display`.
    static func accountNamesOlderPeer(
        hostsDir: URL?, since: Date, me: String = SharedWorkspace.currentHost.id
    ) -> String? {
        // Every entry: a peer that plants files must not push an older Mac out of view.
        guard let hostsDir, let entries = FileManager.snapshotFolderEntries(
            in: hostsDir, includingPropertiesForKeys: nil) else { return nil }
        for file in entries.filter({ $0.pathExtension == "json" })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let data = BoundedFile.stateData(file),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let host = object["host"] as? [String: Any], let id = host["id"] as? String,
                  id != me,
                  let collected = (object["lastCollectAt"] as? String).flatMap(ISO8601Time.parse),
                  collected > since.addingTimeInterval(-SharedWorkspace.clockSkewTolerance)
            else { continue }
            let version = object["appVersion"] as? String
            guard version.map({
                JamfCLIInstaller.compareVersions($0, "2.12") == .orderedAscending }) ?? true
            else { continue }
            return SharedWorkspace.Host(id: id, name: host["name"] as? String ?? "").display
        }
        return nil
    }

    /// One `.suggest` row while backups skip Jamf Pro, or are about to, because the workspace is
    /// on storage other Macs reach and the choice is not in effect on this Mac. Whether that
    /// storage may hold Jamf Pro's configuration is the organization's call, so this points at
    /// the setting.
    static func proSyncedBackupRows(_ choice: ProBackup.SyncedStorageChoice?) -> [DoctorRow] {
        guard let choice, choice.setting != .allowed,
              choice.setting != .configUnreadable else { return [] }
        let key = SharedConfigPin.Key.proBackupOnSyncedStorage.rawValue
        let secrets = L("A Jamf Pro backup contains LDAP, SMTP and API-client configuration and scripts that can hold secrets. From jamf-cli 1.40 it also holds the action log, with names.")
        let title: String
        let consequence: String
        let hint: String
        switch choice.setting {
        case .notChosen:
            title = L("Jamf Pro backups on this storage need a choice")
            consequence = L("Where a backup schedule already ran here, up to \(BackupMaintenance.graceRunsBeforeAsking) scheduled or command-line backups still run. After that, backups skip Jamf Pro and read as Partial.")
            hint = L("If your organization's storage and access policy allows it, turn on \"Back up Jamf Pro in this folder\" in Backups (\(key)); otherwise set it to false to record that Jamf Pro stays out.")
        case .awaitingConfirmation:
            title = L("Jamf Pro backups are waiting for confirmation on this Mac")
            consequence = L("\(key) is on in config.yaml but not confirmed here, so backups skip Jamf Pro and read as Partial.")
            hint = L("Confirm it in the shared config row, or from the Backups switch.")
        default:
            title = L("Backups leave Jamf Pro out on this storage")
            consequence = L("\(key) is false, so backups here skip Jamf Pro.")
            hint = L("If your organization's storage and access policy allows it, turn on \"Back up Jamf Pro in this folder\" in Backups (\(key)).")
        }
        return [DoctorRow(
            id: "backup.pro_synced_storage", severity: .suggest, title: title,
            detail: L("This workspace is \(choice.screenPlace). \(secrets) \(consequence)"), hint: hint)]
    }

    /// One `.fail` row for a workspace whose profile is an organization-level Platform
    /// integration: it reaches Jamf Account only, and `collect` stops at one `[error]` line.
    static func organizationLevelRows(
        profile: String, auth: ProfileAuthMethod.Resolved?
    ) -> [DoctorRow] {
        guard auth?.isOrganizationLevel == true else { return [] }
        return [DoctorRow(
            id: "platform.organization_level",
            severity: .fail,
            title: L("This profile is an organization-level Platform integration"),
            detail: L("'\(ConfigSchema.displayText(profile))' names no environment ID or tenant ID, so its credential reaches only Jamf Account. No Jamf Pro report can be collected with it, and collecting stops at once."),
            hint: PlatformScopeLevel.organizationLevelReason
        )]
    }

    /// `organizationLevelRows` for the live profile; nil unless jamf-cli answers `config list`.
    static func organizationLevelRows(profile: String) -> [DoctorRow] {
        organizationLevelRows(profile: profile, auth: ProfileAuthMethod.resolve(profile: profile))
    }

    /// One `.suggest` row on a workspace that has a twin: a platform profile and an oauth2
    /// profile for the same Jamf Pro, each with a workspace of its own. jamf-cli's wiki
    /// recommends keeping the oauth2 profile for commands the gateway refuses, but Jamf Reports
    /// collects one profile per fleet, so collecting both splits history and doubles the
    /// consolidated totals. Nothing is changed for a user who already has both. `learn` gives a
    /// platform profile's Jamf Pro URL (a stored one, else the read-only probe).
    static func platformTwinRows(
        profile: String,
        discovered: [JamfCLIProfile],
        hasWorkspace: (String) -> Bool,
        learn: (String) -> String?
    ) -> [DoctorRow] {
        guard let me = discovered.first(where: { $0.name == profile }) else { return [] }
        let withFolder = discovered.filter { hasWorkspace($0.name) && $0.status != .error }
        let pairs: [(platform: JamfCLIProfile, twin: JamfCLIProfile)]
        if me.auth?.isPlatform == true {
            let found = PlatformTwin.twins(ofPlatformProfile: me, among: withFolder, learn: learn)
            pairs = (found?.twins ?? []).map { (me, $0) }
        } else {
            pairs = withFolder.compactMap { platform in
                PlatformTwin.twins(ofPlatformProfile: platform, among: [me], learn: learn)
                    .map { _ in (platform, me) }
            }
        }
        guard let pair = pairs.first else { return [] }
        let platform = ConfigSchema.displayText(pair.platform.name)
        let twin = ConfigSchema.displayText(pair.twin.name)
        return [DoctorRow(
            id: "platform.twin",
            severity: .suggest,
            title: L("Two workspaces collect the same Jamf Pro"),
            detail: L("'\(platform)' (Platform API) and '\(twin)' (oauth2) reach the same Jamf Pro server, and both have a workspace. \(ProductName.display) collects one profile per fleet, so history is split across two folders and a consolidated report counts the fleet twice."),
            hint: L("Merge '\(platform)' into '\(twin)' from Data Sources › Environment › Merge another workspace into this one. '\(twin)' keeps running the Jamf Pro commands and '\(platform)' becomes its Platform API profile. Nothing is changed until you merge.")
        )]
    }

    /// `platformTwinRows` for the live profiles. jamf-cli is asked only when this workspace and
    /// another both have a folder, one profile is platform and another is oauth2.
    static func platformTwinRows(profile: String) -> [DoctorRow] {
        let discovered = ProfileService.discoverJamfCLIProfiles(scheduleCounts: [:])
        let store = ConnectionStore()
        return platformTwinRows(
            profile: profile, discovered: discovered,
            hasWorkspace: { ProfileService.hasWorkspace($0) },
            learn: { store.jamfProURL(profile: $0) ?? PlatformTwin.learnJamfProURL(profile: $0) })
    }
}
