import Foundation

/// Whether the automatic account-name pass may rewrite a workspace on this Mac. The rewrite
/// cannot be undone, so the rule is stricter than every other storage test and is used only
/// here: anything that might be shared with another Mac or a sync provider refuses it.
enum AccountNameReduceGate {

    enum Storage: Equatable, Sendable {
        case local
        /// Why, in English, for tests and diagnostics.
        case shared(String)
    }

    struct Probes: Sendable {
        var volumeIsLocal: @Sendable (URL) -> Bool? = CloudStorage.isOnLocalVolume
        var syncProbe: CloudStorage.SyncProbe = .live
        var home: URL = FileManager.default.homeDirectoryForCurrentUser
        var hasPin: @Sendable (String) -> Bool = { SharedConfigPin.hasPin(profile: $0) }

        static let live = Probes()
    }

    /// `.local` only when config.yaml could be read, `shared_workspace.enabled` is absent or
    /// false (a peer's false does not make shared storage local), this Mac holds no
    /// shared-config pin for the workspace, and the workspace and every one of `folders` that
    /// exists is local where its links lead: no provider path or File Provider folder, no sync
    /// marker, and a volume known to be local (an unknown locality is shared). A folder that does
    /// not exist is not written, so it is not judged; one that cannot be checked, or a link that
    /// leads nowhere, is shared.
    static func storage(
        workspace: WorkspaceID, workspaceURL: URL, configText: String?, folders: [URL],
        probes: Probes = .live
    ) -> Storage {
        guard let configText else { return .shared("config.yaml could not be read") }
        if sharedEnabledIsSet(configText) { return .shared("shared_workspace.enabled is set") }
        if probes.hasPin(workspace.name) { return .shared("this Mac pins its shared config") }
        let home = probes.home.resolvingSymlinksInPath().standardizedFileURL.path
        var underHome = false
        for folder in [workspaceURL] + folders {
            if let why = sharedReason(folder, probes: probes) { return .shared(why) }
            underHome = underHome
                || folder.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(home + "/")
        }
        if underHome, CloudStorage.homeIsSynced(probes.home, probe: probes.syncProbe) {
            return .shared("the home folder is synced")
        }
        return .local
    }

    /// `shared_workspace.enabled` holds anything but false, read from the parse; a file that
    /// does not parse counts as set.
    private static func sharedEnabledIsSet(_ text: String) -> Bool {
        guard let document = try? YAMLCodec.decode(text),
              case .mapping(let root) = document.root else { return true }
        guard case .mapping(let shared)? = root.value(for: "shared_workspace"),
              let value = shared.value(for: "enabled") else { return false }
        switch value {
        case .scalar(.bool(false)): return false
        case .scalar(.string(let typed)) where typed.lowercased() == "false": return false
        default: return true
        }
    }

    /// `sharedStorage` judges every test where `folder`'s links lead; a link that leads nowhere
    /// has no local volume, so it counts as shared.
    private static func sharedReason(_ folder: URL, probes: Probes) -> String? {
        var info = stat()
        guard lstat(folder.path, &info) == 0 else {
            return errno == ENOENT ? nil : "a folder could not be checked"
        }
        // The volume probe answers for a path that leads nowhere as for its parent.
        guard stat(folder.path, &info) == 0 else { return "a link leads nowhere" }
        if let storage = CloudStorage.sharedStorage(
            for: folder, volumeIsLocal: probes.volumeIsLocal, syncProbe: probes.syncProbe,
            home: probes.home) {
            return storage.displayName
        }
        let resolved = folder.resolvingSymlinksInPath()
        return probes.volumeIsLocal(resolved) == true ? nil : "its volume could not be checked"
    }
}
