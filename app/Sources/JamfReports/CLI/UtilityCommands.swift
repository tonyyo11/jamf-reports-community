import ArgumentParser
import Foundation

struct Backup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Back up a Jamf Pro profile's config objects, and Jamf Protect too when "
            + "connected; a Jamf School workspace backs up its Jamf Protect alone. Refuses a "
            + "Jamf School workspace without Jamf Protect, or another product's profile.")
    @Option(help: "Workspace profile slug.") var profile: String

    static func refusal(profile: String) throws -> String? {
        CollectRouter.backupRefusal(profile: profile, config: try routingConfig(profile: profile))
    }

    func run() async throws {
        CLIRun.requireValidProfile(profile)
        // Before the tick lock and before anything is written, once: the bridge would print
        // the same refusal and ArgumentParser would print it again as an error.
        let refusal: String?
        do { refusal = try Self.refusal(profile: profile) } catch {
            CLIRun.fail(CLIRun.undecodableConfigRefusal(error, profile: profile))
        }
        if let refusal { CLIRun.fail(refusal) }
        let (code, outcome, detail) = try await CLIRun.exclusively(profile: profile) {
            () -> (Int32, RunOutcome, String?) in
            try await Self.perform(profile: profile)
        }
        // After the lock is given back: `fail` and `finish` can end the process. jamf-cli's own
        // code passes through; a timeout's -2 exits 1, not 254.
        if let detail {
            CLIRun.fail(detail, code: outcome.exitCode(passthrough: code))
        }
        try CLIRun.finish(
            outcome,
            partial: "backup for '\(profile)' is incomplete; the lines above say which "
                + "product's part is missing",
            failed: "backup for '\(profile)' failed")
    }

    /// The backup in a Run History record of its own, returning jamf-cli's exit, the outcome, and
    /// why it failed in words (nil for exit 0).
    static func perform(profile: String) async throws -> (Int32, RunOutcome, String?) {
        let signals = CLIRunSignals.begin(profile: profile, kind: .backup)
        let onLine = signals.teeing(CLIRun.printLogLine)
        do {
            let bridge = await MainActor.run { CLIBridge() }
            // Label like the GUI/scheduled path so a cron'd `backup` participates in
            // the same "keep newest 10" retention instead of growing unbounded.
            let label = "scheduled-\(BackupMaintenance.dateStamp())"
            let run = try await bridge.backupRun(profile: profile, label: label, onLine: onLine)
            // Run housekeeping BEFORE the possible CLIRun.fail in `run()` (which exits the
            // process) so an exit-7 partial export is pruned like any other backup. Second
            // caller of the shared housekeeping (the scheduled run is the other): prune old
            // scheduled backups and sweep abandoned `.tmp-*` staging dirs.
            let keptNote = CLIBridge.backupOutputIsPrunable(exit: run.exit)
                ? BackupMaintenance.performPostSuccessHousekeeping(
                    profile: profile, justFinished: run.folder, onLine: onLine)
                : nil
            // Explain the exit code (cause + remediation) rather than a bare integer: the same
            // translation the GUI and the scheduled path use.
            let detail = run.exit == 0 ? nil : BackupMaintenance.failureDetail(
                run.failureText(operation: "Backup for '\(profile)'"),
                exit: run.exit, keptNote: keptNote)
            let outcome = await signals.finishBackup(
                code: run.exit, keptNothing: run.folder == nil, failureDetail: detail,
                missing: run.missing, failureCause: run.cause)
            return (run.exit, outcome, detail)
        } catch {
            await signals.finishFailure(error)
            throw error
        }
    }
}

struct Scaffold: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Scaffold a minimal jamf-cli config.yaml, optionally importing Extension "
            + "Attributes from a Jamf Pro CSV export once.")
    @Option(help: ArgumentHelp(
        "Path to a Jamf Pro CSV export. Its non-built-in columns are written as custom_eas "
            + "once; no column mapping is written or read. Omit to write the minimal config "
            + "alone, the same starting point the GUI's workspace step writes."
    )) var csv: String?
    @Option(help: "Output config.yaml path. A workspace's own config.yaml gets its profiles: block.") var out: String

    func run() async throws {
        CLIRun.requireSafeOutput(out)
        let outURL = URL(fileURLWithPath: out)
        // A workspace's own config.yaml gets its `profiles:` block (D3). Anywhere else the
        // file is profile-agnostic (`jamf_cli.profile: ""`), since a block must name the
        // workspace it serves. Like Python's `scaffold`, this OVERWRITES `--out` if it
        // exists — it's an initial-setup command. The file it replaces is copied aside first.
        let workspace = SharedConfigPin.profile(forConfigAt: outURL).flatMap {
            ProfileService.isValid($0) ? $0 : nil
        }
        let profile = workspace ?? ""
        let kind = workspace.map { ProfilesConfigWriter.NewWorkspace.of($0) }
        let existed = FileManager.default.fileExists(atPath: outURL.path)
        try ConfigService.rejectLinkedWorkspacesFolder(forWriteTo: outURL, operation: "scaffold")
        try ConfigService.rejectLinkedWorkspaceFolder(outURL)
        try prepareFolder(of: outURL, workspace: workspace, kind: kind)
        guard let csv else {
            if existed { try keepCopy(of: outURL) }
            let written = try ScaffoldService.writeMinimalConfig(
                to: outURL, profile: profile, workspace: kind)
            SharedConfigPin.confirmWrittenConfig(written, at: outURL)
            print(outURL.path)
            return
        }
        let sample = try ScaffoldService.readSample(from: URL(fileURLWithPath: csv))
        let eas = ScaffoldService.proposeEAs(
            headers: sample.headers, sampleRows: sample.rows, mappedHeaders: [])
        if existed { try keepCopy(of: outURL) }
        let written = try ScaffoldService.writeConfig(
            to: outURL, eas: eas, profile: profile, workspace: kind)
        SharedConfigPin.confirmWrittenConfig(written, at: outURL)
        print(outURL.path)
    }

    /// A workspace folder is made through `initializeWorkspace`, the seam the GUI uses (owner-only
    /// folders, the never-index marker), after the case-variant check it lacks. Any other folder
    /// is made owner-only too.
    private func prepareFolder(
        of outURL: URL, workspace: String?, kind: ProfilesConfigWriter.NewWorkspace?
    ) throws {
        guard let workspace else {
            try FileManager.default.createDirectory(
                at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            return
        }
        if let refusal = CLIRun.profileRefusal(workspace) { CLIRun.fail(refusal) }
        try ReportEngine.initializeWorkspace(
            profile: workspace, workspacesRoot: ProfileService.workspacesRoot(), kind: kind,
            onLine: { _ in })
    }

    /// On stderr, so stdout stays the one path a script reads.
    private func keepCopy(of url: URL) throws {
        guard let backup = try ConfigService.backUp(url) else { return }
        let omitted = ConfigService.backupOmissions(backup)
        let restore = omitted.count > 1 ? "them" : "it"
        CLIRun.write(
            "note: kept a copy of the existing file at \(backup.path)"
                + (omitted.isEmpty ? "" : "; its \(omitted.joined(separator: " and ")) "
                    + "\(omitted.count > 1 ? "are" : "is") not kept, so enter \(restore) again "
                    + "after a restore")
                + "\n", to: .standardError)
    }
}

struct Check: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check a profile's config, data accuracy and workspace, with a fix for "
            + "each finding."
    )
    @Option(help: "Workspace profile slug.") var profile: String
    @Flag(help: "Emit machine-readable JSON.") var json = false

    func run() async throws {
        CheckMasker.requireValidProfile(profile)
        guard json else { Foundation.exit(runCheck(profile: profile)) }

        // JSON mode reports the doctor alone. The plain path's extra lines
        // (config decoded, snapshot counts) are narration for a human reading
        // a terminal; a machine wants the findings and the verdict.
        let report = ConfigDoctorService.run(profile: profile)
        try CheckJSON.write(
            profile: profile, report: report, masker: CheckMasker.prepared(for: profile),
            to: .standardOutput)
        Foundation.exit(report.failCount > 0 ? 1 : 0)
    }
}

struct TreatAsSharedCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "treat-as-shared",
        abstract: "Pin a workspace's config.yaml on this Mac as shared, for a folder other people "
            + "reach in a way the app cannot detect. Lists what it would hold; saves only with "
            + "--apply. With --undo it lists what removing the pin releases; --apply removes "
            + "it only when no held value would take effect, so review those in Config Doctor.")
    @Option(help: "Workspace profile slug.") var profile: String
    @Flag(help: "Save the pin (or, with --undo, remove it when nothing would be released). Without it, only the list is printed.")
    var apply = false
    @Flag(help: "Stop treating the workspace as shared on this Mac instead.") var undo = false

    func run() async throws {
        CheckMasker.requireValidProfile(profile)
        Foundation.exit(runTreatAsShared(profile: profile, apply: apply, undo: undo))
    }
}

/// `jamf-reports verify <stem>.manifest.json`: read-only, so it takes no lock and no profile.
struct Verify: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Check a report run's manifest: every artifact's size and SHA-256, and the "
            + "RFC 3161 timestamp (.tsr) beside it when there is one. Exits 1 when anything "
            + "differs.")
    @Argument(help: "The run's <stem>.manifest.json, beside its workbook.") var manifest: String
    @Option(name: .customLong("signer-sha256"), help: ArgumentHelp(
        "The SHA-256 of the timestamp authority's signing certificate. With it, a run with no "
            + "timestamp, or one signed by another certificate, exits 1.",
        valueName: "hex"))
    var signerSHA256: String?

    func validate() throws {
        if let signerSHA256, RunManifest.normalizedSignerSHA256(signerSHA256) == nil {
            throw ValidationError("--signer-sha256 needs 64 hex digits (colons and spaces allowed)")
        }
    }

    func run() async throws {
        let result = RunManifest.verify(
            manifestAt: URL(fileURLWithPath: manifest),
            expectedSigner: signerSHA256.flatMap(RunManifest.normalizedSignerSHA256))
        CLIRun.write(result.lines.joined(separator: "\n") + "\n", to: .standardOutput)
        Foundation.exit(result.passed ? 0 : 1)
    }
}

/// Shape of `check --json`. Stable enough to gate a CI job on: `passed` and the
/// exit code agree, and `findings` carries the same fix text a human sees.
struct CheckJSON: Encodable {
    struct Counts: Encodable {
        let pass: Int
        let suggest: Int
        let warn: Int
        let fail: Int
    }
    /// Every finding carries the same six keys: `fix` reads null for a row with no repair, and
    /// `reason` for a row with no fixed word for why, so a script reads one shape.
    struct Finding: Encodable {
        let id: String
        let severity: String
        let title: String
        let detail: String
        let fix: String?
        let reason: String?

        private enum CodingKeys: String, CodingKey {
            case id, severity, title, detail, fix, reason
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(severity, forKey: .severity)
            try container.encode(title, forKey: .title)
            try container.encode(detail, forKey: .detail)
            try container.encode(fix, forKey: .fix)
            try container.encode(reason, forKey: .reason)
        }
    }
    let profile: String
    let passed: Bool
    let counts: Counts
    let findings: [Finding]
    /// Only when a workspaces folder was not listed (`CheckMasker.gap`), so a redirected
    /// document says it too.
    let notes: [String]?

    /// `document` and a line feed on `stream`, through the writer the text path uses.
    static func write(
        profile: String, report: DoctorReport, masker: CheckMasker, to stream: FileHandle
    ) throws {
        // On stderr too: a person piping the document into another program sees it.
        if let note = masker.gapNote { CLIRun.write(note + "\n", to: .standardError) }
        CLIRun.write(
            try document(profile: profile, report: report, masker: masker) + "\n", to: stream)
    }

    /// The document `check --json` prints for a Doctor report: its failures, warnings and
    /// suggestions with a fix each, and the verdict. The text a row carries is masked as a
    /// `check` line is (`CheckMasker`: the home folder's user name, a host, an address, the other
    /// Macs' and workspaces' names; this profile's own name stays), since a CI log or an issue
    /// keeps this document too. The encoder escapes only the C0 controls, not a right-to-left
    /// override or a zero-width character in a name from a peer's file, and `CLIRun.write` cleans
    /// only what goes to a terminal, so every string here is masked and goes through
    /// `terminalSafe` as a `check` line does, to a pipe or file as well; its `\uNNNN` text is
    /// still valid JSON. The `id` a script reads masks only the name a row built it from
    /// (`DoctorRow.idParts`) and takes the escape that can be undone (`CheckMasker.maskID`).
    /// `profile` goes through the mask too: a name that reads as an address or a host is hidden
    /// in the text lines and is here.
    static func document(
        profile: String, report: DoctorReport, masker: CheckMasker
    ) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payload = CheckJSON(
            profile: masker.mask(profile),
            passed: report.failCount == 0,
            counts: .init(
                pass: report.passCount, suggest: report.suggestCount,
                warn: report.warnCount, fail: report.failCount
            ),
            findings: report.rows
                .filter { $0.severity != .pass }
                .map { row in
                    func shared(_ text: String) -> String { masker.mask(text, names: row.names) }
                    return Finding(
                        id: masker.maskID(row.id, parts: row.idParts, names: row.names),
                        severity: row.severity.rawValue,
                        title: shared(row.title), detail: shared(row.detail),
                        fix: row.hint.map(shared), reason: row.reason
                    )
                },
            notes: masker.gap.map { [$0] }
        )
        return String(decoding: try encoder.encode(payload), as: UTF8.self)
    }
}

struct Capabilities: AsyncParsableCommand {
    static let configuration =
        CommandConfiguration(abstract: "Report detected jamf-cli command capabilities.")
    // No --profile: the probe runs `jamf-cli pro --help`, which is profile-less.
    @Flag(help: "Emit machine-readable JSON.") var json = false

    func run() async throws {
        defer { TickerWakeCheck.report() }
        let bridge = await MainActor.run { CLIBridge() }
        let snapshot = await CapabilityService.probe(executor: DefaultCLIExecutor(bridge: bridge))
        if json {
            let commands = snapshot.availability.mapValues { $0 == .available ? "available" : "blocked" }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(CapabilityJSON(version: snapshot.version, commands: commands))
            print(String(decoding: data, as: UTF8.self))
        } else {
            print("jamf-cli " + (snapshot.version ?? "(not installed)"))
            for cmd in CapabilityService.trackedCommands {
                let state = snapshot.availability[cmd] == .available ? "available" : "blocked"
                print("  \(cmd.padding(toLength: 34, withPad: " ", startingAt: 0)) \(state)")
            }
        }
    }
}

/// `capabilities --json` payload — keeps serialization out of the model so the
/// CLI shape can evolve without touching `CLICapabilitySnapshot`.
private struct CapabilityJSON: Encodable {
    let version: String?
    let commands: [String: String]
}

struct DiagnosticBundleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "diagnostic-bundle",
        abstract: "Build a redacted diagnostic bundle for a profile.",
        discussion: "Writes the zip under ~/Library/Logs/JamfReports/diagnostics/<profile> "
            + "and prints its path. " + readNote
    )
    /// English, as all CLI output.
    private static let readNote = "The zip can still name Macs, internal hosts, files and other "
        + "things in your organization. Read it before you post it."
    @Option(help: "Workspace profile slug.") var profile: String

    func run() async throws {
        CLIRun.requireValidProfile(profile)
        let (url, listed) = try LogRedactor.noticingGaps {
            try DiagnosticBundleService.generate(profile: profile)
        }
        // The path alone on stdout, for scripts.
        print(url.path)
        FileHandle.standardError.write(Data((Self.readNote + "\n").utf8))
        if !listed {
            let warning = "warning: \(LogRedactor.gapCause), so some names may not be hidden.\n"
            FileHandle.standardError.write(Data(warning.utf8))
        }
    }
}

struct Device: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Look up one device by serial number or id. "
            + "Refuses a profile of another product.")
    @Option(help: "Workspace profile slug.") var profile: String
    @Option(help: "Device serial number or id.") var id: String

    /// No onLine: `CLIRun.fail` is the one place the text is printed. A config.yaml that does not
    /// decode cannot say which product this is, as for `collect` and `backup` (D10): the Pro
    /// gate's own read would take it for Jamf Pro on its own profile. It ends with the same
    /// pointer to `check` as theirs.
    static func refusal(profile: String) async -> String? {
        do { _ = try routingConfig(profile: profile) } catch {
            return CLIRun.undecodableConfigRefusal(error, profile: profile)
        }
        return await CLIBridge.refusesProCommand(
            profile: profile, operation: "Device lookup", onLine: nil)
    }

    func run() async throws {
        CLIRun.requireValidProfile(profile)
        if let refusal = await Self.refusal(profile: profile) { CLIRun.fail(refusal) }
        let bridge = await MainActor.run { CLIBridge() }
        guard let result = await bridge.deviceDetailWithProvenance(
            profile: profile, deviceID: id, onLine: CLIRun.printLogLine) else {
            CLIRun.fail("device lookup failed for '\(id)' (auth, or device not found)", code: 1)
        }
        if result.fromCache {
            CLIRun.write(
                "warning: live lookup failed — returned last-known-good cache\n",
                to: .standardError)
        }
        CLIRun.write(String(decoding: result.data, as: UTF8.self) + "\n", to: .standardOutput)
    }
}

struct SchoolCheck: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "school-check",
        abstract: "Validate a Jamf School workspace. Refuses a profile that is not one."
    )
    @Option(help: "Workspace profile slug.") var profile: String

    func run() async throws {
        CheckMasker.requireValidProfile(profile)
        Foundation.exit(runSchoolCheck(profile: profile))
    }
}
