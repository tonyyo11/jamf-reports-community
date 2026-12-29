import Foundation

/// Installs the `junco` and `jamf-reports` symlinks into a PATH directory pointing at this
/// app's in-bundle executable, so the GUI binary doubles as the included CLI
/// (the `code`/`subl` pattern). When invoked by either name with a subcommand,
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

    /// The binary the symlink points at: `.../Junco.app/Contents/MacOS/Junco`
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
    /// `replacing` is the text of the link to replace, set only when that is a link of ours.
    /// The command is run later, so it forces only if the link still reads the same.
    static func manualCommand(
        name: String = linkName, source: URL, targetDir: URL, replacing judged: String? = nil
    ) -> String {
        let dest = ProfileName.shellWord(targetDir.appendingPathComponent(name).path)
        let words = "\(ProfileName.shellWord(source.path)) \(dest)"
        let make = "sudo mkdir -p \(ProfileName.shellWord(targetDir.path)) && "
        guard let judged else { return make + "sudo ln -sn \(words)" }
        return make + "if [ \"$(/usr/bin/readlink \(dest))\" = \(ProfileName.shellWord(judged)) ];"
            + " then sudo ln -sfn \(words);"
            + " else echo 'Not replaced: the link has changed. Install again from "
            + "\(ProductName.display).' >&2;"
            + " false; fi"
    }

    /// Why no link to `source` goes in a shared folder, nil when one may: a link there points
    /// every account on the Mac at the app, so the app must be in /Applications, where only an
    /// administrator can put it.
    static func sharedLinkRefusal(source: URL) -> String? {
        source.path.hasPrefix("/Applications/") ? nil
            : L("""
                Move \(ProductName.display).app to /Applications first, then install the \
                command-line tool.
                """)
    }

    /// Create (or verify) the symlink. `source`/`targetDir`/`sharedDir`/`fileManager` are
    /// injectable for tests; the app uses the defaults. `sharedDir` is the folder every
    /// account shares, injectable so that its rule is tested without touching the real one.
    static func install(
        name: String = linkName,
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        source: URL? = sourceBinary(),
        targetDir: URL = defaultTargetDir,
        sharedDir: URL = defaultTargetDir,
        fileManager fm: FileManager = .default
    ) -> Outcome {
        guard let source = source?.resolvingSymlinksInPath() else {
            return .failed(reason: L("could not locate the app executable"))
        }
        // Asked first, so that an earlier link to such a copy is not reported as installed.
        if targetDir.resolvingSymlinksInPath().path == sharedDir.resolvingSymlinksInPath().path,
           let why = sharedLinkRefusal(source: source) {
            // An earlier version could make that link, and it goes on running.
            let dest = targetDir.appendingPathComponent(name)
            let runs = dest.resolvingSymlinksInPath()
            guard sharedLinkRefusal(source: runs) != nil, fm.fileExists(atPath: runs.path),
                  runs.path == source.path || isOurs(
                      target: runs, executableName: source.lastPathComponent,
                      bundleIdentifier: ownBundleIdentifier)
            else { return .failed(reason: why) }
            let still = L("""
                Until then, \(dest.path) still runs a copy that is not in /Applications.
                """)
            return .failed(reason: "\(why) \(still)")
        }
        let dest = targetDir.appendingPathComponent(name)

        // Decide before anything else whether the name is ours to touch: the manual command below
        // runs with `sudo`, so it is offered only where the name is free or already ours.
        let existing = try? fm.destinationOfSymbolicLink(atPath: dest.path)
        if let existing {
            let target = URL(fileURLWithPath: existing, relativeTo: targetDir)
            // Its text, not where it leads: one that goes by way of the old app name stops when
            // that link goes.
            if existing == source.path { return .alreadyInstalled(path: dest.path) }
            guard isOurs(target: target, executableName: source.lastPathComponent,
                         bundleIdentifier: ownBundleIdentifier) else {
                return .leftAlone(path: dest.path, pointsTo: existing)
            }
        } else if fm.fileExists(atPath: dest.path) {
            // A real file/dir we didn't create — never clobber it.
            return .failed(reason: L("""
                \(dest.path) exists and is not a symlink — remove it, then retry
                """))
        }

        // Asked at the moment of use: whether the link judged above is still what is at the name.
        func judgedLinkRemains() -> Bool {
            existing != nil && (try? fm.destinationOfSymbolicLink(atPath: dest.path)) == existing
        }
        func byHand() -> Outcome {
            if let why = sharedLinkRefusal(source: source) { return .failed(reason: why) }
            // Shown to be pasted into a shell: a link text that does not show as written
            // gets no command.
            if let existing, SecurityPolicyConfigLoader.stripped(existing) != existing {
                return .leftAlone(path: dest.path, pointsTo: existing)
            }
            return .manual(command: manualCommand(
                name: name, source: source, targetDir: targetDir,
                replacing: judgedLinkRemains() ? existing : nil))
        }

        var isDir: ObjCBool = false
        let dirWritable = fm.fileExists(atPath: targetDir.path, isDirectory: &isDir)
            && isDir.boolValue && fm.isWritableFile(atPath: targetDir.path)
        guard dirWritable else { return byHand() }

        do {
            // `unlink`, which never removes a folder; anything new at the name fails the create.
            if judgedLinkRemains(), unlink(dest.path) != 0 {
                let why = String(cString: strerror(errno))
                return .failed(reason: L("could not remove \(dest.path): \(why)"))
            }
            try fm.createSymbolicLink(at: dest, withDestinationURL: source)
            return .installed(path: dest.path)
        } catch {
            let why = error.localizedDescription
            return .failed(reason: L("could not create \(dest.path): \(why)"))
        }
    }

    /// Whether a link pointing at `target` was made by this app: it points into a bundle's
    /// `Contents/MacOS`, and that bundle has our identifier, or no identifier can be read, nothing
    /// is there any more and the file is named as our executable is, or was before 3.0 (the app
    /// was moved or deleted). A link to a folder or into another app is not ours.
    static func isOurs(
        target: URL, executableName: String, bundleIdentifier: String?
    ) -> Bool {
        let resolved = target.resolvingSymlinksInPath()
        let macOS = resolved.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              contents.deletingLastPathComponent().pathExtension == "app"
        else { return false }
        // A bundle that says who it is settles it; only one that cannot say falls to the rule
        // for a missing file.
        if let bundleIdentifier, let found = identifier(inContents: contents) {
            return found == bundleIdentifier
        }
        return isGone(resolved.path)
            && [executableName, ProductName.formerExecutableName]
                .contains(resolved.lastPathComponent)
    }

    /// Only what the system says is not there: a permission error leaves it unknown, not gone.
    private static func isGone(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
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

    /// The same-named tool on `searchPath` that Terminal would run instead of the link in
    /// `installedIn`, nil when what it runs first is ours. A folder holding the name without the
    /// executable bit is skipped, as the shell does.
    static func shadowingTool(
        named name: String, installedIn: URL, searchPath: String,
        fileManager fm: FileManager = .default
    ) -> String? {
        let ours = installedIn.resolvingSymlinksInPath().path
        let linked = installedIn.appendingPathComponent(name).resolvingSymlinksInPath().path
        for folder in searchPath.split(separator: ":", omittingEmptySubsequences: true) {
            let dir = URL(fileURLWithPath: String(folder), isDirectory: true)
            if dir.resolvingSymlinksInPath().path == ours { return nil }
            let candidate = dir.appendingPathComponent(name).path
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue,
               fm.isExecutableFile(atPath: candidate) {
                // Terminal runs the first one and looks no further.
                let runs = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
                return runs == linked ? nil : candidate
            }
        }
        return nil
    }

    /// Where a same-named tool could run first. `/etc/paths` lists `/usr/local/bin` first, so
    /// that list alone never shows one; these are the folders a shell profile commonly puts
    /// ahead of it, followed by the system's own list.
    static func terminalSearchPath(
        home: String = NSHomeDirectory(), etc: String = "/etc"
    ) -> String {
        ["/opt/homebrew/bin", "/opt/homebrew/sbin", "\(home)/.local/bin", "\(home)/bin",
         systemSearchPath(etc: etc)].joined(separator: ":")
    }

    /// The search path a login shell starts with: `/etc/paths`, then `/etc/paths.d/*` in name
    /// order (what `path_helper` reads). An app launched from Finder has a shorter one and cannot
    /// see what a shell profile adds, so a tool put on the path there is not found.
    static func systemSearchPath(etc: String = "/etc") -> String {
        func entries(_ file: URL) -> [String] {
            let data = (try? BoundedFile.read(file, limit: 1 << 16)) ?? Data()
            return String(decoding: data, as: UTF8.self)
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

// MARK: - Both names

extension CLIInstaller {
    /// The two names the button makes, the current one first.
    static let commandNames = [ProductName.command, linkName]

    /// What one name got. `shadow` is a same-named tool that runs first; `fileAtName` says a
    /// file or folder, not a link, sits at the name.
    struct LinkResult: Equatable {
        let name: String
        let outcome: Outcome
        var shadow: String?
        var fileAtName = false
    }

    /// The Settings button: each name judged, guarded and reported by itself, so a refusal on one
    /// does not stop the other.
    static func installCommands(
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        source: URL? = sourceBinary(),
        targetDir: URL = defaultTargetDir,
        sharedDir: URL = defaultTargetDir,
        searchPath: String = terminalSearchPath()
    ) -> [LinkResult] {
        let files = FileManager.default
        return commandNames.map { name in
            let outcome = install(
                name: name, ownBundleIdentifier: ownBundleIdentifier, source: source,
                targetDir: targetDir, sharedDir: sharedDir)
            let dest = targetDir.appendingPathComponent(name).path
            return LinkResult(
                name: name, outcome: outcome,
                shadow: shadowingTool(named: name, installedIn: targetDir, searchPath: searchPath),
                fileAtName: files.fileExists(atPath: dest)
                    && (try? files.destinationOfSymbolicLink(atPath: dest)) == nil)
        }
    }

    /// What the Settings card shows after an install: one message, each sentence once, and one
    /// line to copy for the names that have to be linked by hand.
    static func report(_ results: [LinkResult]) -> (message: String, command: String?) {
        let commands = results.compactMap { result -> String? in
            if case let .manual(command) = result.outcome { command } else { nil }
        }
        let byHand = commands.isEmpty ? nil
            : L("The app can't write to /usr/local/bin. Run this in Terminal to finish installing:")
        var seen = Set<String>()
        // The sentence that gives the command is last, next to the command it introduces.
        let sentences = [success(results)] + results.map(refusal) + results.map(shadowNote)
            + [copiedCommandNote(results), byHand]
        let message = sentences.compactMap { $0 }.filter { seen.insert($0).inserted }
        return (message.joined(separator: "\n"),
                commands.isEmpty ? nil : commands.joined(separator: "; "))
    }

    /// Said once, naming the first name that worked.
    private static func success(_ results: [LinkResult]) -> String? {
        var installed = false
        var worked: [(name: String, path: String, shadowed: Bool)] = []
        for result in results {
            switch result.outcome {
            case let .installed(path):
                installed = true
                worked.append((result.name, path, result.shadow != nil))
            case let .alreadyInstalled(path):
                worked.append((result.name, path, result.shadow != nil))
            case .manual, .failed, .leftAlone:
                break
            }
        }
        guard let first = worked.first else { return nil }
        guard installed else { return L("Already installed at \(first.path).") }
        // The command shown to try is never one that another tool answers first: the next name,
        // or else the link by its full path.
        let clear = worked.first { !$0.shadowed }
        let command = clear?.name ?? first.path
        let path = clear?.path ?? first.path
        return L("Installed — open a new Terminal and run `\(command) --help`. (\(path))")
    }

    private static func refusal(_ result: LinkResult) -> String? {
        switch result.outcome {
        case let .leftAlone(path, pointsTo):
            // Another program wrote the link's text, and it may hold line breaks or overrides.
            let shown = SecurityPolicyConfigLoader.stripped(pointsTo)
            return L("""
                \(path) already points to \(shown), so it was left alone. \
                Remove it yourself if you want this app's link there.
                """)
        case let .failed(reason):
            return L("Couldn't install: \(reason)")
        case .installed, .alreadyInstalled, .manual:
            return nil
        }
    }

    private static func shadowNote(_ result: LinkResult) -> String? {
        switch result.outcome {
        case .installed, .alreadyInstalled, .manual:
            return result.shadow.map {
                L("""
                Another \(result.name) is at \($0). \
                Terminal may run that one instead of this app’s link.
                """)
            }
        case .leftAlone, .failed:
            return nil
        }
    }

    /// The app's screens give commands that begin with `junco`: said when that would start
    /// something else, or when only the other name was installed.
    private static func copiedCommandNote(_ results: [LinkResult]) -> String? {
        guard let junco = results.first(where: { $0.name == ProductName.command })
        else { return nil }
        let other = L("""
            Commands copied from this app begin with junco, so they would start that other tool, \
            not this app.
            """)
        if case .leftAlone = junco.outcome { return other }
        if junco.shadow != nil || junco.fileAtName { return other }
        guard case .failed = junco.outcome, success(results) != nil else { return nil }
        return L("Commands copied from this app begin with junco, which was not installed.")
    }
}
