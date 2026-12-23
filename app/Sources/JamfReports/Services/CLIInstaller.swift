import Foundation

/// Installs a `jamf-reports` symlink into a PATH directory pointing at this
/// app's in-bundle executable, so the GUI binary doubles as the included CLI
/// (the `code`/`subl` pattern). When invoked as `jamf-reports <subcommand>`,
/// `runJamfReports()` routes to the CLI before any GUI init.
///
/// A link is replaced only when it is ours (see `isOurs`); a link to anything else is left alone,
/// and the manual command is offered only where the name is free or already ours.
///
/// No privilege escalation: the app only writes the symlink itself when the
/// target directory is already writable. Otherwise it returns the exact
/// `sudo` command for the user to run — the app never invokes `sudo` or an
/// admin AppleScript.
enum CLIInstaller {
    static let linkName = "jamf-reports"

    /// On the default PATH (`/etc/paths`) for every macOS install. Apple-silicon
    /// Macs often lack it by default, so the manual command `mkdir -p`s it first.
    static let defaultTargetDir = URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)

    enum Outcome: Equatable {
        case installed(path: String)
        case alreadyInstalled(path: String)
        /// Target dir not writable — run this command (includes `sudo`) yourself.
        case manual(command: String)
        case failed(reason: String)
        /// A different tool's link (or a link to a folder) sits at the name: not replaced.
        case leftAlone(path: String, pointsTo: String)
    }

    /// The binary the symlink points at: `.../JamfReports.app/Contents/MacOS/JamfReports`
    /// in a bundle, or the built executable in dev. Symlinks resolved so the link
    /// target is stable.
    static func sourceBinary() -> URL? {
        Bundle.main.executableURL?.resolvingSymlinksInPath()
    }

    /// The real executable to run instead when this process started through the link: then
    /// `Bundle.main` has no identifier and the standard preferences read a `jamf-reports` domain,
    /// missing the app's preferences and configuration profiles. Nil for a bundled launch, a
    /// `swift run` binary (it resolves outside any `.app`) and a path that is not a link.
    static func relaunchPath(bundleIdentifier: String?, executablePath: String?) -> String? {
        guard bundleIdentifier == nil, let executablePath,
              let resolved = realpath(executablePath, nil) else { return nil }
        defer { free(resolved) }
        let path = String(cString: resolved)
        guard path != executablePath, path.contains(".app/Contents/MacOS/") else { return nil }
        return path
    }

    /// The command to run in a terminal when the app cannot write `targetDir` itself. Each
    /// path is single-quoted: inside double quotes a shell still runs `$(…)` and backticks.
    /// `replacing` forces over what is there, so it is set only when that is a link of ours.
    static func manualCommand(
        name: String = linkName, source: URL, targetDir: URL, replacing: Bool = false
    ) -> String {
        let dest = targetDir.appendingPathComponent(name)
        return "sudo mkdir -p \(ProfileName.shellWord(targetDir.path))"
            + " && sudo ln \(replacing ? "-sfn" : "-sn") \(ProfileName.shellWord(source.path))"
            + " \(ProfileName.shellWord(dest.path))"
    }

    /// Why the `sudo` command is not offered for `source`, nil when it may be: a link made with
    /// `sudo` in a shared folder points every account on the Mac at the app, so the app must be
    /// in /Applications, where this account cannot change it without an administrator.
    static func sudoRefusal(source: URL) -> String? {
        source.path.hasPrefix("/Applications/") ? nil
            : "Move JamfReports.app to /Applications first, then install the command-line tool."
    }

    /// Create (or verify) the symlink. `source`/`targetDir`/`fileManager` are
    /// injectable for tests; production calls use the defaults.
    static func install(
        name: String = linkName,
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        source: URL? = sourceBinary(),
        targetDir: URL = defaultTargetDir,
        fileManager fm: FileManager = .default
    ) -> Outcome {
        guard let source = source?.resolvingSymlinksInPath() else {
            return .failed(reason: "could not locate the app executable")
        }
        let dest = targetDir.appendingPathComponent(name)

        // Decide before anything else whether the name is ours to touch: the manual command below
        // runs with `sudo`, so it is offered only where the name is free or already ours.
        let existing = try? fm.destinationOfSymbolicLink(atPath: dest.path)
        if let existing {
            let target = URL(fileURLWithPath: existing, relativeTo: targetDir)
            if target.resolvingSymlinksInPath().path == source.path {
                return .alreadyInstalled(path: dest.path)
            }
            guard isOurs(target: target, executableName: source.lastPathComponent,
                         bundleIdentifier: ownBundleIdentifier, fileManager: fm) else {
                return .leftAlone(path: dest.path, pointsTo: existing)
            }
        } else if fm.fileExists(atPath: dest.path) {
            // A real file/dir we didn't create — never clobber it.
            return .failed(reason: "\(dest.path) exists and is not a symlink — remove it, then retry")
        }

        // Asked at the moment of use: whether the link judged above is still what is at the name.
        func judgedLinkRemains() -> Bool {
            existing != nil && (try? fm.destinationOfSymbolicLink(atPath: dest.path)) == existing
        }
        func byHand() -> Outcome {
            sudoRefusal(source: source).map { .failed(reason: $0) }
                ?? .manual(command: manualCommand(
                    name: name, source: source, targetDir: targetDir,
                    replacing: judgedLinkRemains()))
        }

        var isDir: ObjCBool = false
        let dirWritable = fm.fileExists(atPath: targetDir.path, isDirectory: &isDir)
            && isDir.boolValue && fm.isWritableFile(atPath: targetDir.path)
        guard dirWritable else { return byHand() }

        do {
            // `unlink`, which never removes a folder; anything new at the name fails the create.
            if judgedLinkRemains() { unlink(dest.path) }
            try fm.createSymbolicLink(at: dest, withDestinationURL: source)
            return .installed(path: dest.path)
        } catch {
            return byHand()
        }
    }

    /// Whether a link pointing at `target` was made by this app: it points into a bundle's
    /// `Contents/MacOS`, and that bundle has our identifier, or nothing exists there any more
    /// and the file is named as our executable is (the app was moved or deleted). A link to a
    /// folder, to anything else in our app, or to another app's executable is not ours.
    static func isOurs(
        target: URL, executableName: String, bundleIdentifier: String?,
        fileManager fm: FileManager = .default
    ) -> Bool {
        let resolved = target.resolvingSymlinksInPath()
        let macOS = resolved.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              contents.deletingLastPathComponent().pathExtension == "app"
        else { return false }
        if let bundleIdentifier, identifier(inContents: contents) == bundleIdentifier {
            return true
        }
        return !fm.fileExists(atPath: resolved.path) && resolved.lastPathComponent == executableName
    }

    /// `CFBundleIdentifier` in a bundle's `Contents`, nil when it cannot be read.
    private static func identifier(inContents contents: URL) -> String? {
        // Another app's file: bounded, and a pipe at the name cannot hang the read. An
        // unreadable one leaves the link alone, which is the safe answer.
        let plist = contents.appendingPathComponent("Info.plist")
        guard let data = try? BoundedFile.read(plist, limit: 1 << 20),
              let info = try? PropertyListSerialization.propertyList(
                  from: data, format: nil) as? [String: Any]
        else { return nil }
        return info["CFBundleIdentifier"] as? String
    }

    /// The first same-named tool on `searchPath` that Terminal would run instead of the link in
    /// `installedIn`, nil when ours is the first. A folder holding the name without the
    /// executable bit is skipped, as the shell does.
    static func shadowingTool(
        named name: String, installedIn: URL, searchPath: String,
        fileManager fm: FileManager = .default
    ) -> String? {
        let ours = installedIn.resolvingSymlinksInPath().path
        for folder in searchPath.split(separator: ":", omittingEmptySubsequences: true) {
            let dir = URL(fileURLWithPath: String(folder), isDirectory: true)
            if dir.resolvingSymlinksInPath().path == ours { return nil }
            let candidate = dir.appendingPathComponent(name).path
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue,
               fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    /// The search path a login shell starts with: `/etc/paths`, then `/etc/paths.d/*` in name
    /// order (what `path_helper` reads). An app launched from Finder has a shorter one and cannot
    /// see what a shell profile adds, so a tool put on the path there is not found.
    static func systemSearchPath(etc: String = "/etc") -> String {
        func entries(_ file: URL) -> [String] {
            let data = (try? BoundedFile.read(file, limit: 1 << 16)) ?? Data()
            return (String(data: data, encoding: .utf8) ?? "")
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        let root = URL(fileURLWithPath: etc, isDirectory: true)
        let listed = FileManager.snapshotFolderEntries(in: root.appendingPathComponent("paths.d"))
        let dropIns = (listed ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
        return dropIns.reduce(entries(root.appendingPathComponent("paths"))) { $0 + entries($1) }
            .joined(separator: ":")
    }
}
