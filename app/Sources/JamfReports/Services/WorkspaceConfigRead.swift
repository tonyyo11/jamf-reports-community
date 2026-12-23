import Foundation

/// What `WorkspaceStore.loadConfig` reads from a workspace's config.yaml, read in one step off
/// the main actor (a share can be slow, and the file may be linked or large) and applied by the
/// store once the step ends. Each part keeps its own failure mode: the loaders never throw and
/// fall back to defaults, `loaded` carries the full decode's error for the Config screen.
struct WorkspaceConfigRead: Sendable {
    var securityPolicy: SecurityControlPolicy
    var securityPolicyIssues: [SecurityPolicyIssue]
    /// Nil when config.yaml is there but does not load: no format was read.
    var percentFormat: PercentFormat?
    var alertLevels: [AlertLevel]
    var alertLevelsUnreadable: Bool
    var charts: ChartsOptions
    var environment: EnvironmentRead
    var loaded: Result<LoadedConfig, any Error>

    /// The products config.yaml names, and whether the file is absent or does not decode.
    struct EnvironmentRead: Sendable {
        var profiles: EnvironmentProfiles
        var configUnreadable: Bool
    }

    nonisolated static func read(profile: String) -> WorkspaceConfigRead {
        let alerts = AlertLevel.load(profile: profile)
        return WorkspaceConfigRead(
            securityPolicy: SecurityPolicyConfigLoader.load(profile: profile),
            securityPolicyIssues: SecurityPolicyConfigLoader.issues(profile: profile),
            percentFormat: DisplayConfigLoader.readPercentFormat(profile: profile),
            alertLevels: alerts.levels,
            alertLevelsUnreadable: alerts.unreadable,
            charts: ChartsConfigLoader.load(profile: profile),
            environment: readEnvironment(profile: profile),
            loaded: Result { try ConfigService.load(profile: profile) })
    }

    /// The products the workspace's config.yaml names (`EnvironmentProfiles`), as the store
    /// applies them: a peer's Protect-only edit of a workspace this Mac did not accept as one
    /// leaves it as it was (`showsProtectOnly`), and a missing config.yaml counts as unreadable,
    /// since a Protect login's folder may have none.
    nonisolated static func readEnvironment(profile: String) -> EnvironmentRead {
        let configURL = ProfileService.workspaceURL(for: profile)?
            .appendingPathComponent("config.yaml")
        var environment = configURL.map {
            EnvironmentProfiles.read(configURL: $0, workspace: profile)
        } ?? EnvironmentProfiles.resolve(config: nil, workspace: profile)
        // A refused block stays as written: naming a Jamf Pro login here would lift the refusal.
        if environment.isProtectOnly, environment.refusal(workspace: profile) == nil,
           !environment.showsProtectOnly(workspace: profile, persist: true) {
            environment.jamfPro = profile
        }
        return EnvironmentRead(
            profiles: environment,
            configUnreadable: environment.unreadable != nil
                || !(configURL.map(ConfigLoader.isPresent) ?? false))
    }
}
