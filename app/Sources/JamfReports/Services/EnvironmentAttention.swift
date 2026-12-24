import Foundation

/// The Needs attention item for a workspace a schedule on this Mac covers and whose `profiles:`
/// block nothing can run for (`EnvironmentProfiles.Refusal`). A run refuses it, or leaves it out of
/// an all-workspaces run, so no backup, collect or report of it is made until someone changes the
/// block. Read from config.yaml at each refresh, so it goes when the block is put right.
enum EnvironmentAttention {
    static func items(
        profiles: [String], now: Date = Date(), schedules: [Schedule]? = nil
    ) -> [AttentionItem] {
        profiles.compactMap { item(profile: $0, now: now, schedules: schedules) }
    }

    /// With its share away a workspace has no config.yaml and no backups, which is not put right.
    static func folderIsThere(_ profile: String) -> Bool {
        ProfileService.workspaceURL(for: profile)
            .map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// A run's part of a dismissal's end, since the app may not be open while the block is right:
    /// `config`, as the run loaded it, names what can run.
    static func noteRun(profile: String, config: ReportConfig?) {
        guard folderIsThere(profile) else { return }
        let environment = EnvironmentProfiles.resolve(
            config: config, workspace: profile, pinned: false)
        guard environment.refusalReason(workspace: profile) == nil else { return }
        AttentionDismissals.forget(.environmentCannotRun, profile: profile)
    }

    private static func item(
        profile: String, now: Date, schedules: [Schedule]?
    ) -> AttentionItem? {
        // One that does not load is not this item: its runs fail and say so.
        guard let url = ProfileService.workspaceURL(for: profile)?
            .appendingPathComponent("config.yaml"),
            let config = try? ConfigLoader.loadIfPresent(from: url)
        else { return nil }
        let environment = EnvironmentProfiles.resolve(
            config: config, workspace: profile, pinned: false)
        guard let refusal = environment.refusalReason(workspace: profile),
            // A cached-only run makes its report without a login.
            (schedules ?? WorkspaceStore.loadScheduleList(baseProfile: profile).schedules)
                .contains(where: { $0.mode != .jamfCLIOnly && $0.runs(for: profile) })
        else { return nil }
        // The refusal follows from these names.
        let names = [
            environment.jamfPro, environment.platform, environment.jamfSchool,
            environment.protect, environment.securityCloud,
        ]
        return AttentionItem(
            code: .environmentCannotRun, message: message(profile: profile, refusal: refusal),
            firstSeen: now, lastSeen: now, count: 1, profile: profile, runLog: nil,
            dismissKey: AttentionDismissals.key(of: names))
    }

    static func message(profile: String, refusal: EnvironmentProfiles.Refusal) -> String {
        let name = ConfigSchema.displayText(profile)
        let text = switch refusal {
        case .twoMDMs:
            L("Nothing runs for \(name): its config.yaml names both a Jamf Pro and a Jamf School login.")
        case .noLogin:
            L("Nothing runs for \(name): the profiles block in its config.yaml names no login.")
        case .otherLogin(let key, _):
            L("Nothing runs for \(name): \(key) in its config.yaml names another login.")
        }
        return String(text.prefix(AttentionItem.maxMessageLength))
    }
}
