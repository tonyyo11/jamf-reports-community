import Foundation

/// The one writer of config.yaml's `profiles:` block (spec 3.4). A scoped `saveBlock` like
/// `ChartsConfigWriter`: other blocks and the comments outside this one stay, and a dropped
/// comment is copied out first. The old keys are never removed (D14).
enum ProfilesConfigWriter {
    enum Slot: String, CaseIterable, Sendable {
        case jamfPro = "jamf_pro", platform, jamfSchool = "jamf_school", protect
        case securityCloud = "security_cloud"
    }

    enum WriteError: Error, LocalizedError, Equatable {
        case invalidProfile(String)
        case invalidSlotProfile(String)
        case mdmIsTheWorkspace
        case configDoesNotLoad(String)
        case protectHasNoProfile
        /// jamf-cli could not say what the workspace's own login is, so a first write would have
        /// to guess the block's Platform slot.
        case workspaceAuthUnknown(String)

        var errorDescription: String? {
            switch self {
            case .invalidProfile(let name), .invalidSlotProfile(let name):
                ProfileName.invalidMessage(name)
            case .mdmIsTheWorkspace:
                L("The Jamf Pro or Jamf School slot always names this workspace's own profile")
            case .configDoesNotLoad(let reason):
                L("config.yaml does not load, so the profiles block was not written: \(reason)")
            case .protectHasNoProfile:
                L("Protect is on but has no profile; set protect.profile or disconnect Protect first")
            case .workspaceAuthUnknown(let name):
                L("""
                    jamf-cli could not read the profile \(name), so the profiles block was not \
                    written. Check the profile in jamf-cli, then try again.
                    """)
            }
        }
    }

    /// Sets (`name`) or clears (nil) one slot. On a file without `profiles:`, first writes the
    /// slots `EnvironmentProfiles` derives from the old keys, plus `platform: <workspace>` when
    /// the workspace's own profile is a Platform one (an old-shape file routes the Platform
    /// kinds to the workspace's profile; the block must keep that), so the run that follows
    /// collects the same kinds; the old keys are left in place (D14). When jamf-cli cannot say
    /// what that profile is, the write is refused (`workspaceAuthUnknown`) and the file stays:
    /// a block is never written from a guess about the login. A Platform write sets that slot
    /// itself, so it asks nothing. `save`
    /// never writes the MDM slots (D17): only this seed does. On a file with
    /// `protect.enabled: false` and a `protect.profile`, the seed moves the `protect.profile`
    /// pin token to "" (the block has no protect slot); this Mac confirms that, so only a peer
    /// sharing the folder sees one Config Doctor drift row until it confirms; this fails safe.
    static func apply(
        _ slot: Slot, to name: String?, derived: EnvironmentProfiles,
        root: inout YAMLCodec.YAMLMapping
    ) {
        var block = root.value(for: "profiles")?.mapping ?? seeded(from: derived)
        if let name {
            block.set(slot.rawValue, value: .scalar(.string(name)))
        } else {
            block.entries.removeAll { $0.key == slot.rawValue }
        }
        root.set("profiles", value: .mapping(block))
    }

    /// What a new workspace's own profile is, for the block it starts with (D3).
    struct NewWorkspace: Equatable, Sendable {
        var school = false
        /// A Platform API profile also collects the Platform kinds, so it fills `platform` too.
        var platform = false
        /// jamf-cli's record of the profile could not be read: the file starts with no
        /// `profiles:` block, on the old `jamf_cli.profile` key, and a later write that can ask
        /// writes the block. Guessing a product here would store the guess as the owner's choice.
        var unreadable = false

        /// From jamf-cli's record of the profile; one it cannot read is `unreadable`.
        static func of(
            _ profile: String,
            resolve: (String) -> ProfileAuthMethod.Resolved? = {
                ProfileAuthMethod.resolve(profile: $0)
            }
        ) -> NewWorkspace {
            guard let resolved = resolve(profile) else { return NewWorkspace(unreadable: true) }
            if resolved.product == .school { return NewWorkspace(school: true) }
            return NewWorkspace(platform: resolved.method?.isPlatform == true)
        }
    }

    /// The `profiles:` block a new workspace starts with (D3): its own profile in the MDM slot,
    /// and in `platform` too for a Platform API profile. Empty for an `unreadable` profile.
    static func newWorkspaceBlock(workspace: String, _ kind: NewWorkspace) -> String {
        if kind.unreadable { return "" }
        let own = "\"\(ScaffoldService.yamlEscape(workspace))\""
        var block = "\nprofiles:\n  \((kind.school ? Slot.jamfSchool : Slot.jamfPro).rawValue): \(own)\n"
        if kind.platform, !kind.school { block += "  \(Slot.platform.rawValue): \(own)\n" }
        return block
    }

    /// For setup only, on a config.yaml that same setup wrote: a block that names the workspace
    /// as Jamf Pro (setup began on the Jamf Pro path, then the check found no Jamf Pro) moves its
    /// MDM slot to `jamf_school`, and a `platform` slot naming the workspace itself goes with it.
    /// Any other School write under a block is refused (`ConfigError.profilesBlock`). Nil when
    /// the block does not name the workspace as Jamf Pro.
    @discardableResult
    static func schoolTakesTheMDMSlot(
        workspace: String, appSupport: URL = AppSupport.directory()
    ) throws -> ConfigSaveReport? {
        guard hasProfilesBlock(workspace: workspace) else { return nil }
        var droppedPlatform = false
        var moved = false
        let report = try ConfigService.saveBlock(key: "profiles", profile: workspace) { root in
            guard var block = root.value(for: "profiles")?.mapping,
                  block.value(for: Slot.jamfPro.rawValue)?.stringValue == workspace,
                  block.value(for: Slot.jamfSchool.rawValue) == nil else { return }
            droppedPlatform = block.value(for: Slot.platform.rawValue)?.stringValue == workspace
            let drop: Set = droppedPlatform
                ? [Slot.jamfPro.rawValue, Slot.platform.rawValue] : [Slot.jamfPro.rawValue]
            block.entries.removeAll { drop.contains($0.key) }
            block.set(Slot.jamfSchool.rawValue, value: .scalar(.string(workspace)))
            root.set("profiles", value: .mapping(block))
            moved = true
        }.report
        guard moved else { return nil }
        // The operator's own act: this Mac's pin takes the product the write made.
        SharedConfigPin.confirmWritten(
            EnvironmentProfiles.Product.jamfSchool.rawValue, key: .product, profile: workspace,
            appSupport: appSupport)
        if droppedPlatform {
            SharedConfigPin.confirmWritten(
                "", key: .platformProfile, profile: workspace, appSupport: appSupport)
        }
        return report
    }

    /// The `profiles:` block of a Protect-only environment: the one slot, no MDM slot.
    static func protectOnlyBlock(login: String) -> String {
        "\nprofiles:\n  \(Slot.protect.rawValue): \"\(ScaffoldService.yamlEscape(login))\"\n"
    }

    /// The block a file without one starts from: the slots the old keys give today.
    private static func seeded(from derived: EnvironmentProfiles) -> YAMLCodec.YAMLMapping {
        var block = YAMLCodec.YAMLMapping(entries: [])
        let slots: [(Slot, String?)] = [
            (.jamfPro, derived.jamfPro), (.platform, derived.platform),
            (.jamfSchool, derived.jamfSchool), (.protect, derived.protect),
        ]
        for case let (slot, value?) in slots {
            block.set(slot.rawValue, value: .scalar(.string(value)))
        }
        return block
    }

    /// Whether the workspace's config.yaml has a `profiles:` mapping, read from the raw YAML and
    /// not the decoder: an old-shape file that does not decode must stay editable by the
    /// old-key writers (Disconnect is a recovery), while one with a `profiles` mapping goes to
    /// the block writer, which reports that the file does not load.
    static func hasProfilesBlock(workspace profile: String) -> Bool {
        guard let url = ProfileService.workspaceURL(for: profile)?
            .appendingPathComponent("config.yaml"),
            let text = try? ConfigLoader.readText(at: url),
            let root = try? ConfigLoader.rawMapping(fromYAML: text) else { return false }
        return root["profiles"] is [String: Any]
    }

    @discardableResult
    static func save(
        _ slot: Slot, to name: String?, workspace profile: String,
        appSupport: URL = AppSupport.directory(),
        workspaceAuth: (String) -> ProfileAuthMethod.Resolved? = {
            ProfileAuthMethod.resolve(profile: $0)
        }
    ) throws -> ConfigSaveReport {
        guard ProfileService.isValid(profile) else { throw WriteError.invalidProfile(profile) }
        if slot == .jamfPro || slot == .jamfSchool { throw WriteError.mdmIsTheWorkspace }
        if let name, !ProfileService.isValid(name) { throw WriteError.invalidSlotProfile(name) }
        var config: ReportConfig?
        if let url = ProfileService.workspaceURL(for: profile)?
            .appendingPathComponent("config.yaml") {
            // `loadIfPresent`, not `fileExists`: a dangling link is a config that does not load.
            do { config = try ConfigLoader.loadIfPresent(from: url) } catch {
                throw WriteError.configDoesNotLoad(ConfigLoader.screenText(for: error))
            }
        }
        // The file's own shape: the block it seeds says what config.yaml says, not what this
        // Mac's pin holds in its place.
        var derived = EnvironmentProfiles.resolve(config: config, workspace: profile, pinned: false)
        let seeding = config?.profiles == nil
        if seeding, derived.protectWithoutProfile { throw WriteError.protectHasNoProfile }
        // A Platform write sets the slot itself, so what the workspace's own login is cannot change it.
        if seeding, derived.jamfPro != nil, slot != .platform {
            guard let auth = workspaceAuth(profile) else {
                throw WriteError.workspaceAuthUnknown(profile)
            }
            if auth.method?.isPlatform == true { derived.platform = profile }
        }
        let report = try ConfigService.saveBlock(key: "profiles", profile: profile) {
            apply(slot, to: name, derived: derived, root: &$0)
        }.report
        // The operator's own act: confirm the token this write put there, not whatever the file
        // holds by now (a peer's copy synced in between stays drift). A cleared slot reads "".
        let key: SharedConfigPin.Key? = switch slot {
        case .platform: .platformProfile
        case .protect: .protectProfile
        case .securityCloud: .securityCloudProfile
        default: nil
        }
        if let key {
            SharedConfigPin.confirmWritten(
                name ?? "", key: key, profile: profile, appSupport: appSupport)
        }
        if seeding {
            // The seed moved these tokens too; the operator's write confirms them on this Mac.
            if slot != .platform, let seeded = derived.platform {
                SharedConfigPin.confirmWritten(
                    seeded, key: .platformProfile, profile: profile, appSupport: appSupport)
            }
            if slot != .protect, derived.protect == nil, config?.protect?.profile != nil {
                SharedConfigPin.confirmWritten(
                    "", key: .protectProfile, profile: profile, appSupport: appSupport)
            }
        }
        return report
    }
}
