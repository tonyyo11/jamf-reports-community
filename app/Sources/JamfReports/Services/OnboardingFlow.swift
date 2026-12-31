import Darwin
import Foundation
import Synchronization
import Observation

@MainActor
@Observable
final class OnboardingFlow {
    enum Step: Int, CaseIterable, Identifiable {
        case welcome = 0
        case installCLI
        case workspace
        case authenticate
        case validate
        case addProducts
        case firstReport
        // Jamf School-only path step.
        case schoolConnect

        var id: Int { rawValue }
        var number: Int { rawValue + 1 }

        var label: String {
            switch self {
            case .welcome: L("Welcome")
            case .installCLI: L("Install jamf-cli")
            case .workspace: L("Workspace")
            case .authenticate: L("Authenticate")
            case .validate: L("Validate")
            case .addProducts: L("Add products")
            case .firstReport: L("First report")
            case .schoolConnect: L("Connect School")
            }
        }
    }

    /// Which product this onboarding run is setting up.
    ///
    /// `.pro` is the default and lenient fallback (every test that constructs
    /// `OnboardingFlow()` gets it). The first-launch chooser and the Add sheet set
    /// `pendingProductPath` before the view constructs the flow.
    enum ProductPath: String, Sendable {
        case pro
        case school
    }

    /// Handoff from `FirstLaunchChooserView` to a freshly-constructed
    /// `OnboardingFlow`. The chooser and the flow's `init` both run on the main
    /// actor, so this MainActor-isolated static is a race-free one-shot: the
    /// chooser sets it, `init()` consumes and clears it. Nil (the default) means
    /// the Jamf Pro path, so nothing existing changes.
    static var pendingProductPath: ProductPath?

    /// The same one-shot handoff for the Jamf Pro connection type: the chooser's "Connect with
    /// Jamf Account" card sets `.platformGateway` so the Authenticate step opens on it. Nil keeps
    /// the default, `.oauth2`.
    static var pendingProConnectionType: ProConnectionType?

    // MARK: - Connection types

    enum ProConnectionType: String, CaseIterable, Identifiable {
        case oauth2
        case platformGateway

        var id: String { rawValue }
        var label: String {
            switch self {
            case .oauth2: L("Jamf Pro server (OAuth2)")
            case .platformGateway: L("Jamf Account (Platform API, recommended for Jamf Cloud)")
            }
        }
    }

    /// What setup knows about the installed jamf-cli. It starts at `.checking` and leaves it
    /// only when the probe answers, so the install step never says "not detected" about a
    /// probe that is still running.
    enum JamfCLIStatus: Equatable, Sendable {
        case checking
        case installed(version: String?)
        case missing
    }

    /// Finds jamf-cli and reads its version. It launches child processes and waits on them,
    /// so the flow only calls it off the main actor, never during a SwiftUI update.
    typealias InstallationProbe = @Sendable () -> JamfCLIInstaller.Installation?

    /// The jamf-cli profile names that exist now, nil when they could not be read. Launches
    /// jamf-cli, so it runs off the main actor.
    typealias ProfileLister = @Sendable () -> Set<String>?

    /// The login jamf-cli has under a name, or under one that differs only by letter case.
    enum NamedLogin: Equatable, Sendable {
        case free
        case taken(spelled: String, product: JamfCLIProduct)
        /// jamf-cli has a config file, and neither it nor `config list` could be read.
        case notRead

        nonisolated static func look(
            for name: String,
            listed: [JamfCLIProfile]? = ProfileService.listJamfCLIProfiles(scheduleCounts: [:]),
            configFile: URL? = ProfileService.defaultConfigFileURL
        ) -> NamedLogin {
            guard let listed else {
                // No file is a first setup, with no login to write over.
                return configFile.map { ConfigLoader.isPresent($0) } == true ? .notRead : .free
            }
            let found = listed.first { $0.name == name } ?? listed.first {
                ProfileName.folderKey($0.name) == ProfileName.folderKey(name)
            }
            return found.map { .taken(spelled: $0.name, product: $0.product) } ?? .free
        }
    }

    /// Removes one jamf-cli profile: nil when it is gone, else what went wrong.
    typealias ProfileRemover = @Sendable (String) async -> String?

    /// Moves a profile's workspace folder to the Trash.
    typealias WorkspaceTrasher = (String) throws -> Void

    enum FlowError: LocalizedError {
        case invalidProfile
        case profileCaseConflict(existing: String)
        case invalidJamfURL
        case invalidGatewayHost(String)
        case invalidScopeID
        case missingJamfCLI
        case missingWorkspace
        /// Setting up `product` under `name` could replace the login of another product.
        case loginTaken(name: String, by: JamfCLIProduct, product: JamfCLIProduct)
        /// Setting up `name` could replace the login `workspace` uses.
        case loginInUse(name: String, workspace: String)
        /// Whether another workspace uses the login could not be told.
        case workspaceLoginsNotRead
        /// Whether `name` is a login of another product could not be told.
        case loginNotChecked(name: String)
        case workspaceHasConfig(String)
        /// The workspace's config.yaml was already there and does not load. `detail` is the
        /// decoder's key path and problem, nil when it names none.
        case configUnreadable(workspace: String, detail: String?)
        case processFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidProfile:
                L("Use a name without a line break or tab, that doesn't start or end with a space, and is short enough to be a folder name.")
            case .profileCaseConflict(let existing):
                L("A workspace named \(existing) already exists, and a name that differs from it only by letter case would share its folder. Choose a different name.")
            case .invalidJamfURL:
                L("Jamf Pro URL must start with https:// and include a valid host.")
            case .invalidGatewayHost(let problem):
                problem
            case .invalidScopeID:
                OnboardingFlow.scopeIDProblemText
            case .missingJamfCLI:
                L("Could not find jamf-cli on PATH.")
            case .loginTaken(let name, let owner, let product):
                L("jamf-cli already has a \(owner.displayName) login named \(name), and connecting \(product.displayName) under that name could replace it. Use another name, or remove that login in jamf-cli first.")
            case .loginInUse(let name, let workspace):
                L("""
                    The \(workspace) workspace already uses the jamf-cli login \(name), and \
                    connecting here could replace it. Use another name.
                    """)
            case .workspaceLoginsNotRead:
                L("""
                    The logins of the other workspaces could not be read, so nothing was \
                    sent. Check that the workspaces folder is connected and every \
                    config.yaml loads, then try again.
                    """)
            case .loginNotChecked(let name):
                L("jamf-cli could not say whether \(name) is already a login of another product, so nothing was sent. Check that jamf-cli works, or use another name.")
            case .missingWorkspace:
                L("Create the workspace before running this step.")
            case .workspaceHasConfig(let name):
                L("\(name) already has a config.yaml, so it was not made a Jamf Protect environment. That config.yaml was left as it is.")
            case .configUnreadable(let name, let detail):
                if let detail {
                    L("\(name) already has a config.yaml that cannot be read (\(LShown(detail))), so the workspace is not ready. Choose another name, or restore that file first. That config.yaml was left as it is.")
                } else {
                    L("\(name) already has a config.yaml that cannot be read, so the workspace is not ready. Choose another name, or restore that file first. That config.yaml was left as it is.")
                }
            case .processFailed(let message):
                message
            }
        }
    }

    var currentStep: Step = .welcome

    /// The product this run is setting up. Drives `stepSequence` and the
    /// firstReport routing. Defaults to `.pro`; set from `pendingProductPath`
    /// in `init`.
    var productPath: ProductPath = .pro

    // MARK: - Jamf Pro fields

    var proConnectionType: ProConnectionType = .oauth2

    var profileName = ""
    var jamfURL = ""
    var clientID = ""
    // Not observed, so a clear zeroes the stored bytes in place; the has-text Bool drives the UI.
    @ObservationIgnored var clientSecret = Data()
    /// True when the secure field has keystrokes but `clientSecret` is not yet finalized.
    var secretFieldHasText = false

    /// The Platform API scope level: which flag `config add-profile` sends. Organization level is
    /// not offered: it sends no scope header, and every call the app makes needs one.
    enum PlatformScope: String, CaseIterable, Sendable {
        case environment, tenant

        var label: String {
            switch self {
            case .environment: L("Environment")
            case .tenant: L("Tenant (legacy)")
            }
        }

        /// Shown under the scope picker in onboarding and Update credentials.
        static var caption: String {
            L("Environment is the level to use: it reaches Jamf Pro, Blueprints, Compliance Benchmarks and DDM. Tenant is legacy: direct Jamf Pro endpoints only, with no Compliance Benchmarks or Blueprints.")
        }

        var idFieldLabel: String {
            switch self {
            case .environment: L("Environment ID")
            case .tenant: L("Tenant ID")
            }
        }
    }

    // Platform Gateway additional fields
    var gatewayURL = "https://us.api.jamfcloud.com"
    /// The picker is on Other. Kept apart from `gatewayURL` so typing a host that names a region
    /// does not switch the picker under the field.
    var gatewayOtherSelected = false
    var platformScope: PlatformScope = .environment
    var platformScopeID = ""
    var platformClientID = ""
    @ObservationIgnored var platformClientSecret = Data()
    var platformSecretFieldHasText = false

    // MARK: - Jamf Protect fields

    var protectEnabled = false
    var protectURL = ""
    var protectClientID = ""
    @ObservationIgnored var protectClientSecret = Data()
    var protectSecretFieldHasText = false
    var protectProfileName = ""
    var isConnectingProtect = false
    var protectConnected = false
    var protectConnectionError: String?
    /// What recording the connection in config.yaml did not keep (a backup was made).
    var protectConfigNote: String?

    // MARK: - Jamf School fields

    var schoolURL = ""
    var schoolNetworkID = ""
    @ObservationIgnored var schoolAPIKey = Data()
    var schoolAPIKeyFieldHasText = false
    var schoolProfileName = ""
    var isConnectingSchool = false
    var schoolConnected = false
    var schoolConnectionError: String?
    /// What recording the connection in config.yaml did not keep (a backup was made).
    var schoolConfigNote: String?
    /// Platform API fields `school setup` writes onto the School profile itself: Jamf School's
    /// Platform API is never a profile of its own.
    var schoolPlatformEnabled = false
    var schoolPlatformRegion: GatewayRegion = .us
    var schoolPlatformTenantID = ""
    var schoolPlatformClientID = ""
    @ObservationIgnored var schoolPlatformClientSecret = Data()
    var schoolPlatformSecretFieldHasText = false
    /// The blueprints check after a setup that sent Platform fields; nil otherwise.
    var schoolPlatformCheck: SchoolPlatformCheck.Verdict?

    // MARK: - State flags

    private(set) var jamfCLIStatus: JamfCLIStatus = .checking
    var workspaceCreated = false
    var profileRegistered = false
    var connectionValidated = false
    var firstReportExitCode: Int32?

    /// The connection was checked: a Jamf Pro or Platform profile that validated, or a School
    /// profile whose Connect step confirmed it (School has no Validate step).
    var connectionConfirmed: Bool {
        productPath == .school ? schoolConnected : connectionValidated
    }

    /// The first report ran to the end, so setup is finished and only leaving the screen is left.
    var firstReportSucceeded: Bool { firstReportExitCode == 0 && !isRunningFirstReport }

    var isRegisteringProfile = false
    var isValidatingConnection = false
    var isRunningFirstReport = false

    var lastError: String?
    /// Workspace folders this run created (by profile name) and jamf-cli profiles it added, so
    /// Start over removes exactly those: a folder or profile that existed before is never listed.
    var createdWorkspaces: [String] = []
    var createdProfiles: [String] = []
    /// Workspaces whose config.yaml this run wrote, so only those get a `platform` slot.
    var configsWritten: Set<String> = []
    /// Logins the setup this one took over from made: the same person's own, minutes old, so the
    /// other product may be set up under the name.
    private(set) var replaceableLogins: Set<String> = []

    /// Goes on from `earlier`, which found that its product is not the one that is there.
    func takeOver(from earlier: OnboardingFlow) {
        configsWritten = earlier.configsWritten
        replaceableLogins = Set(earlier.createdProfiles)
    }
    var validationOutput: [CLIBridge.LogLine] = []
    var validationExitCode: Int32?
    /// The gateway's answer about a Platform API profile's scope ID; nil for OAuth2 profiles
    /// and before validation.
    var connectionCheck: ConnectionCheck.Verdict?
    var firstReportOutput: [CLIBridge.LogLine] = []
    /// "Run automatically" on the last step; on by default, as in the adopt-existing flow.
    var automation = AutomationSetupChoice()
    /// Optional scheduled-run webhook for the new workspace; written at Finish only when the URL
    /// is a usable https one. Never logged.
    var webhookProvider: NotifyConfig.Provider = .teams
    var webhookURL = ""

    private let installer = JamfCLIInstaller()
    /// Where a validated Platform API profile is recorded under its connection.
    @ObservationIgnored var connectionStore = ConnectionStore()
    private let installationProbe: InstallationProbe
    @ObservationIgnored let profileLister: ProfileLister
    @ObservationIgnored let profileRemover: ProfileRemover
    @ObservationIgnored let loginNamed: @Sendable (String) -> NamedLogin
    @ObservationIgnored let workspaceTrasher: WorkspaceTrasher
    /// The jamf-cli the Protect and School setups run, and the signature check before a secret
    /// goes to it; a test points them at a stub.
    @ObservationIgnored let binaryLocator: () -> URL?
    @ObservationIgnored let binaryGate: (URL) throws -> Void

    /// Runs no subprocess: `@State` builds this during a view update, and a child-process wait
    /// there spins the main run loop into a nested layout that aborts AttributeGraph. The
    /// jamf-cli probe is `refreshJamfCLIStatus()`, which a view starts from `.task`.
    init(
        installationProbe: @escaping InstallationProbe = { JamfCLIInstaller.currentInstallation() },
        profileLister: @escaping ProfileLister = OnboardingFlow.listJamfCLIProfiles,
        profileRemover: @escaping ProfileRemover = OnboardingFlow.removeJamfCLIProfile,
        loginNamed: @escaping @Sendable (String) -> NamedLogin = { NamedLogin.look(for: $0) },
        workspaceTrasher: @escaping WorkspaceTrasher = {
            try ProfileService.trashLocalWorkspace(profile: $0)
        },
        binaryLocator: @escaping () -> URL? = { CLIBridge().locate("jamf-cli") },
        binaryGate: @escaping (URL) throws -> Void = { try OnboardingFlow.signatureGate(binary: $0) }
    ) {
        self.installationProbe = installationProbe
        self.profileLister = profileLister
        self.profileRemover = profileRemover
        self.loginNamed = loginNamed
        self.workspaceTrasher = workspaceTrasher
        self.binaryLocator = binaryLocator
        self.binaryGate = binaryGate
        if let pending = Self.pendingProductPath {
            productPath = pending
            Self.pendingProductPath = nil
        }
        if let pending = Self.pendingProConnectionType {
            proConnectionType = pending
            Self.pendingProConnectionType = nil
        }
    }

    var jamfCLIInstalled: Bool {
        if case .installed = jamfCLIStatus { return true }
        return false
    }

    var jamfCLIVersion: String? {
        if case .installed(let version) = jamfCLIStatus { return version }
        return nil
    }

    var isCheckingJamfCLI: Bool { jamfCLIStatus == .checking }

    /// The ordered steps for the active `productPath`. The Jamf School sequence skips the
    /// Pro-only Authenticate / Validate / Add-products steps for `.schoolConnect`, which merges
    /// `school_cli` into the config.yaml the workspace step wrote.
    var stepSequence: [Step] {
        switch productPath {
        case .pro:
            [.welcome, .installCLI, .workspace, .authenticate, .validate,
             .addProducts, .firstReport]
        case .school:
            [.welcome, .installCLI, .workspace, .schoolConnect, .firstReport]
        }
    }

    /// 1-based position of `currentStep` within `stepSequence`.
    var stepPosition: Int { (stepSequence.firstIndex(of: currentStep) ?? 0) + 1 }

    /// Total number of steps in the active path.
    var stepCount: Int { stepSequence.count }

    var canAdvance: Bool {
        switch currentStep {
        case .welcome:
            true
        case .installCLI:
            jamfCLIInstalled
        case .workspace:
            isProfileNameValid
        case .authenticate:
            switch proConnectionType {
            case .oauth2:
                isProfileNameValid && isJamfURLValid && !clientID.trimmed.isEmpty
                    && (!clientSecret.isEmpty || secretFieldHasText) && !isRegisteringProfile
            case .platformGateway:
                isProfileNameValid && isGatewayURLValid
                    && isPlatformScopeIDValid
                    && !platformClientID.trimmed.isEmpty
                    && (!platformClientSecret.isEmpty || platformSecretFieldHasText)
                    && !isRegisteringProfile
            }
        case .validate:
            profileRegistered && !isValidatingConnection
        case .addProducts:
            // Protect is optional — always advanceable.
            !isConnectingProtect
        case .schoolConnect:
            // A School-only workspace needs a real, successful School
            // connection: only then is `school_cli` written and detection
            // resolves to Jamf School. Advancing without it would leave a
            // Pro-detected empty config.
            schoolConnected && !isConnectingSchool
        case .firstReport:
            !isRunningFirstReport
        }
    }

    /// Whether the School connect fields are complete enough to attempt a
    /// connection (used by the Connect button; canAdvance requires the
    /// connection to have actually succeeded).
    var canAttemptSchoolConnect: Bool {
        isSchoolURLValid
            && !schoolNetworkID.trimmed.isEmpty
            && (!schoolAPIKey.isEmpty || schoolAPIKeyFieldHasText)
            && (!schoolPlatformEnabled || isSchoolPlatformComplete)
            && !isConnectingSchool
    }

    /// The Platform API fields are all filled in, with a tenant ID jamf-cli can take.
    var isSchoolPlatformComplete: Bool {
        ConnectionEnvironments.isUsableID(schoolPlatformTenantID.trimmed)
            && !schoolPlatformClientID.trimmed.isEmpty
            && (!schoolPlatformClientSecret.isEmpty || schoolPlatformSecretFieldHasText)
    }

    var isProfileNameValid: Bool {
        ProfileService.isValid(profileName.trimmed)
    }

    /// What a validated field shows under it. A field nothing has been typed into shows its
    /// rule as a hint: marking it red reports a mistake the user has not made yet.
    enum FieldFeedback: Equatable {
        case hint, valid, invalid
    }

    static func feedback(for value: String, isValid: Bool) -> FieldFeedback {
        if value.trimmed.isEmpty { return .hint }
        return isValid ? .valid : .invalid
    }

    var isJamfURLValid: Bool {
        normalizedJamfURL != nil
    }

    var workspaceURL: URL? {
        ProfileService.workspaceURL(for: profileName.trimmed)
    }

    /// Where onboarding will create the workspace. Resolves through the
    /// configured root so it agrees with `workspaceURL` directly above — the
    /// two used to answer the same question differently once the root moved.
    var workspacePreviewPath: String {
        let name = profileName.trimmed.isEmpty ? L("<profile>") : profileName.trimmed
        return WorkspaceRootStore.displayPath(profile: name) + "/"
    }

    var brewCommand: String {
        installer.brewInstallCommand()
    }

    /// Looks for jamf-cli off the main actor, then publishes the answer.
    func refreshJamfCLIStatus() async {
        jamfCLIStatus = .checking
        let probe = installationProbe
        let installation = await Task.detached(priority: .userInitiated) { probe() }.value
        if let installation {
            jamfCLIStatus = .installed(version: installation.version)
        } else {
            jamfCLIStatus = .missing
        }
    }

    func nextStep() {
        let sequence = stepSequence
        guard let idx = sequence.firstIndex(of: currentStep), idx + 1 < sequence.count else {
            return
        }
        currentStep = sequence[idx + 1]
        lastError = nil
    }

    func previousStep() {
        let sequence = stepSequence
        guard let idx = sequence.firstIndex(of: currentStep), idx > 0 else { return }
        if currentStep == .authenticate {
            clearClientSecret()
            clearPlatformSecrets()
        }
        if currentStep == .addProducts {
            clearProductSecrets()
        }
        if currentStep == .schoolConnect {
            clearSchoolSecrets()
            // The workspace step can change the profile, so the connection is made again.
            schoolConnected = false
            schoolConnectionError = nil
        }
        if currentStep == .firstReport {
            // An earlier step can change the profile, so the first report is run again.
            firstReportExitCode = nil
        }
        currentStep = sequence[idx - 1]
        lastError = nil
    }

    func createWorkspace() throws {
        let profile = profileName.trimmed
        let existed = ProfileService.workspaceURL(for: profile)
            .map { FileManager.default.fileExists(atPath: $0.path) } ?? true
        // Platform or OAuth is chosen on a later step; a Platform registration adds its slot.
        if try Self.createJamfCLIOnlyWorkspace(
            for: profile, as: .init(school: productPath == .school)) {
            configsWritten.insert(profile)
        } else if productPath == .school, configsWritten.contains(profile) {
            // Set up Jamf School after the check found no Jamf Pro: this setup's own file.
            try ProfilesConfigWriter.schoolTakesTheMDMSlot(workspace: profile)
        }
        if !existed, !createdWorkspaces.contains(profile) { createdWorkspaces.append(profile) }
        workspaceCreated = true
        lastError = nil
    }

    /// The folders of `profile`'s workspace, private to this user and kept out of Spotlight.
    /// Add environments creates its workspaces through this too.
    nonisolated static func createWorkspaceFolders(for profile: String) throws {
        guard ProfileService.isValid(profile) else { throw FlowError.invalidProfile }
        guard let workspace = ProfileService.workspaceURL(for: profile) else {
            throw FlowError.invalidProfile
        }
        // Checked before jamf-cli has a profile by this name: the connection
        // scaffold would otherwise overwrite that workspace's config.yaml.
        if let existing = ProfileService.caseVariantWorkspace(of: profile) {
            throw FlowError.profileCaseConflict(existing: existing)
        }

        let isNew = WorkspacePaths.isNewWorkspace(workspace)
        try WorkspacePaths.createWorkspaceFolders(
            at: workspace, root: ProfileService.workspacesRoot())

        // Spotlight exclusion (security audit C-02): without this marker, the
        // workspace contents (device serials, usernames, compliance findings)
        // get indexed and become queryable system-wide via `mdfind`, leak via
        // universal search, and end up in iCloud / Time Machine metadata.
        // `.metadata_never_index` is the documented opt-out for `mdimport`. Only into a workspace
        // with no config.yaml yet: one that has it keeps what its owner chose (the migration
        // backfills).
        if isNew { WorkspaceMigration.dropNeverIndexMarker(at: workspace) }

        // Backfill: tighten any 0644 artifacts a previous version of the app
        // (or a prior CLI run with default umask) left behind. Cheap because
        // newly created workspaces have no files; expensive only on a long-
        // standing workspace, which is exactly when we want to do it (audit
        // C-03 documented an inflection on 2026-05-01 where some writers got
        // the chmod and others didn't).
        WorkspacePermissionHardener.tighten(profile: profile)
    }

    func registerJamfCLIProfile() async throws {
        switch proConnectionType {
        case .oauth2:
            try await registerOAuth2Profile()
        case .platformGateway:
            try await registerPlatformGatewayProfile()
        }
        // Update credentials can switch a profile's auth method or scope level. Collect and
        // the health strip read both through ProfileAuthMethod's process-lifetime cache,
        // which kept the old answer, and skipped kinds, until Settings opened or a relaunch.
        ProfileAuthMethod.invalidateCache()
        PlatformTwin.invalidateCache()
        if proConnectionType == .platformGateway, profileRegistered {
            try recordOwnPlatformSlot(profileName.trimmed)
        }
    }

    private func registerOAuth2Profile() async throws {
        guard let binary = binaryLocator() else { throw FlowError.missingJamfCLI }
        try binaryGate(binary)
        guard let url = normalizedJamfURL else { throw FlowError.invalidJamfURL }
        guard isProfileNameValid else { throw FlowError.invalidProfile }

        isRegisteringProfile = true
        defer { isRegisteringProfile = false }
        if let taken = await loginTaken(profileName.trimmed, for: .pro) { throw taken }

        // jamf-cli config add-profile only reads the Client ID and Client Secret
        // from a controlling TTY (see golang.org/x/term). Allocate a pty so the
        // GUI can drive the prompts without launching an interactive terminal.
        // The "\n" terminator is what the term reader uses to delimit each value.
        var stdinData = Self.proOAuth2Stdin(clientID: clientID.trimmed, clientSecret: clientSecret)
        defer {
            stdinData.resetBytes(in: 0..<stdinData.count)
            clearClientSecret()
        }

        let isNew = await isNewProfile(profileName.trimmed)
        let result = try await Self.runWithPTY(
            executable: binary,
            arguments: Self.proOAuth2Arguments(
                profile: profileName.trimmed, url: url.absoluteString),
            stdin: stdinData
        )

        guard result.exitCode == 0 else {
            let combined = redactedCredentialOutput(result.combined.trimmed)
            let message = combined.isEmpty ? L("jamf-cli exited \(result.exitCode).") : combined
            throw FlowError.processFailed(message)
        }

        if isNew { noteCreatedProfile(profileName.trimmed) }
        profileRegistered = true
        connectionValidated = false
        validationExitCode = nil
        validationOutput.removeAll()
        connectionCheck = nil
        lastError = nil
    }

    private func registerPlatformGatewayProfile() async throws {
        guard let gatewayURL = normalizedGatewayURL else {
            throw FlowError.invalidGatewayHost(
                GatewayRegion.problem(with: self.gatewayURL) ?? GatewayRegion.invalidHostText)
        }
        guard isPlatformScopeIDValid else { throw FlowError.invalidScopeID }
        guard let binary = binaryLocator() else { throw FlowError.missingJamfCLI }
        try binaryGate(binary)
        guard isProfileNameValid else { throw FlowError.invalidProfile }

        isRegisteringProfile = true
        defer { isRegisteringProfile = false }
        if let taken = await loginTaken(profileName.trimmed, for: .pro) { throw taken }

        defer { clearPlatformSecrets() }

        let isNew = await isNewProfile(profileName.trimmed)
        try await Self.registerPlatformProfile(
            binary: binary,
            profile: profileName.trimmed,
            gatewayURL: gatewayURL,
            scope: platformScope,
            scopeID: platformScopeID.trimmed,
            clientID: platformClientID.trimmed,
            clientSecret: platformClientSecret
        )

        if isNew { noteCreatedProfile(profileName.trimmed) }
        profileRegistered = true
        connectionValidated = false
        validationExitCode = nil
        validationOutput.removeAll()
        connectionCheck = nil
        lastError = nil
    }

    /// A Platform API workspace collects the Platform kinds as its own profile, so the block
    /// this run wrote names it in `platform` too. A config.yaml that was already there is left.
    func recordOwnPlatformSlot(
        _ profile: String, appSupport: URL = AppSupport.directory()
    ) throws {
        guard configsWritten.contains(profile) else { return }
        try ProfilesConfigWriter.save(
            .platform, to: profile, workspace: profile, appSupport: appSupport)
    }

    // MARK: - Registration (Protect on the Pro path, School on the School path)

    /// The login name the connect sheet starts with: a Protect-only workspace's own name, the
    /// only one it runs on.
    nonisolated static func suggestedProtectLogin(for workspace: String) -> String {
        ProfilesConfigWriter.protectLoginRefusal("protect", workspace: workspace) == nil
            ? "protect" : workspace
    }

    /// The other workspace that uses the login `name`, nil when none does or `workspace` uses it
    /// too. `isNew` is a workspace this setup made; it and one not made yet have used no login.
    /// Throws when nobody is found and the logins of some workspace could not be read.
    nonisolated private static func otherWorkspace(
        using name: String, than workspace: String, isNew: Bool
    ) throws -> String? {
        let root = ProfileService.workspacesRoot()
        if !isNew, ProfileService.hasWorkspace(workspace, under: root) {
            let own = EnvironmentProfiles.read(workspace: workspace, under: root)
            if name == workspace || own.connectedProfiles.contains(name) { return nil }
        }
        let uses = try workspaceFolders(under: root).map {
            loginUse(of: name, in: $0, except: workspace)
        }
        for case .usedBy(let other) in uses { return other }
        if uses.contains(.notRead) { throw FlowError.workspaceLoginsNotRead }
        return nil
    }

    nonisolated private static func workspaceFolders(under root: URL) throws -> [URL] {
        do {
            return try ProfileService.rootEntries(of: root, options: [.skipsHiddenFiles])
        } catch {
            // No default folder is a first setup; a chosen one may be on a share not connected.
            if WorkspaceRootStore.isDefault(root), !ConfigLoader.isPresent(root) { return [] }
            throw FlowError.workspaceLoginsNotRead
        }
    }

    private enum LoginUse: Equatable {
        case none, notRead
        case usedBy(String)
    }

    /// Whether the workspace in `folder` uses the login `name`, or one that differs only by letter
    /// case. `workspace` itself is not asked.
    nonisolated private static func loginUse(
        of name: String, in folder: URL, except workspace: String
    ) -> LoginUse {
        guard let other = ProfileName.name(fromPathComponent: folder.lastPathComponent),
              ProfileName.folderKey(other) != ProfileName.folderKey(workspace) else { return .none }
        let config = folder.appendingPathComponent("config.yaml")
        guard ConfigLoader.isPresent(config) else {
            // A link to a folder that is not there now.
            return FileManager.default.fileExists(atPath: folder.path) ? .none : .notRead
        }
        let environment = EnvironmentProfiles.read(configURL: config, workspace: other)
        let named = ([other] + environment.connectedProfiles).map(ProfileName.folderKey)
        if named.contains(ProfileName.folderKey(name)) { return .usedBy(other) }
        return environment.unreadable == nil ? .none : .notRead
    }

    /// The refusal when `name` is, or may be, a login of another product or one another workspace
    /// uses, asked by every setup before anything is sent: `config add-profile` writes over the
    /// login that has the name, and jamf-cli does not say that `protect setup` and `school setup`
    /// keep it.
    private func loginTaken(_ name: String, for product: JamfCLIProduct) async -> FlowError? {
        if replaceableLogins.contains(name) { return nil }
        let loginNamed = loginNamed
        let found = await Task.detached(priority: .userInitiated) { loginNamed(name) }.value
        switch found {
        // Another workspace may name a login this Mac does not have yet.
        case .free: break
        case .notRead: return .loginNotChecked(name: name)
        case .taken(let spelled, .unknown) where product != .pro:
            return .loginNotChecked(name: spelled)
        case .taken(let spelled, let owner):
            // An unknown product is handled like Jamf Pro.
            let same = owner == product || (owner == .unknown && product == .pro)
            guard same, spelled == name else {
                return .loginTaken(name: spelled, by: owner, product: product)
            }
            if createdProfiles.contains(name) { return nil }
        }
        // A Jamf Pro or Jamf School login has its workspace's name.
        let workspace = product == .protect ? profileName.trimmed : name
        let isNew = configsWritten.contains(workspace)
        return await Task.detached(priority: .userInitiated) { () -> FlowError? in
            do {
                return try Self.otherWorkspace(using: name, than: workspace, isNew: isNew)
                    .map { .loginInUse(name: name, workspace: $0) }
            } catch {
                return .workspaceLoginsNotRead
            }
        }.value
    }

    func registerProtectProfile() async {
        protectConnected = false
        protectConnectionError = nil
        protectConfigNote = nil

        let name = protectProfileName.trimmed
        guard ProfileService.isValid(name) else {
            protectConnectionError = FlowError.invalidProfile.localizedDescription
            return
        }
        // Before jamf-cli saves a login this workspace could not run on.
        let workspace = profileName.trimmed
        // Set before the first suspension, so the button cannot start a second setup.
        isConnectingProtect = true
        defer { isConnectingProtect = false }
        if let refused = await Task.detached(priority: .userInitiated, operation: {
            ProfilesConfigWriter.protectLoginRefusal(name, workspace: workspace)
        }).value {
            protectConnectionError = refused.localizedDescription
            return
        }
        guard let binary = binaryLocator() else {
            protectConnectionError = FlowError.missingJamfCLI.localizedDescription
            return
        }
        // The client secret goes to this binary, so it passes the same signature gate as
        // the Jamf Pro paths. A binary that fails it is not retried with the same secret.
        do {
            try binaryGate(binary)
        } catch {
            protectConnectionError = error.localizedDescription
            clearProtectSecret()
            return
        }
        // S1: reject http:// URLs before any secret reaches the PTY.
        // Mirrors the Platform Gateway guard at registerPlatformGatewayProfile().
        guard isProtectURLValid else {
            protectConnectionError = FlowError.invalidJamfURL.localizedDescription
            return
        }

        if let taken = await loginTaken(name, for: .protect) {
            protectConnectionError = taken.localizedDescription
            return
        }

        var stdinData = Self.protectStdin(
            clientID: protectClientID.trimmed, clientSecret: protectClientSecret
        )
        defer {
            stdinData.resetBytes(in: 0..<stdinData.count)
            clearProtectSecret()
        }

        let isNew = await isNewProfile(name)
        let previousDefault = ProductSetupChecks.defaultProfile()
        do {
            let result = try await Self.runWithPTY(
                executable: binary,
                arguments: Self.protectArguments(
                    profile: name, url: protectURL.trimmed
                ),
                stdin: stdinData
            )
            guard result.exitCode == 0 else {
                let redacted = protectRedactedOutput(result.combined.trimmed)
                let msg = redacted.isEmpty ? L("jamf-cli exited \(result.exitCode).") : redacted
                protectConnectionError = msg
                return
            }
            if isNew { noteCreatedProfile(name) }
        } catch {
            protectConnectionError = error.localizedDescription
            return
        }

        // The checks read the saved profile, so the secret goes now rather than after them.
        stdinData.resetBytes(in: 0..<stdinData.count)
        clearProtectSecret()
        let defaultNote = await ProductSetupChecks.restoreDefault(
            previous: previousDefault, setUp: name, binary: binary)
        let checkNote: String?
        switch await ProductSetupChecks.checkCredentials(
            .protect, profile: name, runner: ConnectionCheck.runner(binary: binary)) {
        case .failed(let message):
            protectConnectionError = ProductSetupChecks.joined(message, defaultNote)
            return
        case .note(let note): checkNote = note
        case .accepted: checkNote = nil
        }

        do {
            try recordProtectConnection(profileSlug: profileName.trimmed, protectProfileName: name)
            protectConfigNote = ProductSetupChecks.joined(protectConfigNote, checkNote, defaultNote)
        } catch {
            protectConnectionError = ProductSetupChecks.joined(
                "Connected, but config update failed: \(error.englishDescription)",
                checkNote, defaultNote)
        }
    }

    /// Writes protect.enabled + protect.profile into the workspace config after setup
    /// succeeded, and keeps what the write did not keep as `protectConfigNote`.
    func recordProtectConnection(profileSlug: String, protectProfileName: String) throws {
        protectConfigNote = try writeProtectConfig(
            profileSlug: profileSlug, protectProfileName: protectProfileName).statusLine
        protectConnected = true
        protectEnabled = true
    }

    func registerSchoolProfile() async {
        schoolConnected = false
        schoolConnectionError = nil
        schoolConfigNote = nil
        schoolPlatformCheck = nil

        let name = schoolProfileName.trimmed
        guard ProfileService.isValid(name) else {
            schoolConnectionError = FlowError.invalidProfile.localizedDescription
            return
        }
        guard let binary = binaryLocator() else {
            schoolConnectionError = FlowError.missingJamfCLI.localizedDescription
            return
        }
        // The API key goes to this binary, so it passes the same signature gate as the
        // Jamf Pro paths. A binary that fails it is not retried with the same secrets.
        do {
            try binaryGate(binary)
        } catch {
            schoolConnectionError = error.localizedDescription
            clearSchoolSecrets()
            return
        }
        // S1: reject http:// URLs before any secret reaches the PTY.
        // Mirrors the Platform Gateway guard at registerPlatformGatewayProfile().
        guard isSchoolURLValid else {
            schoolConnectionError = FlowError.invalidJamfURL.localizedDescription
            return
        }
        // With the switch on, a blank tenant ID would send the setup an empty prompt answer.
        guard !schoolPlatformEnabled || isSchoolPlatformComplete else {
            schoolConnectionError = FlowError.invalidScopeID.localizedDescription
            return
        }

        isConnectingSchool = true
        defer { isConnectingSchool = false }
        if let taken = await loginTaken(name, for: .school) {
            schoolConnectionError = taken.localizedDescription
            return
        }

        let sendsPlatform = schoolPlatformEnabled
        var stdinData = schoolSetupStdin()
        defer {
            stdinData.resetBytes(in: 0..<stdinData.count)
            clearSchoolSecrets()
        }

        let isNew = await isNewProfile(name)
        let previousDefault = ProductSetupChecks.defaultProfile()
        do {
            let result = try await Self.runWithPTY(
                executable: binary,
                arguments: Self.schoolArguments(
                    profile: name, url: Self.normalizedSchoolURL(schoolURL) ?? schoolURL.trimmed
                ),
                stdin: stdinData
            )
            guard result.exitCode == 0 else {
                let redacted = schoolRedactedOutput(result.combined.trimmed)
                let msg = redacted.isEmpty ? L("jamf-cli exited \(result.exitCode).") : redacted
                schoolConnectionError = msg
                return
            }
            if isNew { noteCreatedProfile(name) }
        } catch {
            schoolConnectionError = error.localizedDescription
            return
        }

        // The checks read the saved profile, so the secrets go now rather than after them.
        stdinData.resetBytes(in: 0..<stdinData.count)
        clearSchoolSecrets()
        let defaultNote = await ProductSetupChecks.restoreDefault(
            previous: previousDefault, setUp: name, binary: binary)
        let checkNote: String?
        switch await ProductSetupChecks.checkCredentials(
            .school, profile: name, runner: ConnectionCheck.runner(binary: binary)) {
        case .failed(let message):
            schoolConnectionError = ProductSetupChecks.joined(message, defaultNote)
            return
        case .note(let note): checkNote = note
        case .accepted: checkNote = nil
        }

        do {
            try recordSchoolConnection(profileSlug: profileName.trimmed, schoolProfileName: name)
            schoolConfigNote = ProductSetupChecks.joined(schoolConfigNote, checkNote, defaultNote)
        } catch {
            schoolConnectionError = ProductSetupChecks.joined(
                "Connected, but config update failed: \(error.englishDescription)",
                checkNote, defaultNote)
        }
        // A rejected answer keeps the profile: the School API key works without the gateway.
        if sendsPlatform {
            schoolPlatformCheck = await SchoolPlatformCheck.run(
                profile: name, workspace: profileName.trimmed,
                runner: ConnectionCheck.runner(binary: binary))
        }
    }

    /// `schoolStdin` from the School fields: the Platform API answers only with the switch on.
    func schoolSetupStdin() -> Data {
        Self.schoolStdin(
            networkID: schoolNetworkID.trimmed, apiKey: schoolAPIKey,
            platform: schoolPlatformEnabled
                ? (schoolPlatformRegion, schoolPlatformTenantID.trimmed,
                   schoolPlatformClientID.trimmed, schoolPlatformClientSecret)
                : nil)
    }

    /// Writes school_cli.enabled + school_cli.profile into the workspace config after setup
    /// succeeded, and keeps what the write did not keep as `schoolConfigNote`.
    func recordSchoolConnection(profileSlug: String, schoolProfileName: String) throws {
        schoolConfigNote = try writeSchoolConfig(
            profileSlug: profileSlug, schoolProfileName: schoolProfileName).statusLine
        schoolConnected = true
    }

    /// Connect Jamf School as the workspace's PRIMARY product (School-only path).
    ///
    /// On the Jamf School path the workspace profile itself is the School
    /// jamf-cli profile — there is no separate Pro profile — so the School
    /// setup uses `profileName` and `writeSchoolConfig` wires
    /// `school_cli.enabled/profile = <profileName>` into that workspace's
    /// config.yaml, which is exactly what `ProfileProductType.detect` reads to
    /// route the workspace to Jamf School. A Jamf Pro workspace never records a
    /// School connection: a profile other than its own would route nothing to School.
    func connectSchoolAsPrimary() async {
        schoolProfileName = profileName.trimmed
        await registerSchoolProfile()
    }

    // MARK: - Pure argument builders (testable without PTY)

    /// Arguments for `jamf-cli config add-profile` using OAuth2 auth. The name goes last,
    /// after `--`, so one starting with `-` is not read as a flag. `--no-verify` keeps Save a
    /// local write, so the Validate step stays the connection check.
    static func proOAuth2Arguments(profile: String, url: String) -> [String] {
        ["config", "add-profile",
         "--url", url,
         "--auth-method", "oauth2",
         "--no-color", "--no-verify", "--", profile]
    }

    /// stdin bytes for OAuth2 profile registration (clientID\nclientSecret\n).
    ///
    /// The secret's bytes are copied straight in, never through a String. The caller wipes the
    /// returned Data and its own copy of the secret in a `defer`.
    static func proOAuth2Stdin(clientID: String, clientSecret: Data) -> Data {
        var data = Data()
        data.append(contentsOf: clientID.utf8)
        data.append(0x0A)
        data.append(clientSecret)
        data.append(0x0A)
        return data
    }

    /// Arguments for `jamf-cli config add-profile` using Platform Gateway auth. Sends exactly one
    /// scope flag (`--environment-id` / `--tenant-id`); the flags are mutually exclusive. The
    /// name goes last, after `--`, and `--no-verify` is passed, as for OAuth2.
    static func platformGatewayArguments(
        profile: String, gatewayURL: String, scope: PlatformScope, scopeID: String
    ) -> [String] {
        var args = ["config", "add-profile",
                     "--auth-method", "platform"]
        switch scope {
        case .environment: args += ["--environment-id", scopeID]
        case .tenant: args += ["--tenant-id", scopeID]
        }
        return args + ["--url", gatewayURL, "--no-color", "--no-verify", "--", profile]
    }

    /// stdin bytes for Platform Gateway profile registration (clientID\nclientSecret\n).
    ///
    /// Built and wiped as `proOAuth2Stdin` is.
    static func platformGatewayStdin(clientID: String, clientSecret: Data) -> Data {
        var data = Data()
        data.append(contentsOf: clientID.utf8)
        data.append(0x0A)
        data.append(clientSecret)
        data.append(0x0A)
        return data
    }

    /// Arguments for `jamf-cli protect setup`.
    static func protectArguments(profile: String, url: String) -> [String] {
        ["protect", "setup",
         "--profile-name", profile,
         "--url", url,
         "--no-color"]
    }

    /// stdin bytes for Protect setup (clientID\nclientSecret\n).
    ///
    /// Built and wiped as `proOAuth2Stdin` is.
    static func protectStdin(clientID: String, clientSecret: Data) -> Data {
        var data = Data()
        data.append(contentsOf: clientID.utf8)
        data.append(0x0A)
        data.append(clientSecret)
        data.append(0x0A)
        return data
    }

    /// Arguments for `jamf-cli school setup`.
    static func schoolArguments(profile: String, url: String) -> [String] {
        ["school", "setup",
         "--profile-name", profile,
         "--url", url,
         "--no-color"]
    }

    /// stdin bytes for School setup, in jamf-cli's prompt order: Network ID, API key, then
    /// "Configure Platform API access for blueprints?" answered `n`, or `y` followed by the
    /// region number, tenant ID, client ID and client secret.
    ///
    /// Built and wiped as `proOAuth2Stdin` is.
    static func schoolStdin(
        networkID: String, apiKey: Data,
        platform: (region: GatewayRegion, tenantID: String, clientID: String,
                   clientSecret: Data)? = nil
    ) -> Data {
        var data = Data()
        data.append(contentsOf: networkID.utf8)
        data.append(0x0A)
        data.append(apiKey)
        data.append(0x0A)
        guard let platform else {
            data.append(contentsOf: "n\n".utf8)
            return data
        }
        data.append(contentsOf: "y\n\(platform.region.setupChoice)\n".utf8)
        for line in [platform.tenantID, platform.clientID] {
            data.append(contentsOf: line.utf8)
            data.append(0x0A)
        }
        data.append(platform.clientSecret)
        data.append(0x0A)
        return data
    }

    func validateRegisteredProfile() async {
        validationOutput.removeAll()
        validationExitCode = nil
        connectionValidated = false
        connectionCheck = nil
        lastError = nil

        let profile = profileName.trimmed
        guard ProfileService.isValid(profile) else {
            lastError = FlowError.invalidProfile.localizedDescription
            return
        }

        isValidatingConnection = true
        defer { isValidatingConnection = false }

        let exit: Int32
        do {
            exit = try await CLIBridge().validateConnection(profile: profile) { [weak self] line in
                Task { @MainActor in self?.validationOutput.append(line) }
            }
        } catch {
            validationExitCode = -1
            lastError = error.localizedDescription
            return
        }

        validationExitCode = exit
        guard exit == 0 else {
            lastError = L("jamf-cli config validate failed for \(profile). Review the URL, client ID, secret, and API role privileges, then retry.")
            return
        }
        guard proConnectionType == .platformGateway else {
            connectionValidated = true
            return
        }
        applyConnectionCheck(await runConnectionCheck(profile: profile))
    }

    private func runConnectionCheck(profile: String) async -> ConnectionCheck.Verdict {
        guard let runner = ConnectionCheck.liveRunner() else { return .undecided(exitCode: nil) }
        return await ConnectionCheck.run(profile: profile, runner: runner)
    }

    /// Only an answering Jamf Pro validates. A rejected ID stays unvalidated, an unconfirmed one
    /// or one whose check lacks a permission offers Continue without validating (the ID passed
    /// the gateway; only the data that needs the permission is missing), and an environment with
    /// no Jamf Pro is probably Jamf School: the banner points to a School workspace and offers no
    /// way on with this profile.
    func applyConnectionCheck(_ verdict: ConnectionCheck.Verdict) {
        connectionCheck = verdict
        switch verdict {
        case .accepted: connectionValidated = true
        case .rejectedID, .noJamfPro, .missingPermission, .undecided: connectionValidated = false
        }
        if connectionValidated { recordConnectionMember(for: verdict) }
    }

    /// Records the validated profile under a Connection on this Mac (`ConnectionStore`). A write
    /// failure is logged without the scope ID and does not fail setup: the profile works
    /// without the grouping.
    private func recordConnectionMember(for verdict: ConnectionCheck.Verdict) {
        let profile = profileName.trimmed
        let scopeID = platformScopeID.trimmed
        guard proConnectionType == .platformGateway,
              ProfileService.isValid(profile), !scopeID.isEmpty else { return }
        let product: Connection.Member.Product
        if case .accepted = verdict { product = .pro } else { product = .unknown }
        do {
            try connectionStore.recordMember(
                profile: profile, scopeID: scopeID, product: product,
                region: .region(forGatewayURL: normalizedGatewayURL ?? gatewayURL.trimmed),
                level: platformScope == .tenant ? .tenant : .environment)
        } catch {
            AppLogger.auth.warning(
                """
                OnboardingFlow: could not record the connection: \
                \(error.englishDescription, privacy: .private)
                """
            )
        }
    }

    /// "Continue without validating" after a failed validation. For a Platform API profile,
    /// not after the gateway rejected the ID (spec §10.4).
    var offersContinueWithoutValidating: Bool {
        guard !connectionValidated, canAdvance, let exit = validationExitCode else { return false }
        guard proConnectionType == .platformGateway, exit == 0 else { return exit != 0 }
        switch connectionCheck {
        case .undecided, .missingPermission: return true
        case .accepted, .rejectedID, .noJamfPro, nil: return false
        }
    }

    /// One first-report stage (collect or generate) for a profile, streaming log lines. The
    /// `Date` is the run's start, one for all stages, so the collect and the report that
    /// follows date the day's summary the same across midnight.
    typealias FirstReportStep = (
        String, Date, @escaping @Sendable (CLIBridge.LogLine) -> Void
    ) async throws -> Int32

    /// Whether the first report's pill says PARTIAL: a workbook written without some sheets
    /// (exit 7). Any other nonzero exit is the exit code itself.
    nonisolated static func isPartialReport(exit: Int32) -> Bool {
        exit != 0 && CLIBridge.reportWasWritten(exit: exit)
    }

    /// Runs the first report. The Jamf Pro path collects (refresh + inventory
    /// tiers only) before generating, so a fresh workspace with no CSV has
    /// cached data to render — `generate` alone throws `noCachedData` on a
    /// brand-new workspace. The per-device scan tier is skipped here so a
    /// large fleet's first report doesn't wait on it; it runs later on
    /// schedule or via Collect now. The Jamf School path collects too (the
    /// collect routes it to the School loop) and then writes the School
    /// workbook: `schoolGenerate` only reads snapshots, so without the collect
    /// the first School workbook had no sheets.
    ///
    /// `collect` / `generate` / `schoolGenerate` default to the real `CLIBridge`
    /// calls; tests inject spies to prove ordering without spawning jamf-cli.
    func runFirstReport(
        workspaceStore: WorkspaceStore,
        now: Date = Date(),
        collect: @escaping FirstReportStep = { profile, now, onLine in
            try await WorkspaceStore.recordingCollect(
                profile: profile, honesty: CollectHonestyWatcher()
            ) { recorded in
                try await CLIBridge().collect(
                    profile: profile, tiers: [.refresh, .inventory], force: true, now: now,
                    onLine: { onLine($0); recorded($0) }
                )
            }.exit
        },
        generate: @escaping FirstReportStep = { profile, now, onLine in
            try await CLIBridge.holdingGenerate {
                let bridge = CLIBridge()
                return try await bridge.exitOrWorkbookFailure(
                    bridge.generate(profile: profile, now: now, onLine: onLine))
            }
        },
        schoolGenerate: @escaping FirstReportStep = { profile, now, onLine in
            try await CLIBridge.holdingGenerate {
                let bridge = CLIBridge()
                return try await bridge.exitOrWorkbookFailure(
                    bridge.schoolGenerate(profile: profile, now: now, onLine: onLine))
            }
        }
    ) async {
        firstReportOutput.removeAll()
        firstReportExitCode = nil
        lastError = nil

        isRunningFirstReport = true
        defer { isRunningFirstReport = false }

        let profile = profileName.trimmed
        let onLine: @Sendable (CLIBridge.LogLine) -> Void = { [weak self] line in
            Task { @MainActor in self?.firstReportOutput.append(line) }
        }

        let collectExit: Int32
        do {
            collectExit = try await collect(profile, now, onLine)
        } catch {
            firstReportExitCode = -1
            lastError = error.localizedDescription
            return
        }
        guard collectExit == 0 else {
            let failure = CLIBridge.collectFailureExit(collectExit)
            firstReportExitCode = failure
            // The pill reads the run's verdict (`failure`); the note names the collect's own exit.
            lastError = L("Collect exited \(collectExit) — check the log above.")
            return
        }

        let exit: Int32
        do {
            let step = productPath == .school ? schoolGenerate : generate
            exit = try await step(profile, now, onLine)
        } catch let error as ReportEngineError where error.saysWhyNoWorkbook {
            // The run ended by itself, with exit 1; the sentence says more than the code.
            firstReportExitCode = 1
            lastError = error.localizedDescription
            return
        } catch {
            firstReportExitCode = -1
            lastError = error.localizedDescription
            return
        }
        await finishFirstReport(exit: exit, workspaceStore: workspaceStore)
    }

    /// Shared "generate finished" bookkeeping for both product paths.
    private func finishFirstReport(exit: Int32, workspaceStore: WorkspaceStore) async {
        // The app's own code for the snapshot check is not an exit to show.
        firstReportExitCode = exit == CLIBridge.exitCodeSnapshotCheck ? 1 : exit
        if exit == 0 {
            await finishSetup(in: workspaceStore)
        } else if CLIBridge.reportWasWritten(exit: exit) {
            // Written without some sheets, or with an HTML that lacks a source: setup does not
            // finish on a first report that is not whole, and Skip & finish stays open for the
            // person who accepts that. The log on this step names what is missing.
            lastError = L("The report was written without some of its data. The log above says what is missing.")
        } else {
            lastError = exit == CLIBridge.exitCodeSnapshotCheck
                ? L("""
                    The snapshot check stopped the report. The log above says what failed and \
                    what to do.
                    """)
                : L("Generate exited \(exit) — check the log above.")
        }
    }

    /// Point the app at the profile setup just created, leaving demo mode first.
    ///
    /// Then applies the last step's choices: the webhook and the automation policy, also when
    /// setup started in demo mode, unless the store is still in demo mode because no real
    /// profile was found. Automation is only ever turned on here, never off.
    func finishSetup(in workspaceStore: WorkspaceStore) async {
        // A finished setup keeps what it made: Start over no longer applies, and the run is
        // not parked when its tab goes away.
        createdProfiles = []
        createdWorkspaces = []
        if workspaceStore.demoMode {
            workspaceStore.setDemoMode(false)
        } else {
            AppSupport.defaults.removeObject(forKey: WorkspaceStore.forceDemoModeKey)
            workspaceStore.reloadFromDisk()
        }
        guard !workspaceStore.demoMode else { return }
        // From the Add sheet another workspace is still active; Overview should open on this one.
        let created = profileName.trimmed
        if workspaceStore.profile != created,
           workspaceStore.profiles.contains(where: { $0.name == created }) {
            workspaceStore.setProfile(created)
        }
        saveWebhook(in: workspaceStore)
        let base = AutomationPolicy.current()
        guard automation.enabled, !base.isManaged else { return }
        AppSupport.defaults.set(
            automation.applied(to: base).serialize(), forKey: AutomationPolicy.storageKey)
        await workspaceStore.applyAutomationPolicy()
        workspaceStore.warnIfTickerNeedsApproval()
    }

    /// Whether the typed webhook would be written: `NotifyConfig.isUsable`, the send gate.
    var isWebhookUsable: Bool {
        NotifyConfig(
            enabled: true, provider: webhookProvider.rawValue, url: webhookURL, detail: nil
        ).isUsable
    }

    private func saveWebhook(in workspaceStore: WorkspaceStore) {
        guard isWebhookUsable else { return }
        do {
            try NotifyConfigWriter.save(
                enabled: true, provider: webhookProvider.rawValue, url: webhookURL,
                detail: NotifyConfig.Detail.full.rawValue, profile: profileName.trimmed)
        } catch {
            // The reason is left out: a config error can quote the file.
            AppLogger.webhook.warning("onboarding: could not save the notify block")
            workspaceStore.toast = Toast(
                message: L("Setup finished, but the webhook was not saved — add it under Automation › Notifications"),
                style: .warning)
        }
    }

    /// Verifies the jamf-cli binary's code signature before credentials are passed to it.
    ///
    /// Extracted from `registerJamfCLIProfile` so the gate logic can be exercised
    /// in tests without spawning a PTY or requiring a live jamf-cli binary. The
    /// defaulted parameters reflect production behaviour; tests override them.
    ///
    /// - Parameters:
    ///   - binary: The resolved URL of the jamf-cli binary to inspect.
    ///   - enforce: Whether the gate is active. Defaults to `JamfCLIIdentity.enforceSignatureCheck`.
    ///   - expectedTeamID: The Team ID the binary must be signed by. Defaults to
    ///     `JamfCLIIdentity.expectedTeamID`.
    ///   - verify: Closure that performs the actual signature check. Defaults to
    ///     `CodeSignVerifier.verify(url:expectedTeamID:)`.
    /// - Throws: `FlowError.processFailed` when enforcement is on and verification fails.
    ///
    /// `nonisolated`, so `runWithPTY` can repeat the gate at launch off the main actor.
    nonisolated static func signatureGate(
        binary: URL,
        enforce: Bool = JamfCLIIdentity.enforceSignatureCheck,
        expectedTeamID: String? = JamfCLIIdentity.expectedTeamID,
        verify: @Sendable (URL, String) -> Bool = { CodeSignVerifier.verify(url: $0, expectedTeamID: $1) }
    ) throws {
        if enforce {
            // Through the fingerprint cache, so the launch-time check is a cache hit.
            guard let teamID = expectedTeamID,
                  case .success = JamfCLIIdentity.ensureVerifiedJamfCLI(
                    executable: binary, expectedTeamID: teamID, verify: verify)
            else {
                throw FlowError.processFailed(
                    L("jamf-cli signature verification failed — binary may be untrusted")
                )
            }
        } else {
            // SF-7: audit-log the skip so reviewers can confirm which gate was off.
            AppLogger.auth.info(
                "OnboardingFlow: codesign verification skipped (enforce=false, teamID=\(expectedTeamID == nil ? "nil" : "set", privacy: .private))"
            )
        }
    }

    var isGatewayURLValid: Bool { normalizedGatewayURL != nil }

    /// The ID goes to `config add-profile` as a flag value, so it passes the check Add
    /// environments applies to each ID.
    var isPlatformScopeIDValid: Bool { ConnectionEnvironments.isUsableID(platformScopeID.trimmed) }

    nonisolated static var scopeIDProblemText: String {
        L("Use only letters, digits, dots, hyphens and underscores, and don't start with a hyphen. Copy the ID from Jamf Account without spaces.")
    }

    /// Shown under the ID field once something is typed that the check refuses.
    var platformScopeIDProblem: String? {
        platformScopeID.trimmed.isEmpty || isPlatformScopeIDValid ? nil : Self.scopeIDProblemText
    }
    var isProtectURLValid: Bool { normalizedURL(protectURL.trimmed) != nil }
    var isSchoolURLValid: Bool { Self.normalizedSchoolURL(schoolURL) != nil }

    /// The Jamf School URL as jamf-cli should store it: `https://` added when no scheme is
    /// typed, and trailing slashes and a trailing `/api` removed. School's API settings page
    /// shows the URL with `/api`, and jamf-cli adds it again, so every list call 404s.
    /// Nil unless the result is https with a host.
    nonisolated static func normalizedSchoolURL(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.contains("://") { value = "https://" + value }
        while value.hasSuffix("/") { value.removeLast() }
        if value.lowercased().hasSuffix("/api") { value.removeLast(4) }
        while value.hasSuffix("/") { value.removeLast() }
        guard let components = URLComponents(string: value), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty else { return nil }
        return value
    }

    private var normalizedJamfURL: URL? { normalizedURL(jamfURL.trimmed) }

    private func normalizedURL(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme == "https",
              let host = components.host,
              !host.isEmpty,
              let url = components.url
        else { return nil }
        return url
    }

    /// P9-A-07: Accept finalized credential bytes from `SecureSecretField`.
    ///
    /// The field calls this once on focus-loss or Return, passing UTF-8 bytes
    /// read directly from `NSSecureTextField.stringValue`, and the bytes are kept as handed
    /// over. A value already held is zeroed first.
    func setClientSecret(_ data: Data) {
        clientSecret.wipe()
        clientSecret = data
    }

    private func clearClientSecret() {
        clientSecret.wipe()
        secretFieldHasText = false
    }

    // MARK: - Platform Gateway credential management

    func setPlatformClientSecret(_ data: Data) {
        platformClientSecret.wipe()
        platformClientSecret = data
    }

    private func clearPlatformSecrets() {
        platformClientSecret.wipe()
        platformSecretFieldHasText = false
    }

    // MARK: - Protect credential management

    func setProtectClientSecret(_ data: Data) {
        protectClientSecret.wipe()
        protectClientSecret = data
    }

    private func clearProtectSecret() {
        protectClientSecret.wipe()
        protectSecretFieldHasText = false
    }

    // MARK: - School credential management

    func setSchoolAPIKey(_ data: Data) {
        schoolAPIKey.wipe()
        schoolAPIKey = data
    }

    func setSchoolPlatformClientSecret(_ data: Data) {
        schoolPlatformClientSecret.wipe()
        schoolPlatformClientSecret = data
    }

    func clearSchoolSecrets() {
        schoolAPIKey.wipe()
        schoolAPIKeyFieldHasText = false
        schoolPlatformClientSecret.wipe()
        schoolPlatformSecretFieldHasText = false
    }

    private func clearProductSecrets() {
        clearProtectSecret()
        clearSchoolSecrets()
    }

    /// Wipe every typed-but-unsubmitted secret. Credential sheets call this on
    /// dismissal: the per-register defers only run when a register was
    /// attempted, so a cancel would otherwise release plaintext un-zeroed.
    func clearAllSecrets() {
        clearClientSecret()
        clearPlatformSecrets()
        clearProductSecrets()
    }

    // MARK: - Config wiring helpers

    /// `protect.enabled` and `protect.profile`, through the scoped writer: every other key in
    /// the block stays, and a comment there is copied out first and named in the report. A
    /// profile this write changed is confirmed on this Mac: connecting Protect here is the
    /// operator's own act, and an unconfirmed `protect.profile` stops Protect collection.
    @discardableResult
    internal func writeProtectConfig(
        profileSlug: String, protectProfileName: String
    ) throws -> ConfigSaveReport {
        try Self.writeProtectConfig(
            profileSlug: profileSlug, protectProfileName: protectProfileName)
    }

    /// The same write for a Protect profile jamf-cli already has (the Add sheet, off the main
    /// actor).
    @discardableResult
    nonisolated static func writeProtectConfig(
        profileSlug: String, protectProfileName: String,
        appSupport: URL = AppSupport.directory()
    ) throws -> ConfigSaveReport {
        // Decided once; the block writer confirms the slot itself.
        if ProfilesConfigWriter.hasProfilesBlock(workspace: profileSlug) {
            return try ProfilesConfigWriter.save(
                .protect, to: protectProfileName.trimmingCharacters(in: .whitespaces),
                workspace: profileSlug, appSupport: appSupport)
        }
        let report = try writeProductBlock(
            "protect", profile: protectProfileName, for: profileSlug)
        SharedConfigPin.confirmWritten(
            protectProfileName.trimmingCharacters(in: .whitespaces),
            key: .protectProfile, profile: profileSlug, appSupport: appSupport)
        return report
    }

    /// `school_cli.enabled` and `school_cli.profile`, the same way as `writeProtectConfig`.
    @discardableResult
    internal func writeSchoolConfig(
        profileSlug: String, schoolProfileName: String
    ) throws -> ConfigSaveReport {
        try Self.writeProductBlock("school_cli", profile: schoolProfileName, for: profileSlug)
    }

    nonisolated static func writeProductBlock(
        _ key: String, profile name: String, for profileSlug: String,
        appSupport: URL = AppSupport.directory()
    ) throws -> ConfigSaveReport {
        let slot = key == "school_cli" ? "jamf_school" : key
        let report = try ConfigService.saveBlock(
            key: key, profile: profileSlug, profilesSlot: slot, slotValue: name
        ) { root in
            var block = root.value(for: key)?.mapping ?? YAMLCodec.YAMLMapping(entries: [])
            block.set("enabled", value: .scalar(.bool(true)))
            block.set("profile", value: .scalar(.string(name)))
            root.set(key, value: .mapping(block))
        }.report
        // A School login that is the workspace's own makes it a School workspace; this Mac's pin
        // takes that product, as it takes a Protect login connected here. Another login is
        // recorded and unused, so the product stays.
        if key == "school_cli",
           SchoolCLIConfig(enabled: true, profile: name).isPrimary(forWorkspace: profileSlug) {
            SharedConfigPin.confirmWritten(
                EnvironmentProfiles.Product.jamfSchool.rawValue, key: .product,
                profile: profileSlug, appSupport: appSupport)
        }
        return report
    }

    // MARK: - Per-product redaction helpers

    func protectRedactedOutput(_ text: String) -> String {
        var redacted = Self.redacting(protectClientSecret, in: text)
        let id = protectClientID.trimmed
        if id.count >= 8 {
            redacted = RedactionScan.replacing(id, in: redacted, with: "[redacted]")
        }
        return redacted
    }

    func schoolRedactedOutput(_ text: String) -> String {
        var redacted = Self.redacting(
            schoolPlatformClientSecret, in: Self.redacting(schoolAPIKey, in: text))
        let ids = [(schoolNetworkID.trimmed, 4), (schoolPlatformTenantID.trimmed, 4),
                   (schoolPlatformClientID.trimmed, 8)]
        for (id, minimum) in ids where id.count >= minimum {
            redacted = RedactionScan.replacing(id, in: redacted, with: "[redacted]")
        }
        return redacted
    }

    func redactedCredentialOutput(_ text: String) -> String {
        var redacted = Self.redacting(clientSecret, in: text)
        let trimmedClientID = clientID.trimmed
        if trimmedClientID.count >= 8 {
            redacted = RedactionScan.replacing(trimmedClientID, in: redacted, with: "[redacted]")
        }
        return redacted
    }

    struct PTYResult: Sendable {
        let exitCode: Int32
        let combined: String
    }

    /// Seconds `runWithPTY` waits for output before it writes the next line anyway.
    nonisolated static let ptyPromptGrace: TimeInterval = 2

    /// `data` cut after each newline, so each value can go in on its own; a last value with no
    /// newline is kept as is.
    nonisolated static func ptyLines(_ data: Data) -> [Data] {
        var lines: [Data] = []
        var start = data.startIndex
        for index in data.indices where data[index] == 0x0A {
            lines.append(data[start...index])
            start = data.index(after: index)
        }
        if start < data.endIndex { lines.append(data[start...]) }
        return lines
    }

    /// Run a child process with stdin/stdout/stderr attached to a pty so commands
    /// that probe for a controlling terminal (e.g. `jamf-cli config add-profile`,
    /// which reads credentials via `golang.org/x/term`) work without launching a
    /// separate Terminal window.
    ///
    /// The signature gate runs again here, on the symlink-resolved path that is then launched,
    /// immediately before `process.run()`: the registration-time gate is followed by a
    /// version probe of up to 60 s and the PTY setup, which is long enough to swap the binary.
    ///
    /// `timeout` bounds the whole run: a child still running then is terminated and the call
    /// throws `FlowError.processFailed("jamf-cli did not finish within N s")`. `stdin` is written
    /// one line at a time, in the order given: a line goes in once the child has printed
    /// something since the previous line, or `ptyPromptGrace` seconds after the previous line
    /// for a child that prints no prompt. The order is the caller's; it is not matched to prompt
    /// text.
    nonisolated static func runWithPTY(
        executable: URL,
        arguments: [String],
        stdin: Data,
        expectedTeamID: String? = JamfCLIIdentity.expectedTeamID,
        verify: @escaping @Sendable (URL, String) -> Bool = {
            CodeSignVerifier.verify(url: $0, expectedTeamID: $1)
        },
        timeout: TimeInterval = 120
    ) async throws -> PTYResult {
        try await Task.detached(priority: .userInitiated) {
            let master = Darwin.posix_openpt(O_RDWR | O_NOCTTY)
            guard master >= 0 else {
                throw FlowError.processFailed(L("posix_openpt failed: errno \(errno)"))
            }
            guard Darwin.grantpt(master) == 0 else {
                Darwin.close(master)
                throw FlowError.processFailed(L("grantpt failed: errno \(errno)"))
            }
            guard Darwin.unlockpt(master) == 0 else {
                Darwin.close(master)
                throw FlowError.processFailed(L("unlockpt failed: errno \(errno)"))
            }
            guard let slaveCStr = Darwin.ptsname(master) else {
                Darwin.close(master)
                throw FlowError.processFailed(L("ptsname failed: errno \(errno)"))
            }
            let slavePath = String(cString: slaveCStr)
            let slave = Darwin.open(slavePath, O_RDWR | O_NOCTTY)
            guard slave >= 0 else {
                Darwin.close(master)
                throw FlowError.processFailed(L("open(slave) failed: errno \(errno)"))
            }

            // Disable echo on the slave so the secret written to stdin is not
            // reflected back into the captured PTY output buffer. Without this
            // the no-leak guarantee depends entirely on string-match redaction.
            var term = termios()
            if Darwin.tcgetattr(slave, &term) == 0 {
                term.c_lflag &= ~tcflag_t(ECHO)
                _ = Darwin.tcsetattr(slave, TCSANOW, &term)
            }

            let masterHandle = FileHandle(fileDescriptor: master, closeOnDealloc: true)
            let slaveHandle = FileHandle(fileDescriptor: slave, closeOnDealloc: false)

            let process = Process()
            // The file fingerprinted and verified is the file launched, as for every jamf-cli launch.
            // Called directly, not through verifiedLaunchURL: that skips any file not named jamf-cli.
            let launchURL: URL
            switch JamfCLIIdentity.ensureVerifiedJamfCLI(
                executable: executable, expectedTeamID: expectedTeamID, verify: verify) {
            case .success(let verified):
                launchURL = verified
            case .failure:
                Darwin.close(slave)
                throw FlowError.processFailed(
                    L("jamf-cli signature verification failed — binary may be untrusted"))
            }
            process.executableURL = launchURL
            process.arguments = arguments
            // SF-10/B-13: this is the most security-sensitive Process site —
            // it streams the user's client secret over the PTY into jamf-cli.
            // A hostile DYLD_INSERT_LIBRARIES, SSL_CERT_FILE, or rogue
            // JAMF_CLI_* in the parent env could redirect or capture the
            // secret. Pin a minimal env before launch.
            process.environment = CLIBridge.limiting(
                retriesFor: timeout, in: CLIBridge.environmentForJamfCLI())
            process.standardInput = slaveHandle
            process.standardOutput = slaveHandle
            process.standardError = slaveHandle
            let box = TimedProcessBox()
            box.set(process)
            // Buffered, so an exit before the wait below is not lost.
            let (exits, exitSignal) = AsyncStream<Void>.makeStream()
            process.terminationHandler = { [box] _ in
                box.disarmTimeout()
                exitSignal.yield()
                exitSignal.finish()
            }

            do {
                try process.run()
            } catch {
                Darwin.close(slave)
                throw FlowError.processFailed(L("launch failed: \(error.localizedDescription)"))
            }

            box.stopIfClosing()
            box.armTimeout(timeout)

            // Close the slave end in the parent so reads on master see EOF when
            // the child exits.
            Darwin.close(slave)

            // Drain the master in a background task; jamf-cli writes prompts
            // before consuming stdin, so we cannot block on a single sequential
            // read/write pairing. read(2) rather than FileHandle.availableData: the
            // loop must end on its own when the child is gone (EOF, or EIO once no
            // slave end is open), because closing the handle under a blocked
            // reader raises NSFileHandleOperationException on macOS 26.
            let collector = PTYOutputCollector()
            // read(2) blocks, so it runs on a dispatch thread, not the cooperative pool.
            let drain = Task {
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        var buffer = [UInt8](repeating: 0, count: 4096)
                        while true {
                            let count = buffer.withUnsafeMutableBytes {
                                Darwin.read(master, $0.baseAddress, $0.count)
                            }
                            if count < 0 && errno == EINTR { continue }
                            guard count > 0 else { break }
                            collector.append(Data(buffer[0..<count]))
                        }
                        done.resume()
                    }
                }
            }

            // Push credentials in, one line per prompt. The child's term reader expects "\n"
            // between values. If the write end has already closed (process exited early),
            // suppress EPIPE.
            var seenBytes = 0
            for line in ptyLines(stdin) {
                let deadline = Date().addingTimeInterval(ptyPromptGrace)
                while process.isRunning, !box.didTimeOut, Date() < deadline,
                    collector.byteCount() <= seenBytes {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                guard process.isRunning, !box.didTimeOut else { break }
                // Counted before the write, so a prompt that arrives during it still counts.
                seenBytes = collector.byteCount()
                line.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
                    _ = Darwin.write(master, base, bytes.count)
                }
            }

            for await _ in exits { break }
            // The child's exit closes the last slave end, which ends the drain.
            await drain.value
            try? masterHandle.close()
            if box.didTimeOut {
                throw FlowError.processFailed(
                    L("jamf-cli did not finish within \(Int(timeout.rounded())) s"))
            }

            let combined = collector.snapshot()
            return PTYResult(exitCode: process.terminationStatus, combined: combined)
        }.value
    }
}

private final class PTYOutputCollector: Sendable {
    private let buffer = Mutex(Data())

    func append(_ data: Data) { buffer.withLock { $0.append(data) } }

    func byteCount() -> Int { buffer.withLock { $0.count } }

    func snapshot() -> String { String(decoding: buffer.withLock { $0 }, as: UTF8.self) }
}

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
