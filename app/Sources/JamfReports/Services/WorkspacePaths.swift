import Foundation

/// Resolves per-profile workspace subdirectories that are configurable via
/// `config.yaml` (`jamf_cli.data_dir` and `charts.historical_csv_dir`).
///
/// All Swift call sites had been hardcoding the defaults (`jamf-cli-data` /
/// `snapshots`), which silently broke when a user pointed those keys at a
/// different folder. The Python side resolves them via `Config.resolve_path`
/// (relative paths resolve from the config file's directory). This helper
/// mirrors that behavior, reading the file through the engine's loader.
enum WorkspacePaths {

    /// The workspace's folder under the workspaces root. Every folder path starts here.
    static func workspaceURL(
        for workspace: WorkspaceID, under root: URL = ProfileService.workspacesRoot()
    ) -> URL {
        root.appendingPathComponent(workspace.pathComponent, isDirectory: true)
    }

    /// The folder `output.latest_copy` copies a run's files into, inside the reports folder.
    static let latestFolderName = "Latest"

    /// `Latest` inside `reports`, refused when it is a link or leads out of the reports folder,
    /// as `archiveDir` refuses the same of `archive`. It need not exist yet.
    static func latestFolder(in reports: URL) throws -> URL {
        try confinedFolder([latestFolderName], under: reports)
    }

    /// The conventional subdirectory name for generated report output.
    /// Used by `CLIBridge+Generation` to construct HTML and PDF output paths
    /// without duplicating the literal.
    static let generatedReportsDirName = "Generated Reports"

    /// `<workspace>/Generated Reports` by default; honors `output.output_dir`.
    static func outputDir(for profile: String) throws -> URL {
        guard let workspace = workspaceRoot(for: profile) else {
            throw PathError.invalidProfile(profile)
        }
        return try resolve(
            rawValue: try configValue(workspace: workspace, section: "output", key: "output_dir")
                as? String,
            fallback: "Generated Reports",
            workspace: workspace,
            reportsFolder: true
        )
    }

    /// The folder every report is written to: `outputDir(for:)`, or `Generated Reports` in the
    /// workspace when the typed folder is refused, with one `[warn]` line on `onLine` naming
    /// it and why. Nil for a profile with no workspace.
    static func reportsDir(
        for profile: String, onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> URL? {
        guard let workspace = workspaceRoot(for: profile) else { return nil }
        do {
            return try outputDir(for: profile)
        } catch {
            // A peer can plant a link at the fallback's name; refused, nothing is written.
            guard let fallback = confinedFolderOrWarn(
                [generatedReportsDirName], under: workspace,
                onLine: onLine ?? CLIBridge.noOpOnLine) else { return nil }
            let typed = ((try? configValue(workspace: workspace, section: "output",
                                           key: "output_dir")) ?? nil) as? String ?? ""
            let reason = refusal(of: error, workspace: workspace)
            let shown = typed.isEmpty ? "" : " \"\(ConfigSchema.displayText(typed))\""
            let msg = "[warn] output.output_dir\(shown) is not "
                + "used: \(reason). Writing to \(generatedReportsDirName) in the "
                + "workspace instead."
            AppLogger.report.warning("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            return fallback
        }
    }

    /// The folder the Reports screen lists and Finder actions may open: `reportsDir(for:)` with
    /// symlinks resolved. A folder `resolve` accepted outside the workspace is already resolved,
    /// so it passes unchanged; the `Generated Reports` fallback is not, and a symlink there that
    /// leads out of the workspace is refused (nil) rather than followed.
    static func readableReportsDir(for profile: String) -> URL? {
        guard let workspace = workspaceRoot(for: profile),
              let dir = reportsDir(for: profile, onLine: nil) else { return nil }
        let resolved = dir.resolvingSymlinksInPath().standardizedFileURL
        guard isInside(resolved, root: workspace)
                || resolved.path == dir.standardizedFileURL.path else { return nil }
        return resolved
    }

    /// Why `resolve` refused a typed folder. A log line and the CLI keep `logText`; a screen
    /// shows `shownText`, so a new reason cannot ship without its translation.
    enum RefusalReason: Equatable, CaseIterable, Sendable {
        case reserved, worldReadable, unconfirmed, unconfirmedRecordUnreadable
        case outsideWorkspace, escapes, symlinked, configUnreadable, folderNotListed
        /// A folder that did not read as typed. Its words are the config check's own, English
        /// on screen too (`MistypedPath.reason`), so it is not in `allCases`.
        case mistyped(MistypedPath)

        static let allCases: [RefusalReason] = [
            .reserved, .worldReadable, .unconfirmed, .unconfirmedRecordUnreadable,
            .outsideWorkspace, .escapes, .symlinked, .configUnreadable, .folderNotListed
        ]

        /// With the `workspace` it was resolved against, an opt-in this Mac has not confirmed
        /// is named as that.
        init(of error: Error, workspace: URL? = nil) {
            switch error {
            case PathError.disallowedAbsolutePath(let url) where isSensitiveAbsolutePath(url):
                self = .reserved
            case PathError.worldReadableFolder:
                self = .worldReadable
            case PathError.disallowedAbsolutePath:
                self = Self.outsideReason(in: workspace)
            case PathError.resolutionEscaped:
                self = .escapes
            case PathError.symlinkedSubfolder:
                self = .symlinked
            case PathError.mistyped(let path):
                self = .mistyped(path)
            default:
                self = .configUnreadable
            }
        }

        /// Why a folder outside the workspace is not used there.
        private static func outsideReason(in workspace: URL?) -> RefusalReason {
            let held = workspace.map { SharedConfigPin.pathOverrides(workspace: $0) }
            if held?.foldersUnlisted == true { return .folderNotListed }
            guard let held, held.absolutePaths else { return .outsideWorkspace }
            return held.recordUnreadable ? .unconfirmedRecordUnreadable : .unconfirmed
        }

        /// What to do about it: an opt-in held for confirmation is already set.
        var remedy: String {
            switch self {
            case .unconfirmed, .unconfirmedRecordUnreadable:
                L("Until it is confirmed, use a path inside the workspace.")
            case .folderNotListed:
                L("Give your account permission to read both folders.")
            case .mistyped:
                L("Correct the line, then run the check again.")
            default:
                L("""
                    Use a path inside the workspace, or an absolute path with \
                    output.allow_absolute_paths: true. System folders are always refused.
                    """)
            }
        }

        var logText: String {
            switch self {
            case .reserved: "that folder is reserved by macOS or holds credentials"
            case .worldReadable: "every account on this Mac can read it"
            case .unconfirmed, .unconfirmedRecordUnreadable:
                SharedConfigPin.notConfirmedText(
                    "output.allow_absolute_paths",
                    recordUnreadable: self == .unconfirmedRecordUnreadable) + " (Config Doctor)"
            case .outsideWorkspace:
                "it is outside the workspace and output.allow_absolute_paths is not true"
            case .escapes: "a relative path must stay inside the workspace"
            case .symlinked: "it is a symbolic link inside the workspace"
            case .configUnreadable: "config.yaml could not be read"
            case .folderNotListed:
                ConfigLoader.unreadableText(for: ConfigLoader.LoadError.folderNotListed)
            case .mistyped(let path): path.reason
            }
        }

        var shownText: String {
            switch self {
            case .reserved: L("that folder is reserved by macOS or holds credentials")
            case .worldReadable: L("every account on this Mac can read it")
            case .unconfirmed:
                L("""
                    output.allow_absolute_paths in the shared config.yaml is not confirmed on \
                    this Mac (Config Doctor)
                    """)
            case .unconfirmedRecordUnreadable:
                L("""
                    output.allow_absolute_paths is not confirmed: this Mac cannot read its \
                    record of the shared settings it accepted (Config Doctor)
                    """)
            case .outsideWorkspace:
                L("it is outside the workspace and output.allow_absolute_paths is not true")
            case .escapes: L("a relative path must stay inside the workspace")
            case .symlinked: L("it is a symbolic link inside the workspace")
            case .configUnreadable: L("config.yaml could not be read")
            case .folderNotListed:
                L("""
                    the workspace's folder, or the one it is in, cannot be listed; \
                    give your account permission to read both
                    """)
            case .mistyped(let path): path.reason
            }
        }
    }

    /// `RefusalReason` in the English a `[warn]` line keeps.
    static func refusal(of error: Error, workspace: URL? = nil) -> String {
        RefusalReason(of: error, workspace: workspace).logText
    }

    /// Why `jamf_cli.data_dir` is not used, worded through `refusal(of:)`: never the raw error,
    /// which carries the typed config.yaml text a peer on a shared workspace can write.
    static func dataDirRefusal(_ error: Error, profile: String) -> String {
        "jamf_cli.data_dir is not used: "
            + refusal(of: error, workspace: ProfileService.workspaceURL(for: profile))
    }

    /// What a refused `dataDir` says about itself: the folder `jamf_cli.data_dir` names breaks a
    /// path rule, or config.yaml could not be read and so names no folder. The same split
    /// `refusal(of:)` words, as a case a screen can branch on.
    enum DataDirRefusal: Error, Equatable, Sendable {
        case folderNotUsed
        case configUnreadable
    }

    static func dataDirRefusalKind(_ error: Error) -> DataDirRefusal {
        switch error {
        case PathError.disallowedAbsolutePath, PathError.worldReadableFolder,
             PathError.resolutionEscaped, PathError.symlinkedSubfolder, PathError.mistyped:
            .folderNotUsed
        default:
            .configUnreadable
        }
    }

    /// `dataDir(for:)` for a reader that then reads nothing (never the default folder in place
    /// of a refused one): the folder, or why not, with one log line naming it. Nil for a profile
    /// with no workspace, which is not a refusal of `jamf_cli.data_dir` and logs nothing.
    static func dataDirOrRefusal(
        for profile: String, category: AppLogger.Category
    ) -> Result<URL, DataDirRefusal>? {
        do {
            return .success(try dataDir(for: profile))
        } catch PathError.invalidProfile {
            return nil
        } catch {
            AppLogger.event(category, .notice, dataDirRefusal(error, profile: profile))
            return .failure(dataDirRefusalKind(error))
        }
    }

    /// `dataDirOrRefusal` for a reader that only needs to know there is no folder.
    static func dataDirOrLog(for profile: String, category: AppLogger.Category) -> URL? {
        guard case .success(let dir)? = dataDirOrRefusal(for: profile, category: category) else {
            return nil
        }
        return dir
    }

    /// `<output_dir>/archive` by default; honors `output.archive_dir`.
    ///
    /// Matches Python `Config.resolve_path("output", "archive_dir")`: when the user
    /// supplies a relative path it resolves against the config file's directory
    /// (the workspace root). Only the empty/unset fallback resolves relative to
    /// `output_dir`, mirroring Python's `out_path.parent / "archive"`.
    static func archiveDir(for profile: String) throws -> URL {
        guard let workspace = workspaceRoot(for: profile) else {
            throw PathError.invalidProfile(profile)
        }
        let raw = try configValue(workspace: workspace, section: "output", key: "archive_dir")
            as? String
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return try confinedFolder(["archive"], under: try outputDir(for: profile))
        }
        return try resolve(
            rawValue: trimmed,
            fallback: "archive",
            workspace: workspace,
            reportsFolder: true
        )
    }

    /// `<workspace>/jamf-cli-data` by default; honors `jamf_cli.data_dir`.
    static func dataDir(for profile: String) throws -> URL {
        guard let workspace = workspaceRoot(for: profile) else {
            throw PathError.invalidProfile(profile)
        }
        return try dataDir(workspace: workspace)
    }

    /// `dataDir(for:)` for a workspace folder already found (symlinks resolved).
    static func dataDir(workspace: URL) throws -> URL {
        try resolve(
            rawValue: try configValue(workspace: workspace, section: "jamf_cli", key: "data_dir")
                as? String,
            fallback: "jamf-cli-data",
            workspace: workspace
        )
    }

    /// `<workspace>/snapshots` by default; honors `charts.historical_csv_dir`.
    static func historicalDir(for profile: String) throws -> URL {
        guard let workspace = workspaceRoot(for: profile) else {
            throw PathError.invalidProfile(profile)
        }
        return try resolve(
            rawValue: try configValue(
                workspace: workspace, section: "charts", key: "historical_csv_dir") as? String,
            fallback: "snapshots",
            workspace: workspace
        )
    }

    /// `<historical_csv_dir>/summaries` — the trend-summary directory written
    /// by `_emit_summary_json` on the Python side.
    /// A day without a summary cannot be made up for later, so for a mistyped
    /// `historical_csv_dir`, and only then, every writer and reader uses the default folder;
    /// `mistypedHistoryLine` says so.
    static func summariesDir(for profile: String) throws -> URL {
        let historical: URL
        do {
            historical = try historicalDir(for: profile)
        } catch PathError.mistyped {
            guard let workspace = workspaceRoot(for: profile) else {
                throw PathError.invalidProfile(profile)
            }
            historical = try confinedFolder(["snapshots"], under: workspace)
        }
        return try confinedFolder(["summaries"], under: historical)
    }

    /// The run log's line for a mistyped `charts.historical_csv_dir`; nil when it reads as typed.
    static func mistypedHistoryLine(for profile: String) -> String? {
        do {
            _ = try historicalDir(for: profile)
        } catch PathError.mistyped(let path) {
            return "[warn] charts.historical_csv_dir is not used: \(path.reason). Writing the "
                + "summary to snapshots in the workspace instead."
        } catch { return nil }  // refused for another reason: the writers say it
        return nil
    }

    /// `<jamf_cli.data_dir>/state` — per-report cadence state files
    /// (`<report>.last`) written by `StateFileStore` during `collect`.
    ///
    /// Co-located with the JSON snapshots on purpose: when an operator
    /// clears `jamf-cli-data` to force a fresh refresh, the cadence state
    /// goes with it. Profile-scoped via `data_dir` for multi-tenant use.
    ///
    /// PR-22 T-6.
    static func stateDir(for profile: String) throws -> URL {
        try confinedFolder(["state"], under: try dataDir(for: profile))
    }

    /// `<workspace>/automation/logs` — the run-history log directory written
    /// by LaunchAgent stdout/stderr redirection.
    ///
    /// This path is fixed by convention (not a config knob), so no YAML
    /// parsing is performed. The helper throws when `profile` fails
    /// `ProfileService.isValid`, enforcing the profile-name regex at one
    /// canonical site, and when `automation` or `logs` is a symlink (`confinedFolder`).
    static func runHistoryDir(for profile: String) throws -> URL {
        guard let workspace = workspaceRoot(for: profile) else {
            throw PathError.invalidProfile(profile)
        }
        return try confinedFolder(["automation", "logs"], under: workspace)
    }

    /// `~/Library/Logs/JamfReports/diagnostics/<profile>` — where the native diagnostic bundle
    /// zip is written. Per user and outside the workspace, which may be a team folder every
    /// Mac reads; `SystemActions` already lets Finder reveal `~/Library/Logs/JamfReports`.
    /// Fixed by convention (not a config knob), so no YAML parsing.
    static func diagnosticsDir(for profile: String, home: URL? = nil) throws -> URL {
        guard let id = WorkspaceID(profile) else { throw PathError.invalidProfile(profile) }
        return (home ?? logsHome)
            .appendingPathComponent("Library/Logs/JamfReports/diagnostics", isDirectory: true)
            .appendingPathComponent(id.pathComponent, isDirectory: true)
    }

    /// Where `Library/Logs` hangs from. A test never reaches the real home: the bundle zip and
    /// the saved Source timing result live here, and removing a test workspace forgets the
    /// result of the same name, which would delete the developer's own.
    private static var logsHome: URL {
        if NSClassFromString("XCTestCase") != nil { return testLogsHome }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// One per test process, as `AppSupport` keeps its own.
    private static let testLogsHome = FileManager.default.temporaryDirectory
        .appendingPathComponent("jrc-logs-home-\(UUID().uuidString)", isDirectory: true)

    /// A fixed folder below a workspace (or below a config-derived folder such as `data_dir`),
    /// refused when any component of it is a symbolic link. A peer on a shared folder can
    /// plant a link at `automation`, `backups` or `_archive`, which would send this Mac's
    /// reads, writes and prunes to a folder of the peer's choosing.
    ///
    /// `root` is resolved first, so a workspace root that is itself a link (a synced
    /// `~/Library/CloudStorage` folder, iCloud, `/Volumes`) keeps working; each component below
    /// it is then checked with `lstat`. A component that does not exist yet passes.
    static func confinedFolder(_ components: [String], under root: URL) throws -> URL {
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        var current = base
        var walked: [String] = []
        for component in components {
            current = current.appendingPathComponent(component, isDirectory: true)
            walked.append(component)
            if isSymbolicLink(current) {
                throw PathError.symlinkedSubfolder(walked.joined(separator: "/"))
            }
        }
        guard isInside(current.resolvingSymlinksInPath().standardizedFileURL, root: base) else {
            throw PathError.resolutionEscaped(components.joined(separator: "/"), base)
        }
        return current
    }

    /// `confinedFolder` for best-effort callers: nil for a refused folder, with one `[warn]`
    /// line (Console, and `onLine` when given) naming the folder and why.
    static func confinedFolderOrWarn(
        _ components: [String], under root: URL,
        onLine: @Sendable (CLIBridge.LogLine) -> Void = CLIBridge.noOpOnLine
    ) -> URL? {
        do {
            return try confinedFolder(components, under: root)
        } catch {
            let msg = "[warn] \(components.joined(separator: "/")) is not used: "
                + "\(refusal(of: error))."
            AppLogger.collect.warning("\(msg, privacy: .private)")
            onLine(.init(timestamp: Date(), level: .warn, text: msg))
            return nil
        }
    }

    private static func isSymbolicLink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
    }

    // MARK: - Internals

    enum PathError: Error, LocalizedError {
        case invalidProfile(String)
        case configReadError(URL, Error)
        case resolutionEscaped(String, URL)
        /// An absolute path was supplied that resolves outside the workspace
        /// AND is not on the allow-list (e.g. it points at `~/Library`,
        /// `~/.ssh`, `/etc`, `/var`, `/private`, `/System`). Refused even
        /// when `allow_absolute_paths: true` is set in workspace config.
        case disallowedAbsolutePath(URL)
        /// A report or archive folder in `/Users/Shared` or `~/Public`, which every local
        /// account can read. Refused even with the opt-in.
        case worldReadableFolder(URL)
        /// A fixed workspace subfolder (`automation/logs`, `backups`, ...) that is a symlink.
        case symlinkedSubfolder(String)
        /// A folder typed in config.yaml that did not read as typed.
        case mistyped(MistypedPath)

        var errorDescription: String? {
            switch self {
            case .invalidProfile(let p): ProfileName.invalidMessage(p)
            case .configReadError(let u, let e): "Could not read config at \(u.lastPathComponent): \(ConfigLoader.unreadableText(for: e))"
            case .resolutionEscaped(let val, let root): "Path '\(val)' escapes workspace root \(root.lastPathComponent)"
            case .disallowedAbsolutePath(let u): "Disallowed absolute path: \(u.path)"
            case .worldReadableFolder(let u): "World-readable folder: \(u.path)"
            case .symlinkedSubfolder(let f): "'\(f)' inside the workspace is a symbolic link"
            case .mistyped(let path): "\(path.section).\(path.key): \(path.reason)"
            }
        }
    }

    /// True when an absolute path resolves to a known-sensitive location
    /// (system directories, `/Applications`, `~/Library`, every dot-entry directly under
    /// home, keychain config). Used by tests of the disallowed-absolute-path policy and by
    /// future callers that gate `output.allow_absolute_paths` enforcement.
    ///
    /// The path need not exist: a peer-edited config.yaml can name a folder the app would
    /// create. Matching ignores case (APFS is case-insensitive by default) and Unicode
    /// normalization form, so `~/library/LaunchAgents/x` is denied like `~/Library/...`.
    ///
    /// `workspaceRoot` keeps a workspace root under another dot-folder (`~/.jamf-reports`)
    /// usable: a stored root that newly failed this check would fall back to the default
    /// root and its history would look lost. The credential folders stay refused.
    static func isSensitiveAbsolutePath(_ url: URL, workspaceRoot: Bool = false) -> Bool {
        let path = folded(resolvedForPolicy(url))
        let homes = homeFolds()

        // Carve-out: `~/Library` is denied wholesale, but macOS mounts every
        // modern sync provider (OneDrive/SharePoint, Box, Dropbox, Google Drive,
        // iCloud Drive) under `~/Library/CloudStorage/<Provider>-<Account>/`.
        // Blanket-denying that made "publish reports to the team folder"
        // impossible while doing nothing for security — it is user data, not
        // application support. Everything else under `~/Library` stays denied.
        // Reaching it still requires `output.allow_absolute_paths: true`, and
        // ConfigDoctor warns about what syncing costs.
        let underHome = homes.compactMap { relative(path, under: $0) }
        if underHome.contains(where: { $0.hasPrefix("library/cloudstorage/") }) { return false }

        let denied = ["/etc", "/var", "/private", "/system", "/library", "/usr", "/bin", "/sbin",
                      "/applications"]
        if denied.contains(where: { relative(path, under: $0) != nil }) { return true }

        // Home dotfiles and dot-folders (.zshrc, .netrc, .gitconfig, .docker, .ssh, ...) are
        // where credentials and shell start-up files live; none is a place for reports.
        return underHome.contains { relative in
            if relative == "library" || relative.hasPrefix("library/") { return true }
            guard relative.hasPrefix(".") else { return false }
            let first = relative.split(separator: "/").first.map(String.init) ?? relative
            return !workspaceRoot || credentialFolders.contains(first)
        }
    }

    /// True for a folder every local account can read: `/Users/Shared`, `~/Public`, `/tmp` and
    /// `/var/tmp`.
    /// Applied only to the folders the engine writes reports into (`output.output_dir`,
    /// `output.archive_dir`, `retention.archive_dir`). A workspace root, `jamf_cli.data_dir`,
    /// a save panel or an explicit CLI path is a deliberate choice, and refusing one that
    /// already holds data would orphan it. Same matching as `isSensitiveAbsolutePath`.
    static func isWorldReadableSharedFolder(_ url: URL) -> Bool {
        let path = folded(resolvedForPolicy(url))
        // `/tmp` resolves to `/private/tmp`, which the symlink-resolved path then carries.
        let shared = ["/users/shared", "/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp"]
        if shared.contains(where: { relative(path, under: $0) != nil }) { return true }
        return homeFolds().contains { relative(path, under: $0 + "/public") != nil }
    }

    /// Dot-folders refused even as a workspace root (the 2.8.3 list).
    private static let credentialFolders: Set<String> = [
        ".ssh", ".config", ".aws", ".gnupg", ".kube"
    ]

    /// `url` with symlinks resolved. A path that does not exist yet keeps its missing tail:
    /// the deepest existing ancestor is resolved and the rest appended, so an alias or a
    /// different spelling of an existing parent cannot hide a denied folder.
    static func resolvedForPolicy(_ url: URL) -> String {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            return url.resolvingSymlinksInPath().standardizedFileURL.path
        }
        var existing = url.standardizedFileURL
        var tail: [String] = []
        while existing.path != "/", !fm.fileExists(atPath: existing.path) {
            tail.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        return tail.reduce(existing.resolvingSymlinksInPath()) {
            $0.appendingPathComponent($1)
        }.standardizedFileURL.path
    }

    /// Where a typed folder lands, for a row that asks a person to confirm it: built on the
    /// workspace as `resolve` builds it (a relative value is the workspace's, `~` expands),
    /// symlinks resolved through the deepest existing ancestor, and whether it is inside the
    /// workspace. It does not judge the folder; `resolve` still refuses what it refuses.
    static func destination(
        of typed: String, workspace: URL
    ) -> (path: String, insideWorkspace: Bool) {
        let root = workspace.resolvingSymlinksInPath().standardizedFileURL
        let expanded = expandTilde(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        let candidate = expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded, isDirectory: true)
            : root.appendingPathComponent(expanded, isDirectory: true)
        let path = resolvedForPolicy(candidate)
        return (path, isInside(URL(fileURLWithPath: path), root: root))
    }

    private static func folded(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The home folder as typed and with symlinks resolved, folded for comparison.
    private static func homeFolds() -> [String] {
        let home = NSString(string: "~").expandingTildeInPath
        let resolved = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
        return Array(Set([folded(home), folded(resolved)]))
    }

    /// `path` below `root` ("" for `root` itself), or nil when it is not inside it.
    private static func relative(_ path: String, under root: String) -> String? {
        if path == root { return "" }
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : nil
    }

    /// Whether `profile` has a workspace folder. A reader whose data folder `dataDir(for:)` refused
    /// asks it to tell a read that did not happen from a profile that has collected nothing.
    static func hasWorkspace(for profile: String) -> Bool { workspaceRoot(for: profile) != nil }

    private static func workspaceRoot(for profile: String) -> URL? {
        guard let url = ProfileService.workspaceURL(for: profile) else { return nil }
        return url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Resolves a raw config value against the workspace (symlinks resolved): a relative path
    /// must stay inside it; an absolute path outside it needs `output.allow_absolute_paths`
    /// and is never a system or credentials folder. `reportsFolder` marks a folder reports or
    /// archives are written to, which also refuses `/Users/Shared` and `~/Public`.
    /// `retention.archive_dir` follows it too.
    static func resolve(
        rawValue: String?,
        fallback: String,
        workspace: URL,
        reportsFolder: Bool = false
    ) throws -> URL {
        let trimmed = (rawValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? fallback : trimmed
        let expanded = expandTilde(value)
        let candidate: URL
        if expanded.hasPrefix("/") {
            candidate = URL(fileURLWithPath: expanded, isDirectory: true)
        } else {
            candidate = workspace.appendingPathComponent(expanded, isDirectory: true)
        }
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL

        // B-05: default-deny for absolute paths outside the workspace. Even
        // non-sensitive absolute paths (e.g. /Volumes/Share, another user's
        // home) are refused unless the workspace's config opts in via
        // `output.allow_absolute_paths: true`. Sensitive locations are still
        // refused even when the opt-in is set.
        if expanded.hasPrefix("/") {
            if isSensitiveAbsolutePath(resolved) {
                throw PathError.disallowedAbsolutePath(resolved)
            }
            if isInside(resolved, root: workspace) {
                return resolved
            }
            if reportsFolder, isWorldReadableSharedFolder(resolved) {
                throw PathError.worldReadableFolder(resolved)
            }
            let optedIn = optIn((try? configValue(
                workspace: workspace, section: "output", key: "allow_absolute_paths"
            )) ?? nil) == true
            // SF-8 (option b): record the opt-in decision alongside the policy
            // decision, so "Disallowed absolute path" can be told apart from a
            // missing or unreadable opt-in. The typed value stays out of the log.
            AppLogger.collect.info(
                "WorkspacePaths: allow_absolute_paths opts in: \(optedIn, privacy: .public)"
            )
            if optedIn {
                AppLogger.collect.warning(
                    "WorkspacePaths: accepting absolute path outside workspace via opt-in"
                )
                return resolved
            }
            throw PathError.disallowedAbsolutePath(resolved)
        }

        // If it's relative, it must stay inside the workspace.
        if isInside(resolved, root: workspace) {
            return resolved
        }

        throw PathError.resolutionEscaped(value, workspace)
    }

    /// `output.allow_absolute_paths` as read from `rawMapping`: true for true, yes, on or 1, false
    /// for false, no, off or 0 (any case, quoted or not), nil for anything else. The opt-in has
    /// always taken these spellings; the Config Doctor suggests writing true.
    static func optIn(_ value: Any?) -> Bool? {
        if let flag = value as? Bool { return flag }
        guard let word = ((value as? String) ?? (value as? Int).map { String($0) })?.lowercased()
        else { return nil }
        if ["yes", "on", "1"].contains(word) { return true }
        return ["no", "off", "0"].contains(word) ? false : nil
    }

    static func expandTilde(_ value: String) -> String {
        guard value.hasPrefix("~") else { return value }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if value == "~" { return home }
        if value.hasPrefix("~/") { return home + String(value.dropFirst(1)) }
        return value
    }

    /// Creates `folder` and any missing parents: owner-only (0700) inside `workspace`, as
    /// `WorkspacePermissionHardener` leaves a workspace; outside it (a shared `output_dir` or
    /// `retention.archive_dir`) at the default mode, as report outputs are.
    static func createFolder(_ folder: URL, inside workspace: URL?) throws {
        guard isInWorkspace(folder, workspace) else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return
        }
        // mkdir with 0700 (umask only takes bits away), then the exact mode: a new folder is
        // never wider than owner-only, not even between its creation and a chmod.
        var missing: [URL] = []
        var current = folder.standardizedFileURL
        while !FileManager.default.fileExists(atPath: current.path), current.path != "/" {
            missing.insert(current, at: 0)
            current = current.deletingLastPathComponent()
        }
        for url in missing {
            if mkdir(url.path, 0o700) == 0 {
                // The folder just made, not a link that took its name since.
                fchmodat(AT_FDCWD, url.path, 0o700, AT_SYMLINK_NOFOLLOW)
            } else if errno != EEXIST {
                throw mkdirFailure(url.path)
            }
        }
    }

    /// The failure of a `mkdir` that just returned -1. `errno` is read before the path is spelled:
    /// spelling it can run code that resets `errno`, which a caller passing both would not see.
    static func mkdirFailure(_ path: @autoclosure () -> String) -> CocoaError {
        let code = errno
        let cause = POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        return CocoaError(.fileWriteUnknown, userInfo: [
            NSFilePathErrorKey: path(), NSUnderlyingErrorKey: cause])
    }

    /// `folder` as a real owner-only (0700) folder, for per-user output such as
    /// `~/Library/Logs/JamfReports`: missing folders are made 0700 and an existing wider one is
    /// tightened. A link at `folder` is refused (ENOTDIR), never followed or chmodded.
    static func makeOwnerOnlyFolder(_ folder: URL) throws {
        try createFolder(folder, inside: folder)
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// The fixed subfolders every workspace starts with, as the components `confinedFolder`
    /// takes: the places the collect, the reports, the schedule and the history write to.
    static let workspaceSubfolders: [[String]] = [
        ["jamf-cli-data"], [generatedReportsDirName], ["automation"], ["automation", "logs"],
        ["snapshots"],
    ]

    /// A workspace with no config.yaml yet. A folder a run's log folder made first is still new,
    /// so it gets the Spotlight marker; a link at config.yaml is a config.yaml (`isPresent` is an
    /// `lstat`).
    static func isNewWorkspace(_ workspace: URL) -> Bool {
        !ConfigLoader.isPresent(workspace.appendingPathComponent("config.yaml"))
    }

    /// The two refusals a writer into `workspace` starts with: the workspaces folder is reached
    /// through a link that sits in or leads to shared storage, or the workspace folder itself is
    /// a link that sits in shared storage (a peer can plant one there). Reads follow such a link on
    /// purpose; a write, a delete or a re-mode through one lands wherever a peer pointed it. A
    /// writer that runs before `createWorkspaceFolders` (the run recorder, the attention log)
    /// asks here first, so no mode is changed and nothing is written ahead of the refusal.
    static func rejectLinkedWorkspace(
        _ workspace: URL, root: URL? = nil, operation: String,
        isSharedStorage: (URL) -> Bool = { CloudStorage.isSharedStorage($0) }
    ) throws {
        try ConfigService.rejectLinkedWorkspacesFolder(
            for: operation, under: root ?? workspace.deletingLastPathComponent())
        try ConfigService.rejectLinkedWorkspaceFolder(
            workspace.appendingPathComponent("config.yaml"), isSharedStorage: isSharedStorage)
    }

    /// What a run says when it writes through a linked folder a teammate could repoint: the
    /// workspace's own inside a shared folder, else the workspaces folder into shared storage.
    /// Nil for neither. The run goes on. No path: the line may be shared.
    static func linkedRunWarning(profile: String) -> String? {
        ProfileService.workspaceURL(for: profile).flatMap { linkedRunWarning(workspace: $0) }
    }

    /// `linkedRunWarning` for a writer that has the workspace's folder and not its profile.
    static func linkedRunWarning(workspace: URL) -> String? {
        if isLinkedSharedFolder(workspace) { return linkedWorkspaceWarningText }
        return linkedRootWarning(under: workspace.deletingLastPathComponent())
    }

    /// The same for the workspaces folder alone, under which a multi schedule writes.
    static func linkedRootWarning(under root: URL = ProfileService.workspacesRoot()) -> String? {
        guard ConfigService.linkedWorkspacesFolderEnd(under: root) != nil else { return nil }
        return linkedRootWarningText
    }

    // English in logs and records; the health card shows them in the app's language (`LShown`).
    private static let linkedWorkspaceWarningText = LK("""
        The workspace folder is a link inside a shared folder, which a teammate could repoint; \
        replace the link with a real folder, or change the workspaces folder in Settings > \
        Workspace
        """)
    private static let linkedRootWarningText = LK("""
        The workspaces folder is reached through a link that sits in or leads to shared storage, \
        which a teammate could repoint; point Settings > Workspace at the folder it leads to
        """)

    /// Both linked-folder texts, for a run that says one of them more than once.
    static var linkedRunWarnings: [String] {
        [linkedWorkspaceWarningText, linkedRootWarningText]
    }

    /// A workspace folder that is a link inside a shared folder. A folder on a local external
    /// disk is not shared (`sharedForLinkRefusal`, as for the workspaces folder).
    static func isLinkedSharedFolder(_ workspace: URL) -> Bool {
        let config = workspace.appendingPathComponent("config.yaml")
        return (try? ConfigService.rejectLinkedWorkspaceFolder(
            config, isSharedStorage: { ConfigService.sharedForLinkRefusal($0) })) == nil
    }

    /// Makes `workspace` (and `root`, the workspaces folder above it, where onboarding owns it)
    /// and its fixed subfolders owner-only, for every path that creates a workspace. A subfolder
    /// goes through `confinedFolder`, which refuses a link at it as every reader of these names
    /// does, and is tightened through the folder itself: `createDirectory` accepts a link to a
    /// folder and `setAttributes` follows it, so a link planted in a folder others can write
    /// would have had its target re-moded. The workspace folder and `root` may be links (a
    /// synced folder), refused on shared storage only, as for a config write. A mode that cannot
    /// be set (a share that ignores chmod) is logged and the folder kept.
    static func createWorkspaceFolders(
        at workspace: URL, root: URL? = nil,
        isSharedStorage: (URL) -> Bool = { CloudStorage.isSharedStorage($0) }
    ) throws {
        try rejectLinkedWorkspace(
            workspace, root: root, operation: "workspace folder setup",
            isSharedStorage: isSharedStorage)
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: NSNumber(value: Int16(0o700))]
        for url in [root, workspace].compactMap({ $0 }) {
            try FileManager.default.createDirectory(
                at: url, withIntermediateDirectories: true, attributes: attrs)
            do { try FileManager.default.setAttributes(attrs, ofItemAtPath: url.path) } catch {
                warnNotTightened(url, error)
            }
        }
        for components in workspaceSubfolders {
            _ = try confinedFolder(components, under: workspace)
            try makeOwnerOnlySubfolder(components, under: workspace)
        }
    }

    /// `components` under `workspace` as owner-only folders, walked by descriptor: each step is a
    /// `mkdirat` and an `openat` with O_NOFOLLOW from the folder before it, so a link or file
    /// that took a name after `confinedFolder` looked is refused (ENOTDIR with O_DIRECTORY,
    /// ELOOP without), and nothing is made or re-moded through it. The workspace itself is
    /// followed (it may be a synced folder) and made when it is not there yet. A mode a share
    /// cannot take, or a folder this account cannot open, is logged and the folder kept.
    static func makeOwnerOnlySubfolder(_ components: [String], under workspace: URL) throws {
        // A first run asks for its log folder before its workspace exists (the run recorder).
        try FileManager.default.createDirectory(
            at: workspace, withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o700))])
        var dir = open(workspace.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dir >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(dir) }
        var folder = workspace
        for name in components {
            folder.appendPathComponent(name, isDirectory: true)
            if mkdirat(dir, name, 0o700) != 0, errno != EEXIST { throw mkdirFailure(folder.path) }
            let next = openat(dir, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                let cause = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                // A link or a file at the name is refused; a folder this account cannot open
                // (its mode, another owner) is as it was before: logged, and the walk ends.
                if cause.code == .ELOOP || cause.code == .ENOTDIR { throw cause }
                warnNotTightened(folder, cause)
                return
            }
            close(dir)
            dir = next
            if fchmod(dir, 0o700) != 0 {
                warnNotTightened(folder, POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
            }
        }
    }

    private static func warnNotTightened(_ folder: URL, _ error: Error) {
        AppLogger.collect.warning(
            "createWorkspaceFolders: mode not set on \(folder.lastPathComponent, privacy: .private): \(error.englishDescription, privacy: .private)"
        )
    }

    /// Whether `url` (which need not exist) lies inside `workspace`, links resolved.
    static func isInWorkspace(_ url: URL, _ workspace: URL?) -> Bool {
        workspace.map {
            isInside(URL(fileURLWithPath: resolvedForPolicy(url)),
                     root: URL(fileURLWithPath: resolvedForPolicy($0)))
        } ?? false
    }

    /// The folder a read of files in `folder` opens from (`BoundedFile` `inside:`), which refuses a
    /// link anywhere below it and follows one above it. A folder inside `workspace` opens from the
    /// workspace root, so a link swapped in at any level under it is refused; one the config put
    /// outside it (`output.allow_absolute_paths`) opens from its own parent, as far up as it can be
    /// trusted.
    static func readRoot(for folder: URL, workspace: URL) -> URL {
        let root = workspace.resolvingSymlinksInPath().standardizedFileURL
        return isInside(folder, root: root) ? root : folder.deletingLastPathComponent()
    }

    /// `readRoot(for:workspace:)` for a caller that holds only the folder: the workspace is the
    /// folder of the workspaces root that `folder` sits in, named as `folder` spells it (the read
    /// needs the root to be a prefix of the file's path, and resolving here would break that for a
    /// caller that holds a linked spelling, which is the case the root exists to refuse). A folder
    /// in no workspace (the absolute-path opt-in, a test's temporary folder) opens from its own
    /// parent.
    static func readRoot(for folder: URL) -> URL {
        let workspaces = ProfileService.workspacesRoot()
        let path = folder.standardizedFileURL.pathComponents
        for base in [workspaces, workspaces.resolvingSymlinksInPath()]
            .map({ $0.standardizedFileURL.pathComponents })
        where path.count > base.count + 1 && Array(path.prefix(base.count)) == base {
            return URL(
                fileURLWithPath: NSString.path(withComponents: Array(path.prefix(base.count + 1))),
                isDirectory: true)
        }
        return folder.deletingLastPathComponent()
    }

    private static func isInside(_ url: URL, root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let rootPath = root.standardizedFileURL.path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    /// SF-8: `<workspace>/config.yaml` read through the engine's loader, so a value has the
    /// type the decoder would give it (a path is a `String`, the opt-in a `Bool`) and a key set
    /// twice reads as its last value. Nil only when the section/key isn't present.
    private static func configValue(workspace: URL, section: String, key: String) throws -> Any? {
        let configURL = workspace.appendingPathComponent("config.yaml")
        let read = Result { try ConfigLoader.readText(at: configURL) }
        // Before the pin: to it, a folder that did not read is a change to "none", and its safe
        // value is the default folder.
        if case .success(let text) = read, let path = MistypedPath.find([section, key], in: text) {
            throw PathError.mistyped(path)
        }
        // A pinned key that drifted on a shared workspace reads as its safe value.
        if let safe = SharedConfigPin.safePathValue(
            workspace: workspace, section: section, key: key) {
            return safe
        }
        guard ConfigLoader.isPresent(configURL) else { return nil }

        let text: String
        do {
            text = try read.get()
        } catch {
            throw PathError.configReadError(configURL, error)
        }

        do {
            return ConfigLoader.rawValue(
                at: [section, key], in: try ConfigLoader.rawMapping(fromYAML: text))
        } catch {
            // YAMLCodec rejects only documents whose top level is not a
            // mapping (e.g. an empty file or a sequence at the root). Both
            // are legitimate "no value here" outcomes; surface a debug log
            // so an unparseable config doesn't masquerade as a missing key.
            AppLogger.collect.warning(
                "WorkspacePaths: could not parse config.yaml: \(error.englishDescription, privacy: .private)"
            )
        }
        return nil
    }
}
