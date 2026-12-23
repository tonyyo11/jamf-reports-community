import Foundation
import os

/// Where `~/Jamf-Reports/` actually lives.
///
/// The default is the user's home directory, which is what every install used
/// before 2.7.0 and what a single-Mac operator should keep. A team that wants
/// several Macs reporting on the same tenants points this at a synced folder
/// (OneDrive/SharePoint, Box, Dropbox, or a mounted share) so history, raw
/// snapshots and reports accumulate in one place.
///
/// **This is per-machine on purpose.** A provider mounts the same team folder
/// under the signed-in user's home — `/Users/alice/Library/CloudStorage/...`
/// on one Mac and `/Users/bob/...` on the next — so the path is not shareable
/// and cannot live in the workspace's own `config.yaml`. Coordination *policy*
/// (lease length, collect interval) does live there, in `shared_workspace:`,
/// because every machine must agree on it. See `SharedWorkspace`.
enum WorkspaceRootStore {

    /// UserDefaults key holding the operator's chosen root. Absent = default.
    static let defaultsKey = "workspacesRootPath"

    /// Environment override consulted before UserDefaults. Settable by hand for
    /// the included CLI (`JRC_WORKSPACES_ROOT=… jamf-reports check --profile
    /// prod`) when a scheduled run shouldn't depend on the GUI's preferences
    /// being readable.
    static let environmentKey = "JRC_WORKSPACES_ROOT"

    enum Validation: Equatable {
        case ok
        /// Path is fine but does not exist yet; the caller may create it.
        case missing
        case notADirectory
        case notWritable
        case sensitiveLocation
        /// Another account owns the folder, so its permissions are not ours to harden.
        case notOwned
        case groupOrWorldWritable
        case hasACL

        var isUsable: Bool { self == .ok || self == .missing }

        var message: String? {
            switch self {
            case .ok, .missing: return nil
            case .notADirectory: return L("That path is a file, not a folder.")
            case .notWritable: return L("That folder is not writable by your account.")
            case .sensitiveLocation:
                return L("That location is reserved by macOS or holds credentials.")
            case .notOwned:
                return L("That folder belongs to another account. Pick a folder you own.")
            case .groupOrWorldWritable:
                return L("Other accounts can write to that folder. Remove group and world write access (chmod go-w) or pick another folder.")
            case .hasACL:
                return L("That folder has an access control list that can give other accounts access. macOS puts one on its own home subfolders (Documents, Desktop), so a folder created inside one is fine. Otherwise remove it (chmod -N) or pick another folder.")
            }
        }
    }

    /// A debug run a harness has pointed at a root of its own with `JRC_TEST_WORKSPACES_ROOT`
    /// (the journey table). Its CLI start-up does not import the old schedule agents or register
    /// the background item, and it runs no launchctl, no SOFA fetch and no installed jamf-cli
    /// (each names this test; the GUI's own import and registration are not gated). A release
    /// build is never one: it ignores the variable, as `current` does.
    static func isIsolatedTestRun(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        #if DEBUG
        return !(environment["JRC_TEST_WORKSPACES_ROOT"] ?? "").isEmpty
        #else
        return false
        #endif
    }

    /// The active workspace root.
    ///
    /// Resolution order — first match wins:
    /// 1. `JRC_TEST_WORKSPACES_ROOT` (DEBUG only) so tests are never affected
    ///    by a real preference on the developer's machine.
    /// 2. A test process (any build) reading the standard preferences gets a temporary
    ///    folder of its own, as `AppSupport` and the diagnostics folder do, so a test that
    ///    sets no root never writes the real one, whatever `JRC_WORKSPACES_ROOT` holds.
    /// 3. A root a configuration profile sets, ahead of the variable below so a shell cannot
    ///    steer a managed Mac elsewhere.
    /// 4. `JRC_WORKSPACES_ROOT` — explicit, used by headless runs.
    /// 5. The stored preference.
    /// 6. `~/Jamf-Reports`.
    ///
    /// A stored path that has become unusable (share unmounted, folder deleted)
    /// is **not** silently swapped for the default: doing so would start a
    /// second, empty history beside the real one. The path is returned as
    /// configured and `ConfigDoctorService` reports why nothing can be read.
    static func current(
        defaults: UserDefaults = AppSupport.defaults,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        #if DEBUG
        if let path = environment["JRC_TEST_WORKSPACES_ROOT"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        // Before the headless variable, so a root exported in the developer's shell for the
        // CLI cannot send a test run to their real workspaces. A test that checks resolution
        // passes its own preferences suite. In every build: a release-configuration test build
        // has no variable above, and must still never reach the real root.
        if NSClassFromString("XCTestCase") != nil, defaults === AppSupport.defaults {
            return testProcessRoot
        }

        if ManagedPreference.isForced(defaultsKey, defaults: defaults),
           let managed = defaults.string(forKey: defaultsKey),
           !managed.trimmingCharacters(in: .whitespaces).isEmpty {
            if let ignored = environment[environmentKey], !ignored.isEmpty {
                noteEnvironmentIgnored()
            }
            return refusingSensitive(URL(fileURLWithPath: managed, isDirectory: true))
        }

        if let path = environment[environmentKey], !path.isEmpty {
            return refusingSensitive(URL(fileURLWithPath: path, isDirectory: true))
        }

        if let stored = defaults.string(forKey: defaultsKey),
           !stored.trimmingCharacters(in: .whitespaces).isEmpty {
            return refusingSensitive(URL(fileURLWithPath: stored, isDirectory: true))
        }

        return defaultRoot
    }

    private static let environmentIgnoredLogged = OSAllocatedUnfairLock(initialState: false)

    private static func noteEnvironmentIgnored() {
        guard environmentIgnoredLogged.withLock({ logged in
            defer { logged = true }
            return !logged
        }) else { return }
        AppLogger.platform.notice(
            "\(environmentKey, privacy: .public) ignored: a configuration profile sets the root"
        )
    }

    /// Re-check the one validation rule that must hold on every read.
    ///
    /// `set(_:)` validates fully, but neither the environment variable nor the
    /// preferences key can only be written through it — `defaults write` and a
    /// hand-edited launchd job both reach this path. Only the sensitive-location
    /// rule is re-applied: a system directory or credential store is never a
    /// legitimate workspace, whereas a root that is merely *unreachable* is the
    /// ordinary state of an unmounted share and must be returned as configured.
    /// Silently substituting the default there would start a second, empty
    /// history beside the real one and read as total data loss.
    private static func refusingSensitive(_ url: URL) -> URL {
        guard WorkspacePaths.isSensitiveAbsolutePath(url, workspaceRoot: true) else { return url }
        AppLogger.platform.error(
            """
            workspace root \(url.path, privacy: .private) is a reserved location \
            — using the default
            """
        )
        return defaultRoot
    }

    /// One per test process, so what a test writes early in a run is read back later in it.
    private static let testProcessRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("jrc-workspaces-\(UUID().uuidString)", isDirectory: true)

    /// True for the root nobody chose. Missing, it means no workspace yet; a chosen folder that
    /// is missing is one this Mac cannot read, such as an unmounted share.
    static func isDefault(_ root: URL) -> Bool {
        [defaultRoot, testProcessRoot, ProfileService.defaultSearchRoot]
            .contains { $0.path == root.path }
    }

    /// `~/Jamf-Reports` — the value used when nothing is configured.
    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Jamf-Reports")
    }

    /// Home-relative display form of the workspace root (`~/Jamf-Reports`, or
    /// the configured path when it lives outside the home directory).
    ///
    /// Every screen that shows the user where a file lives must go through this
    /// — a hardcoded `~/Jamf-Reports/...` in UI copy names a path that stops
    /// existing the moment the root is moved to a team folder.
    static var displayRoot: String {
        let path = ProfileService.workspacesRoot().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }

    /// Display path for one profile's workspace, with an optional subpath. Shows the folder's
    /// real name (`ProfileName.pathComponent`), which is what the user would look for in Finder.
    static func displayPath(profile: String, subpath: String = "") -> String {
        let base = "\(displayRoot)/\(ProfileName.pathComponent(profile))"
        return subpath.isEmpty ? base : "\(base)/\(subpath)"
    }

    /// Display path for a folder a profile's reports go to: under its workspace it reads as
    /// `displayPath(profile:subpath:)` does, elsewhere (`output.output_dir` on a shared folder)
    /// it is the folder's own path with `~` for the home folder.
    static func displayPath(of folder: URL, profile: String) -> String {
        let path = folder.standardizedFileURL.path
        if let workspace = ProfileService.workspaceURL(for: profile)?
            .resolvingSymlinksInPath().standardizedFileURL.path {
            if path == workspace { return displayPath(profile: profile) }
            if path.hasPrefix(workspace + "/") {
                return displayPath(profile: profile,
                                   subpath: String(path.dropFirst(workspace.count + 1)))
            }
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    /// True when the operator has moved the root off its default.
    static func isCustomised(defaults: UserDefaults = AppSupport.defaults) -> Bool {
        guard let stored = defaults.string(forKey: defaultsKey), !stored.isEmpty else {
            return false
        }
        return URL(fileURLWithPath: stored, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL.path
            != defaultRoot.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Pre-flight a candidate root. Pure apart from the filesystem probe.
    static func validate(_ url: URL, fileManager: FileManager = .default) -> Validation {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL

        // The root holds device inventory and run logs; it must never be aimed
        // at a system directory or a credential store. The CloudStorage
        // carve-out in isSensitiveAbsolutePath is what lets a provider mount
        // under ~/Library/CloudStorage through.
        if WorkspacePaths.isSensitiveAbsolutePath(resolved, workspaceRoot: true) {
            return .sensitiveLocation
        }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else {
            return .missing
        }
        guard isDirectory.boolValue else { return .notADirectory }
        guard fileManager.isWritableFile(atPath: resolved.path) else { return .notWritable }
        return ownershipProblem(atPath: resolved.path) ?? .ok
    }

    /// Network and File Provider mounts map owners, modes and ACLs in ways that say nothing
    /// about who can read the folder, so the checks below would only produce false refusals.
    /// Case-insensitive, like the deny-list: APFS is, by default. A mount under `/Volumes` or a
    /// File Provider folder is found by its path, and any other volume that is not local (NFS or
    /// autofs elsewhere) by asking the volume for its own `volumeIsLocal` value. A folder that
    /// exists on a volume that cannot be asked is not shown to be local, so its checks are
    /// skipped too and the Doctor says so. Shared storage as such is not the test: a sync tool's folder and iCloud Desktop
    /// & Documents are local, with real owners and modes.
    static func skipsOwnershipChecks(
        _ path: String,
        volumeIsLocal: @Sendable (URL) -> Bool? = CloudStorage.isOnLocalVolume
    ) -> Bool {
        // Where a link leads, as `validate` already passes it, so the Doctor's unresolved path
        // gets the same answer as the save did.
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let folded = resolved.path.lowercased()
        if folded.hasPrefix("/volumes/") || folded.contains("/library/cloudstorage/") { return true }
        switch volumeIsLocal(resolved) {
        case true?: return false
        case false?: return true
        // A folder that is not there has no owner to check, and `validate` says it is missing.
        // One that is there but whose volume cannot be asked is not shown to be local.
        case nil: return FileManager.default.fileExists(atPath: resolved.path)
        }
    }

    /// Why a folder's owner or permissions make it unfit to hold fleet data, or nil.
    ///
    /// A root under another account's folder keeps that owner's mode or an inheritable ACL,
    /// which the 0700 hardener on the workspace folders cannot override. `uid` is a parameter
    /// so a test can stand in for a different account.
    static func ownershipProblem(
        atPath path: String, uid: uid_t = getuid(),
        volumeIsLocal: @Sendable (URL) -> Bool? = CloudStorage.isOnLocalVolume
    ) -> Validation? {
        guard !skipsOwnershipChecks(path, volumeIsLocal: volumeIsLocal) else { return nil }
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        if info.st_uid != uid { return .notOwned }
        if info.st_mode & 0o022 != 0 { return .groupOrWorldWritable }
        return hasExtendedACL(atPath: path) ? .hasACL : nil
    }

    private static func hasExtendedACL(atPath path: String) -> Bool {
        guard let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return false }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == 0
    }

    /// Persist a new root. Creates the folder when it does not exist yet.
    ///
    /// Existing workspaces are **not** moved — the operator either points at a
    /// folder that already holds them or copies them across deliberately. A
    /// silent multi-gigabyte relocation onto a synced volume is not something
    /// to do on a button press.
    @discardableResult
    static func set(
        _ url: URL?,
        defaults: UserDefaults = AppSupport.defaults,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard !ManagedPreference.isForced(defaultsKey, defaults: defaults) else {
            throw RootError.managed
        }
        guard let url else {
            defaults.removeObject(forKey: defaultsKey)
            return defaultRoot
        }

        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let validation = validate(resolved, fileManager: fileManager)
        guard validation.isUsable else {
            throw RootError.rejected(validation)
        }
        if validation == .missing {
            try fileManager.createDirectory(
                at: resolved,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }

        defaults.set(resolved.path, forKey: defaultsKey)
        AppLogger.platform.notice(
            "workspace root set to \(resolved.path, privacy: .private)"
        )
        return resolved
    }

    enum RootError: Error, LocalizedError {
        case rejected(Validation)
        case managed

        var errorDescription: String? {
            switch self {
            case .managed:
                return L("The workspace location is set by your organization's configuration profile, so it cannot be changed here.")
            case .rejected(let validation):
                return validation.message ?? L("That folder cannot be used as a workspace root.")
            }
        }
    }
}
