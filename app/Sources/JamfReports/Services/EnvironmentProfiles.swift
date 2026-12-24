import Foundation

/// Which jamf-cli profile serves which product in a workspace (one environment). The one reader
/// of config.yaml's `profiles:` block, and of the keys it replaces: a file without the block
/// derives the same slots from the workspace ID, `protect.enabled/profile` and
/// `school_cli.enabled/profile`, so a workspace set up before 2.12 runs exactly as it did. When
/// the block is present the old keys are not read. Nil is a product the environment does not
/// have. Every command takes its `-p` from these slots; folders come from the `WorkspaceID`.
struct EnvironmentProfiles: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case profilesBlock
        case legacyKeys
    }

    /// Old keys: the workspace ID; `jamf_cli.profile` never names the profile commands run as.
    var jamfPro: String?
    var platform: String?
    var jamfSchool: String?
    var protect: String?
    var securityCloud: String?
    /// `protect.enabled: true` with a blank `protect.profile` (old keys only): Protect was asked
    /// for and has no login, which collect and backup say instead of skipping in silence.
    var protectWithoutProfile = false
    /// A School login an earlier build recorded in a Jamf Pro workspace (`school_cli.profile`
    /// naming another profile). Not used there; named so discovery does not offer it.
    var foreignSchool: String?
    /// The MDM profile the file says owns this folder: the block's MDM slot, or a non-blank
    /// `jamf_cli.profile` in an old-shape file. Only the folder checks read it (a case variant
    /// sharing the folder, a copied folder); commands run as `jamfPro` or `jamfSchool`.
    var namedOwner: String?
    var source = Source.legacyKeys
    /// Set by `read` when config.yaml is there and does not load. The slots above are then the
    /// old-shape defaults (Jamf Pro on the workspace's own profile) and say nothing about the
    /// product, so a command that would route on them refuses (`unreadableRefusal`).
    var unreadable: UnreadableConfig?

    /// `detail` is the decoder's key path and problem, nil when the failure names none.
    struct UnreadableConfig: Equatable, Sendable {
        let detail: String?
    }

    static let none = EnvironmentProfiles()

    /// What the workspace is: the one fact a shared workspace pins per Mac
    /// (`SharedConfigPin.Key.product`), so a peer's edit of the `profiles:` block or `school_cli`
    /// does not switch what this Mac runs against. The raw values are what the pin stores.
    enum Product: String, Equatable, Sendable {
        case jamfPro = "jamf_pro"
        case jamfSchool = "jamf_school"
        case protectOnly = "protect_only"

        /// English, for the Config Doctor row and the log.
        var displayName: String {
            switch self {
            case .jamfPro: "Jamf Pro"
            case .jamfSchool: "Jamf School"
            case .protectOnly: "Jamf Protect only"
            }
        }
    }

    /// The product these slots give, nil when they give none (a block with neither MDM nor
    /// Protect slot, or with both MDM slots: `refusal` says why nothing runs).
    var product: Product? {
        switch (jamfPro != nil, jamfSchool != nil) {
        case (true, false): .jamfPro
        case (false, true): .jamfSchool
        case (false, false): isProtectOnly ? .protectOnly : nil
        case (true, true): nil
        }
    }

    /// This environment as `pinned` says it is: the workspace's own login in the slot that
    /// product uses and none in the other. Every other slot stays as the file has it, each one
    /// held by its own pin key. Only a `profiles:` block can say there is no MDM, so a file
    /// without one is read as a block for Protect-only.
    func holding(_ pinned: Product, workspace: String) -> EnvironmentProfiles {
        guard product != pinned else { return self }
        var held = self
        let own = Self.named(workspace)
        held.jamfPro = pinned == .jamfPro ? own : nil
        held.jamfSchool = pinned == .jamfSchool ? own : nil
        if pinned == .protectOnly { held.source = .profilesBlock }
        if held.source == .profilesBlock { held.namedOwner = held.mdm }
        return held
    }

    /// The MDM's profile: Jamf Pro, else Jamf School.
    var mdm: String? { jamfPro ?? jamfSchool }
    /// Jamf School is this environment's MDM.
    var isSchool: Bool { jamfPro == nil && jamfSchool != nil }
    var runsProtect: Bool { protect != nil || protectWithoutProfile }
    /// Jamf School with a Protect profile: its backup is the Protect part alone (2.12).
    var isSchoolWithProtect: Bool { isSchool && protect != nil }
    /// The key the Protect login was read from, for messages.
    var protectKey: String { source == .profilesBlock ? "profiles.protect" : "protect.profile" }
    /// The logins this workspace names besides its MDM; none of them is a workspace of its own.
    var connectedProfiles: [String] {
        [platform, protect, securityCloud, foreignSchool].compactMap { $0 }
    }

    /// The logins a redaction seed hides: `seedLoginProducts` without the products.
    func seedLogins(workspace: String) -> [String] {
        seedLoginProducts(workspace: workspace).map(\.login)
    }

    /// The logins besides the workspace's own name, with the product each serves, as a run
    /// record's placeholder names it: `connectedProfiles`, the Protect, Platform and Security
    /// Cloud logins this Mac pinned (a file a peer edited may no longer name the one this Mac
    /// uses), and another login in the MDM slot or `jamf_cli.profile`. Those last never run, but
    /// a refused run's record, a backup's ignored-profile line, `check` and the bundle's config
    /// rows quote them. A config.yaml that did not load holds none, so the logins its text names
    /// are read too (none when it is not YAML, not UTF-8, over the size limit or a link): a
    /// diagnostic bundle made to debug that file is the one that must hide them.
    func seedLoginProducts(workspace: String) -> [(login: String, product: String)] {
        let owners: [(String?, String)] = [
            (jamfPro, "PRO"), (jamfSchool, "SCHOOL"),
            // A `profiles:` block's owner is its MDM slot, already listed.
            (source == .legacyKeys ? namedOwner : nil, "PRO"),
        ] + typedOwners(of: workspace)
        let connected: [(String?, String)] = owners.filter { $0.0 != workspace } + [
            (platform, "PLATFORM"), (protect, "PROTECT"),
            (securityCloud, "SECURITY_CLOUD"), (foreignSchool, "SCHOOL"),
        ]
        let typed = pins(of: workspace).flatMap { pin in
            [(pin.platformProfile, "PLATFORM"), (pin.protectProfile, "PROTECT"),
             (pin.securityCloudProfile, "SECURITY_CLOUD")]
        }
        let named: [(login: String, product: String)] = connected.compactMap { login, product in
            login.map { (login: $0, product: product) }
        }
        let pinned: [(login: String, product: String)] = typed.filter { !$0.0.isEmpty }
            .map { (login: $0.0, product: $0.1) }
        // A slot and the file's text usually name the same login: each pair once.
        var seen = Set<[String]>()
        return (named + pinned).filter { seen.insert([$0.login, $0.product]).inserted }
    }

    /// The MDM and old-key logins config.yaml's text names, with their products. Read whether or
    /// not the file loaded: `pins(of:)` recovers only the connected ones, and a pin that holds
    /// the workspace Protect-only takes the MDM login out of the slots above.
    private func typedOwners(of workspace: String) -> [(String?, String)] {
        guard let folder = ProfileService.workspaceURL(for: workspace) else { return [] }
        let url = folder.appendingPathComponent("config.yaml")
        guard ConfigLoader.isPresent(url) else { return [] }
        let root: [String: Any]
        do {
            root = try ConfigLoader.rawMapping(fromYAML: ConfigLoader.readText(at: url))
        } catch {
            LogRedactor.noteGap()
            AppLogger.collect.warning(
                """
                redaction: config.yaml not read; logins only its text names are not hidden: \
                \(error.englishDescription, privacy: .private)
                """)
            return []
        }
        return [
            ("profiles", "jamf_pro", "PRO"), ("profiles", "jamf_school", "SCHOOL"),
            ("jamf_cli", "profile", "PRO"), ("school_cli", "profile", "SCHOOL"),
        ].map { section, key, product in
            let typed = ConfigLoader.rawValue(at: [section, key], in: root)
            return (Self.named(ConfigLoader.textValue(typed)), product)
        }
    }

    private func pins(of workspace: String) -> [SharedConfigPin] {
        let stored = SharedConfigPin.load(
            profile: workspace,
            appSupport: AppSupport.resolved(
                home: FileManager.default.homeDirectoryForCurrentUser))
        let typed = unreadable == nil ? nil
            : ProfileService.workspaceURL(for: workspace)
                .flatMap { SharedConfigPin.current(workspace: $0, profile: nil) }
        return [stored, typed].compactMap { $0 }
    }

    /// `workspace` is the profile whose config.yaml this is. An old-shape file derives no
    /// `platform` slot (D19): see `platformRoute`.
    ///
    /// On a shared workspace this Mac pins the product (`SharedConfigPin.pinnedProduct`), and the
    /// pinned product wins over what the file says now: a peer's edit that turns Jamf Pro into
    /// Jamf School, or either into Protect-only, shows as drift and changes nothing here until it
    /// is confirmed. It never hides a refusal, which is judged on the file's own slots, and it
    /// only reads the pin (`check` writes it), so a look at another workspace pins nothing.
    /// What jamf-cli says about the login is asked later, at command time
    /// (`CLIBridge.refusesProCommand`), and still refuses a Jamf Pro command on a School login.
    /// `pinned: false` is what config.yaml alone says, for a caller that rewrites or describes
    /// the file. `appSupport` is where this Mac's pins live (tests).
    static func resolve(
        config: ReportConfig?, workspace: String, appSupport: URL? = nil, pinned: Bool = true
    ) -> EnvironmentProfiles {
        let file = resolveFile(
            profiles: config?.profiles, school: config?.schoolCli, protect: config?.protect,
            jamfCLIProfile: config?.jamfCli?.profile, workspace: workspace)
        guard pinned, file.refusal(workspace: workspace) == nil,
              let held = SharedConfigPin.pinnedProduct(
                profile: workspace,
                appSupport: appSupport
                    ?? AppSupport.resolved(home: FileManager.default.homeDirectoryForCurrentUser))
        else { return file }
        return file.holding(held, workspace: workspace)
    }

    /// The product config.yaml's parsed text gives `workspace`, derived by the same rules as
    /// `resolve` from the raw mapping, so a file the full decode rejects still has one. This is
    /// what the pin records; nil when the file names none.
    static func product(fromRaw root: [String: Any], workspace: String) -> Product? {
        func text(_ section: String, _ key: String) -> String? {
            ConfigLoader.textValue(ConfigLoader.rawValue(at: [section, key], in: root))
        }
        let profiles = ConfigLoader.rawValue(at: ["profiles"], in: root)
        // A `profiles` that is not a mapping names no product: the legacy keys must not stand in
        // for it, or the pin would record Jamf Pro for a file the app cannot read as one.
        if let profiles, !(profiles is NSNull), !(profiles is [String: Any]) { return nil }
        let block = profiles is [String: Any]
            ? ProfilesConfig(
                jamfPro: text("profiles", "jamf_pro"), jamfSchool: text("profiles", "jamf_school"),
                protect: text("profiles", "protect"))
            : nil
        let school = SchoolCLIConfig(
            enabled: ConfigLoader.rawValue(at: ["school_cli", "enabled"], in: root) as? Bool,
            profile: text("school_cli", "profile"))
        return resolveFile(
            profiles: block, school: school, protect: nil, jamfCLIProfile: nil,
            workspace: workspace).product
    }

    private static func resolveFile(
        profiles block: ProfilesConfig?, school: SchoolCLIConfig?, protect: ProtectConfig?,
        jamfCLIProfile: String?, workspace: String
    ) -> EnvironmentProfiles {
        if let block {
            var environment = EnvironmentProfiles(
                jamfPro: named(block.jamfPro), platform: named(block.platform),
                jamfSchool: named(block.jamfSchool), protect: named(block.protect),
                securityCloud: named(block.securityCloud), source: .profilesBlock)
            environment.namedOwner = environment.mdm
            return environment
        }
        var environment = EnvironmentProfiles()
        environment.namedOwner = named(jamfCLIProfile)
        let recorded = named(workspace)
        if school?.isPrimary(forWorkspace: workspace) == true {
            environment.jamfSchool = recorded
        } else {
            environment.jamfPro = recorded
            if school?.isForeign(toWorkspace: workspace) == true {
                environment.foreignSchool = named(school?.profile)
            }
        }
        if protect?.isEnabled == true {
            environment.protect = named(protect?.profile)
            environment.protectWithoutProfile = environment.protect == nil
        }
        return environment
    }

    /// Whether Protect is part of this environment (its workbook tabs and report sections), with
    /// or without a usable login.
    static func runsProtect(_ config: ReportConfig?) -> Bool {
        resolve(config: config, workspace: "", pinned: false).runsProtect
    }

    /// The `profiles:` blocks nothing may run under.
    enum Refusal: Equatable, Sendable {
        case twoMDMs
        case noLogin
        /// `key` names `name`, which is not the workspace.
        case otherLogin(key: String, name: String)
    }

    /// Why nothing may run for `workspace` under a `profiles:` block, or nil. Until the slots are
    /// pinned on a shared workspace, the MDM slot must name the workspace's own profile, so a
    /// peer's edit cannot point this Mac's collect at another tenant; the old keys never refuse.
    func refusalReason(workspace: String) -> Refusal? {
        guard source == .profilesBlock else { return nil }
        if jamfPro != nil, jamfSchool != nil { return .twoMDMs }
        guard let first = mdm ?? protect else { return .noLogin }
        guard first != workspace else { return nil }
        return .otherLogin(
            key: jamfPro != nil ? "profiles.jamf_pro"
                : jamfSchool != nil ? "profiles.jamf_school" : "profiles.protect",
            name: first)
    }

    /// `refusalReason` as the English sentence of a log line.
    func refusal(workspace: String) -> String? {
        let shown = ConfigSchema.displayText
        switch refusalReason(workspace: workspace) {
        case nil: return nil
        case .twoMDMs:
            return "config.yaml names both profiles.jamf_pro and profiles.jamf_school; one "
                + "environment has one MDM, so nothing runs. Keep one and add the other as a "
                + "workspace of its own."
        case .noLogin:
            return "config.yaml's profiles block names neither profiles.jamf_pro, "
                + "profiles.jamf_school nor profiles.protect, so nothing runs for "
                + "'\(shown(workspace))'."
        case .otherLogin(let key, let name):
            return "\(key) names '\(shown(name))' but this workspace is "
                + "'\(shown(workspace))', so nothing runs. Set \(key) to "
                + "'\(shown(workspace))'."
        }
    }

    /// A `profiles:` block with a `protect` slot and neither MDM slot.
    var isProtectOnly: Bool { source == .profilesBlock && mdm == nil && protect != nil }

    /// Whether the Protect login is the one `workspace` runs on. False for a block that names
    /// another login: nothing runs on that one, so it can be cleared.
    func runsOnProtectAlone(workspace: String) -> Bool {
        isProtectOnly && refusalReason(workspace: workspace) == nil
    }

    /// Whether a report, summary or model input for this workspace has no Jamf Pro to read:
    /// `showsProtectOnly`, which never writes the pin here (a report never confirms a peer's
    /// edit). One answer for the workbook, the HTML report, the narrative, the daily summary and
    /// Config Doctor's sheet names, so none reads a leftover Jamf Pro snapshot.
    static func showsProtectOnlyReport(config: ReportConfig, workspace: String) -> Bool {
        resolve(config: config, workspace: workspace).showsProtectOnly(workspace: workspace)
    }

    /// The same answer for a caller with no loaded config: the Generate sheet's lists and the
    /// inventory CSV, which must agree with what the engine writes.
    static func showsProtectOnlyReport(workspace: String) -> Bool {
        read(workspace: workspace).showsProtectOnly(workspace: workspace)
    }

    /// What a report of a refused `profiles:` block says, or nil. Only a run refuses it, so the
    /// report names why it was not treated as the block says.
    static func reportRefusalNote(config: ReportConfig, workspace: String) -> String? {
        let environment = resolve(config: config, workspace: workspace)
        return environment.refusal(workspace: workspace).map {
            // Accepted as Protect-only before the edit, or the record of that cannot be read.
            environment.showsProtectOnly(workspace: workspace)
                ? "[warn] config.yaml's profiles block is refused; this report holds the "
                    + "Protect sections only: \($0)"
                : "[warn] config.yaml's profiles block is refused, so this report keeps every "
                    + "section: \($0)"
        }
    }

    /// Protect-only, not refused, and this Mac has confirmed the `profiles.protect` change: the
    /// one test for treating a workspace as having no Jamf Pro where a peer's unconfirmed edit
    /// must not count. A refused block confirms nothing, and pins nothing.
    func isConfirmedProtectOnly(
        workspace: String, appSupport: URL = AppSupport.directory(), persist: Bool = true
    ) -> Bool {
        isProtectOnly && refusal(workspace: workspace) == nil && SharedConfigPin.protectAllowed(
            profile: workspace, name: protect ?? "", appSupport: appSupport, persist: persist)
    }

    /// Whether a screen or a report of what is already collected shows this workspace with no
    /// Jamf Pro: a confirmed Protect-only one, or one this Mac accepted as Protect-only whose
    /// login waits for a Confirm. It decides no send and lists no workspace: those ask
    /// `isConfirmedProtectOnly` and `SharedConfigPin.protectAllowed`.
    func showsProtectOnly(
        workspace: String, appSupport: URL = AppSupport.directory(), persist: Bool = false
    ) -> Bool {
        isProtectOnly && (
            isConfirmedProtectOnly(workspace: workspace, appSupport: appSupport, persist: persist)
                || SharedConfigPin.runsAsProtectOnly(profile: workspace, appSupport: appSupport))
    }

    /// Why no command may route on this environment: its config.yaml does not load. The sentence
    /// is the one a collect gives (`CLIBridgeError.configLoadFailed`), with no path in it.
    var unreadableRefusal: String? {
        unreadable.map {
            CLIBridgeError.configLoadFailed(path: "", detail: $0.detail).englishDescription
        }
    }

    /// `refusal`, plus a refusal of a Protect-only environment for a command that needs Jamf Pro.
    func proCommandRefusal(workspace: String, operation: String) -> String? {
        if let refusal = refusal(workspace: workspace) { return refusal }
        // From config.yaml, so it holds when jamf-cli cannot be asked which product a login is.
        if isSchool {
            return "\(operation) is a Jamf Pro command; "
                + "'\(ConfigSchema.displayText(workspace))' is a Jamf School workspace"
        }
        guard isProtectOnly else { return nil }
        return "'\(ConfigSchema.displayText(workspace))' holds only a Jamf Protect profile; "
            + "\(operation) needs Jamf Pro."
    }

    /// A config.yaml that is missing reads as the old shape with no keys: Jamf Pro on the
    /// workspace's own profile, nothing else. One that is there and does not load (a dangling
    /// link included) reads the same but is marked `unreadable`.
    static func read(
        configURL: URL, workspace: String, appSupport: URL? = nil, pinned: Bool = true
    ) -> EnvironmentProfiles {
        do {
            return resolve(
                config: try ConfigLoader.loadIfPresent(from: configURL), workspace: workspace,
                appSupport: appSupport, pinned: pinned)
        } catch {
            var environment = resolve(
                config: nil, workspace: workspace, appSupport: appSupport, pinned: pinned)
            environment.unreadable = UnreadableConfig(detail: ConfigLoader.displayDetail(of: error))
            return environment
        }
    }

    static func read(
        workspace: String, under root: URL = ProfileService.workspacesRoot(),
        appSupport: URL? = nil, pinned: Bool = true
    ) -> EnvironmentProfiles {
        guard let id = WorkspaceID(workspace) else {
            return resolve(
                config: nil, workspace: workspace, appSupport: appSupport, pinned: pinned)
        }
        return read(
            configURL: WorkspacePaths.workspaceURL(for: id, under: root)
                .appendingPathComponent("config.yaml"),
            workspace: workspace, appSupport: appSupport, pinned: pinned)
    }

    private static func named(_ value: String?) -> String? {
        guard let name = value?.trimmingCharacters(in: .whitespaces), !name.isEmpty else {
            return nil
        }
        return name
    }
}

/// Who collects the Platform-only kinds (`ReportEngine.platformOnlyKinds`), spec 3.2 and D19.
/// The one answer for `collect`, the Data Sources plan and the freshness strip.
enum PlatformRoute: Equatable, Sendable {
    /// No `profiles:` block: the workspace's own profile, skipped by its auth method as before.
    case workspaceProfile
    /// The `platform` slot's profile.
    case profile(String)
    /// The block leaves them out, for the reason named (its text is the `[skip]` and `[plan]`
    /// line's).
    case unavailable(PlatformUnavailable)

    /// They run as another profile than `workspace`'s own, so that profile's checks (the Platform
    /// part of `pro audit`) are not in the workspace profile's answers.
    func runsSeparately(from workspace: String) -> Bool {
        if case .profile(let named) = self { return named != workspace }
        return false
    }
}

/// Why a `profiles:` block leaves the Platform kinds out. A case, not its sentence: a screen that
/// must tell "no Platform profile at all" from "one that is named and unusable" asks the case.
enum PlatformUnavailable: Equatable, Sendable {
    /// The block names no Platform profile.
    case noProfile
    /// `profiles.platform` is not a usable profile name.
    case invalidName
    /// A peer changed `profiles.platform` in the shared config.yaml and this Mac has not
    /// confirmed it.
    case held
    /// This Mac cannot read its record of the shared settings it accepted, so it cannot tell.
    case recordUnreadable

    /// The `[skip]` and `[plan]` sentence; English, it is logged.
    var reason: String {
        switch self {
        case .noProfile: EnvironmentProfiles.noPlatformReason
        case .invalidName: EnvironmentProfiles.invalidPlatformReason
        case .held: EnvironmentProfiles.heldPlatformReason
        case .recordUnreadable:
            SharedConfigPin.notConfirmedText("profiles.platform", recordUnreadable: true)
        }
    }
}

extension EnvironmentProfiles {
    static let noPlatformReason = "no Platform API profile in this environment"
    static let invalidPlatformReason = "profiles.platform is not a usable profile name"
    static let organizationLevelPlatformReason =
        "profiles.platform names an organization-level profile"
    static let heldPlatformReason =
        SharedConfigPin.notConfirmedText("profiles.platform", recordUnreadable: false)

    /// The auth method that judges the Platform kinds, and why they do not run, for a route:
    /// the one answer `collect`'s screens (freshness strip, Data Sources) share. `resolve` is
    /// asked only for a separate profile, so a slot naming the workspace costs no second probe.
    static func platformInputs(
        route: PlatformRoute, workspace: String, workspaceAuth: ProfileAuthMethod.Resolved?,
        resolve: (String) -> ProfileAuthMethod.Resolved?
    ) -> (auth: ProfileAuthMethod.Resolved?, unavailable: String?) {
        switch route {
        case .workspaceProfile: return (workspaceAuth, nil)
        case .unavailable(let reason): return (workspaceAuth, reason.reason)
        case .profile(let named):
            guard named != workspace else { return (workspaceAuth, nil) }
            let auth = resolve(named)
            // Collect skips these for an organization-level profile (spec 3.1).
            return auth?.isOrganizationLevel == true
                ? (workspaceAuth, Self.organizationLevelPlatformReason) : (auth, nil)
        }
    }

    /// `platformPinAllows` is `SharedConfigPin.platformAllowed`; it matters only under a block,
    /// and only for another profile than the workspace's own (D18): the writer's seed names the
    /// workspace, which cannot point this Mac at another tenant. Compared with the workspace, not
    /// the Jamf Pro slot, which the same file could set to match.
    func platformRoute(
        workspace: String, platformPinAllows: Bool, recordUnreadable: Bool = false
    ) -> PlatformRoute {
        guard source == .profilesBlock else { return .workspaceProfile }
        guard let platform else { return .unavailable(.noProfile) }
        guard ProfileService.isValid(platform) else {
            return .unavailable(.invalidName)
        }
        guard platformPinAllows || platform == workspace else {
            return .unavailable(recordUnreadable ? .recordUnreadable : .held)
        }
        return .profile(platform)
    }
}
