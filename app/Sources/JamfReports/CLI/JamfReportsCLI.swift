import ArgumentParser
import Foundation

/// Root of the included `junco` command-line interface (v2.4.0). The same
/// binary launches the GUI on no-args; `runJamfReports()` routes here when
/// `routesToCLI` accepts the first argument. Each subcommand is a thin shell over
/// an existing engine entry point. xlsx + HTML only — PDF stays a GUI feature
/// (WKWebView needs an AppKit run loop a headless CLI lacks).
///
/// The availability annotation is required because we invoke `main()` manually
/// (the binary is GUI-first, so there's no `@main` to synthesize it); without
/// it ArgumentParser's async runtime refuses to dispatch `run()`.
@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct JamfReportsCLI: AsyncParsableCommand {
    /// The command word for what the CLI prints: `junco` when the last part of `argv[0]` is
    /// `junco` in any case (the program's own path ends in `Junco`), else `jamf-reports`.
    /// `argv[0]` only chooses between the two words and is never printed.
    static func commandName(startedAs argv0: String?) -> String {
        guard let argv0, (argv0 as NSString).lastPathComponent.lowercased() == ProductName.command
        else { return CLIInstaller.linkName }
        return ProductName.command
    }

    /// The word for this process.
    static let startedName = commandName(startedAs: CommandLine.arguments.first)

    static let configuration = CommandConfiguration(
        commandName: startedName,
        abstract: "Generate Jamf Pro and Jamf School fleet reports from the command line.",
        version: AppVersionState.currentVersion,
        subcommands: [
            Generate.self, Collect.self, Html.self, Backup.self, Scaffold.self,
            Check.self, Capabilities.self, DiagnosticBundleCommand.self, Device.self,
            SchoolCheck.self, Schedules.self, Verify.self, TreatAsSharedCommand.self,
        ]
    )

    /// Recognized subcommand names. With `help` and the help/version flags they make up
    /// `isKnownSubcommand`, which is how `routesToCLI` still sends `--help` to the CLI.
    static let subcommandNames: Set<String> = [
        "generate", "collect", "html", "backup", "scaffold", "check",
        "capabilities", "diagnostic-bundle", "device", "school-check", "schedules", "verify",
        "treat-as-shared",
    ]

    /// `help` is ArgumentParser's built-in subcommand (`jamf-reports help generate`),
    /// so it routes here without being in `subcommandNames`, which lists only the
    /// subcommands this root declares.
    static func isKnownSubcommand(_ arg: String) -> Bool {
        subcommandNames.contains(arg) || ["help", "--help", "-h", "--version"].contains(arg)
    }

    /// `runJamfReports()`'s CLI-vs-GUI test for `argv[1]`: a known subcommand or help flag, any
    /// word that is not a flag, or a double-dash flag, so ArgumentParser rejects a removed or
    /// mistyped subcommand or `--word` with exit 64 instead of the app opening (#207 G31).
    /// Launch Services arguments (`-psn_…`, `-NS…`, `-Apple…`) start with one dash and still
    /// open the GUI; no GUI launch flag has two.
    static func routesToCLI(_ firstArgument: String) -> Bool {
        isKnownSubcommand(firstArgument) || !firstArgument.hasPrefix("-")
            || firstArgument.hasPrefix("--")
    }

    /// `argv[1]` only: help and version are read-only and must work for a policy author or a
    /// version extension attribute running as root. `sudo jamf-reports schedules --help` has
    /// `schedules` in `argv[1]`, so it is not exempt.
    static func isHelpOrVersion(_ firstArgument: String?) -> Bool {
        guard let firstArgument else { return false }
        return ["help", "-h", "--help", "--version"].contains(firstArgument)
    }

    /// Whether `runIncludedCLI` imports legacy plists and registers the background item: a
    /// subcommand other than `verify`. Help, `--version` and a mistyped word register nothing.
    static func registersBackgroundItem(_ firstArgument: String?) -> Bool {
        guard let firstArgument, !isHelpOrVersion(firstArgument) else { return false }
        return subcommandNames.contains(firstArgument) && firstArgument != "verify"
    }

    /// The start-up both CLI paths share, `runIncludedCLI` and `schedules add` (which saves a
    /// schedule after the first bootstrap ran): import the old schedule agents and register the
    /// background item. A run a harness has isolated with its own root does neither, so no row
    /// of the journey table unloads the developer's agents or reaches Login Items.
    static func bootstrapTicker(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bootstrap: () -> Void = { WorkspaceStore.bootstrapTickerHeadless() }
    ) {
        guard !WorkspaceRootStore.isIsolatedTestRun(environment: environment) else { return }
        bootstrap()
    }

    /// The root-guard message for euid 0, nil otherwise or when `argv[1]` is help or version.
    /// Stays English: it is CLI output, outside the catalog.
    static func rootRefusal(effectiveUID: uid_t, arguments: [String]) -> String? {
        guard effectiveUID == 0, !isHelpOrVersion(arguments.dropFirst().first) else { return nil }
        let name = commandName(startedAs: arguments.first)
        return "error: \(name) runs as the logged-in user, not root. From a Jamf policy, "
            + "run it with: launchctl asuser <uid> sudo -H -u <user> \(name) …"
    }

    /// Writes the root refusal and returns the status to exit with; nil when the run may go on.
    static func refuseRoot(
        effectiveUID: uid_t, arguments: [String], write: (String) -> Void = { fputs($0, stderr) }
    ) -> Int32? {
        guard let refusal = rootRefusal(effectiveUID: effectiveUID, arguments: arguments)
        else { return nil }
        write(refusal + "\n")
        return 1
    }
}

/// The mask for what one `check` run prints, since the output is pasted into issues and kept in
/// CI logs. One redactor serves every line, so a name reads as the same placeholder throughout (a
/// redactor per line drew its own, and one home folder read as several); `names` are the other
/// Macs' names a Doctor row prints. The profile and its workspace name are left readable, since
/// they are what the person reads `check` for; `prepare` seeds what no profile seed would hide
/// and the run can still print: the Jamf hosts the app knows, bare or in a URL, the other
/// workspaces' names, and what the diagnostic bundle hides of this workspace's config.yaml (the
/// other jamf-cli logins it names and the prefix its report files start with). The text is
/// escaped after it is masked.
final class CheckMasker: @unchecked Sendable {
    static let shared = CheckMasker()
    private let redactor = DiagnosticRedactor()
    private let lock = NSLock()
    private var hosts: [String] = []
    private var otherNames: [String] = []
    private var scopeIDs: [String] = []
    private var loginRules: [RunRecordLogins] = []
    private var unlisted = false

    /// What a `check` command says when a workspaces folder or a file that names something to
    /// hide could not be read while `prepare` gathered the names; nil when all were.
    var gap: String? {
        lock.lock()
        defer { lock.unlock() }
        return unlisted ? LogRedactor.gapWarning : nil
    }

    /// `gap` as a line of a command's output.
    var gapNote: String? { gap.map { "[warn] \($0)" } }

    /// A masker for `profile`'s run, for a caller that is not the shared one (the JSON document).
    static func prepared(for profile: String) -> CheckMasker {
        let masker = CheckMasker()
        masker.prepare(profile: profile)
        return masker
    }

    /// Takes the hosts and the other names a run for `profile` can print. Every entry point
    /// that prints `check` text calls this first with the profile it checks.
    ///
    /// `showingConfigValues` is for the command whose output is the values config.yaml holds
    /// (`treat-as-shared` lists the webhook's and the time-stamp authority's hosts and the file
    /// prefix for a person to review): what config.yaml and this Mac's pin say is then left
    /// readable, and the other workspaces' names and the servers' hosts are still hidden.
    func prepare(
        profile: String,
        showingConfigValues: Bool = false,
        serverHosts: ((String) -> [String])? = nil,
        localWorkspaces: () -> [String] = { LogRedactor.localWorkspaceNameForms() },
        configNames: ((String) -> [String])? = nil,
        scopeIDs foundScopeIDs: ((String) -> [String])? = nil
    ) {
        // The refusal for a typed name prints it cleaned, so the cleaned forms are the profile's
        // own too: they would otherwise match the folder of a workspace the name is a stray
        // space or line break away from.
        let typed = [profile, ConfigSchema.displayText(profile)]
        let own = Set(
            (typed + typed.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                + LogRedactor.writtenForms(of: profile))
                .map { $0.lowercased() })
        // A name that is a whole word of the run's own name stays readable: `contoso` as a file
        // prefix would cut `contoso_prod` in two. A product word is no name either: a login called
        // `protect` is hidden where a line names it as a login (the rules below), not in every
        // "Protect".
        // A login spelled like a word of the run's name stays readable as well (the filter on
        // `rules` below). A name typed as a path or with escapes is no name of a workspace, so its
        // pieces are not words of one.
        let isPlainName = ProfileName.pathComponent(profile) == profile
        let ownWords = Set(isPlainName ? own.flatMap { name in
            name.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        } : [])
        // Everything read here can name what to hide, so all of it is read inside the gap
        // check.
        let (seeded, listed) = LogRedactor.noticingGaps {
            () -> (hosts: [String], names: [String], ids: [String], rules: [RunRecordLogins]) in
            // A workspace linked to another's folder reads that folder's logs, which hold what the
            // other workspace saved: its server, its environments and its logins.
            let linked = LogRedactor.workspacesSharingFolder(with: profile)
            let localNames = localWorkspaces()
            let foundHosts = linked.flatMap {
                serverHosts?($0)
                    ?? CheckMasker.knownHosts(profile: $0, showingConfigValues: showingConfigValues)
            }
            // The values config.yaml holds are shown, but a linked workspace is another workspace
            // whose name stays hidden, short as it is.
            let fromConfig = showingConfigValues
                ? linked.dropFirst().flatMap(LogRedactor.writtenForms(of:))
                : linked.flatMap { configNames?($0) ?? CheckMasker.configNames(profile: $0) }
            let foundNames = (localNames + fromConfig).filter {
                let name = $0.lowercased()
                return !own.contains(name) && !ownWords.contains(name)
                    && !RunRecordLogins.productWords.contains(name)
            }
            let ids = linked.flatMap {
                foundScopeIDs?($0) ?? DiagnosticBundleService.scopeIDs(profile: $0)
            }
            // The login rules hide the short logins and the ones spelled like a log word, where a
            // line names them. `treat-as-shared` lists the logins for a person to review, a linked
            // workspace's too: it shares the typed one's config.yaml, so they are the same values.
            let rules = showingConfigValues ? [] : linked.map { workspace in
                RunRecordLogins(
                    logins: EnvironmentProfiles.read(workspace: workspace)
                        .seedLoginProducts(workspace: workspace)
                        .filter { !ownWords.contains($0.login.lowercased()) },
                    own: profile)
            }
            return (foundHosts, foundNames, ids, rules)
        }
        lock.lock()
        defer { lock.unlock() }
        hosts = seeded.hosts
        otherNames = seeded.names
        scopeIDs = seeded.ids
        loginRules = seeded.rules
        unlisted = !listed
    }

    /// The Jamf hosts jamf-cli and the connections hold, the timestamp authority and proxy, and
    /// the webhook and timestamp-authority hosts config.yaml and this Mac's pin hold: the shared
    /// config rows print the last two bare, and the pin's copy can be one config.yaml no longer
    /// has. With `showingConfigValues` the webhook and time-stamp authority hosts are left out,
    /// since the command lists them. A peer can name a server's own host as either, so no
    /// server host is taken off the list: it stays hidden, and the list shows it as a
    /// placeholder, which is the safe direction.
    static func knownHosts(profile: String, showingConfigValues: Bool = false) -> [String] {
        guard !showingConfigValues else {
            return DiagnosticBundleService.serverHosts(
                profile: profile, includingTimestampAuthority: false)
        }
        let workspace = ProfileService.workspaceURL(for: profile)
        let current = workspace.flatMap { SharedConfigPin.current(workspace: $0, profile: profile) }
        let pinned = SharedConfigPin.load(profile: profile, appSupport: AppSupport.directory())
        return DiagnosticBundleService.serverHosts(profile: profile)
            + hosts(of: [current, pinned])
    }

    /// What the diagnostic bundle seeds from this workspace beyond its own name: the other
    /// jamf-cli logins its config.yaml and this Mac's pin name, the MDM login when it is not the
    /// workspace's own, the prefix its report files start with and the logins its last Source
    /// timing named. `prepare` takes the run's own name out.
    static func configNames(profile: String) -> [String] {
        LogRedactor.workspaceNameSeeds(profiles: [profile], localWorkspaces: { [] })
    }

    /// The webhook's and the timestamp authority's host of each pin, with and without a port;
    /// a pin keeps the host only, never the path of an incoming-webhook URL, which is its secret.
    static func hosts(of pins: [SharedConfigPin?]) -> [String] {
        pins.compactMap { $0 }
            .flatMap { [$0.notifyURLHost, $0.timestampAuthorityHost] }
            .filter { !$0.isEmpty }
            .flatMap(DiagnosticBundleService.seedableHostForms(ofURL:))
    }

    /// `text` masked and escaped. `names` are the other Macs' names a row prints; they are hidden
    /// before the generic patterns, since the serial pattern would otherwise cut a Mac named
    /// after its serial in two and leave the first half.
    func mask(_ text: String, names: [String] = []) -> String {
        CLIRun.terminalSafe(redacted(text, names: names))
    }

    private func redacted(_ text: String, names: [String]) -> String {
        lock.lock()
        defer { lock.unlock() }
        // A one-character name, edge spaces aside, is matched with the quotes a row puts around
        // it, so the same letter elsewhere in the sentence stays. An empty name gets no quotes:
        // `''` would match ordinary empty quotes.
        let names = names.map {
            !$0.isEmpty && $0.trimmingCharacters(in: .whitespacesAndNewlines).count <= 1
                ? "'\($0)'" : $0
        }
        // A plist label (`<prefix>.<profile>.<slug>`) embeds a profile name no seed may cover.
        return LogRedactor.redactedForSharing(
            DiagnosticBundleService.hidingLegacyLabelProfiles(in: text),
            profiles: [], redactor: redactor, otherNames: names + otherNames,
            otherHosts: hosts, namesFirst: names, extraScopeIDs: scopeIDs,
            loginRules: loginRules)
    }

    /// A finding's `id`, which a script reads. Only the parts a row built from a name that came
    /// from a file (`parts`: an EA, agent or baseline name, a config key) go through the mask;
    /// every other character of the id is one of this app's fixed words (`shared_config.drift`),
    /// which another workspace, a login or a host spelled the same way must not turn into a
    /// placeholder. A part is a whole dot-separated segment of the id, and a row declares it once
    /// for each place its id holds it: the same letters inside a fixed word (`ea_results` for an
    /// EA named `results`) or in a second segment the row did not declare are not the name. The
    /// escape is the
    /// one a reader can undo (`CLIRun.readableBackEscape`), so a name that holds the text
    /// `\u001b` and one that holds the control character stay two ids.
    /// The mask is not injective: names that differ only in case share a placeholder, a name that
    /// is itself a placeholder equals the one it stands for, and two placeholders can share their
    /// 32 bits. The id's first word names the family of finding and is never a part. A part the
    /// search cannot find (a combining mark, joiner or variation selector at its start: the search
    /// matches by canonical equivalence), or an id that holds more than this app's fixed alphabet
    /// outside its parts, hides everything after the family word instead.
    func maskID(_ id: String, parts: [String] = [], names: [String] = []) -> String {
        // Split on scalars: a name that starts with a combining mark would join the dot into one
        // character and move the split past the name.
        let scalars = id.unicodeScalars
        let dot = scalars.firstIndex(of: ".")
        let family = CLIRun.readableBackEscape(dot.map { String(scalars[...$0]) } ?? "")
        let rest = dot.map { Substring(scalars[scalars.index(after: $0)...]) } ?? Substring(id)
        // Each declared part is one place of the id, taken in the order the id holds them, so a
        // name spelled like a fixed word of its own id masks the place the row put it, not both.
        var remaining = parts.filter { !$0.isEmpty }
        let declared = remaining
        var kept: [String] = []
        var out = ""
        var from = rest.startIndex
        while let hit = remaining.enumerated().compactMap({ index, part in
            Self.segment(of: part, in: rest, from: from).map { (index: index, part: part, at: $0) }
        }).min(by: {
            // The longer part wins a tie, so a part inside another leaves none of it readable.
            ($0.at.lowerBound, $1.part.unicodeScalars.count)
                < ($1.at.lowerBound, $0.part.unicodeScalars.count)
        }) {
            let before = String(rest[from..<hit.at.lowerBound])
            kept.append(before)
            out += CLIRun.readableBackEscape(before)
                + CLIRun.readableBackEscape(maskedPart(hit.part, names: names))
            from = hit.at.upperBound
            remaining.remove(at: hit.index)
        }
        let tail = String(rest[from...])
        kept.append(tail)
        // `config.value.<key>` ids interpolate a key this app names, some with capitals.
        let onlyFixedWords = id.hasPrefix("config.value.")
            || kept.allSatisfy { $0.unicodeScalars.allSatisfy(Self.fixedIDScalars.contains) }
        // A declared name that is also a whole segment of what is left may be a fixed word or the
        // name again: the text cannot say which, so none of it is kept.
        let ambiguous = declared.contains { part in
            kept.contains { Self.segment(of: part, in: Substring($0), from: $0.startIndex) != nil }
        }
        guard remaining.isEmpty, onlyFixedWords, !ambiguous else {
            let all = String(rest)
            return family + CLIRun.readableBackEscape(redacted(all, names: names + [all]))
        }
        return family + out + CLIRun.readableBackEscape(tail)
    }

    /// What the fixed words, numbers and list marks of this app's ids are made of.
    private static let fixedIDScalars: CharacterSet =
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_.[]-")

    /// The first place at or after `from` where `part` stands between two dots (or an end) of `id`.
    private static func segment(
        of part: String, in id: Substring, from: Substring.Index
    ) -> Range<Substring.Index>? {
        var search = from
        while search < id.endIndex,
              let hit = id.range(of: part, options: [], range: search..<id.endIndex) {
            let before = id[..<hit.lowerBound].unicodeScalars.last
            let after = id[hit.upperBound...].unicodeScalars.first
            if (before == nil || before == ".") && (after == nil || after == ".") { return hit }
            search = id.index(after: hit.lowerBound)
        }
        return nil
    }

    /// A part as the id prints it. The title shows the name cleaned of control and format
    /// characters (`ConfigSchema.displayText`), so a name that hides only once cleaned
    /// (`Glo` + a zero-width space + `bex`) is hidden whole here too.
    private func maskedPart(_ part: String, names: [String]) -> String {
        let masked = redacted(part, names: names)
        if masked != part { return masked }
        let shown = ConfigSchema.displayText(part)
        return shown != part && redacted(shown, names: names) != shown
            ? redacted(part, names: names + [part]) : part
    }

    /// `requireValidProfile` for a command that prints `check` text: the refusal quotes what was
    /// typed (a path pasted in place of a name holds the home folder's user name) and, for a case
    /// variant, the other spelling's folder, so it goes through the mask like every other line.
    static func requireValidProfile(_ profile: String) {
        if let refusal = maskedRefusal(for: profile) { CLIRun.fail(refusal) }
    }

    /// The refusal for `profile` as a `check` command prints it, nil for a name the app takes.
    static func maskedRefusal(for profile: String) -> String? {
        guard let refusal = CLIRun.profileRefusal(profile) else { return nil }
        shared.prepare(profile: profile)
        let shown = shared.mask(refusal)
        return shared.gapNote.map { "\(shown)\n\($0)" } ?? shown
    }
}

/// Shared CLI helpers — tier parsing, log-line stream routing, fatal exit.
enum CLIRun {
    /// Parse a `--tiers refresh,inventory,scan` CSV into a `CollectionTier` set; nil or no
    /// tokens → every tier (the engine default). A token that is not a tier is a usage error
    /// (exit 64), not a dropped word that widens the run.
    static func parseTiers(_ csv: String?) throws -> Set<CollectionTier> {
        let tiers = try tierTokens(csv)
        return tiers.isEmpty ? Set(CollectionTier.allCases) : tiers
    }

    /// The tiers `csv` names, empty for nil or no tokens; throws on an unknown token. The one
    /// reader for `collect --tiers`, `schedules add --tiers` and `--scheduled-run --tiers`.
    static func tierTokens(_ csv: String?) throws -> Set<CollectionTier> {
        var tiers: Set<CollectionTier> = []
        for token in (csv ?? "").split(separator: ",") {
            let name = token.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { continue }
            guard let tier = CollectionTier(rawValue: name) else {
                let valid = CollectionTier.allCases.map(\.rawValue).joined(separator: ", ")
                throw ValidationError("Unknown tier '\(name)'. Valid tiers: \(valid).")
            }
            tiers.insert(tier)
        }
        return tiers
    }

    /// Route engine log lines: warnings/errors → stderr, progress/ok → stdout.
    static func printLogLine(_ line: CLIBridge.LogLine) {
        let stream: FileHandle = (line.level == .fail || line.level == .warn)
            ? .standardError : .standardOutput
        write(renderedLogLine(line), to: stream)
    }

    /// Writes `text`, made safe for a terminal when `stream` is one; a pipe or file gets the
    /// bytes unchanged, so a script reads the value as jamf-cli or the cache holds it.
    ///
    /// `write(2)`, not `FileHandle.write`: the headless entries ignore SIGPIPE, so a reader that
    /// went away (`| head`) makes the write fail with EPIPE, and `FileHandle.write` turns that
    /// into a raised exception. A failed write ends the output quietly; the run goes on.
    static func write(_ text: String, to stream: FileHandle) {
        let shown = isatty(stream.fileDescriptor) == 1 ? terminalSafe(text) : text
        writeAll(Array(shown.utf8), to: stream.fileDescriptor)
    }

    /// Every byte of `bytes` to `descriptor`, resuming after a short write or EINTR, and after
    /// EAGAIN once a non-blocking descriptor can take more. Stops at the first other error
    /// (EPIPE: nobody is reading) without reporting it.
    static func writeAll(_ bytes: [UInt8], to descriptor: Int32) {
        bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let n = Foundation.write(descriptor, base + offset, buffer.count - offset)
                if n > 0 { offset += n; continue }
                guard n < 0, errno == EINTR || errno == EAGAIN else { return }
                if errno == EAGAIN {
                    var ready = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&ready, 1, -1)
                }
            }
        }
    }

    /// `text` with C0 controls other than tab and newline, DEL, C1 controls, the line and
    /// paragraph separators, the bidi controls, the zero-width and invisible format characters
    /// (U+2060 to U+206F whole, the Mongolian vowel separator, the interlinear annotation marks)
    /// and the tag characters written as `\uNNNN` (a surrogate pair above the BMP): a device name
    /// or server error can otherwise clear the screen, retitle the window, set the clipboard,
    /// reorder what the line shows or hide text in it. JSON stays valid JSON for the same value.
    /// It runs more than once on the way to a line (a row, the mask, the writer), so a backslash
    /// is left alone and the text `\u001b` reads the same as the character it stands for.
    static func terminalSafe(_ text: String) -> String {
        escapingControls(in: text, doublingBackslash: false)
    }

    /// As `terminalSafe`, with a backslash written `\\` first, so a reader can undo it: the text
    /// `\u001b` and the control character come out as two different strings. For the value a
    /// script reads back (a finding's `id`); run it once, on the text as it was, since a second
    /// pass would double the doubled backslashes.
    static func readableBackEscape(_ text: String) -> String {
        escapingControls(in: text, doublingBackslash: true)
    }

    private static func escapingControls(in text: String, doublingBackslash: Bool) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if doublingBackslash, scalar.value == 0x5C {
                out.append(contentsOf: "\\\\".unicodeScalars)
            } else if needsEscape(scalar.value) {
                out.append(contentsOf: escaped(scalar.value).unicodeScalars)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    private static func needsEscape(_ value: UInt32) -> Bool {
        (value < 0x20 && value != 0x09 && value != 0x0A) || (0x7F...0x9F).contains(value)
            || value == 0x061C || (0x200B...0x200F).contains(value)
            || (0x2028...0x202E).contains(value) || (0x2060...0x206F).contains(value)
            || value == 0x180E || (0xFFF9...0xFFFB).contains(value) || value == 0xFEFF
            || (0xE0000...0xE007F).contains(value)
    }

    private static func escaped(_ value: UInt32) -> String {
        guard value > 0xFFFF else { return String(format: "\\u%04x", value) }
        let offset = value - 0x10000
        return String(format: "\\u%04x\\u%04x", 0xD800 + (offset >> 10), 0xDC00 + (offset & 0x3FF))
    }

    /// A doctor row's text for a line of `check` or a run record: escaped as `terminalSafe`
    /// does, with every line after the first indented, so a name from a peer's file that holds
    /// a line feed cannot start a line that reads as a row of its own.
    static func rowText(_ text: String) -> String {
        terminalSafe(text)
            .replacingOccurrences(of: "\n", with: "\n            ", options: .literal)
    }

    /// The bytes written for `line`: credentials masked, since jamf-cli echoes its own errors
    /// and a terminal or a scheduler's capture keeps them.
    static func renderedLogLine(_ line: CLIBridge.LogLine) -> String {
        LogRedactor.redact(line.text) + "\n"
    }

    /// Runs `body` holding the tick lock, as a GUI collect, a report and the tick do, so this
    /// command cannot overlap one of them or another command. When another live process holds
    /// it, nothing runs: one line on stderr and exit `TickRunner.queuedExitCode`, the code a
    /// tick turned away by the lock exits with. `fail` exits without unwinding, so a command
    /// that ends with a failure exit returns what it would have exited with and fails after.
    /// After the body, returned or thrown, the profile's workspace is tightened to 0700/0600.
    /// Past the lock's time limit the process ends and `profile`'s Run History says why.
    static func exclusively<T: Sendable>(
        profile: String,
        lock: TickLock = TickLock(url: TickLock.defaultURL),
        onGiveUp: (@Sendable () -> Void)? = nil,
        _ body: () async throws -> T
    ) async throws -> T {
        let giveUp = onGiveUp ?? lockGiveUp(.command, workspaces: { [profile] })
        guard let result = try await lock.holdingForRun(
            onGiveUp: giveUp, activity: "Command-line run", {
            // Whatever the body wrote, a failed run included, ends owner-only (a workspace
            // `scaffold` made at 0755 included), as the scheduled path's sweep does.
            do {
                let value = try await body()
                await WorkspacePermissionHardener.tightenOffMain(profile: profile)
                return value
            } catch {
                await WorkspacePermissionHardener.tightenOffMain(profile: profile)
                throw error
            }
        }) else {
            write("error: \(TickLock.busyMessage)\n", to: .standardError)
            throw ExitCode(TickRunner.queuedExitCode)
        }
        return result
    }

    /// Ends a command whose run finished with `outcome` (wiki 07 "Exit codes"): ok and skipped
    /// return, partial writes `[partial] <partial>` to stderr and exits 7, failed fails with
    /// `failed` and exits 1. Call after the tick lock is given back: it can end the process.
    static func finish(_ outcome: RunOutcome, partial: String, failed: String) throws {
        switch outcome {
        case .ok, .skipped: return
        case .partial:
            write(LogRedactor.redact("[partial] " + partial) + "\n", to: .standardError)
            throw ExitCode(outcome.exitCode(passthrough: 0))
        case .failed:
            fail(failed, code: outcome.exitCode(passthrough: 1))
        }
    }

    /// What ArgumentParser prints for `error` thrown out of parsing or `run()`, and the code it
    /// exits with; nil for a clean exit (help, `--version`), which it prints itself. The text is
    /// credential-masked like `fail`'s.
    static func failure(for error: Error) -> (text: String, code: Int32)? {
        let code = JamfReportsCLI.exitCode(for: error)
        guard code != .success else { return nil }
        return (LogRedactor.redact(JamfReportsCLI.fullMessage(for: error)), code.rawValue)
    }

    /// Ends the process for `error` as ArgumentParser's `main` would, through `failure(for:)` and
    /// `write`, so the text is redacted and terminal-safe.
    static func end(with error: Error) -> Never {
        guard let (text, code) = failure(for: error) else { JamfReportsCLI.exit(withError: error) }
        if !text.isEmpty { write(text + "\n", to: .standardError) }
        exit(code)
    }

    /// Print an error to stderr and exit with the given code (jamf-cli convention).
    static func fail(_ message: String, code: Int32 = 1) -> Never {
        // A Jamf policy recipe stores CLI stderr as a policy log on the server.
        write("error: " + LogRedactor.redact(message) + "\n", to: .standardError)
        exit(code)
    }

    /// Why a config.yaml that exists could not be read as the routing config, redacted for a
    /// thrown `ValidationError`, which prints without going through `fail`.
    static func undecodableConfigText(_ error: Error) -> String {
        LogRedactor.redact(ConfigLoader.undecodableText(error))
    }

    /// `undecodableConfigText` and where to look next, for a command that names a profile. The
    /// pointer is a command to paste, so the name is quoted as `ProfileName.profileOption` does.
    /// `check` prints the plain text: it is the command the pointer names.
    static func undecodableConfigRefusal(_ error: Error, profile: String) -> String {
        let text = undecodableConfigText(error)
        return (text.hasSuffix(".") ? text : text + ".")
            + " Run `\(JamfReportsCLI.startedName) check \(ProfileName.profileOption(profile))`"
            + " for what to fix."
    }

    /// `routingConfig(profile:)`, or exit 1 with the decode error.
    static func routingConfigOrFail(profile: String) -> ReportConfig? {
        do { return try routingConfig(profile: profile) } catch {
            fail(undecodableConfigRefusal(error, profile: profile))
        }
    }

    /// Exit unless `profile` is a name the app takes and its workspace folder is its own, before
    /// any command opens a lock, a run record or a file in it. Every subcommand that names a
    /// profile calls this first, `generate` and `html` before `loadProfile`.
    static func requireValidProfile(_ profile: String) {
        if let refusal = profileRefusal(profile) { fail(refusal) }
    }

    /// Why `profile` cannot be used here: a name the app does not take (filtered before it is
    /// printed, since it can hold control characters), or a case variant whose folder is
    /// another spelling's (`ProfileService.caseVariantRefusal`).
    static func profileRefusal(_ profile: String) -> String? {
        guard ProfileService.isValid(profile) else {
            return "invalid profile '\(ConfigSchema.displayText(profile))'"
        }
        return ProfileService.caseVariantRefusal(of: profile)
    }

    /// Reject a user-supplied output path that lands in a sensitive directory
    /// (`~/.ssh`, `~/Library`, …). The GUI applies this deny-list in `CLIBridge`;
    /// the CLI calls the engine directly, so it must guard the path itself —
    /// otherwise `--output ~/.ssh/authorized_keys` would be overwritten.
    static func requireSafeOutput(_ path: String) {
        if WorkspacePaths.isSensitiveAbsolutePath(URL(fileURLWithPath: path)) {
            fail("refusing to write into a sensitive path: \(path)")
        }
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue {
            fail("--output names a folder, not a file: \(path)")
        }
    }

    /// Load a profile's parsed config + snapshot data dir — the setup the
    /// `generate`/`html` commands share. A missing workspace is an operator
    /// error (immediate exit), and so is a config.yaml that does not load.
    static func loadProfile(_ profile: String) throws -> (config: ReportConfig, dataDir: URL) {
        guard let workspace = ProfileService.workspaceURL(for: profile) else {
            fail("no workspace for profile '\(profile)'")
        }
        CLIBridge.sayLinkedRun(profile: profile, onLine: printLogLine)
        // Before any report folder or lock: a config.yaml that does not load is one error line, and
        // `check` says what to fix.
        let config: ReportConfig
        do {
            config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        } catch {
            fail(undecodableConfigRefusal(error, profile: profile))
        }
        // Before the first folder is resolved, so a drifted shared-config folder reads as its
        // safe value from here on.
        // The run's own attention log opens after this.
        SharedConfigPin.checkpointOutsideARun(profile: profile, onLine: printLogLine)
        let dataDir = try WorkspacePaths.dataDir(for: profile)
        return (config, dataDir)
    }

    /// Resolve the `--template` id. nil → `FullInstanceTemplate` (the CLI default,
    /// matching GUI generation). `custom` needs a sheet selection the CLI doesn't
    /// expose, so it's rejected like any unknown id rather than silently downgraded.
    static func resolveTemplate(_ id: String?) throws -> any ReportTemplate {
        guard let id else { return FullInstanceTemplate() }
        let known = TemplateResolver.allTemplates.map(\.identifier).filter { $0 != "custom" }
        guard known.contains(id) else {
            throw ValidationError(
                "unknown template '\(id)'. Known: \(known.joined(separator: ", "))")
        }
        return TemplateResolver.resolve(identifier: id)
    }
}
