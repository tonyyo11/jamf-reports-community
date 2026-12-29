import ArgumentParser
import Foundation

/// Load `profile`'s config for `CollectRouter`'s product-type routing. A missing workspace or
/// config.yaml is nil (a first collect creates it); a file that exists and does not decode
/// throws, because nil routes as Jamf Pro and would collect a School profile as the wrong product.
func routingConfig(profile: String) throws -> ReportConfig? {
    guard let url = ProfileService.workspaceURL(for: profile)?
        .appendingPathComponent("config.yaml")
    else { return nil }
    return try ConfigLoader.loadIfPresent(from: url)
}

struct Generate: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Generate an xlsx workbook for a profile.",
        discussion: "With html.with_workbook: true in the profile's config.yaml, the HTML "
            + "report is written beside the workbook, with the same name and a .html extension. "
            + "--csv-folder (or output.csv_folder: true) also writes one CSV per workbook tab "
            + "into a folder named like the workbook with _csv added. "
            + "A Jamf School workspace writes the School workbook and ignores --template.")
    @Option(help: "Workspace profile slug.") var profile: String
    @Option(help: "Output .xlsx path (default: the workspace's Generated Reports dir).") var output: String?
    @Option(help: "Report template id (default: full-instance).") var template: String?
    @Flag(help: ArgumentHelp(
        "Also write one CSV per workbook tab into a folder beside the workbook. The run exits 7 "
            + "(partial) when that folder cannot be written."))
    var csvFolder = false

    func run() async throws {
        CLIRun.requireValidProfile(profile)
        if let output { CLIRun.requireSafeOutput(output) }
        let resolved = try CLIRun.resolveTemplate(template)
        let (config, dataDir) = try CLIRun.loadProfile(profile)
        let outcome = try await CLIRun.exclusively(profile: profile) {
            try await write(config: config, dataDir: dataDir, template: resolved)
        }
        // After the lock is given back: `finish` can end the process. Sheet failures are
        // partial (exit 7), and so are an HTML beside the workbook without a source it could not
        // read and a `--csv-folder` that was not written: the workbook is still written and its
        // path printed.
        try CLIRun.finish(
            outcome, partial: Self.partialLine(profile: profile),
            failed: "report for '\(profile)' failed")
    }

    /// True of every way a run ends partial; the lines above it say what is missing.
    static func partialLine(profile: String) -> String {
        "report for '\(profile)' is incomplete; the lines above say what is missing (workbook "
            + "still written)"
    }

    /// Returns the run's outcome. Internal for tests, which reach it without the tick lock.
    func write(
        config: ReportConfig, dataDir: URL, template resolved: any ReportTemplate
    ) async throws -> RunOutcome {
        try await AttentionLog.recording(profile: profile) {
            try await writeRecording(config: config, dataDir: dataDir, template: resolved)
        }
    }

    private func writeRecording(
        config: ReportConfig, dataDir: URL, template resolved: any ReportTemplate
    ) async throws -> RunOutcome {
        let engine = ReportEngine(
            config: config, dataDir: dataDir, workspace: try WorkspaceID(validating: profile))
        // A School workspace writes the School workbook whatever the template: the Pro
        // engine would skip every sheet.
        let isSchool = ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool
        // Trust signals (Run History record + webhook digest) — best-effort,
        // additive, and mode-consistent with a scheduled jamf-cli-only run.
        // generate does not collect, so it never evaluates metric alerts.
        let signals = CLIRunSignals.begin(profile: profile, kind: .generate, config: config)
        signals.bindAttention()
        let outputURL = try output.map { URL(fileURLWithPath: $0) }
            ?? engine.resolveOutputURL(
                stem: ExportNaming.reportKind(
                    for: .xlsx, schoolMode: isSchool, prefix: config.filePrefix),
                onLine: signals.teeing(CLIRun.printLogLine))
        do {
            let onLine = signals.teeing(CLIRun.printLogLine)
            let generated: GeneratedReport
            if isSchool {
                generated = try await ReportEngine.schoolGenerateReport(
                    config: config, dataDir: dataDir, outputURL: outputURL,
                    workspace: try WorkspaceID(validating: profile), csvFolder: csvFolder,
                    now: signals.startedAt, onLine: onLine)
            } else {
                generated = try await engine.generateReport(
                    outputURL: outputURL, template: resolved, csvFolder: csvFolder,
                    now: signals.startedAt, onLine: onLine)
            }
            let failures = generated.failures
            // html.with_workbook, then the run manifest over everything written. Before the
            // path below, which stays the last line of stdout for a script that reads it. There
            // is no School HTML report.
            var html: (url: URL?, unreadSources: [UnreadSource]) = (nil, [])
            if !isSchool {
                html = await engine.writeHTMLWithWorkbook(
                    besideWorkbook: outputURL, template: resolved, now: signals.startedAt,
                    onLine: onLine)
            }
            await ReportEngine.sealRun(
                artifacts: [outputURL, html.url, generated.csvFolder].compactMap { $0 },
                config: config, profile: profile, onLine: onLine)
            // The workbook is written even when some sheets error, so always emit
            // the path (scripts can still find the artifact); the outcome flags partial.
            print(outputURL.path)
            if !failures.isEmpty {
                // Same marker text the scheduled path records (HeadlessRun.swift), so
                // RunHistoryService.isPartialRun recognizes a partially-failed
                // CLI generate the same way it does a scheduled one.
                signals.recorder?.record(partialRunMarker(sheetFailures: failures.count))
            }
            // Only when the flag asked: `output.csv_folder` alone keeps its `[warn]` line.
            let csvFolderMissing = csvFolder && generated.csvFolder == nil
            if csvFolderMissing {
                signals.recorder?.record("[partial] CSV folder not written — see lines above")
            }
            return await signals.finishSuccess(
                artifact: outputURL, sheetFailures: failures.count,
                unreadSources: html.unreadSources, csvFolderMissing: csvFolderMissing)
        } catch {
            await signals.finishFailure(error)
            throw error
        }
    }
}

struct Collect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Collect jamf-cli snapshots for a profile. A Jamf School workspace collects "
            + "School data and a Protect-enabled Jamf Pro one also collects Protect; a profile "
            + "of another product is refused.")
    @Option(help: "Workspace profile slug.") var profile: String
    @Option(help: "Comma-separated collection tiers (refresh,inventory,scan). Default: all.") var tiers: String?
    @Flag(help: ArgumentHelp(
        "Collect even if the profile was collected today, and fetch every source whether or "
            + "not it is due (Jamf Pro and Jamf School alike).")) var force = false

    static func refusal(profile: String, config: ReportConfig?) -> String? {
        CollectRouter.runRefusal(profile: profile, operation: "Collect", config: config)
    }

    /// The check `run()` makes before the workspace exists: a School login nobody has collected
    /// passes, and `refusal` asks again once its config.yaml is written. A record of the shared
    /// settings that cannot be read is said and listed here: the run's own log never opens.
    static func refusalBeforeWorkspace(profile: String, config: ReportConfig?) -> String? {
        guard let refusal = CollectRouter.runRefusal(
            profile: profile, operation: "Collect", config: config, beforeWorkspaceSetup: true)
        else { return nil }
        CollectRouter.sayUnreadablePin(ofRefused: profile, config: config)
        return refusal
    }

    func run() async throws {
        CLIRun.requireValidProfile(profile)
        let config = CLIRun.routingConfigOrFail(profile: profile)
        // Before the run record, the signals and the tick lock: nothing is created for a
        // profile that belongs to another product. A School login nobody has collected has no
        // config.yaml yet, so it passes here and `prepared` below writes its School config.
        if let refusal = Self.refusalBeforeWorkspace(profile: profile, config: config) {
            CLIRun.fail(refusal)
        }
        let tiers = try CLIRun.parseTiers(tiers)
        let (stop, outcome) = try await CLIRun.exclusively(profile: profile) {
            () -> (String?, RunOutcome) in
            // The same seam the GUI's collect creates a new profile's workspace through. Its
            // config.yaml decides the route, so it is read again afterwards: a first collect
            // of a School profile would otherwise route as Jamf Pro (D9).
            let created: ReportConfig?
            do { created = try await Self.prepared(profile: profile) } catch let error
                as UndecodableConfig { return (error.description, .failed) }
            if let refusal = Self.refusal(profile: profile, config: created) {
                return (refusal, .skipped)
            }
            return (nil, try await Self.perform(
                profile: profile, tiers: tiers, force: force, config: created))
        }
        // After the lock is given back: `fail` and `finish` can end the process. A refusal and
        // an undecodable config exit 1 (a thrown `ValidationError` would exit 64 with usage).
        if let stop { CLIRun.fail(stop) }
        try CLIRun.finish(
            outcome,
            partial: "collect for '\(profile)' is incomplete; the lines above say which sources "
                + "did not land",
            failed: "collect for '\(profile)' failed: \(ReportEngine.noSourceLandedReason)")
    }

    /// Creates the workspace on first use, then reads the routing config the route follows.
    static func prepared(profile: String) async throws -> ReportConfig? {
        let bridge = await MainActor.run { CLIBridge() }
        // `CollectRouter.run` says a linked folder.
        try await bridge.ensureWorkspace(
            profile: profile, announcingLink: false, onLine: CLIRun.printLogLine)
        do { return try routingConfig(profile: profile) } catch {
            throw UndecodableConfig(
                description: CLIRun.undecodableConfigRefusal(error, profile: profile))
        }
    }

    /// The workspace's config.yaml exists and does not decode; `run()` fails it with exit 1.
    struct UndecodableConfig: Error, CustomStringConvertible { let description: String }

    /// The collect itself, in a Needs attention scope of its own, returning its outcome.
    /// `proCollect` is the test seam.
    @discardableResult
    static func perform(
        profile: String, tiers: Set<CollectionTier>, force: Bool, config: ReportConfig?,
        proCollect: CollectRouter.ProCollect? = nil
    ) async throws -> RunOutcome {
        try await AttentionLog.recording(profile: profile) {
            // Trust signals — a CLI collect records to Run History, evaluates metric alerts,
            // and posts the notify digest exactly like a snapshot-only scheduled run. The
            // outcome `finishSuccess` decides is the command's exit code.
            let signals = CLIRunSignals.begin(profile: profile, kind: .collect, config: config)
            signals.bindAttention()
            do {
                // Route through CollectRouter — not ReportEngine.collect directly —
                // so a Jamf School profile collects via schoolCollect and a
                // Protect-enabled Pro profile also runs protectCollect, matching
                // every other production collect entry point.
                try await CollectRouter.run(
                    workspace: try WorkspaceID(validating: profile),
                    tiers: tiers,
                    force: force,
                    config: config,
                    workspacePaths: WorkspacePaths.self,
                    now: signals.startedAt,
                    proCollect: proCollect,
                    onLine: signals.teeing(CLIRun.printLogLine)
                )
                let outcome = await signals.finishSuccess()
                if outcome == .ok || outcome == .skipped {
                    print("[ok] collect complete for \(profile)")
                }
                return outcome
            } catch {
                await signals.finishFailure(error)
                throw error
            }
        }
    }
}

struct Html: AsyncParsableCommand {
    static let configuration =
        CommandConfiguration(
            abstract: "Generate the self-contained HTML report for a profile. Refuses a Jamf "
                + "School workspace, which has no HTML report.")
    @Option(help: "Workspace profile slug.") var profile: String
    @Option(help: "Output .html path (default: the workspace's Generated Reports dir).") var output: String?

    static func refusal(config: ReportConfig, profile: String) -> String? {
        guard ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool
        else { return nil }
        return "'\(profile)' is a Jamf School workspace, which has no HTML report; "
            + "use `\(JamfReportsCLI.startedName) generate` for the School workbook"
    }

    func run() async throws {
        CLIRun.requireValidProfile(profile)
        if let output { CLIRun.requireSafeOutput(output) }
        let (config, dataDir) = try CLIRun.loadProfile(profile)
        if let refusal = Self.refusal(config: config, profile: profile) { CLIRun.fail(refusal) }
        // Reuse the xlsx naming convention (timestamp + profile attribution),
        // swapping the extension — there's no HTML-specific path resolver.
        let defaultURL = try ReportEngine(
            config: config, dataDir: dataDir, workspace: try WorkspaceID(validating: profile))
            .resolveOutputURL(stem: ExportNaming.reportKind(
                for: .html, schoolMode: false, prefix: config.filePrefix),
                              onLine: output == nil ? CLIRun.printLogLine : nil)
            .deletingPathExtension().appendingPathExtension("html")
        let outputURL = output.map { URL(fileURLWithPath: $0) } ?? defaultURL
        let outcome = try await CLIRun.exclusively(profile: profile) {
            try await AttentionLog.recording(profile: profile) {
                try await Self.write(
                    config: config, dataDir: dataDir, outputURL: outputURL, profile: profile)
            }
        }
        print(outputURL.path)
        try CLIRun.finish(
            outcome, partial: "report for '\(profile)' is incomplete; the lines above say why",
            failed: "report for '\(profile)' failed")
    }

    /// The report in a Run History record of its own, returning its outcome. The HTML file is
    /// the artifact, so a stood-down run is the only one that posts no success card.
    static func write(
        config: ReportConfig, dataDir: URL, outputURL: URL, profile: String
    ) async throws -> RunOutcome {
        let signals = CLIRunSignals.begin(profile: profile, kind: .html, config: config)
        signals.bindAttention()
        let onLine = signals.teeing(CLIRun.printLogLine)
        do {
            let unread = try await ReportEngine.generateHTML(
                config: config, dataDir: dataDir, outputURL: outputURL,
                workspace: try WorkspaceID(validating: profile), onLine: onLine).unreadSources
            await ReportEngine.sealRun(
                artifacts: [outputURL], config: config, profile: profile, onLine: onLine)
            if !unread.isEmpty {
                // Run History reads a `[partial]` line as a partial run; the engine's `[warn]`
                // line above names the sources. Recorder-only, as the generate marker is.
                signals.recorder?.record(
                    "[partial] HTML report written without \(unread.count) unread source(s)"
                    + " — see lines above")
            }
            return await signals.finishSuccess(artifact: outputURL, unreadSources: unread)
        } catch {
            await signals.finishFailure(error)
            throw error
        }
    }
}
