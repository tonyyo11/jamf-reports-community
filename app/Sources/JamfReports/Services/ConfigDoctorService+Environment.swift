import Foundation

extension ConfigDoctorService {

    /// `.fail` for a `profiles:` block nothing can run under (`EnvironmentProfiles.Refusal`), so the
    /// row says why before a run does.
    static func cannotRunRows(
        environment: EnvironmentProfiles, workspace: String
    ) -> [DoctorRow] {
        let shown = ConfigSchema.displayText(workspace)
        let nameALogin = L("If it has only Jamf Protect, connect it in Data Sources under the name \(shown). Otherwise set `profiles.jamf_pro` or `profiles.jamf_school` to \(shown) in config.yaml.")
        let row: (id: String, title: String, detail: String, hint: String)
        switch environment.refusalReason(workspace: workspace) {
        case nil: return []
        case .twoMDMs:
            row = (
                "environment.two_mdms", L("One environment has one MDM"),
                L("profiles names both jamf_pro and jamf_school, so collect refuses to run. Keep one and add the other as a workspace of its own."),
                L("Delete `profiles.jamf_pro` or `profiles.jamf_school` in config.yaml."))
        case .noLogin:
            row = (
                "environment.no_login", L("profiles names no login"),
                L("The profiles block names no Jamf Pro, Jamf School or Jamf Protect login, so nothing runs for this workspace."),
                nameALogin)
        case .otherLogin(let key, let name):
            row = (
                "environment.other_login", L("\(key) names another login"),
                L("\(key) is '\(ConfigSchema.displayText(name))' but this workspace is '\(shown)', so nothing runs for it."),
                environment.mdm == nil ? nameALogin : L("Set `\(key)` to \(shown) in config.yaml."))
        }
        return [DoctorRow(
            id: row.id, severity: .fail, title: row.title, detail: row.detail, hint: row.hint)]
    }

    /// `.suggest` for old profile keys left beside a `profiles:` block, where nothing reads them.
    /// Without the block they are live, so there is no row.
    static func oldKeyRows(environment: EnvironmentProfiles, config: ReportConfig) -> [DoctorRow] {
        guard environment.source == .profilesBlock else { return [] }
        let present: [(String, Bool)] = [
            ("jamf_cli.profile", config.jamfCli?.profile != nil),
            ("protect.enabled", config.protect?.enabled != nil),
            ("protect.profile", config.protect?.profile != nil),
            ("school_cli.enabled", config.schoolCli?.enabled != nil),
            ("school_cli.profile", config.schoolCli?.profile != nil)
        ]
        let keys = present.filter(\.1).map(\.0)
        guard !keys.isEmpty else { return [] }
        let list = keys.joined(separator: ", ")
        return [DoctorRow(
            id: "environment.old_keys",
            severity: .suggest,
            title: L("Old profile keys are not read"),
            detail: L("While profiles is set these keys are not read: \(list). Delete the lines when every Mac sharing this workspace runs this version."),
            hint: L("Nothing is changed for you.")
        )]
    }

    /// `.warn` for a filled `platform` or `protect` slot whose profile jamf-cli does not list.
    /// `listed` is nil when jamf-cli could not be asked, which is no answer, not an empty list.
    static func unknownSlotProfileRows(
        environment: EnvironmentProfiles, listed: [String]?
    ) -> [DoctorRow] {
        guard environment.source == .profilesBlock, let listed else { return [] }
        let slots: [(key: String, name: String?, detail: (String) -> String)] = [
            ("platform", environment.platform, { name in
                L("'\(name)' is not in jamf-cli's profiles, so Platform API reports fail on every run.")
            }),
            ("protect", environment.protect, { name in
                L("'\(name)' is not in jamf-cli's profiles, so Jamf Protect fails on every run.")
            })
        ]
        return slots.compactMap { slot in
            guard let name = slot.name, !listed.contains(name) else { return nil }
            return DoctorRow(
                id: "environment.unknown_profile",
                severity: .warn,
                title: L("profiles.\(slot.key) names a profile jamf-cli does not have"),
                detail: slot.detail(ConfigSchema.displayText(name)),
                hint: L("Run `jamf-cli config list`, then set profiles.\(slot.key) to a profile it shows.")
            )
        }
    }

    /// `.fail` when another workspace on this Mac names the same profile in an add-on slot.
    /// Doctor only: collect does not refuse (spec 3.1), but every rollup counts that tenant twice.
    /// A `.fail` row reaches the run log in a shared folder, so only a slot value this Mac has
    /// confirmed (`confirmed(workspace, slot key, name)`) counts; a peer's unconfirmed guess is
    /// the shared-config drift row's to report, and must not name this Mac's other workspaces.
    static func profileSharedRows(
        profile: String, environment: EnvironmentProfiles,
        others: [(workspace: String, environment: EnvironmentProfiles)],
        confirmed: (_ workspace: String, _ key: String, _ name: String) -> Bool
    ) -> [DoctorRow] {
        func slots(_ e: EnvironmentProfiles, in workspace: String) -> [(key: String, name: String)] {
            [("platform", e.platform), ("protect", e.protect), ("security_cloud", e.securityCloud)]
                .compactMap { pair in pair.1.map { (pair.0, $0) } }
                .filter { confirmed(workspace, $0.0, $0.1) }
        }
        for mine in slots(environment, in: profile) {
            for other in others where other.workspace != profile
                && slots(other.environment, in: other.workspace)
                    .contains(where: { $0.name == mine.name }) {
                let name = ConfigSchema.displayText(mine.name)
                let otherName = ConfigSchema.displayText(other.workspace)
                return [DoctorRow(
                    id: "environment.profile_shared",
                    severity: .fail,
                    title: L("Two environments collect one tenant"),
                    detail: L("'\(name)' is profiles.\(mine.key) here and in '\(otherName)'. Every rollup counts that tenant twice."),
                    hint: L("Keep the profile in one workspace and clear it in the other."),
                    // Another workspace's name, which a mask seeded from the workspaces on this
                    // Mac skips when it is shorter than four characters.
                    names: [otherName]
                )]
            }
        }
        return []
    }

    /// `.warn` when a separate `platform` profile reaches another Jamf Pro than `jamf_pro`. The
    /// hosts are shown here only, in the Doctor on this Mac. Unknown hosts give no row.
    static func platformHostRows(
        profile: String, environment: EnvironmentProfiles,
        hosts: (jamfPro: String?, platform: String?)?
    ) -> [DoctorRow] {
        guard let hosts, let platform = environment.platform,
              platform != (environment.jamfPro ?? profile),
              case let .different(jamfProHostRaw, platformHostRaw) = PlatformHostCheck.verdict(
                jamfProURL: hosts.jamfPro, platformJamfProURL: hosts.platform)
        else { return [] }
        let jamfPro = ConfigSchema.displayText(environment.jamfPro ?? profile)
        let jamfProHost = ConfigSchema.displayText(jamfProHostRaw)
        let platformHost = ConfigSchema.displayText(platformHostRaw)
        let platformName = ConfigSchema.displayText(platform)
        return [DoctorRow(
            id: "environment.platform_host",
            severity: .warn,
            title: L("profiles.platform reaches a different Jamf Pro"),
            detail: L("'\(platformName)' reaches \(platformHost) and '\(jamfPro)' reaches \(jamfProHost), so Platform API reports are skipped. Choose the Platform profile for this Jamf Pro."),
            hint: L("Set profiles.platform to the Platform API profile of this Jamf Pro, or clear it."),
            // Hosts the servers reported, held in memory and in no config a mask is seeded from.
            names: [jamfProHost, platformHost]
        )]
    }

    /// `.warn` when under half of the identified Protect computers match this environment's
    /// inventory, read from the newest daily summary's pair (`of < 5` is too few to judge).
    /// Counts are compared, never a rounded percentage. No row otherwise, not even a pass.
    static func protectMatchRows(
        environment: EnvironmentProfiles, matched: MobileSummary.Share?
    ) -> [DoctorRow] {
        guard let protect = environment.protect, let mdm = environment.mdm,
              let matched, matched.isLowMatch
        else { return [] }
        let name = ConfigSchema.displayText(protect)
        let product = environment.isSchool ? "Jamf School" : "Jamf Pro"
        return [DoctorRow(
            id: "environment.protect_match",
            severity: .warn,
            title: L("Few Jamf Protect computers match this environment"),
            detail: L("\(matched.met) of \(matched.of) identified Jamf Protect computers match this environment's inventory ('\(name)' against \(product))."),
            // `check` hides the login in the detail, so the hint says which key to open.
            hint: L("Check \(environment.protectKey) in config.yaml.") + " "
                + L("The Protect profile may belong to another environment, Protect may be installed on Macs this \(product) does not manage, or the two products may report different hardware identifiers.")
        )]
    }

    // MARK: - Live wrappers

    /// Every wrapper reads the environment first and does no IO for a workspace without a
    /// `profiles:` block, where none of these rows can apply.
    private static func blockEnvironment(
        _ profile: String, _ config: ReportConfig
    ) -> EnvironmentProfiles? {
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        return environment.source == .profilesBlock ? environment : nil
    }

    /// Reads the newest daily summary only; no snapshot decode and no probe.
    static func protectMatchRows(profile: String, config: ReportConfig) -> [DoctorRow] {
        let environment = EnvironmentProfiles.resolve(config: config, workspace: profile)
        guard environment.protect != nil, environment.mdm != nil,
              let day = SummaryJSONParser.newestSummaryDay(profile: profile),
              // A workspace that stopped collecting must not keep warning on an old figure.
              let date = SummaryJSONParser.dateFormatter.date(from: day),
              (-86_400..<8 * 86_400).contains(Date().timeIntervalSince(date)),
              let dir = try? WorkspacePaths.summariesDir(for: profile),
              let summary = try? SummaryJSONParser.parse(
                dir.appendingPathComponent("summary_\(day).json"))
        else { return [] }
        return protectMatchRows(environment: environment, matched: summary.protectMatched)
    }

    static func cannotRunRows(profile: String, config: ReportConfig) -> [DoctorRow] {
        blockEnvironment(profile, config).map {
            cannotRunRows(environment: $0, workspace: profile)
        } ?? []
    }

    static func oldKeyRows(profile: String, config: ReportConfig) -> [DoctorRow] {
        blockEnvironment(profile, config).map { oldKeyRows(environment: $0, config: config) } ?? []
    }

    static func unknownSlotProfileRows(
        profile: String, config: ReportConfig, includeProbes: Bool = true
    ) -> [DoctorRow] {
        guard includeProbes, let environment = blockEnvironment(profile, config),
              environment.platform != nil || environment.protect != nil else { return [] }
        return unknownSlotProfileRows(
            environment: environment,
            listed: ProfileService.listJamfCLIProfiles(scheduleCounts: [:])?.map(\.name))
    }

    static func profileSharedRows(profile: String, config: ReportConfig) -> [DoctorRow] {
        guard let environment = blockEnvironment(profile, config),
              !environment.connectedProfiles.isEmpty else { return [] }
        let root = ProfileService.workspacesRoot()
        let mine = ProfileService.workspaceURL(for: profile)?.resolvingSymlinksInPath()
        let key = ProfileName.folderKey(profile)
        let folders: [URL]
        do { folders = try ProfileService.rootEntries(of: root, options: [.skipsHiddenFiles]) } catch {
            return [sharedUncheckedRow(L("The workspaces folder could not be read, so the logins of this workspace were not compared with the others'."))]
        }
        var others: [(workspace: String, environment: EnvironmentProfiles)] = []
        var notCompared = max(0, folders.count - sharedLoginFolderCap)
        var unreadable: [String] = []
        for folder in folders.prefix(sharedLoginFolderCap) {
            do {
                if let other = try otherEnvironment(at: folder, mine: mine, myKey: key) {
                    others.append(other)
                }
            } catch {
                notCompared += 1
                unreadable.append(ConfigSchema.displayText(folder.lastPathComponent))
            }
        }
        let unchecked = notCompared == 0 ? [] : [sharedUncheckedRow(
            notCompared == 1 && unreadable.count == 1
            ? L("'\(unreadable[0])' was not compared, because its config.yaml could not be read.")
            : notCompared == 1
            ? L("One other workspace was not compared, because there are more than \(sharedLoginFolderCap).")
            : L("\(notCompared) other workspaces were not compared, because their config.yaml could not be read or there are more than \(sharedLoginFolderCap)."),
            names: unreadable)]
        return profileSharedRows(
            profile: profile, environment: environment, others: others,
            // Other workspaces are only looked at: no first pin is written for one nobody on this
            // Mac opened (`SharedConfigPin.protectAllowed`, `persist`).
            confirmed: { workspace, key, name in
                let appSupport = AppSupport.directory()
                return switch key {
                case "platform": SharedConfigPin.platformAllowed(
                    profile: workspace, name: name, appSupport: appSupport,
                    persist: workspace == profile)
                case "protect": SharedConfigPin.protectAllowed(
                    profile: workspace, name: name, appSupport: appSupport,
                    persist: workspace == profile)
                default: SharedConfigPin.securityCloudAllowed(
                    profile: workspace, name: name, appSupport: appSupport,
                    persist: workspace == profile)
                }
            }) + unchecked
    }

    private static let sharedLoginFolderCap = 200

    /// `.warn`, as the folder checks that cannot be made are: nothing is known to be wrong.
    private static func sharedUncheckedRow(
        _ detail: String, names: [String] = []
    ) -> DoctorRow {
        DoctorRow(
            id: "environment.profile_shared_unchecked", severity: .warn,
            title: L("Not checked whether another workspace collects the same tenant"),
            detail: detail,
            hint: L("Check that the workspaces folder is connected and readable, and open Config Doctor for the workspaces whose config.yaml does not load."),
            names: names)
    }

    /// Another workspace's environment, or nil for a folder that is this one (a link or a case
    /// variant), a link, a file, or one with no config.yaml. Throws when its config.yaml does not
    /// load.
    private static func otherEnvironment(
        at folder: URL, mine: URL?, myKey: String
    ) throws -> (workspace: String, environment: EnvironmentProfiles)? {
        let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values?.isDirectory == true, values?.isSymbolicLink != true,
              let name = ProfileName.name(fromPathComponent: folder.lastPathComponent),
              ProfileName.folderKey(name) != myKey,
              folder.resolvingSymlinksInPath() != mine,
              let other = try ConfigLoader.loadIfPresent(
                  from: folder.appendingPathComponent("config.yaml"))
        else { return nil }
        return (name, EnvironmentProfiles.resolve(config: other, workspace: name))
    }

    /// The Platform login worth probing, or nil. The Jamf Pro side is the workspace itself, so a
    /// `profiles.jamf_pro` a peer pointed at another login (`refusal`) is never asked for a URL.
    static func platformProbeTarget(profile: String, environment: EnvironmentProfiles) -> String? {
        guard environment.jamfPro != nil, environment.refusal(workspace: profile) == nil,
              let platform = environment.platform, platform != profile else { return nil }
        return platform
    }

    static func platformHostRows(
        profile: String, config: ReportConfig, includeProbes: Bool = true
    ) -> [DoctorRow] {
        guard includeProbes, let environment = blockEnvironment(profile, config),
              let platform = platformProbeTarget(profile: profile, environment: environment),
              // The probe sends a request as `platform`: never for a name this Mac has not confirmed.
              SharedConfigPin.platformAllowed(profile: profile, name: platform),
              let bin = ExecutableLocator.locate("jamf-cli") else { return [] }
        return platformHostRows(
            profile: profile, environment: environment,
            hosts: PlatformHostCheck.live(profile, platform, bin))
    }
}
