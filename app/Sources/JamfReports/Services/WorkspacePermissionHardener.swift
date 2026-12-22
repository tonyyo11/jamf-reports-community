import Foundation

/// Tightens permissions on workspace artifacts so device data is owner-only readable.
///
/// The Python CLI writes generated reports, charts, and `jamf-cli-data/*.json`
/// snapshots with the process default umask, which on most macOS systems leaves
/// files as 0644 (world-readable). That exposes device serials, usernames, AD
/// emails, and compliance findings to any local user, every unsandboxed app,
/// the Spotlight indexer, and Time Machine metadata. This helper walks the
/// workspace after each successful CLI invocation and forces 0600 on every
/// regular file plus 0700 on every directory.
///
/// Companion to `OnboardingFlow.createWorkspace`'s `.metadata_never_index` drop
/// — that file kills new indexing; this helper closes the local-read gap.
///
/// Contract: this is **explicit invocation only**. Files newly created via
/// `Data.write(to:)`, `FileHandle.write(_:)`, or `FileManager.createFile(...)`
/// after a sweep are NOT re-secured automatically — call `tighten` again after
/// any new write. Wave 1 + Wave 2 wire `tighten` into every CLIBridge writer's
/// success branch; new write paths must follow the same convention or use the
/// per-file `chmod` helper inline.
///
/// Security audit refs: C-01 (reports world-readable), C-03 (regression in
/// permission mode across writers), C-04 (jamf-cli-data dirs at 0755).
enum WorkspacePermissionHardener {

    private static let fileMode: mode_t = 0o600
    private static let dirMode: mode_t = 0o700

    /// `tighten(profile:)` for a caller on the main actor. A workspace holds thousands of
    /// files, and the sweep froze the window for 3.9 s on one of 6,910 (2026-10-30).
    @discardableResult
    static func tightenOffMain(profile: String) async -> SweepResult {
        await Task.detached(priority: .utility) { tighten(profile: profile) }.value
    }

    /// Walk `<profile>` and tighten file/dir permissions in-place.
    ///
    /// Best-effort: per-entry failures are logged but do not abort the sweep.
    /// Symlinks are not followed — we set permissions on the link target only
    /// when the target lives inside the workspace.
    @discardableResult
    static func tighten(profile: String) -> SweepResult {
        guard ProfileService.isValid(profile) else {
            return SweepResult(touched: 0, failed: 0, enumerated: false)
        }
        guard let workspace = ProfileService.workspaceURL(for: profile) else {
            return SweepResult(touched: 0, failed: 0, enumerated: false)
        }
        // Linked into shared storage, at the workspaces folder or at this workspace's, the path
        // leads where a peer can repoint it (a link to the shared folder itself would pass the
        // check below), so nothing is swept. The run goes on.
        if WorkspacePaths.linkedRunWarning(workspace: workspace) != nil {
            AppLogger.collect.info("permission sweep skipped: a linked folder")
            return SweepResult(touched: 0, failed: 0, enumerated: false)
        }
        // C-13 defense-in-depth: when invoked via the profile entry point, the
        // resolved workspace must remain a child of the workspaces root.
        // Prevents a planted directory symlink at `<workspacesRoot>/<profile>`
        // from causing the sweep to chmod a tree outside the sandbox.
        let resolved = workspace.resolvingSymlinksInPath().standardizedFileURL.path
        let workspacesRoot = ProfileService.workspacesRoot()
            .resolvingSymlinksInPath().standardizedFileURL.path
        if resolved != workspacesRoot,
           !resolved.hasPrefix(workspacesRoot + "/") {
            AppLogger.collect.error(
                "WorkspacePermissionHardener: refusing sweep — profile=\(profile, privacy: .private) resolves outside workspaces root"
            )
            return SweepResult(touched: 0, failed: 0, enumerated: false)
        }
        // C-07/MFS-4: emit a unified-log entry so forensics can confirm the
        // sweep ran on a given profile + timestamp. Profile name is %{public}
        // because the slug is also visible in LaunchAgent labels and is not
        // itself a secret.
        AppLogger.collect.info(
            "WorkspacePermissionHardener.tighten profile=\(profile, privacy: .private)"
        )
        return tighten(directory: workspace)
    }

    /// Sweep an arbitrary directory tree (escape-hatch for tests + onboarding
    /// backfill). The caller is responsible for verifying the directory belongs
    /// to a trusted workspace before calling this. A workspace may be a link (a synced
    /// folder), so `root` is followed by default; a folder that is not a workspace passes
    /// `followingRootLink: false`, and a link at it is refused with nothing changed.
    /// Sweep result so callers and forensic logs can confirm the sweep actually
    /// did work, not just that it returned without throwing. Per the silent-
    /// failure audit (post Wave 1+2): a sweep that touches zero files when the
    /// workspace is non-empty is itself a signal worth surfacing.
    @discardableResult
    static func tighten(
        directory root: URL, followingRootLink: Bool = true, beforeChmod: (URL) -> Void = { _ in }
    ) -> SweepResult {
        AppLogger.signpost("Permission sweep") {
            sweep(root, followingRootLink: followingRootLink, beforeChmod: beforeChmod)
        }
    }

    private static func sweep(
        _ root: URL, followingRootLink: Bool, beforeChmod: (URL) -> Void
    ) -> SweepResult {
        let fm = FileManager.default
        guard let walker = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else {
            // Workspace deleted, unreadable, or otherwise un-enumerable. Surface
            // this loudly: a CLI run that completes "successfully" without a
            // matching tighten leaves files at 0644.
            AppLogger.collect.error(
                "WorkspacePermissionHardener: cannot enumerate \(root.lastPathComponent, privacy: .private) — sweep skipped"
            )
            return SweepResult(touched: 0, failed: 0, enumerated: false)
        }

        // Every chmod is relative to the root, held open here, and refuses a link at any step
        // below it: a folder swapped for a link mid-walk sends nothing outside. The root's own
        // links (`/var`, a linked workspace) are followed.
        let rootFD = open(
            root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (followingRootLink ? 0 : O_NOFOLLOW))
        guard rootFD >= 0 else {
            AppLogger.collect.error(
                "WorkspacePermissionHardener: cannot open \(root.lastPathComponent, privacy: .private) — sweep skipped"
            )
            return SweepResult(touched: 0, failed: 0, enumerated: false)
        }
        defer { close(rootFD) }
        let rootPaths = [root.standardizedFileURL.path,
                         root.resolvingSymlinksInPath().standardizedFileURL.path]

        var touched = 0
        var failed = 0
        var changed = 0
        for case let url as URL in walker {
            let vals = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey
            ])
            // Skip symlinks — chmod on a symlink modifies its target, which may
            // legitimately escape the workspace and we don't want to touch it.
            if vals?.isSymbolicLink == true { continue }

            let mode: mode_t
            if vals?.isRegularFile == true {
                mode = fileMode
            } else if vals?.isDirectory == true {
                mode = dirMode
            } else {
                continue
            }

            beforeChmod(url)
            do {
                let path = url.standardizedFileURL.path
                guard let base = rootPaths.first(where: { path.hasPrefix($0 + "/") }) else {
                    throw POSIXError(.ELOOP)  // not below the root as walked
                }
                let relative = String(path.dropFirst(base.count + 1))
                let noLinks = Int32(AT_SYMLINK_NOFOLLOW_ANY)
                // Most entries are already right after the first sweep; chmod was most of the cost.
                var info = stat()
                if fstatat(rootFD, relative, &info, noLinks) != 0
                    || info.st_mode & 0o7777 != mode {
                    guard fchmodat(rootFD, relative, mode, noLinks) == 0 else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    changed += 1
                }
                touched += 1
            } catch {
                failed += 1
                let name = url.lastPathComponent
                AppLogger.collect.warning(
                    "WorkspacePermissionHardener: chmod failed on \(name): \(error.englishDescription)"
                )
            }
        }
        // The walk lists what is below the root, not the root: a workspace folder an older
        // `scaffold` made at 0755 would stay readable by every local user.
        var rootInfo = stat()
        if fstat(rootFD, &rootInfo) == 0, rootInfo.st_mode & 0o7777 != dirMode {
            if fchmod(rootFD, dirMode) == 0 { changed += 1 } else { failed += 1 }
        }
        return SweepResult(touched: touched, failed: failed, enumerated: true, changed: changed)
    }

    struct SweepResult: Sendable, Equatable {
        let touched: Int
        let failed: Int
        let enumerated: Bool
        /// Entries whose mode was changed (`touched` counts those already right too).
        var changed = 0
    }
}
