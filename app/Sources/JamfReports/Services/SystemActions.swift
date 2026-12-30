import AppKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

/// Thin wrapper around `NSWorkspace` for the "Reveal in Finder", "Open file",
/// and "Copy to clipboard" actions wired throughout the UI.
///
/// Every public method validates that the path exists and refuses to follow
/// symlinks outside user data/report locations — defense against an attacker
/// who could plant a symlink in a workspace folder to trick the GUI into
/// revealing or opening files outside the sandboxed scope.
enum SystemActions {

    /// Reveal a file or directory in Finder. Returns `false` if the path is
    /// outside the allow-list or fails canonicalization; the rejection is also
    /// logged via `AppLogger.ui` so operators tailing console logs can spot it.
    /// Pass `profile` for a report: the folder its `output.output_dir` resolves to is allowed too.
    /// Pass `runLogsOf` when showing a run log: a linked workspace's logs folder, outside the
    /// allow-list, is added for that workspace and this call only. `open` takes neither.
    @discardableResult
    static func reveal(_ url: URL, profile: String? = nil, runLogsOf: String? = nil) -> Bool {
        guard let resolved = canonicalize(url, profile: profile, runLogsOf: runLogsOf) else {
            AppLogger.ui.warning(
                "SystemActions.reveal: path not in allow-list: \(url.path, privacy: .private)"
            )
            notifyDenied(url, verb: "reveal")
            return false
        }
        NSWorkspace.shared.activateFileViewerSelecting([resolved])
        return true
    }

    /// Surface a refused reveal/open so the click isn't silently swallowed.
    /// Posts on the main queue; `ContentView` turns it into a toast.
    private static func notifyDenied(_ url: URL, verb: String) {
        notify(refusalMessage(.outsideAllowedFolders, url: url, verb: verb), style: .danger)
    }

    /// `style` has no default: VoiceOver reads the toast as it, and a warning is not "Error".
    private static func notify(_ message: String, style: Toast.Style) {
        NotificationCenter.default.post(
            name: .systemActionDenied, object: nil,
            userInfo: ["message": message, "style": style])
    }

    /// Why a programmatic reveal/open was refused.
    enum Refusal: Equatable {
        case outsideAllowedFolders
        /// Inside the allow-list, but nothing is there yet — a workspace folder
        /// the app creates on first use, such as run logs before the first run.
        case missingFolder
        /// Something is there and it is not a folder Finder would list.
        case notAFolder
        /// Not a file or folder `isOpenable` lets through, or gone.
        case notAReport
        /// This Mac has no default app for that kind of file.
        case noApp
    }

    /// The toast for a refused action. Pure, so tests can pin the wording.
    static func refusalMessage(_ refusal: Refusal, url: URL, verb: String) -> String {
        let name = url.lastPathComponent
        switch refusal {
        case .outsideAllowedFolders:
            let root = (ProfileService.workspacesRoot().path as NSString).abbreviatingWithTildeInPath
            // Two whole sentences: a verb put into one cannot be translated.
            return verb == "reveal"
                ? L("Can't reveal \"\(name)\" — it's outside the app's allowed folders (\(root), LaunchAgents, Logs).")
                : L("Can't open \"\(name)\" — it's outside the app's allowed folders (\(root), LaunchAgents, Logs).")
        case .missingFolder:
            return L("Can't open \"\(name)\" — the folder does not exist yet.")
        case .notAFolder:
            return L("Can't open \"\(name)\" — it is not a folder.")
        case .notAReport:
            return L("""
                Can't open "\(name)" — it is not a report or config.yaml, or it is no longer \
                there.
                """)
        case .noApp:
            return L("Can't open \"\(name)\" — this Mac has no app for that kind of file.")
        }
    }

    /// Returns true when `url` should be opened directly via `NSWorkspace.open`
    /// without going through the file allow-list. Only `https` and `http` qualify;
    /// the caller also requires a non-empty host before actually opening.
    ///
    /// Extracted as a pure helper so tests can assert scheme-acceptance decisions
    /// without triggering real browser launches.
    static func isBrowserOpenable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }

    private static let openableTypes: Set<String> = ["xlsx", "html", "pdf", "csv", "yaml"]

    /// Whether `open` takes `resolved`: a report file, config.yaml or a CSV folder.
    private static func isOpenable(_ resolved: URL) -> Bool {
        guard let kind = try? resolved.resourceValues(
            forKeys: [.isRegularFileKey, .isPackageKey, .isAliasFileKey]), kind.isAliasFile != true
        else { return false }
        if kind.isRegularFile == true {
            return openableTypes.contains(resolved.pathExtension.lowercased())
        }
        return kind.isPackage == false && ReportLibrary.isCSVFolder(resolved)
    }

    /// Open a report or config.yaml in the default app for its type, a CSV folder in Finder, or a
    /// URL in the default browser.
    /// `profile` as for `reveal`. `appForType` and `opener` are a test's, so none launches
    /// anything; `opener` gets no app for a folder or a web address.
    static func open(
        _ url: URL, profile: String? = nil,
        appForType: (UTType) -> URL? = { NSWorkspace.shared.urlForApplication(toOpen: $0) },
        opener: (_ item: URL, _ app: URL?) -> Void = launch
    ) {
        if isBrowserOpenable(url) {
            // Reject non-http(s) schemes disguised as URL components (javascript:, data:, file:).
            guard let host = url.host, !host.isEmpty else {
                notifyDenied(url, verb: "open")
                return
            }
            opener(url, nil)
            return
        }
        // Never a linked workspace's logs: this opens whatever a path resolves to.
        guard let resolved = canonicalize(url, profile: profile, runLogsOf: nil) else {
            notifyDenied(url, verb: "open")
            return
        }
        guard isOpenable(resolved) else {
            notify(refusalMessage(.notAReport, url: url, verb: "open"), style: .danger)
            return
        }
        guard openableTypes.contains(resolved.pathExtension.lowercased()) else {
            opener(resolved, nil)
            return
        }
        guard let app = UTType(filenameExtension: resolved.pathExtension).flatMap(appForType) else {
            notify(refusalMessage(.noApp, url: url, verb: "open"), style: .danger)
            return
        }
        opener(resolved, app)
    }

    private static func launch(_ item: URL, with app: URL?) {
        guard let app else {
            NSWorkspace.shared.open(item)
            return
        }
        NSWorkspace.shared.open(
            [item], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Open a directory in Finder. A missing folder inside the allow-list gets
    /// its own message: it used to read as "outside the allowed folders".
    /// `profile` and `runLogsOf` as for `reveal`.
    static func openFolder(_ url: URL, profile: String? = nil, runLogsOf: String? = nil) {
        guard let resolved = canonicalize(url, profile: profile, runLogsOf: runLogsOf) else {
            notifyDenied(url, verb: "open")
            return
        }
        guard FileManager.default.fileExists(atPath: resolved.path) else {
            notify(refusalMessage(.missingFolder, url: url, verb: "open"), style: .danger)
            return
        }
        // `open` launches whatever is at the path, so a file planted where a folder is expected,
        // or an app bundle, is refused.
        let kind = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        guard kind?.isDirectory == true, kind?.isPackage != true else {
            notify(refusalMessage(.notAFolder, url: url, verb: "open"), style: .danger)
            return
        }
        NSWorkspace.shared.open(resolved)
    }

    /// Returns true when `url` is within the allow-list used by `reveal` and
    /// `open`. Delegates to `canonicalize` so QuickLook preview and the
    /// reveal/open paths enforce an identical boundary. `profile` and `runLogsOf` as for `reveal`.
    static func isURLAllowed(
        _ url: URL, profile: String? = nil, runLogsOf: String? = nil
    ) -> Bool {
        canonicalize(url, profile: profile, runLogsOf: runLogsOf) != nil
    }

    /// Beside a Copy or Export made while something that lists names to hide cannot be read
    /// (`LogRedactor.noticingGaps`, around the redaction).
    static func warnOfSharingGap(isListed: Bool) {
        guard !isListed else { return }
        notify(LogRedactor.tooManyWorkspaces
            ? L("There are more than 200 workspaces, so some names may not be hidden.")
            : L("Something that lists names to hide could not be read, so some names may not be hidden."),
            style: .warning)
    }

    /// Copy a string to the general pasteboard, and say so to VoiceOver.
    @MainActor static func copyToClipboard(_ text: String, announcing: String = L("Copied")) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        AccessibilityNotification.Announcement(announcing).post()
    }

    /// Resolve `~`, follow symlinks, and confirm the final path lives inside
    /// one of the allowed parents. Returns nil otherwise.
    ///
    /// Both the candidate and each parent are fully resolved before comparison
    /// so an allowed parent that is itself a symlink (e.g. `~/Jamf-Reports` on
    /// an external-drive workspace) does not cause false rejections.
    ///
    /// The profile's reports folder is read last, only for a path no fixed parent covers: it
    /// costs a config.yaml read, and `isURLAllowed` runs on every Quick Look refresh.
    private static func canonicalize(_ url: URL, profile: String?, runLogsOf: String?) -> URL? {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        let resolvedPath = resolved.path
        if allowedParents().contains(where: { contains($0, resolvedPath) }) { return resolved }
        if let runLogsOf, isLinkedRunLog(resolved, of: runLogsOf) { return resolved }
        if let profile, let reports = WorkspacePaths.readableReportsDir(for: profile),
           contains(reports, resolvedPath) {
            return resolved
        }
        return nil
    }

    /// A workspace folder that is a link writes its run logs where the link leads: that logs
    /// folder and the `.log` files in it are Run History's to show, and nothing else there is.
    private static func isLinkedRunLog(_ resolved: URL, of workspace: String) -> Bool {
        let folder = resolved.pathExtension == "log" ? resolved.deletingLastPathComponent() : resolved
        // The name check comes first: the listing costs.
        return folder.path.hasSuffix("/automation/logs")
            && RunHistoryService.isLinkedWorkspaceLogsFolder(folder, of: workspace)
    }

    private static func contains(_ parent: URL, _ resolvedPath: String) -> Bool {
        let parentPath = parent.resolvingSymlinksInPath().standardizedFileURL.path
        return resolvedPath == parentPath || resolvedPath.hasPrefix(parentPath + "/")
    }

    /// B-04: narrowed to Jamf-owned data only.
    /// - Removed `/tmp` (TOCTOU/symlink-prone, shared across users on macOS;
    ///   canonicalize() resolves /tmp → /private/tmp anyway, leaving the
    ///   allow-list dead).
    /// - Removed `~/Documents` and `~/Downloads`: the audit found these too
    ///   broad to claim "bounded to Jamf data".
    ///
    /// B-04 follow-up (2026-06-01): the secondary `userExportTargetIsAllowed`
    /// path-prefix gate for NSSavePanel exports was removed. The save panel
    /// itself is stronger per-action consent than any prefix check, and the
    /// gate rejected legitimate destinations (network shares, iCloud Drive) —
    /// silently, in AuditView's case. This reveal/open allow-list remains the
    /// boundary for all programmatic (non-panel) actions.
    ///
    /// 2.7.0: the workspace entry follows `ProfileService.workspacesRoot()`
    /// rather than hardcoding `~/Jamf-Reports`. An operator who repoints the
    /// root at a synced team folder would otherwise find every Reveal-in-Finder
    /// and Open-report action silently refused, because the allow-list still
    /// described the old location. The default root stays listed too, so
    /// reports left behind by an earlier layout remain reachable.
    ///
    /// A report folder outside the workspace (`output.output_dir` with
    /// `output.allow_absolute_paths`) is not listed here: it belongs to one profile, so
    /// `canonicalize` adds it for the profile the caller names, and only once
    /// `WorkspacePaths.readableReportsDir` accepted it, which refuses system and
    /// credential folders.
    private static func allowedParents() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var parents = [
            ProfileService.workspacesRoot(),
            home.appendingPathComponent("Library/LaunchAgents"),
            home.appendingPathComponent("Library/Logs/JamfReports"),
        ]
        let fallback = WorkspaceRootStore.defaultRoot
        if !parents.contains(where: { sameResolvedPath($0, fallback) }) {
            parents.append(fallback)
        }
        return parents
    }

    private static func sameResolvedPath(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.resolvingSymlinksInPath().standardizedFileURL.path
            == rhs.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
