import Foundation

/// The one place `CollectSourcesPlan.Inputs` are assembled: Data Sources and the Jamf Security
/// Cloud part both ask what this Mac's collect would run, so a source turned off or refused
/// reads the same on both. The loaded config, the readers that spawn jamf-cli or touch the
/// workspace, and the clock-free state files come in as parameters, so a test injects them.
enum CollectSourcesPlanAssembly {
    /// Shown where a plan would be when config.yaml is there and does not decode.
    static var unreadableConfigText: String {
        L("""
            config.yaml could not be read, so what this workspace collects cannot be listed. \
            Fix it in Config Doctor.
            """)
    }

    struct Result: Sendable {
        let plan: CollectSourcesPlan
        let product: ProfileProductType
        /// The workspace's own login as `authResolver` answered, for the School card.
        let workspaceAuth: ProfileAuthMethod.Resolved?
        let environment: EnvironmentProfiles
    }

    /// Off the main actor: `authResolver` may run `jamf-cli config list`, and `fleetState` reads
    /// a snapshot folder that may sit on a synced share.
    nonisolated static func build(
        profile: String, config: ReportConfig?, installedVersion: String?, skipExpensive: Bool,
        authResolver: (String) -> ProfileAuthMethod.Resolved?,
        advisoryCauses: (String) -> [String: FailureCause],
        fleetState: () -> FleetState,
        appSupport: URL = AppSupport.directory()
    ) -> Result {
        let detected = ProfileProductType.detect(
            from: config, profile: profile, appSupport: appSupport)
        let workspaceAuth = authResolver(profile)
        // The Platform kinds follow the route `collect` takes (no network probe here).
        let route = WorkspaceID(profile).map {
            ReportEngine.platformRoute(config: config, workspace: $0)
        } ?? .workspaceProfile
        let routed = CollectSourcesPlan.routedAuth(
            product: detected.type, route: route, workspace: profile,
            workspaceAuth: workspaceAuth, resolve: authResolver)
        let environment = EnvironmentProfiles.resolve(
            config: config, workspace: profile, appSupport: appSupport)
        let typedSkip = config?.jamfCli?.collectSkip
        let skipList = SharedConfigPin.collectSkipList(
            configured: typedSkip, profile: profile, appSupport: appSupport)
        let optInList = SharedConfigPin.collectOptInList(
            configured: config?.jamfCli?.collectOptIn, profile: profile, appSupport: appSupport)
        var inputs = CollectSourcesPlan.Inputs(product: detected.type, profile: profile)
        inputs.protectProfile = environment.protect
        inputs.protectOnly = environment.showsProtectOnly(
            workspace: profile, appSupport: appSupport, persist: true)
        // A login a peer changed in the shared config.yaml is held until it is confirmed on this
        // Mac, as `CollectRouter` holds it: no row, and so no `-p` for it, in Data Sources or
        // in Source timing.
        inputs.protectRefusal = environment.protect.flatMap { name in
            SharedConfigPin.protectAllowed(profile: profile, name: name, appSupport: appSupport)
                ? authResolver(name)?.protectRefusal(profile: name)
                : CollectRouter.protectNotConfirmedReason(
                    environment, profile: profile, appSupport: appSupport)
        }
        inputs.securityCloudProfile = environment.securityCloud
        inputs.securityCloudRefusal = environment.securityCloud.flatMap { name in
            SharedConfigPin.securityCloudAllowed(
                profile: profile, name: name, appSupport: appSupport)
                ? authResolver(name)?.securityCloudRefusal(profile: name)
                : SharedConfigPin.notConfirmedText(
                    CollectRouter.securityCloudKey, profile: profile, appSupport: appSupport)
        }
        inputs.staleDays = config?.thresholds?.resolvedStaleDays ?? 30
        inputs.installedVersion = installedVersion
        inputs.skipExpensive = skipExpensive
        inputs.authMethod = routed.auth?.authMethod
        inputs.tenantLevel = routed.auth?.isTenantLevel == true
        inputs.hasTenantID = workspaceAuth?.hasTenantID == true
        inputs.collectSkipList = skipList.effective
        inputs.collectSkipInFile = skipList.drifted ? typedSkip ?? [] : nil
        inputs.fleet = detected.type == .jamfPro ? fleetState() : .unknown
        inputs.platformUnavailable = routed.unavailable
        inputs.workspaceAuthIsPlatform =
            JamfCLIAuthMethod(raw: workspaceAuth?.authMethod)?.isPlatform == true
        inputs.platformRunsSeparately = route.runsSeparately(from: profile)
        inputs.advisory = advisoryCauses(profile)
        inputs.optInList = optInList.effective
        inputs.optInDrifted = optInList.drifted
        inputs.optInInFile = optInList.drifted ? config?.jamfCli?.collectOptIn ?? [] : nil
        return Result(
            plan: CollectSourcesPlan.build(inputs), product: detected.type,
            workspaceAuth: workspaceAuth, environment: environment)
    }
}
