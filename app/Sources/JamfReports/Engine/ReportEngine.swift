import Foundation
import CoreGraphics
import CryptoKit
import Synchronization

// MARK: - ReportEngine

/// Top-level orchestrator replacing the Python `cmd_generate`, `cmd_collect`,
/// `cmd_html`, `cmd_inventory_csv`, and school command functions.
///
/// Coordinates `CoreDashboard` (jamf-cli JSON sheets), `EASheets` (custom EA tabs from collected
/// results), chart rendering, and OOXML writing. Writes the final `.xlsx` atomically.
///
/// Usage:
/// ```swift
/// let engine = ReportEngine(config: config, dataDir: workspaceDataURL)
/// try await engine.generate(outputURL: reportURL)
/// ```
struct ReportEngine: Sendable {

    let config: ReportConfig
    /// Directory containing cached jamf-cli JSON snapshots (`jamf_cli.data_dir`).
    let dataDir: URL
    /// The workspace this run is for, from the caller (the one the user or schedule named). Every
    /// folder the run reads or writes is this workspace's, the pinned logo and HTML history file
    /// included; nothing in config.yaml names it, since a peer on a shared workspace can edit
    /// that file. An engine with none (tests, library use) resolves no workspace folder.
    var workspace: WorkspaceID? = nil
    /// The sources turned off for this run (`SharedConfigPin.collectSkip`); nil reads them for
    /// `workspace`. The daily summary treats them as absent, never as current.
    var turnedOffKinds: Set<String>? = nil
    /// The patch history this engine's workbook and the HTML beside it share (one read, one
    /// "now" per run).
    let patchHistoryShare = PatchHistoryShare()

    /// The sheet writers a run uses. A test swaps one for a writer that fails part-way, which no
    /// writer does on data a test can stage.
    var editPlan: @Sendable ([SheetWriter], Workbook) -> [SheetWriter] = { plan, _ in plan }
    typealias SheetWriter = (name: String, write: () throws -> Void)

    /// The trend-chart tab, the one tab no sheet plan writes.
    static let chartsSheetName = "Charts"

    // MARK: - Public API: generate

    /// Generate an `.xlsx` report and write it atomically to `outputURL`.
    ///
    /// - Parameters:
    ///   - outputURL: Destination path for the `.xlsx` file.
    ///                Parent directory is created if absent.
    ///   - template: The `ReportTemplate` that controls which sheets are included and
    ///               in what order. Defaults to `ExecutiveTemplate()` — preserving the
    ///               legacy behavior for callers that do not supply a template.
    ///   - aiNarrative: Optional AI executive narrative (F3). GUI-generate flows pass
    ///                  a pre-generated paragraph; headless callers (scheduled runs,
    ///                  included CLI) leave the default nil and no AI block is written.
    ///   - csvFolder: Also write the workbook's tabs as a folder of CSVs beside it, as
    ///                `output.csv_folder` does for every run.
    ///   - locateJamfCLI: Finds the jamf-cli whose version the Cover sheet records; tests
    ///                    pass `{ nil }` so no jamf-cli runs.
    ///   - now: The run's start. The trend summary is dated by it, so a run whose `collect`
    ///          dated the day's summary at its start does not add a second one past midnight.
    ///   - onLine: Optional streaming log callback. Post-generate side-effect warnings
    ///             (archive rotation, summary JSON) are routed here when
    ///             provided, so callers with a live log view (e.g. GenerateSheet) see them.
    /// - Returns: A list of `SheetFailure` entries for sheets that encountered unexpected
    ///            errors. An empty list means all sheets that had data were written cleanly.
    ///            Sheets that threw `SheetSkippable` (absent cached data) are not included.
    @discardableResult
    func generate(
        outputURL: URL,
        template: any ReportTemplate = FullInstanceTemplate(),
        aiNarrative: String? = nil,
        csvFolder: Bool = false,
        locateJamfCLI: @Sendable () -> URL? = { ExecutableLocator.locate("jamf-cli") },
        now: Date = Date(),
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) async throws -> [SheetFailure] {
        try await generateReport(
            outputURL: outputURL, template: template, aiNarrative: aiNarrative,
            csvFolder: csvFolder, locateJamfCLI: locateJamfCLI, now: now, onLine: onLine
        ).failures
    }

    /// `generate`, also naming the CSV folder it wrote (nil when none), so a scheduled run can
    /// record it.
    func generateReport(
        outputURL: URL,
        template: any ReportTemplate = FullInstanceTemplate(),
        aiNarrative: String? = nil,
        csvFolder: Bool = false,
        locateJamfCLI: @Sendable () -> URL? = { ExecutableLocator.locate("jamf-cli") },
        now: Date = Date(),
        clock: @Sendable () -> Date = { Date() },
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) async throws -> GeneratedReport {
        // When the report began: the latest day its device ages can count to. A scheduled run's
        // `now` is its start, before the collect saved the files.
        let run = clock()
        // A share a caller already bound (one generateAll across formats) is the run's.
        let share = PatchVelocityBuilder.runShare ?? patchHistoryShare
        share.adopt(now: now)
        // The workspace's own `charts.palette`, not the screen's active workspace.
        return try await ChartPalette.$reportColourSet.withValue(config.chartColourSet) {
            try await PatchVelocityBuilder.$runShare.withValue(share) {
                try await generateReportBody(
                    outputURL: outputURL, template: template, aiNarrative: aiNarrative,
                    csvFolder: csvFolder, locateJamfCLI: locateJamfCLI, now: now, run: run,
                    onLine: onLine)
            }
        }
    }

    private func generateReportBody(
        outputURL: URL,
        template: any ReportTemplate,
        aiNarrative: String?,
        csvFolder: Bool,
        locateJamfCLI: @Sendable () -> URL?,
        now: Date,
        run: Date,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) async throws -> GeneratedReport {
        let workspaceName = workspace?.name ?? ""
        // Read-only: a report never writes the pin. A workspace this Mac has not accepted as
        // Protect-only keeps the full workbook.
        let protectOnly = EnvironmentProfiles.showsProtectOnlyReport(
            config: config, workspace: workspaceName)
        if let note = EnvironmentProfiles.reportRefusalNote(
            config: config, workspace: workspaceName) {
            onLine?(.init(timestamp: Date(), level: .warn, text: note))
        }

        // PR-10 / threat-model T-11: strict-mode pre-flight. Abort before any
        // sheet writes if the workspace has tampered or corrupt-manifest
        // snapshots. Catching per-sheet inside writeSelected wouldn't abort
        // the run — SheetSkippable would just skip the offending sheet.
        try Self.preflightStrictManifestCheck(config: config, dataDir: dataDir)

        let accent = (config.branding ?? BrandingConfig()).sanitizedAccentColor
        let workbook = Workbook(accentColor: accent, percentFormat: config.percentFormat)
        // Read from the collect's verdict, never re-derived: this run may be hours later.
        workbook.siteScopeNote = protectOnly
            ? nil : SiteScope.persisted(dataDir: dataDir).reportSentence

        // Capture provenance once per run — jamf-cli version + tenant URL are best-effort.
        let prov = await Provenance.current(
            profile: workspaceName,
            jamfCLIURL: locateJamfCLI(),
            dataDir: dataDir,
            readsTenantURL: !protectOnly
        )

        // CoreDashboard sheets (jamf-cli JSON)
        // Build the sheet registry from the dashboard's plan, then dispatch in
        // template order rather than plan order. Unknown SheetID values are skipped
        // with a warning — they are engine-team follow-ups, not fatal errors.
        BoundedFile.resetSizeRefusals()
        // A Protect-only workbook ignores the template, as the Jamf School one does: every tab a
        // template could name besides these reads Jamf Pro data. The Custom checklist's ticks
        // still pick among these.
        let sheetTemplate: any ReportTemplate = protectOnly
            ? CustomTemplate(includedSheets: CoreDashboard.protectOnlySheetIDs.filter {
                template.identifier != "custom" || template.includedSheets.contains($0)
            }) : template
        let chartsOn = config.charts?.isEnabled == true && !protectOnly
        let core = CoreDashboard(config: config, dataDir: dataDir, workbook: workbook,
                                 provenance: prov, aiNarrative: aiNarrative, onLine: onLine,
                                 optInKinds: SharedConfigPin.collectOptIn(
                                     configured: config.jamfCli?.collectOptIn,
                                     profile: workspaceName),
                                 includesPlatformAudit: AuditRows.includesPlatform(
                                     config: config, workspace: workspaceName),
                                 protectOnly: protectOnly, now: now, run: run)
        let registry = SheetRegistry(plan: editPlan(core.sheetPlan, workbook))
        for sheetID in sheetTemplate.includedSheets {
            AppLogger.report.debug("sheet \(sheetID.rawValue, privacy: .public)")
        }
        // The EA results are read first so `sheets.only` is judged against every tab this
        // workbook can have.
        let eaSheets = protectOnly ? nil : EASheets.load(
            config: config, workbook: workbook, dataDir: dataDir, now: now, onLine: onLine)
        let sheets = Self.sheetSettings(
            config, tabs: sheetTemplate.includedSheets.map(\.rawValue)
                + (eaSheets?.sheetPlan.map(\.name) ?? [])
                + (chartsOn ? [Self.chartsSheetName] : []),
            onLine: onLine)
        let (writtenCore, sheetFailures, unimplementedSheets) =
            registry.writeSelected(template: sheetTemplate, sheets: sheets, onLine: onLine)
        // Not a tab's verdict: a template with no tab that fails on the file still ends partial.
        let fileFailures = [
            core.damagedComputersFailure(alreadyNamed: sheetFailures),
            core.damagedProtectAgentsFailure(alreadyNamed: sheetFailures),
        ].compactMap { $0 }
        fileFailures.forEach { SheetRegistry.emit($0, onLine: onLine) }
        let coreFailures = sheetFailures + fileFailures
        for sheetID in unimplementedSheets {
            let msg = "[warn] template '\(template.identifier)': SheetID '\(sheetID.rawValue)' " +
                      "has no writer in CoreDashboard — skipped (engine follow-up required)"
            AppLogger.report.warning("\(msg, privacy: .private)")
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
            } else {
                print(msg)
            }
        }

        let eaWritten = eaSheets?.writeAll(sheets: sheets) ?? []

        // Chart sheet — render PNG charts from trend summaries and embed in workbook.
        // Standalone PNGs land next to the xlsx via ExportNaming conventions.
        // charts.save_png gates only the standalone files; embedding is governed
        // separately by embed_in_xlsx, so turning PNGs off still leaves charts in
        // the workbook. Defaults to true: the key was declared but unread before
        // 2.7.0, so PNGs always appeared, and absent config must keep doing that.
        // A Charts tab the lists drop is still rendered when its PNGs are saved.
        let savePNGs = config.charts?.savePng ?? true
        if chartsOn, savePNGs || sheets.keeps(Self.chartsSheetName),
           let summariesDir = resolvedSummariesDir(profile: workspaceName, onLine: onLine) {
            // The PNGs are written before the workbook creates its folder.
            let pngDir = savePNGs ? outputURL.deletingLastPathComponent() : nil
            if let pngDir { createPNGFolder(pngDir) }
            renderChartSheet(workbook: workbook, summariesDir: summariesDir,
                             pngOutputDir: pngDir, profile: workspaceName)
        }
        // After the chart block: it reads snapshots too, and what it refuses is said.
        Self.reportSizeRefusals(artifact: "tabs", onLine: onLine)
        // Nothing to write: no jamf-cli sheet had data, no EA tab, and no Charts tab that stays.
        // The Cover, Compliance Posture, Patch Velocity and OS Currency are written with no data
        // too, so a run where nothing was ever collected is asked for by the folder.
        // A sheet that failed had data, so that run is not told to collect: `arrange` below ends it
        // with the sheets by name. A damaged computers file no sheet asked for is no data: this
        // error names it.
        // A Protect-only workspace keeps its old Jamf Pro folders, which none of its tabs read.
        let nothing = Self.nothingCollected(
            in: dataDir, of: protectOnly ? DataFreshnessHealth.protectKinds : nil)
        if writtenCore.isEmpty || nothing,
           sheetFailures.isEmpty, eaWritten.isEmpty,
           workbook.sheet(named: Self.chartsSheetName) == nil
            || !sheets.keeps(Self.chartsSheetName) {
            let refused = BoundedFile.refusalSummary
            // The ticked tabs hold none of what was collected: "run collect" would be wrong.
            if protectOnly, template.identifier == "custom", refused == nil, !nothing {
                throw ReportEngineError.noTabs
            }
            throw ReportEngineError.noCachedData(dataDir, refused: refused)
        }

        // The tabs of every writer above, the Charts tab included, as one list.
        try workbook.arrange(by: sheets, leavingOut: coreFailures)
        // No writer picked had anything to write, and a workbook with no tabs does not open. A
        // file that could not be read is the reason before an empty list is.
        guard workbook.firstSheet != nil else {
            throw BoundedFile.refusalSummary.map {
                ReportEngineError.noCachedData(dataDir, refused: $0)
            } ?? ReportEngineError.noTabs
        }
        CoreDashboard.writeCoverManifest(in: workbook, extra: Dictionary(
            (config.customEas ?? []).map { ($0.name, "Custom extension attribute: \($0.column)") },
            uniquingKeysWith: { first, _ in first }))
        workbook.noteLeftOut(coreFailures)
        if let logo = ReportLogo.load(from: config, profile: workspaceName) {
            workbook.firstSheet?.insertLogo(data: logo, filename: "logo.png")
        }
        try workbook.write(to: outputURL)
        let csvFolderURL = Self.writeCSVFolder(
            of: workbook, besideWorkbook: outputURL, requested: csvFolder, config: config,
            onLine: onLine)

        finishWorkbook(at: outputURL, templateID: template.identifier,
                       profile: workspaceName, provenance: prov, day: now, run: run, onLine: onLine)

        return GeneratedReport(failures: coreFailures, csvFolder: csvFolderURL)
    }

    /// Whether no source ever landed in `dataDir`: it is absent, or its folders hold nothing. The
    /// app's own state and the public OS feeds are not data of this server. A folder that cannot
    /// be listed, and a link or a file at a source's name, is not "nothing": the tabs say why
    /// they could not read it.
    static func nothingCollected(in dataDir: URL, of kinds: [String]? = nil) -> Bool {
        guard let entries = FileManager.snapshotFolderEntries(
            in: dataDir.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)
        else { return !ConfigLoader.isPresent(dataDir) }
        return entries.allSatisfy { entry in
            let name = entry.lastPathComponent
            if SnapshotRetentionService.nonSnapshotSubdirs.contains(name) || name.hasPrefix("_") {
                return true
            }
            // A kind's file may sit beside the folders (`<kind>_<stamp>.json`); readers take it.
            if let kinds, !kinds.contains(where: {
                name == $0 || (name.hasPrefix($0 + "_") && entry.pathExtension.lowercased() == "json")
            }) { return true }
            return FileManager.snapshotFolderEntries(
                in: entry, includingPropertiesForKeys: nil)?.isEmpty == true
        }
    }

    /// This engine's workspace folder; nil for an engine with none (tests).
    private var workspaceFolder: URL? { workspace.map { WorkspacePaths.workspaceURL(for: $0) } }

    /// Best effort, like the PNG writes: a folder that cannot be made is logged, not fatal.
    private func createPNGFolder(_ folder: URL) {
        do {
            try WorkspacePaths.createFolder(folder, inside: workspaceFolder)
        } catch {
            AppLogger.report.warning("""
                generate: could not create \(folder.path, privacy: .private) for chart PNGs: \
                \(error.englishDescription, privacy: .private)
                """)
        }
    }

    /// `config.sheets` for a workbook that can hold `tabs`. An `only` list that names none of
    /// them is ignored, with one `[warn]` line, so a typo can never leave a workbook empty.
    static func sheetSettings(
        _ config: ReportConfig, tabs: [String],
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> SheetsConfig {
        let settings = config.sheets ?? SheetsConfig()
        guard let only = settings.only, !only.isEmpty else { return settings }
        let names = Set(tabs.map { $0.lowercased() })
        guard !only.contains(where: { names.contains($0.lowercased()) }) else { return settings }
        let typed = only.prefix(5).map { "\"\(ConfigSchema.displayText($0))\"" }
            .joined(separator: ", ") + (only.count > 5 ? ", and \(only.count - 5) more" : "")
        let msg = "[warn] sheets.only names no tab of this workbook (\(typed)), so the app "
            + "ignores it."
        AppLogger.report.warning("\(msg, privacy: .private)")
        onLine?(.init(timestamp: Date(), level: .warn, text: msg))
        return SheetsConfig(only: nil, skip: settings.skip, order: settings.order)
    }

    /// What follows a written workbook: the manifest, the sha256 sidecar, run rotation and the
    /// trend summary.
    private func finishWorkbook(
        at outputURL: URL, templateID: String, profile: String,
        provenance prov: Provenance, day: Date, run: Date,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        // Write a SHA-256 manifest alongside the artifact for federal compliance.
        // One pass over the file feeds the manifest, the sidecar and the log line.
        let hash = BoundedFile.sha256Hex(outputURL)
        writeManifest(for: outputURL, profile: profile, template: templateID, hash: hash)

        // T-13 integrity envelope: write `<basename>.xlsx.sha256` sidecar in
        // `shasum -a 256` output format. The hash is also surfaced to the UI
        // via the log stream so GenerateSheet can show it in the toast.
        if let hash = Self.writeSHA256Sidecar(for: outputURL, hash: hash) {
            onLine?(Self.sha256LogLine(hash: hash, artifact: outputURL))
        }

        // Post-write: archive old runs, emit trend summary.
        rotateRuns(besides: outputURL, profile: profile, onLine: onLine)

        if let summariesDir = resolvedSummariesDir(profile: profile, onLine: onLine) {
            emitSummaryJSON(
                summariesDir: summariesDir, provenance: prov, day: day, run: run, onLine: onLine)
        }
    }

    // MARK: - Output rotation (mirrors Python _archive_old_output_runs)

    /// Applies `output.archive_enabled` and `keep_latest_runs` to the runs beside a new workbook.
    private func rotateRuns(
        besides outputURL: URL, profile: String,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        guard config.output?.isArchiveEnabled == true,
              let archiveDir = resolvedArchiveDir(profile: profile, onLine: onLine) else { return }
        archiveOldRuns(
            outputDir: outputURL.deletingLastPathComponent(),
            archiveDir: archiveDir,
            stem: stemFromURL(outputURL),
            keep: config.output?.resolvedKeepLatestRuns ?? 10,
            onLine: onLine
        )
    }

    /// True when `fileStem` is `stem` alone or `stem` plus one run timestamp, so in a shared
    /// output folder `report_acme` does not claim `report_acme-prod_…` or `report_acme_2_…`.
    static func isRun(named fileStem: String, of stem: String) -> Bool {
        guard fileStem.hasPrefix(stem) else { return false }
        let rest = fileStem.dropFirst(stem.count)
        let timestamp = #/
            _(?: \d{8}
               | \d{4}-\d{2}-\d{2}
                 (?: _\d{6} | T\d{6} | T\d{2}_\d{2}_\d{2} | T\d{2}-\d{2}-\d{2} )? )
            /#
        return rest.isEmpty || rest.wholeMatch(of: timestamp) != nil
    }

    /// Move older timestamped report files into `archiveDir`, keeping `keep` newest.
    ///
    /// Supports 6 date suffix patterns:
    ///   `YYYY-MM-DD`, `YYYYMMDD`, `YYYY-MM-DD_HHMMSS`,
    ///   `YYYY-MM-DDTHHMMSS`, `YYYY-MM-DDTHH_MM_SS`, `YYYY-MM-DDTHH-MM-SS`
    /// Falls back to file mtime when no date pattern is found.
    ///
    /// A run is a workbook: `keep` counts workbooks, and one that moves takes its companion HTML
    /// (the same name with `.html`, written by `html.with_workbook`), its CSV folder
    /// (`csvFolderURL`), their sidecars, and its run manifest and `.tsr` with it. An HTML
    /// report or CSV folder with no workbook of the same name beside it is never moved.
    ///
    /// - Parameter onLine: When provided, warnings are emitted here instead of (only) via
    ///   `print`, so live log views (e.g. GenerateSheet) display side-effect failures.
    func archiveOldRuns(
        outputDir: URL,
        archiveDir: URL,
        stem: String,
        keep: Int,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: outputDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        // Runs written under another `output.file_prefix`, or before 2.12 with none, count
        // toward `keep` too, or they would never leave.
        let target = ExportNaming.reportNameParts(stem)?.key ?? stem
        let candidates = files.filter { file in
            let name = file.deletingPathExtension().lastPathComponent
            return file.pathExtension == "xlsx"
                && Self.isRun(named: ExportNaming.reportNameParts(name)?.key ?? name, of: target)
        }

        let sorted = candidates.sorted {
            dateFromFilename($0, fm: fm) > dateFromFilename($1, fm: fm)
        }

        guard sorted.count > keep else { return }

        // Moving a file into its own folder deletes it: the archive's copy is the file.
        guard !Self.isSameFolder(archiveDir, outputDir) else {
            let msg = "[warn] output.archive_dir is the output folder, so no report is "
                + "archived. Set archive_dir to another folder, or leave it empty."
            AppLogger.report.warning("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            return
        }

        do {
            try WorkspacePaths.createFolder(archiveDir, inside: workspaceFolder)
        } catch {
            let msg = "[warn] Could not create archive dir \(archiveDir.lastPathComponent): "
                + error.englishDescription
            AppLogger.report.warning("\(msg, privacy: .private)")
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
            } else {
                print(msg)
            }
            return
        }

        for file in sorted.dropFirst(keep) {
            // The workbook's companion HTML (`html.with_workbook`) and CSV folder are part of its
            // run, as is every file its run manifest lists (a Generate run's HTML, PDF and CSV
            // formats). A `.html` with no workbook or manifest naming it, such as
            // `jamf-reports html` output, is not a run of this stem and is left where it is.
            let manifest = RunManifest.manifestURL(for: file)
            let own = [file, Self.htmlURL(besideWorkbook: file),
                       Self.csvFolderURL(besideWorkbook: file)]
            // What only the peer-writable manifest names never replaces an archive entry.
            let listed = RunManifest.listedFiles(manifestAt: manifest, besideWorkbook: file)
                .filter { !own.contains($0) }
            let run = (own + listed).filter { fm.fileExists(atPath: $0.path) }
            var everyFileMoved = true
            for artifact in run {
                // Skip sidecars when the move failed: sidecars without their report in the
                // archive are uninformative.
                guard Self.moveToArchive(
                    artifact, archiveDir: archiveDir, replacing: !listed.contains(artifact),
                    onLine: onLine) else {
                    everyFileMoved = false
                    continue
                }
                // Sibling sidecar files (sha256 + manifest.txt) move with their report so
                // they don't accumulate as orphans in the reports root. Failures are
                // best-effort: warn and continue rather than block rotation.
                for ext in ["sha256", "manifest.txt"] {
                    let sidecar = artifact.appendingPathExtension(ext)
                    guard fm.fileExists(atPath: sidecar.path) else { continue }
                    Self.moveToArchive(
                        sidecar, archiveDir: archiveDir, label: "sidecar ",
                        replacing: !listed.contains(artifact), onLine: onLine)
                }
            }
            // The run manifest and its timestamp follow their run, whole; they are never runs.
            let records = [manifest, RunManifest.timestampURL(for: file)]
                .filter { fm.fileExists(atPath: $0.path) }
            guard !records.isEmpty else { continue }
            guard everyFileMoved else {
                let msg = "[warn] Run manifest \(manifest.lastPathComponent) left in the report "
                    + "folder: not every file of its run could be archived."
                AppLogger.report.warning("\(msg, privacy: .private)")
                onLine?(.init(timestamp: Date(), level: .warn, text: msg))
                continue
            }
            for record in records {
                Self.moveToArchive(
                    record, archiveDir: archiveDir, label: "sidecar ", onLine: onLine)
            }
        }
    }

    /// True when both URLs are one existing folder (same device and inode), so a differently
    /// cased spelling matches on APFS and two folders differing only in case stay apart on a
    /// case-sensitive volume. A folder that is not there yet is no one's folder.
    static func isSameFolder(_ lhs: URL, _ rhs: URL) -> Bool {
        var a = stat(), b = stat()
        guard stat(lhs.path, &a) == 0, stat(rhs.path, &b) == 0 else { return false }
        return a.st_dev == b.st_dev && a.st_ino == b.st_ino
    }

    private static func isSameFile(_ lhs: URL, _ rhs: URL) -> Bool {
        isSameFolder(lhs.deletingLastPathComponent(), rhs.deletingLastPathComponent())
            && lhs.lastPathComponent.caseInsensitiveCompare(rhs.lastPathComponent)
                == .orderedSame
    }

    /// Moves `file` into `archiveDir`, replacing a file of the same name there unless
    /// `replacing` is false, when an existing entry (a link included) stops the move. A failure
    /// is a `[warn]` line, and the result is false.
    @discardableResult
    static func moveToArchive(
        _ file: URL, archiveDir: URL, label: String = "", replacing: Bool = true,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> Bool {
        let fm = FileManager.default
        let dest = archiveDir.appendingPathComponent(file.lastPathComponent)
        var held = stat()
        guard replacing || lstat(dest.path, &held) != 0 else {
            let msg = "[warn] Could not archive \(label)\(logName(file)): the archive "
                + "already holds an entry of that name, so both are left in place."
            AppLogger.report.warning("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            return false
        }
        guard !isSameFile(dest, file) else {
            let msg = "[warn] Could not archive \(label)\(logName(file)): the archive "
                + "folder is the folder it is in."
            AppLogger.report.warning("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            return false
        }
        do {
            if AtomicInstall.isRealFolder(file) || AtomicInstall.isRealFolder(dest) {
                try archiveFolder(file, as: dest, replacing: replacing, onLine: onLine)
                return true
            }
            guard replacing else {
                try fm.moveItem(at: file, to: dest)
                return true
            }
            if let left = try replaceArchived(file, at: dest) {
                let msg = "[warn] \(label)\(logName(file)) " + left
                AppLogger.report.warning("\(msg, privacy: .private)")
                onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            }
            return true
        } catch {
            // These two name a file or folder that is in the archive, not beside the report.
            let isThere = error is AtomicInstall.OnlyCopyKept
                || error is AtomicInstall.FolderNotInstalled
            let msg = "[warn] Could not archive \(label)\(logName(file)): "
                + (isThere ? "in the archive folder, " : "") + error.englishDescription
            AppLogger.report.warning("\(msg, privacy: .private)")
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
            } else if label.isEmpty {
                print(msg)
            }
            return false
        }
    }

    /// Puts the run's file `file` at `dest` in the archive, over a file there; a folder stops it.
    /// One rename. For an archive on another volume, a copy staged there takes the place, and the
    /// run's file goes last, only while the archive's reads the same. Returns what to say of a
    /// file that stays, nil once it has gone. `copy` is the test seam.
    static func replaceArchived(
        _ file: URL, at dest: URL,
        copy: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) throws -> String? {
        let files = FileManager.default
        let failure = AtomicInstall.moved(file, to: dest, by: AtomicInstall.renameOver)
        if failure == 0 { return nil }
        guard failure == EXDEV else {
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        let arriving = AtomicInstall.stagedURL(for: dest)
        do {
            try copy(file, arriving)
            try refuseCopy(arriving, beside: file)
            guard files.contentsEqual(atPath: file.path, andPath: arriving.path) else {
                throw Workbook.CSVFolderError.changedMeanwhile
            }
            try AtomicInstall.install(arriving, at: dest)
        } catch {
            AtomicInstall.discard(arriving, after: error)
            throw error
        }
        var why = "it could not be matched with its copy"
        if files.contentsEqual(atPath: file.path, andPath: dest.path) {
            if unlink(file.path) == 0 { return nil }
            why = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO).englishDescription
        }
        return AtomicInstall.hasGone(file) ? nil : inBothPlaces + why + compareBoth
    }

    /// Two mounts of one folder differ in device number. The copy `arriving` then lies beside
    /// `source`, and what is compared and removed next would be the only one.
    private static func refuseCopy(_ arriving: URL, beside source: URL) throws {
        let beside = source.deletingLastPathComponent()
            .appendingPathComponent(arriving.lastPathComponent)
        guard AtomicInstall.hasGone(beside) else { throw Workbook.CSVFolderError.archivedInPlace }
    }

    private static let inBothPlaces =
        "was copied to the archive and is still in the report folder: "
    private static let compareBoth =
        ". Compare it with its copy in the archive before you remove either."

    /// Moves the CSV folder `folder` into the archive as `dest`, by the rule for a run that
    /// replaces its folder when the archive has one of that name (`replacing` false: nothing that
    /// is there, or comes in meanwhile, is replaced). It is copied under a hidden name, swapped in,
    /// and removed from the report folder last: a move to another volume can stop with its files in
    /// either place, and until the end the report folder has them all. A folder that changes while
    /// it is copied is not archived. `copy` and `remove` are the test seams.
    static func archiveFolder(
        _ folder: URL, as dest: URL, replacing: Bool = true,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?,
        copy: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) },
        remove: (URL, [String]) throws -> Void = { try AtomicInstall.removeFolder($0, holding: $1) }
    ) throws {
        guard AtomicInstall.isRealFolder(folder) else { throw POSIXError(.ENOTDIR) }
        let arriving = AtomicInstall.stagedURL(for: dest, isDirectory: true)
        guard let before = contents(of: folder), !before.isEmpty else { throw POSIXError(.ENOENT) }
        let warn = { (text: String) in
            AppLogger.report.warning("\(text, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: text))
        }
        do {
            try copy(folder, arriving)
            try refuseCopy(arriving, beside: folder)
            letOwnerWrite(arriving)
            // Another Mac can write to the folder, or archive the same run and empty it.
            guard contents(of: folder) == before else {
                throw Workbook.CSVFolderError.changedMeanwhile
            }
            try installCopy(arriving, at: dest, replacing: replacing, onLine: onLine)
        } catch {
            // The sweep of staging names never looks in the archive.
            if let failure = AtomicInstall.discard(arriving) {
                warn("[warn] A copy of \(logName(dest)) may have been left in the archive folder, "
                    + "as the hidden folder \(logName(arriving)): it could not be removed or "
                    + "checked \(Localization.codes(of: failure as NSError))")
            }
            throw error
        }
        if let left = removeArchived(folder, holding: before, copiedTo: dest, remove) {
            warn("[warn] \(logName(folder)) " + left)
        }
    }

    /// Puts the finished copy `arriving` in the place of `dest`, by the rule above.
    private static func installCopy(
        _ arriving: URL, at dest: URL, replacing: Bool,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) throws {
        guard replacing else { return try AtomicInstall.installExclusive(arriving, at: dest) }
        let name = logName(dest)
        let lost = AtomicInstall.isRealFolder(dest)
            ? try Workbook.trashIfLosing(dest, to: arriving) : []
        if !lost.isEmpty { onLine?(Workbook.trashedLine(name, holding: lost)) }
        let kept = try AtomicInstall.installFolder(
            arriving, at: dest, unless: Workbook.reasonToKeep)
        if let kept { onLine?(Workbook.keptLine(name, as: kept, inArchive: true)) }
    }

    /// A copy has the mode of its original. macOS 15 renames no folder its owner may not write
    /// to, and on any macOS what is in one cannot be removed. Through one descriptor, so nothing
    /// put in its place is changed. Refused, as a share can, it is logged and the install decides.
    private static func letOwnerWrite(_ copy: URL) {
        let folder = open(copy.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        defer { if folder >= 0 { close(folder) } }
        var info = stat()
        if folder >= 0, fstat(folder, &info) == 0 {
            if info.st_mode & S_IWUSR != 0 { return }
            if fchmod(folder, info.st_mode & 0o7777 | S_IWUSR) == 0 { return }
        }
        let why = String(cString: strerror(errno))
        let text = "\(copy.lastPathComponent) could not be made writable: \(why)"
        AppLogger.report.warning("\(text, privacy: .private)")
    }

    /// Removes a run's CSV folder that the archive has as `dest`; nil once it is gone, else what
    /// to say of it. It is renamed first, to a name the staging sweep never matches, so a file
    /// another Mac writes to its place from then on is not in what is removed, and one written
    /// before is seen: only a folder that still is as it was copied (`holding`) goes.
    private static func removeArchived(
        _ folder: URL, holding copied: [String: [Int]], copiedTo dest: URL,
        _ remove: (URL, [String]) throws -> Void
    ) -> String? {
        let leaving = folder.deletingLastPathComponent().appendingPathComponent(
            "\(folder.lastPathComponent).recovered-\(Int(Date().timeIntervalSince1970))")
        do { try AtomicInstall.installExclusive(folder, at: leaving) } catch {
            return AtomicInstall.hasGone(folder) ? nil : inBothPlaces + error.englishDescription
        }
        var why = whyNotArchived(leaving, holding: copied, copiedTo: dest)
        if why == nil {
            do { try remove(leaving, Array(copied.keys)); return nil } catch {
                why = (error as? POSIXError)?.code == .ENOTEMPTY
                    ? "a file came in while it was removed" : error.englishDescription
            }
        }
        let reason = why ?? ""
        do { try AtomicInstall.installExclusive(leaving, at: folder) } catch {
            return "is in the report folder as \(logName(leaving)): \(reason). It could not be put "
                + "back under its name: \(error.englishDescription)" + compareBoth
        }
        return inBothPlaces + reason + compareBoth
    }

    /// Why the folder copied to `dest` may not go, for a log line; nil when it may. Each file is
    /// read again beside its copy: a tool can set the old time back on other bytes of that length.
    private static func whyNotArchived(
        _ folder: URL, holding copied: [String: [Int]], copiedTo dest: URL
    ) -> String? {
        guard let now = contents(of: folder) else { return "it could not be read" }
        guard now == copied else { return "it changed after it was copied" }
        if let why = Workbook.reasonToKeep(folder, against: dest) { return why }
        let isWhole = copied.keys.filter { $0 != ".DS_Store" }.allSatisfy {
            FileManager.default.contentsEqual(
                atPath: folder.appendingPathComponent($0).path,
                andPath: dest.appendingPathComponent($0).path)
        }
        return isWhole ? nil : "a file in it could not be matched with its copy"
    }

    /// Each entry of `folder` with what tells a file written again: its kind, size and
    /// modification time. Nil when the folder or an entry cannot be looked at.
    private static func contents(of folder: URL) -> [String: [Int]]? {
        guard let entries = RunManifest.entries(of: folder) else { return nil }
        var found: [String: [Int]] = [:]
        for entry in entries {
            var info = stat()
            guard lstat(entry.path, &info) == 0 else { return nil }
            found[entry.lastPathComponent] = [
                Int(info.st_mode & S_IFMT), Int(info.st_size),
                info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec
            ]
        }
        return found
    }

    /// A file's name for a log line. Another Mac can have chosen it, in the run manifest.
    private static func logName(_ url: URL) -> String {
        SecurityPolicyConfigLoader.stripped(url.lastPathComponent)
    }

    // MARK: - Summary JSON emission (mirrors Python _build_summary_from_bridge)

    /// Write `summary_YYYY-MM-DD.json` to `summariesDir` from cached jamf-cli snapshots.
    ///
    /// With a valid same-day file already on disk, a run that landed none of the digest's input
    /// sources leaves it untouched; one that landed at least one rebuilds it from the newest
    /// snapshots, keeping any value this run cannot measure (`freshSummaryIsBetter`,
    /// `DailySummary.filling`). compliancePct is the control-gap proxy (flagged via
    /// complianceIsProxy) when per-device security data exists, and the primary baseline's
    /// real pass share when `compliance.baselines` is configured.
    ///
    /// - Parameters:
    ///   - summariesDir: Directory to write the summary file into.
    ///   - provenance: Run provenance captured by the caller; embedded in the JSON output.
    ///   - onLine: When provided, warnings are emitted here in addition to `print`.
    ///   - day: The day the summary is dated. `collect` passes the day it started, so a run
    ///     that crosses midnight writes the day its guard checked, not the next one.
    ///   - run: The instant of this write, after the files it reads were saved: the latest day its
    ///     device ages can count to. Never `day`, which a collect takes before it saves anything.
    /// - Returns: What happened, so a caller can tell "today's point is on
    ///   disk" from "nothing was written, and here is why". Deliberately not a
    ///   bare Bool: the caller also has to know whether the `[partial]` marker
    ///   has already been emitted, or it double-reports the write failure.
    @discardableResult
    func emitSummaryJSON(
        summariesDir: URL,
        provenance: Provenance? = nil,
        liveKinds: Set<String>? = nil,
        day: Date,
        run: Date,
        changes: ScopedChanges? = nil,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) -> SummaryEmitOutcome {
        if let workspace, EnvironmentProfiles.showsProtectOnlyReport(
            config: config, workspace: workspace.name) {
            return .protectOnlyWorkspace
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: summariesDir, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            let msg = "[warn] Could not create summaries dir: \(error.englishDescription)"
            AppLogger.collect.warning("\(msg, privacy: .private)")
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
            } else {
                print(msg)
            }
            return .directoryUnavailable
        }

        let today = SummaryJSONParser.dateFormatter.string(from: day)
        let summaryFile = summariesDir.appendingPathComponent("summary_\(today).json")

        if fm.fileExists(atPath: summaryFile.path),
           let existingData = try? BoundedFile.read(
               summaryFile, limit: SummaryJSONParser.maxSummaryFileBytes, followSymlinks: false),
           let obj = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any],
           obj["date"] != nil, obj["totalDevices"] != nil, obj["source"] != nil {
            // Same-day summary is valid. A run that landed a source today rebuilds it from the
            // newest snapshots; a run that landed nothing, and had no upgrade to offer, keeps
            // the existing file. The rebuild keeps every value the existing summary had that
            // this run cannot measure, so nothing goes from known to nil. A population this
            // run measured as empty has no figures to keep, and a match share is kept only from
            // a day that left out as many devices (`filling`).
            let existing = try? SummaryJSONParser.decode(existingData)
            // A day with no marker counted every Mac.
            if let built = buildSummaryFromCLI(
                date: today, provenance: provenance, liveKinds: liveKinds, now: day, run: run,
                dayWholeFleet: existing.map { $0.fleetScope?.securityWholeFleet ?? true },
                onLine: onLine
               ).map({ var summary = $0; summary.attach(changes, under: config); return summary }),
               let existing,
               Self.freshSummaryIsBetter(existing: existing, fresh: built) {
                let unmeasured = Self.unmeasuredScoreFactors(
                    day: existing.securityScoreBasis, run: built.securityScoreBasis,
                    listed: config.resolvedScoreFactors)
                var fresh = built.filling(from: existing, keepingOlderScore: !unmeasured.isEmpty)
                if !unmeasured.isEmpty, fresh.securityScoreBasis == existing.securityScoreBasis {
                    let kept = "[warn] this run could not measure "
                        + "\(unmeasured.joined(separator: ", ")) for the security score; the "
                        + "day's earlier score is kept"
                    AppLogger.collect.warning("\(kept, privacy: .private)")
                    onLine?(.init(timestamp: Date(), level: .warn, text: kept))
                }
                fresh.collectionSources = Self.mergedSources(
                    existing: existing.collectionSources, fresh: built.collectionSources)
                let upgradeMsg = "[info] summary_\(today).json rebuilt with fresher data"
                AppLogger.collect.info("\(upgradeMsg, privacy: .private)")
                onLine?(.init(timestamp: Date(), level: .info, text: upgradeMsg))
                if Self.writeSummaryFile(fresh, to: summaryFile, onLine: onLine) { return .wrote }
                // The file still holds the earlier run's counts, so the finalize does not take
                // the keys of a rebuild that did not land: it derives them from the newest
                // files, as under the kept branch below, and withholds a match (the day's
                // earlier share stands) when they do not leave out the Macs the day's marker
                // says it left out (`matchInputs`): a newer file, or a source turned off or past
                // `max_cache_age_hours` that the builder treated as absent.
                Self.landedSources?.scopeKeys = nil
                return .writeFailed
            }
            // The day on disk was counted by an earlier run, whose keys this one does not hold.
            Self.landedSources?.scopeKeys = nil
            let msg = "[info] summary_\(today).json already exists — "
                + "leaving existing file in place"
            AppLogger.collect.info("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .info, text: msg))
            return .keptExisting
        }

        guard var summary = buildSummaryFromCLI(
            date: today, provenance: provenance, liveKinds: liveKinds, now: day, run: run,
            onLine: onLine) else {
            // buildSummaryFromCLI returns nil when no cached jamf-cli snapshots
            // are available to summarize (fresh workspace, failed/skipped collect).
            // Surface this so operators understand why
            // the trend chart and StaleDataBanner won't refresh on this run.
            let msg = "[warn] summary JSON not written: no jamf-cli snapshots available to summarize " +
                      "(run `collect` first)"
            AppLogger.collect.warning("\(msg, privacy: .private)")
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
            } else {
                print(msg)
            }
            return .nothingToSummarize
        }

        summary.attach(changes, under: config)
        return Self.writeSummaryFile(summary, to: summaryFile, onLine: onLine)
            ? .wrote : .writeFailed
    }

    // MARK: - Summary upgrade helpers

    /// Returns true when `fresh` should overwrite a same-day summary that would otherwise be
    /// kept.
    ///
    /// Any run that landed at least one of the digest's input sources (`fresh.collectionSources`
    /// has a `live` entry) rebuilds today's summary: its numbers are newer than the morning's.
    /// A run that landed none keeps the file unless it offers a data upgrade, meaning at least
    /// one of:
    /// - `existing.complianceIsProxy == true` AND `fresh.complianceIsProxy == false`
    ///   (real mSCP data is now available where before only the 4-control proxy was), OR
    /// - `existing` has no `mscpBands` (or empty) AND `fresh` has non-empty `mscpBands`, OR
    /// - `existing.staleCount`/`mobileDeviceCount`/`mobile`/`crowdstrikePct` is nil AND
    ///   `fresh` measured it, or `existing.staleCount == 0` on a non-empty fleet AND `fresh`
    ///   measures a real value.
    ///
    /// Never returns true when the fresh run would downgrade (real→proxy, bands dropped, or a
    /// measured value replaced by nil), preserving the PR-18 protection against a partial
    /// collect clobbering a good summary. A population measured empty (every device left out)
    /// is measured: its nil figures are the measurement, and a change of scope may rewrite the
    /// day with them.
    static func freshSummaryIsBetter(existing: DailySummary, fresh: DailySummary) -> Bool {
        // A run that read no Macs (their sources absent or past max_cache_age_hours) must not
        // replace a day that counted them with a mobile-only point. A day whose Macs were all
        // left out has none kept and measured them all (`macsLeftOut`), so it is not that run,
        // and it is a day worth protecting: one test for the existing and the fresh summary.
        let freshMeasuredMacs = EnvironmentComposition.hasMacs(fresh)
        if !freshMeasuredMacs, EnvironmentComposition.hasMacs(existing) { return false }
        // A run that could not tell which Macs are unmanaged (neither `computers` nor the
        // compliance rows read, so no key and no marker) never replaces a day that counted them,
        // whatever else it landed: its figures are over a population it could not name, and the
        // day keeps its match shares as it was. With `computers` unreadable and the compliance
        // rows read the run does name them and may rebuild the day (`filling` keeps the shares).
        // Before the early returns below. A day that was itself uncounted has nothing to
        // protect: refusing there would freeze it, and every other figure of the day, at the
        // first run.
        let existingCountedMacs = existing.fleetScope.map(\.scopesMacs)
            ?? (existing.totalDevices > 0)
        if let scope = fresh.fleetScope, !scope.scopesMacs, existingCountedMacs { return false }
        // The setting changed since the morning's run: that day's figures count other devices
        // than the setting now asks for, and a rewrite is the only way they agree with it.
        // The mobile side is gated on the recorded mobile key: when every mobile device is left
        // out the run has a key and a count of 0 but no figure, and still replaces the old count.
        let differs = fresh.scopeDiffers(from: existing)
        let freshMeasuredMobile = fresh.mobile != nil || fresh.fleetScope?.scopesMobile == true
        if (differs.macs && freshMeasuredMacs) || (differs.mobile && freshMeasuredMobile) {
            return true
        }
        // A change part this run measured is newer than the morning's.
        if fresh.changes?.isEmpty == false { return true }
        if existing.complianceIsProxy == true && fresh.complianceIsProxy == false { return true }
        let existingHasBands = !(existing.mscpBands?.isEmpty ?? true)
        let freshHasBands = !(fresh.mscpBands?.isEmpty ?? true)
        if !existingHasBands && freshHasBands { return true }
        // A later same-day collect that now measures staleness where the earlier
        // one couldn't (nil), or sees stale devices where the earlier one
        // recorded zero on a non-empty fleet, is strictly better — the earlier
        // run's stale source (device-compliance) was absent/degraded. Upgrade
        // only; a real count is never downgraded to 0 or to unknown.
        if existing.staleCount == nil, fresh.staleCount != nil { return true }
        if existing.staleCount == 0, existing.totalDevices > 0,
           let freshStale = fresh.staleCount, freshStale > 0 { return true }
        // Same pattern for mobileDeviceCount: a same-day summary written before
        // a mobile-devices collect landed (or by a prior build that predates
        // the field) must not freeze mobileDeviceCount at nil all day once a
        // later collect measures it. Upgrade only; a measured count is never
        // replaced by nil.
        if existing.mobileDeviceCount == nil, fresh.mobileDeviceCount != nil { return true }
        if existing.mobile == nil, fresh.mobile != nil { return true }
        if freshMeasuresNewEnvironmentField(existing: existing, fresh: fresh) { return true }
        // The same for the EDR figure: the first collect after an upgrade past the build that
        // began recording it must not leave that day's summary, and the Overview's EDR score
        // card reading it, empty. Upgrade only; a recorded figure is never replaced by nil.
        if existing.crowdstrikePct == nil, fresh.crowdstrikePct != nil { return true }
        // A later run landed a source: its numbers are newer, whatever the morning's said.
        if fresh.collectionSources?.values.contains("live") == true { return true }
        return false
    }

    /// The factors the config still scores that the day's score counted and this run's does not,
    /// by basis id. A score without them is short of the day's, whatever kept it from them.
    private static func unmeasuredScoreFactors(
        day: String?, run: String?, listed: [SecurityScoreFactor]
    ) -> [String] {
        func ids(_ basis: String?) -> Set<String> {
            Set(SecurityScoreFactor.withoutDefinitionMarks(basis ?? "")
                .split(separator: ",").map { String($0.prefix { $0 != "=" }) })
        }
        return ids(day).subtracting(ids(run))
            // Weight 0 switches a factor off (`SecurityScoreCalculator`): not one lost.
            .intersection(ids(SecurityScoreFactor.basis(listed.filter { $0.weight > 0 })))
            .sorted()
    }

    /// P9 fields: true when `fresh` measures one `existing` lacks (upgrade only).
    private static func freshMeasuresNewEnvironmentField(
        existing: DailySummary, fresh: DailySummary
    ) -> Bool {
        (existing.protectComputerCount == nil && fresh.protectComputerCount != nil)
            || (existing.protectMatched == nil && fresh.protectMatched != nil)
            || (existing.protectOpenAlerts == nil && fresh.protectOpenAlerts != nil)
            || (existing.protectAlertCounts == nil && fresh.protectAlertCounts != nil)
            || (existing.protectSignaturesBehind == nil && fresh.protectSignaturesBehind != nil)
            || (existing.protectAgentBehind == nil && fresh.protectAgentBehind != nil)
            || (existing.protectDisconnected == nil && fresh.protectDisconnected != nil)
            || (existing.securityCloudDeviceCount == nil && fresh.securityCloudDeviceCount != nil)
            || (existing.securityCloudMatched == nil && fresh.securityCloudMatched != nil)
            || (existing.securityCloudRiskCounts == nil && fresh.securityCloudRiskCounts != nil)
            || (existing.osMajorCounts == nil && fresh.osMajorCounts != nil)
            || (existing.osVersionCounts == nil && fresh.osVersionCounts != nil)
            || (existing.modelFamilyCounts == nil && fresh.modelFamilyCounts != nil)
            || (existing.mobileFormFactorCounts == nil && fresh.mobileFormFactorCounts != nil)
            || (existing.lastSeenBuckets == nil && fresh.lastSeenBuckets != nil)
            || (existing.mobile?.platforms == nil && fresh.mobile?.platforms != nil)
            || (existing.lastSeenBuckets?.mobilePlatforms == nil
                && fresh.lastSeenBuckets?.mobilePlatforms != nil)
            || !Set(fresh.products ?? []).isSubset(of: existing.products ?? [])
    }

    /// A rebuilt same-day point keeps "live" for a source an earlier run landed and this run
    /// read back from cache, and keeps an earlier run's status for a source this run cannot
    /// read at all, since the summary's values from that source come from the earlier run
    /// (`DailySummary.filling`).
    static func mergedSources(
        existing: [String: String]?, fresh: [String: String]?
    ) -> [String: String]? {
        guard let fresh else { return existing }
        guard let existing else { return fresh }
        return fresh.merging(existing) { freshValue, existingValue in
            switch (freshValue, existingValue) {
            case ("cache", "live"): return "live"
            case ("absent", "live"), ("absent", "cache"): return existingValue
            default: return freshValue
            }
        }
    }

    /// Encode and atomically write `summary` to `url`, logging the outcome to
    /// `onLine`. Returns whether the file actually landed.
    ///
    /// The failure line carries the `[partial]` marker rather than a plain
    /// `[warn]`: a run whose summary never reached disk has not updated Trends
    /// or the freshness banner, and reporting it as an unqualified success is
    /// exactly the kind of quiet lie this release is closing. The return value
    /// is what lets the scheduled path stop claiming "Trends updated".
    @discardableResult
    static func writeSummaryFile(
        _ summary: DailySummary,
        to url: URL,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try AtomicInstall.write(encoder.encode(summary), to: url, mode: 0o600)
            let msg = "\(summaryWrittenMarker)\(url.lastPathComponent) — trend chart and StaleDataBanner "
                + "will reflect this run"
            AppLogger.collect.info("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .ok, text: msg))
            // One line a headless run's log keeps, so a count that moved says why.
            if let note = summary.scopeNote {
                let line = "[info] " + note.logLine
                AppLogger.collect.info("\(line, privacy: .private)")
                onLine?(.init(timestamp: Date(), level: .info, text: line))
            }
            return true
        } catch {
            let msg = "\(Self.summaryNotWrittenMarker) \(error.englishDescription)"
            AppLogger.collect.warning("\(msg, privacy: .private)")
            if let onLine {
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
            } else {
                print(msg)
            }
            return false
        }
    }

    /// What one `emitSummaryJSON` call did.
    ///
    /// The reason lives here rather than at the emit site because `generate`
    /// calls `emitSummaryJSON` after any workbook, where having no jamf-cli
    /// snapshots is normal and must not mark the run partial. Only the collect
    /// path turns these into a `[partial]` line.
    enum SummaryEmitOutcome: Equatable, Sendable {
        /// This run wrote today's summary.
        case wrote
        /// An earlier run of the day wrote it and this one deliberately left it
        /// in place — today's point is on disk either way.
        case keptExisting
        /// The write was attempted and failed. `writeSummaryFile` has already
        /// emitted the `[partial] summary not written:` line.
        case writeFailed
        /// No cached jamf-cli snapshots to summarize.
        case nothingToSummarize
        /// The summaries directory could not be created.
        case directoryUnavailable
        /// A confirmed Protect-only workspace: its day's summary is written by the collect's own
        /// finalize, and a report run has no Jamf Pro snapshot it may read for one.
        case protectOnlyWorkspace

        /// The reason a caller should put behind the `[partial]` marker, or nil
        /// when there is nothing to say — either the summary is on disk, or the
        /// marker has already been emitted by the writer itself.
        var partialReason: String? {
            switch self {
            case .wrote, .keptExisting, .writeFailed, .protectOnlyWorkspace: nil
            case .nothingToSummarize: "no jamf-cli snapshots available to summarize"
            case .directoryUnavailable: "the summaries directory could not be created"
            }
        }
    }

    /// Prefix of the line `writeSummaryFile` emits when the day's summary could
    /// not be written. `[partial]` is the marker `RunHistoryService.isPartialRun`
    /// scans for, and the prefix is what `CollectHonestyWatcher` matches on.
    static let summaryNotWrittenMarker = "[partial] summary not written:"

    /// Prefix of the line `writeSummaryFile` emits once the day's summary is on disk.
    static let summaryWrittenMarker = "[ok] wrote "

    /// The middle of the `[info]` line the environment overlay logs when it rewrote a summary that
    /// was already on disk; `CollectHonestyWatcher` reads it as a write of this run's fields.
    static let environmentFieldsAddedInfix = " added environment fields: "

    /// The line a run logs when it wrote the day's summary early, before its slow sources.
    static let earlySummaryWrittenLine = "[info] summary written before the slow sources"

    /// Prefix of the line `collect` emits when shared-workspace coordination
    /// told this Mac to stand down. Same `[partial]` contract as above: nothing
    /// was collected, so the run is not the success a bare exit 0 implies.
    static let standDownMarker = "[partial] stood down:"

    /// Ends the stand-down reason for a peer's live claim. Unlike the freshness stand-down it
    /// means this Mac collected nothing that a peer has not yet finished, so a retry can help.
    static let liveClaimStandDownSuffix = "standing down; another machine is already working here"

    /// The stand-down log line for a `CoordinationOutcome.standDown` reason.
    /// The reason already carries its own level tag (`[info] …` / `[warn] …`);
    /// stripping it keeps one level marker per line so `LogLevel.from(line:)`
    /// and the operator both read the line the same way.
    static func standDownLine(reason: String) -> String {
        var body = reason
        if body.hasPrefix("["), let close = body.firstIndex(of: "]") {
            body = String(body[body.index(after: close)...])
                .trimmingCharacters(in: .whitespaces)
        }
        return "\(standDownMarker) \(body)"
    }

    /// Ahead of the kinds in `unlandedSourcesLine`; `CollectHonestyWatcher` reads them back.
    static let unlandedSourcesMarker = "source(s) did not land this run: "

    /// Starts the `[partial]` line for a Protect collect that threw, naming no source: the
    /// failures that throw (no jamf-cli, an unusable profile) are ones a retry repeats.
    static let protectCollectFailedMarker = "[partial] protect collect failed: "

    /// Why no summary is written when every attempted source failed. The watcher reads that
    /// line as a result of the sources named in `unlandedSourcesLine`, not a cause of its own.
    static let noSourceLandedReason = "no source landed this run"
    /// Jamf Pro attempted and none of it landed while Platform kinds did (spec 7.2, D20).
    static let noJamfProSourceLandedReason = "no Jamf Pro source landed this run"

    /// The `[partial]` line for a collect where some attempted sources did not land.
    static func unlandedSourcesLine(_ kinds: [String], attempted: Int) -> String {
        "[partial] \(kinds.count) of \(attempted) \(unlandedSourcesMarker)"
            + "\(kinds.joined(separator: ", ")) — earlier snapshots are used where they exist"
    }

    // MARK: - Private helpers

    private func buildSummaryFromCLI(
        date: String,
        provenance: Provenance? = nil,
        liveKinds: Set<String>? = nil,
        now: Date,
        run: Date,
        dayWholeFleet: Bool? = nil,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) -> DailySummary? {
        // Load each snapshot kind once; cache by kind name to avoid repeated I/O + JSON parses.
        var snapshotCache: [String: Data] = [:]
        // The file each cached kind was read from, and its date as this write reads it.
        var snapshotNames: [String: String] = [:]
        var snapshotDates: [String: Date] = [:]
        // R4: per-input provenance — which of the digest's source kinds came
        // from this run (live), an older snapshot (cache), or nowhere (absent).
        // Only recorded when the caller (collect) knows its live kinds.
        var sourceStatus: [String: String] = [:]
        func recordSource(kind: String, present: Bool) {
            guard let liveKinds else { return }
            sourceStatus[kind] = present
                ? (liveKinds.contains(kind) ? "live" : "cache")
                : "absent"
        }
        // max_cache_age_hours enforcement: an over-age snapshot is treated as
        // ABSENT (skipped + warned, named by kind/age/key) so the daily digest
        // and the freshness signal it feeds never silently absorb ancient cache.
        let maxCacheAgeHours = ReportConfig.cacheAgeHours(config)
        // A source turned off stops updating: its last snapshot must not feed today's figures.
        // A skipped fleet side's old snapshots are absent too (`FleetState`).
        let fleetSides = FleetState.load(dataDir: dataDir, now: now)
        let turnedOff = (turnedOffKinds ?? workspace.map {
            SharedConfigPin.collectSkip(
                configured: config.jamfCli?.collectSkip, profile: $0.name, fleet: fleetSides)
        } ?? []).union(Self.kinds(of: fleetSides.skipped))
        // Kinds whose newest snapshot is there and was refused (a link, an oversize file, an
        // unusable folder): not the same as a kind with no file, which the callers may stand in for.
        var refusedKinds: Set<String> = []
        func cachedData(kind: String) -> Data? {
            if turnedOff.contains(kind) {
                recordSource(kind: kind, present: false)
                return nil
            }
            if let hit = snapshotCache[kind] { return hit }
            do {
                let read = try Self.loadLatestSnapshot(
                    kind: kind, dataDir: dataDir, maxCacheAgeHours: maxCacheAgeHours, now: now)
                let d = read.data
                snapshotCache[kind] = d
                snapshotNames[kind] = read.url.lastPathComponent
                snapshotDates[kind] = FileManager.snapshotDate(of: read.url, now: run)
                recordSource(kind: kind, present: true)
                return d
            } catch let expired as SnapshotCacheExpired {
                AppLogger.collect.warning(
                    "\(expired.kind, privacy: .public): cached snapshot \(expired.ageHours)h old exceeds max_cache_age_hours=\(expired.limitHours) — treating as absent"
                )
                recordSource(kind: kind, present: false)
                return nil
            } catch {
                if Self.snapshotWasRefused(kind: kind, error: error, dataDir: dataDir) {
                    refusedKinds.insert(kind)
                }
                recordSource(kind: kind, present: false)
                return nil
            }
        }

        var totalDevices = 0
        // The fleet scope (`devices.exclude_unmanaged`): the keys are built only with the switch
        // on, since reading `computers` here records it as a source.
        let scope = FleetScope(config: config)
        let scopeKeys: UnmanagedKeys? = scope.excludesUnmanaged
            ? scope.unmanagedKeys(
                computers: Self.snapshotRows(cachedData(kind: "computers"), kinds: ["computers"]),
                compliance: Self.snapshotRows(
                    cachedData(kind: "device-compliance"), kinds: CoreDashboard.complianceKinds))
            : nil
        // The matched shares finalize adds count the Macs this summary did (`LandedSources`).
        Self.landedSources?.scopeKeys = scopeKeys
        // nil = no `security` summary, or one that carried no `total_devices`.
        var securityTotal: Int?
        // nil = source data absent or failed to decode; not the same as 0%.
        var fileVaultPct: Double? = nil
        // v3.5 fleet-health expansion (all optional — populated only when
        // the security summary section carries the source counts).
        var sipCount: Int?
        var firewallCount: Int?
        var gatekeeperCount: Int?
        // P0/P1 and the score: the summary's counts under the workspace's policy, with the
        // one hardware index the compliance proxy also reads.
        let securityPolicy = config.resolvedSecurityPolicy
        var hardware: [String: Bool] = [:]
        var securityOnCounts: [SecurityControl: Int] = [:]
        var securityDevices: [SecurityDevice] = []
        // Compliance proxy (control-gap derivation, same rules as
        // CompliancePostureService): % of devices failing zero of the four
        // baseline controls. Gives the Compliance Benchmark trend and the
        // Stability Index a real signal on jamf-cli-only tenants where no
        // compliance EA / CSV source exists. Marked complianceIsProxy so the
        // UI labels it honestly.
        var complianceProxyPct: Double? = nil

        // Security report: total_devices + per-control counts + per-device
        // sections (decoded once, used for both the summary and the proxy).
        if let secData = cachedData(kind: "security"),
           let items = try? JSONDecoder().decode(
               [SecurityReportItem].self, from: secData.nullAsEmptyList) {
            var deviceGapCounts: [Int] = []
            hardware = HardwareEncryption.index(dataDir: dataDir, for: securityPolicy)
            for item in items {
                switch item {
                case .summary(let s):
                    totalDevices = s.data.totalDevices ?? 0
                    securityTotal = s.data.totalDevices
                    securityOnCounts = SecurityFleetCounts.onCounts(s.data)
                    sipCount = s.data.sipEnabled
                    firewallCount = s.data.firewallEnabled
                    gatekeeperCount = s.data.gatekeeperEnabled
                    if let pctStr = s.data.fileVaultEncryptedPct,
                       let pct = parsePercentString(pctStr) {
                        fileVaultPct = pct
                    } else if totalDevices > 0, let enc = s.data.fileVaultEncrypted {
                        fileVaultPct = Double(enc) / Double(totalDevices) * 100.0
                    }
                    // If neither source is available fileVaultPct remains nil.
                case .device(let device):
                    securityDevices.append(device)
                    let encrypted = HardwareEncryption.lookup(
                        serial: device.serial, name: device.name, in: hardware)
                    if let gaps = CompliancePostureService.deviceGapCount(
                        device, policy: securityPolicy, hardwareEncrypted: encrypted) {
                        deviceGapCounts.append(gaps)
                    }
                default:
                    break
                }
            }
            if !deviceGapCounts.isEmpty {
                let compliant = deviceGapCounts.filter { $0 == 0 }.count
                complianceProxyPct = Double(compliant) / Double(deviceGapCounts.count) * 100.0
            }
        }

        // Fallback: inventory-summary for total device count, read only when the `security`
        // total counts no Mac (reading it records it as a source). The total and the name of the
        // snapshot it came from are chosen together, as every other reader of the aggregate does.
        let inventory: [InventorySummaryRow]? = totalDevices == 0
            ? cachedData(kind: "inventory-summary").flatMap {
                try? JSONDecoder().decode([InventorySummaryRow].self, from: $0.nullAsEmptyList)
            }
            : nil
        let macAggregate = SummaryScopeRun.macAggregate(
            securityTotal: securityTotal, inventory: inventory)
        totalDevices = macAggregate.total

        // Mobile device count for the Overview's "Devices" tile — nil (not
        // 0) when the mobile-devices-list snapshot is absent or undecodable;
        // most tenants that only manage Macs will never populate this.
        var mobileDeviceCount: Int? = nil
        var mobile: MobileSummary? = nil
        var mobileKey: String? = nil
        var mobileLeftOut: Int? = nil
        var mobileUnknown: Int? = nil
        let mobileData = cachedData(kind: "mobile-devices-list")
        // The day mobile ages are counted to: their file's date, never past this write.
        let mobileDay = JudgingDate.file(snapshotDates["mobile-devices-list"], run: run).day
        if let mobileData {
            mobileDeviceCount = MobileFleetService.deviceCount(fromMobileDevicesListData: mobileData)
            // Read past `cachedData` so the scan does not join the digest's sources.
            let scan = turnedOff.contains("update-device-failures") ? nil
                : try? Self.loadLatestSnapshotData(
                    kind: "update-device-failures", dataDir: dataDir,
                    maxCacheAgeHours: maxCacheAgeHours, now: now)
            // Scoped over the inventory rows (the light count above holds every row), and only
            // when some row carries a general section: an old flat list has no managed flag.
            if scope.excludesUnmanaged,
               let inventory = try? JSONDecoder().decode(
                   [MobileDeviceInventoryItem].self, from: mobileData.nullAsEmptyList),
               inventory.contains(where: { $0.general != nil }) {
                let kept = scope.partition(inventory, managed: MobileSummary.managedFlag(of:))
                mobileKey = RecordedFleetScope.unmanagedOut
                mobileLeftOut = kept.leftOut
                mobileUnknown = kept.unknown
                mobileDeviceCount = kept.kept.count
                mobile = mobileFigures(kept.kept, updateFailures: scan, now: mobileDay)
            } else {
                mobile = mobileFigures(mobileData, updateFailures: scan, now: mobileDay)
            }
        }

        // The Mac counts under the scope, from the aggregate above and this run's overview. The
        // overview is read only with the switch on, past `cachedData`.
        var scopeRun = SummaryScopeRun(
            scope: scope, keys: scopeKeys, securityTotal: securityTotal, inventory: inventory,
            overview: scope.excludesUnmanaged ? SummaryScopeRun.overviewRows(dataDir: dataDir) : nil)
        scopeRun.mobileKey = mobileKey
        scopeRun.mobileLeftOut = mobileLeftOut
        scopeRun.mobileUnknown = mobileUnknown
        // The Mac aggregate is the whole fleet; a figure of the kept Macs reads `totalDevices`.
        let aggregateMacs = totalDevices
        let wholeMacs = scopeRun.wholeMacs
        if let kept = scopeRun.keptMacs { totalDevices = kept }
        // The Macs a Mac figure counts; every Mac without a kept total (off, or not countable).
        let macScope: FleetScope = scopeRun.macsScoped ? scope : .whole

        // A fleet with no Macs still gets a point when it manages mobile devices. A Mac
        // figure computed over 0 Macs would be 0 or NaN, never "unmeasured", so none is taken.
        // A fleet whose Macs are all left out, or whose mobile devices all are, is a measured
        // day: it gets its point and its marker, with no figure for what was left out.
        guard totalDevices > 0 else {
            let mobileAllLeftOut = mobileKey != nil && mobileDeviceCount == 0
                && (mobileLeftOut ?? 0) > 0
            guard (mobileDeviceCount ?? 0) > 0 || mobileAllLeftOut || scopeRun.allMacsLeftOut
            else { return nil }
            // Decision 4: patch coverage, the mSCP results and agent coverage count the whole
            // fleet and need no kept Mac, so a day whose Macs are all left out still has them.
            // The control-gap proxy reads the Mac rows and has no kept one to read.
            let whole = scopeRun.allMacsLeftOut
                ? wholeFleetFigures(
                    cachedData: { cachedData(kind: $0) }, wholeMacs: wholeMacs,
                    complianceProxyPct: nil, onLine: onLine)
                : nil
            return Self.mobileOnlySummary(
                date: date, mobileDeviceCount: mobileDeviceCount, mobile: mobile,
                maps: SummaryDeviceMaps.jamfPro(
                    computersData: nil, mobileData: mobileData,
                    rule: config.staleRule, judging: .now(run), mobileDay: mobileDay,
                    scope: scope),
                collectionSources: liveKinds != nil && !sourceStatus.isEmpty ? sourceStatus : nil,
                collectedByHost: Self.collectingHostLabel(dataDir: dataDir),
                fleetScope: scopeRun.recorded, wholeFleet: whole)
        }

        // Stale count from device-compliance under the stale rule (`StaleRule`): the row's
        // resolved day count (`days_since_contact`, falling back to legacy `days_since_checkin`)
        // is the check-in age, more than `stale_device_days` days is stale. Current jamf-cli
        // emits `days_since_contact` (a String), not the legacy `days_since_checkin`, so the
        // old checkin-only filter always read nil and reported 0 stale. When no date is known
        // `isStale` falls back to the server-side `stale` flag. A `stale_basis` that counts
        // the inventory or contact date reads them from the `computers` snapshot.
        let staleRule = config.staleRule
        // nil (not 0) when device-compliance was never collected — unknown is
        // not zero, and a 0 here renders as a measured "0 stale devices".
        var staleCount: Int? = nil
        var staleMeasure: (ages: StaleAgeCounts, rule: StaleRule)? = nil
        var staleSource: StaleSource? = nil
        var complianceRows: [DeviceComplianceRow]? = nil
        var computerDates: ComputerDateIndex? = nil
        var allComplianceRows: [DeviceComplianceRow]? = nil
        // The day the Macs' ages are counted to: the newer of the files that supply them, never
        // past this write. `computers` is read on every basis, to date and name it.
        let computersFile = cachedData(kind: "computers")
        let computersIndex = computersFile.flatMap(ComputerDateIndex.init)
        let everyComplianceRow = cachedData(kind: "device-compliance").flatMap {
            try? JSONDecoder().decode([DeviceComplianceRow].self, from: $0.unwrappingResults)
        }
        let judging = JudgingDate(
            [
                .init(date: snapshotDates["computers"],
                      suppliesDevices: (computersIndex?.macCount ?? 0) > 0),
                .init(date: snapshotDates["device-compliance"],
                      suppliesDevices: everyComplianceRow?.isEmpty == false)
            ], run: run)
        // A `null` list stays unread, so the stale count stays nil: `[]` is a measured zero, and
        // `null` must not become that zero.
        if let everyRow = everyComplianceRow {
            allComplianceRows = everyRow
            let rows = everyRow.filter {
                macScope.keeps(jamfID: $0.jamfID, serial: $0.serial, keys: scopeKeys).isKept
            }
            // A computers file that is there and holds no list (`null`, cut off) gives none of
            // the dates such a basis counts. No file at all counts the check-in alone, as before.
            var computersUnread = false
            if staleRule.needsComputers {
                computerDates = computersIndex
                if computerDates == nil, computersFile != nil || refusedKinds.contains("computers") {
                    computersUnread = true
                } else if computerDates == nil {
                    AppLogger.collect.notice("""
                        stale_basis counts the inventory or contact date but no computers \
                        snapshot is available, so the stale count uses the check-in alone
                        """)
                }
            }
            if computersUnread {
                // A check-in-only count stored under that basis would be taken for the day's
                // figure, so the day records none (a gap in Historical Trends, as for a
                // device-compliance file never collected); `filling` keeps an earlier run's.
                let msg = "[warn] stale count not measured: stale_basis counts the inventory or "
                    + "contact date and the computers snapshot could not be read"
                AppLogger.collect.warning("\(msg, privacy: .private)")
                onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            } else {
                // The ages are what a changed threshold later recounts the day from
                // (`TrendStore.resolvingStale`); the count is read from them so the two agree.
                // They also hold the Active split (`DailySummary.activeDeviceCount`).
                let measure = StaleAgeCounts.measure(
                    rows, rule: staleRule, computers: computerDates, judging: judging)
                staleMeasure = measure
                // The files `cachedData` read, so a later basis change measures them at this day.
                staleSource = snapshotNames["device-compliance"].map {
                    StaleSource(
                        snapshot: $0, measuredAt: judging.day,
                        computers: computersIndex == nil ? nil : snapshotNames["computers"])
                }
                staleCount = measure.ages.count(atDays: measure.rule.days)
                    ?? rows.filter {
                        $0.isStale(measure.rule, computers: computerDates, judging: judging)
                    }.count
            }
            complianceRows = rows
        }

        // OS current % — SOFA-driven: a device is "current" when its OS version is
        // >= the latest release for its own major version per the SOFA macOS feed.
        // Falls back to nil (not 0%) when the SOFA cache or inventory-summary is absent.
        var osCurrentPct: Double? = nil
        func osCurrent(counts osCounts: [String: Int], of total: Int) -> Double? {
            let sofaSnapshot = turnedOff.contains(Self.sofaKind)
                ? SOFAFeedService.Snapshot.empty : SOFAFeedService.load(dataDir: dataDir)
            recordSource(kind: "sofa", present: !sofaSnapshot.rows.isEmpty)
            let macOSRows = sofaSnapshot.rows.filter { $0.platform == "macOS" }
            return Self.osCurrentPercent(
                macOSRows: macOSRows, osCounts: osCounts, totalDevices: total)
        }
        if scopeRun.macsScoped {
            // The numerator and the denominator come from the kept rows of one snapshot, so the
            // share cannot read past 100 from two. No readable `computers` is no share, never
            // the whole fleet's under a kept marker.
            if let items = Self.snapshotRows(cachedData(kind: "computers"), kinds: ["computers"]) {
                let kept = macScope.keptComputers(items, keys: scopeKeys)
                let osCounts = kept.reduce(into: [String: Int]()) {
                    $0[ComputerDates(item: $1).osVersion ?? "", default: 0] += 1
                }
                if !kept.isEmpty { osCurrentPct = osCurrent(counts: osCounts, of: kept.count) }
            }
        } else if let invData = cachedData(kind: "inventory-summary"),
           let rows = try? JSONDecoder().decode(
               [InventorySummaryRow].self, from: invData.unwrappingResults),
           totalDevices > 0 {
            let osCounts = Dictionary(rows.map { ($0.osVersion, $0.count) }, uniquingKeysWith: +)
            osCurrentPct = osCurrent(counts: osCounts, of: totalDevices)
        }

        let whole = wholeFleetFigures(
            cachedData: { cachedData(kind: $0) }, wholeMacs: wholeMacs,
            complianceProxyPct: complianceProxyPct, onLine: onLine)
        let patchRows = whole.patchRows
        let eaRows = whole.eaRows
        let complianceFinalPct = whole.complianceFinalPct
        let complianceIsRealData = whole.complianceIsRealData
        let edrConnectedPct = whole.edrConnectedPct

        // Derive per-control percentages and the weighted v3.5 security
        // score from the same counts the summary section provided. These are
        // all optional — when a tenant lacks any of these signals the field
        // is left nil so consumers (TrendStore, SecurityPostureView) can
        // distinguish "no data" from a zero.
        // P0 = FileVault, SIP or Firewall failures, P1 = Gatekeeper failures, and the score,
        // all as the Security Posture screen counts them. `totalDevices` here may come from
        // inventory-summary when the security summary carries none.
        // Over the aggregate the on-counts cover, not `wholeMacs`: P0 and P1 are class A (a
        // product's own count) and must equal the switch off's, and a managed-only aggregate
        // plus the left-out Macs would read each of them as a failure.
        let fleet = SecurityFleetCounts.build(
            totalDevices: aggregateMacs, onCounts: securityOnCounts, devices: securityDevices,
            hardware: hardware, policy: securityPolicy)
        // The shares and the score count the kept Macs when the `security` rows can recount them
        // (Decision 4); otherwise every one stays whole fleet and the marker says so, since a
        // share over a kept total and whole-fleet on-counts would read past the truth.
        let shares = Self.securityShareBasis(
            run: scopeRun, whole: fleet, onCounts: securityOnCounts, devices: securityDevices,
            hardware: hardware, policy: securityPolicy)
        let shareFleet = shares.fleet
        let shareTotal = shares.total
        let shareOn = shares.onCounts
        // A run with no `security` share of its own has no basis of its own: the day's stands,
        // so its shares are carried, and the `computers` factors below are counted as they were.
        // With no counts the FileVault percentage is still a share this run measured.
        scopeRun.securityWholeFleet = securityOnCounts.isEmpty && fileVaultPct == nil
            ? dayWholeFleet ?? shares.wholeFleet : shares.wholeFleet
        if shares.recounted {
            sipCount = shareOn[.sip]
            firewallCount = shareOn[.firewall]
            gatekeeperCount = shareOn[.gatekeeper]
            // jamf-cli's reported percentage is whole fleet; the kept share is recounted.
            fileVaultPct = shareOn[.fileVault].flatMap { pct(of: $0, total: shareTotal) }
        }
        let securityScoped = scope.excludesUnmanaged && !scopeRun.securityWholeFleet
        // Nil when no Mac reported the control (a fleet of Macs with no inventory yet).
        let sipPct = shareFleet.summaryPct(
            .sip, reported: pct(of: sipCount, total: shareTotal), reportedOn: sipCount)
        let firewallPct = shareFleet.summaryPct(
            .firewall, reported: pct(of: firewallCount, total: shareTotal),
            reportedOn: firewallCount)
        let gatekeeperPct = shareFleet.summaryPct(
            .gatekeeper, reported: pct(of: gatekeeperCount, total: shareTotal),
            reportedOn: gatekeeperCount)
        fileVaultPct = shareFleet.summaryPct(
            .fileVault, reported: fileVaultPct, reportedOn: shareOn[.fileVault])
        // The workspace's score factors, through the one function the Security Posture screen
        // and the workbook use, so a fleet has one score everywhere. A factor without data
        // drops out of the denominator.
        let scoreFactors = config.resolvedScoreFactors
        let computersData = cachedData(kind: "computers")
        // A scoped score reads the kept Macs' rows; the agent and mSCP factors stay whole fleet.
        let scoreComputers: Data? = securityScoped
            ? Self.snapshotRows(computersData, kinds: ["computers"]).flatMap {
                try? JSONSerialization.checkedData(
                    withJSONObject: macScope.keptComputers($0, keys: scopeKeys))
            } ?? computersData
            : computersData
        var scoreSources = Self.scoreSources(
            dataDir: dataDir, computers: scoreComputers,
            patchRows: patchRows, complianceRows: securityScoped ? complianceRows : allComplianceRows,
            eaRows: eaRows, computerDates: computerDates,
            onLine: turnedOff.contains(Self.sofaKind) ? nil : onLine)
        if turnedOff.contains(Self.sofaKind) { scoreSources.sofa = nil }
        // The agent factor stays over the whole fleet (its numerator counts every Mac that reports).
        let scoreMeasures = SecurityScoreInputs.measures(
            for: scoreFactors, fleet: shareFleet, wholeFleet: securityScoped ? fleet : nil,
            wholeFleetMacs: wholeMacs, sources: scoreSources, config: config, now: now,
            checkedIn: judging)
        let score = SecurityScoreCalculator.score(factors: scoreFactors, measures: scoreMeasures)
        // Score is only meaningful when at least one factor contributed. Its value is
        // already rounded to a tenth by `SecurityScoreCalculator`.
        let securityScore: Double? = score.parts.isEmpty ? nil : score.value
        let facts = SecurityScoreInputs.measures(
            for: Self.summaryFactFactors(scoreFactors), fleet: shareFleet, sources: scoreSources,
            config: config, now: now)
        func factPct(_ kind: SecurityScoreFactor.Kind) -> Double? {
            facts[kind.rawValue]?.share.map(round1)
        }

        // complianceIsProxy:
        //   nil   — no compliance data at all (neither proxy nor real)
        //   true  — 4-control proxy from security report
        //   false — real mSCP failure-count data from ea-results
        let complianceIsProxy: Bool?
        if complianceIsRealData {
            complianceIsProxy = false
        } else if complianceProxyPct != nil {
            complianceIsProxy = true
        } else {
            complianceIsProxy = nil
        }

        // Same rule as `staleCount`; the dates come from the `computers` snapshot read above.
        let maps = SummaryDeviceMaps.jamfPro(
            computersData: computersData, mobileData: mobileData,
            rule: staleRule, judging: judging, mobileDay: mobileDay, scope: scope,
            keys: scopeRun.macsScoped ? scopeKeys : nil)

        return DailySummary(
            date: date,
            totalDevices: totalDevices,
            fileVaultPct: fileVaultPct.map(round1),
            compliancePct: complianceFinalPct.map(round1),
            staleCount: staleCount,
            osCurrentPct: osCurrentPct.map(round1),
            crowdstrikePct: edrConnectedPct,
            patchPct: whole.patchPct.map(round1),
            source: "jamf-cli",
            sipPct: sipPct.map(round1),
            firewallPct: firewallPct.map(round1),
            gatekeeperPct: gatekeeperPct.map(round1),
            secureBootPct: factPct(.secureBoot),
            bootstrapPct: factPct(.bootstrapToken),
            xprotectPct: factPct(.xprotectCurrent),
            // Real baseline data only: the proxy is the controls above again.
            mscpScorePct: complianceIsRealData ? complianceFinalPct.map(round1) : nil,
            securityScore: securityScore,
            actionItemsP0: fleet.p0,
            actionItemsP1: fleet.p1,
            complianceIsProxy: complianceIsProxy,
            mscpBands: whole.mscpBands,
            mscpBandColumns: whole.mscpBandColumns,
            collectionSources: liveKinds != nil && !sourceStatus.isEmpty ? sourceStatus : nil,
            mobileDeviceCount: mobileDeviceCount,
            // Only on a shared workspace. On a single-Mac install the answer is
            // trivially "this Mac", and writing it into every summary would add
            // a hostname to a file that never needed one.
            collectedByHost: Self.collectingHostLabel(dataDir: dataDir),
            patchPctBasis: DailySummary.deviceWeightedPatchBasis,
            securityScoreBasis: score.basis,
            securityAgentCoverage: whole.agentCoveragePct,
            mobile: mobile,
            osMajorCounts: maps.osMajor,
            modelFamilyCounts: maps.modelFamily,
            mobileFormFactorCounts: maps.formFactor,
            lastSeenBuckets: maps.lastSeen,
            staleRule: staleMeasure.map { RecordedStaleRule($0.rule) },
            staleAges: staleMeasure?.ages,
            staleSource: staleSource,
            osVersionCounts: maps.osVersion,
            fleetScope: scopeRun.recorded
        )
    }

    /// The figures that count the whole fleet whatever the scope (Decision 4): device-weighted
    /// patch coverage, the mSCP and extension-attribute results, and security agent coverage
    /// over every Mac. None needs a kept Mac, so a day whose Macs are all left out takes them
    /// too. `complianceProxyPct` is the control-gap proxy, the fallback when no baseline resolves.
    private func wholeFleetFigures(
        cachedData: (String) -> Data?, wholeMacs: Int, complianceProxyPct: Double?,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> WholeFleetFigures {
        // Patch % — device-weighted (`PatchStatusService.fleetCompliancePct`); nil when
        // patch-status is absent or no title has devices (not the same as 0%).
        var patchPct: Double? = nil
        var patchRows: [PatchStatusRow]? = nil
        if let patchData = cachedData("patch-status"),
           let rows = try? JSONDecoder().decode(
               [PatchStatusRow].self, from: patchData.nullAsEmptyList) {
            patchPct = PatchStatusService.fleetCompliancePct(rows)
            patchRows = rows
        }

        // Real mSCP compliance from ea-results — overrides the proxy when the
        // primary baseline resolves to at least one device with data.
        // `devicesWithData == 0` → primary.compliancePct is nil → proxy kept.
        var complianceFinalPct: Double? = complianceProxyPct
        var complianceIsRealData = false
        var mscpBandsSnapshot: [String: MSCPBandCounts]? = nil
        // Parallel to mscpBandsSnapshot: baseline name -> failures_count_column.
        // Stable identity that lets the trend chart bridge a later baseline rename.
        var mscpBandColumnsSnapshot: [String: String]? = nil
        // cachedData records the source automatically (live/cache/absent), so a single
        // call here covers both the recordSource and the data load. Guarded on something
        // needing it, so "absent" is not recorded for tenants that configured neither an
        // EA baseline nor a security agent.
        let eaBaselines = config.compliance?.resolvedBaselines ?? []
        // The EDR score card is labelled with the first named security agent
        // (`WorkspaceStore.edrAgentName`); its value comes from the same agent.
        let edrAgent = SecurityScoreInputs.edrAgent(in: config)
        var eaRows: [EAResultRow]? = nil
        if !eaBaselines.isEmpty || edrAgent != nil, let eaData = cachedData("ea-results") {
            let decoded = EAResultRow.decodeNewest(eaData)
            if let rows = decoded.rows, EAResultRow.isSalvageReason(decoded.reason) {
                // A part of the fleet: no figure of the day comes from it.
                let cut = BoundedFile.PartialRead(kind: "ea-results", rows: rows.count)
                let text = "[warn] \(cut.sentence): today's summary records no figure from it"
                AppLogger.report.warning("\(text, privacy: .public)")
                onLine?(.init(timestamp: Date(), level: .warn, text: text))
            } else {
                eaRows = decoded.rows
            }
            if decoded.rows == nil {
                // `.notice` (not `.debug`) so the shape surfaces without verbose logging;
                // `reason` is keys-only (PII-safe).
                AppLogger.platform.notice(
                    "ReportEngine: ea-results undecodable — \(decoded.reason, privacy: .private)"
                )
            }
        }
        if !eaBaselines.isEmpty, let eaRows {
            let results = MSCPComplianceService.evaluate(rows: eaRows, baselines: eaBaselines)
            if let primary = results.first, let realPct = primary.compliancePct {
                complianceFinalPct = realPct
                complianceIsRealData = true
            }
            // Map all baseline results into the mscpBands summary field so the
            // trend chart has per-date band data from the first collect onward.
            let bandsMap = Self.mscpBandsMap(from: results)
            if !bandsMap.isEmpty {
                mscpBandsSnapshot = bandsMap
                // Only the baselines that produced bands carry a column entry.
                mscpBandColumnsSnapshot = Self.mscpBandColumnsMap(
                    from: results, baselines: eaBaselines)
            }
        }
        // EDR coverage, stored under the legacy `crowdstrikePct` key. Before this
        // the jamf-cli writer always left it nil, so the EDR score card, its trend
        // and the security score's EDR weight were empty on every jamf-cli
        // profile. Over the whole fleet, so a Mac that reports no value counts as
        // not connected; nil (unknown, not 0%) when no Mac reports the agent's
        // extension attribute at all — usually a column name that doesn't match.
        // Every named agent's coverage, one pass over the rows; the EDR agent's is the one
        // `crowdstrikePct` and the score read.
        let agentCoverages = eaRows.map {
            SecurityAgentCoverage.compute(
                rows: $0, agents: SecurityScoreInputs.namedAgents(in: config))
        } ?? []
        let edrCoverage = edrAgent.flatMap { edr in
            agentCoverages.first { $0.name == edr.name && $0.column == edr.trimmedColumn }
        }
        var agentCoveragePct: [String: Double] = [:]
        for coverage in agentCoverages where coverage.reporting > 0 {
            if let pct = SecurityAgentCoverage.percent(
                installed: coverage.installed, fleet: wholeMacs) {
                agentCoveragePct[SecurityScoreInputs.agentKey(coverage.name)] = pct
            }
        }
        let edrConnectedPct = edrCoverage.flatMap { coverage in
            coverage.reporting > 0
                ? SecurityAgentCoverage.percent(installed: coverage.installed, fleet: wholeMacs)
                : nil
        }

        return WholeFleetFigures(
            patchPct: patchPct, patchRows: patchRows, complianceFinalPct: complianceFinalPct,
            complianceIsRealData: complianceIsRealData, mscpBands: mscpBandsSnapshot,
            mscpBandColumns: mscpBandColumnsSnapshot, eaRows: eaRows,
            agentCoveragePct: agentCoveragePct.isEmpty ? nil : agentCoveragePct,
            edrConnectedPct: edrConnectedPct)
    }

    struct WholeFleetFigures {
        var patchPct: Double?
        var patchRows: [PatchStatusRow]?
        var complianceFinalPct: Double?
        var complianceIsRealData = false
        var mscpBands: [String: MSCPBandCounts]?
        var mscpBandColumns: [String: String]?
        var eaRows: [EAResultRow]?
        var agentCoveragePct: [String: Double]?
        var edrConnectedPct: Double?
    }

    /// The summary's `mobile` object from a `mobile-devices-list` snapshot, judged now against
    /// the cached iOS, tvOS and visionOS feeds, with update errors from a `--scan-failures`
    /// snapshot when one exists.
    private func mobileFigures(_ data: Data, updateFailures: Data?, now: Date) -> MobileSummary? {
        return MobileSummary.fromMobileDevicesList(
            data, latestByFeed: SOFAFeedService.mobileLatestByMajor(
                SOFAFeedService.load(dataDir: dataDir).rows),
            staleDays: config.thresholds?.resolvedStaleDays ?? 30, now: now,
            updateErrors: updateFailures.flatMap(Self.mobileUpdateErrorCount))
    }

    /// The same over rows a caller has already partitioned by the fleet scope.
    private func mobileFigures(
        _ rows: [MobileDeviceInventoryItem], updateFailures: Data?, now: Date
    ) -> MobileSummary? {
        MobileSummary.fromInventory(
            rows, latestByFeed: SOFAFeedService.mobileLatestByMajor(
                SOFAFeedService.load(dataDir: dataDir).rows),
            staleDays: config.thresholds?.resolvedStaleDays ?? 30, now: now,
            updateErrors: updateFailures.flatMap(Self.mobileUpdateErrorCount))
    }

    /// Devices a `--scan-failures` snapshot's `error_devices` lists that are not computers (a
    /// device with errors for two products counts once); nil for a summary-only snapshot, whose
    /// empty list says nothing.
    static func mobileUpdateErrorCount(_ data: Data) -> Int? {
        MobileFinding.updateErrors(in: data)?.count
    }

    /// The day's summary for a fleet with no Macs and some mobile devices: `totalDevices` is
    /// 0 and every Mac figure is nil, which every reader treats as unmeasured (never 0%).
    static func mobileOnlySummary(
        date: String, mobileDeviceCount: Int?, mobile: MobileSummary? = nil,
        maps: SummaryDeviceMaps.Fields = .init(),
        collectionSources: [String: String]?, collectedByHost: String?,
        fleetScope: RecordedFleetScope? = nil, wholeFleet: WholeFleetFigures? = nil
    ) -> DailySummary {
        let real = wholeFleet?.complianceIsRealData == true
        return DailySummary(
            date: date, totalDevices: 0, fileVaultPct: nil,
            compliancePct: real ? wholeFleet?.complianceFinalPct.map(Self.round1) : nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: wholeFleet?.edrConnectedPct,
            patchPct: wholeFleet?.patchPct.map(Self.round1),
            source: "jamf-cli", mscpScorePct: real ? wholeFleet?.complianceFinalPct.map(Self.round1) : nil,
            complianceIsProxy: real ? false : nil, mscpBands: wholeFleet?.mscpBands,
            mscpBandColumns: wholeFleet?.mscpBandColumns,
            collectionSources: collectionSources,
            mobileDeviceCount: mobileDeviceCount, collectedByHost: collectedByHost,
            patchPctBasis: wholeFleet?.patchPct == nil ? nil : DailySummary.deviceWeightedPatchBasis,
            securityAgentCoverage: wholeFleet?.agentCoveragePct,
            mobile: mobile, osMajorCounts: maps.osMajor,
            mobileFormFactorCounts: maps.formFactor, lastSeenBuckets: maps.lastSeen,
            osVersionCounts: maps.osVersion, fleetScope: fleetScope)
    }

    /// The day's summary for a Protect-only environment: no Macs and no mobile devices, so
    /// `totalDevices` is 0 and every other figure is nil (unmeasured, never 0%).
    static func protectOnlySummary(
        date: String, collectionSources: [String: String], collectedByHost: String?
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: 0, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", collectionSources: collectionSources,
            mobileDeviceCount: nil, collectedByHost: collectedByHost)
    }

    /// The score's sources from what the summary writer already read, plus the `computers`
    /// snapshot and the SOFA feed, which the summary's Secure Boot, bootstrap token and
    /// XProtect figures need whatever the score lists.
    private static func scoreSources(
        dataDir: URL, computers: Data?,
        patchRows: [PatchStatusRow]?, complianceRows: [DeviceComplianceRow]?,
        eaRows: [EAResultRow]?, computerDates: ComputerDateIndex?,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> SecurityScoreInputs.Sources {
        var sources = SecurityScoreInputs.Sources(
            patchRows: patchRows, complianceRows: complianceRows, computerDates: computerDates,
            eaRows: eaRows)
        sources.computers = computers.flatMap(ComputerScoreFacts.decodeSnapshot)
        sources.sofa = SOFAScoreFeed.load(dataDir: dataDir, onLine: onLine)
        return sources
    }

    /// The summary records Secure Boot, bootstrap token and XProtect shares whether or not the
    /// score lists them; XProtect with the listed grace period, if any.
    private static func summaryFactFactors(
        _ listed: [SecurityScoreFactor]
    ) -> [SecurityScoreFactor] {
        [.secureBoot, .bootstrapToken, .xprotectCurrent].map { kind in
            listed.first { $0.kind == kind } ?? SecurityScoreFactor(kind, weight: 1)
        }
    }

    /// This machine's display name when the workspace is shared, else nil.
    ///
    /// Derived from the data directory rather than a passed-in flag so the
    /// summary writer needs no new parameter threading through its callers.
    static func collectingHostLabel(
        dataDir: URL, syncProbe: CloudStorage.SyncProbe = .live
    ) -> String? {
        guard CloudStorage.isSharedStorage(dataDir, syncProbe: syncProbe) else { return nil }
        return SharedWorkspace.currentHost.display
    }

    /// Map `MSCPComplianceService.BaselineResult` array → `[baselineName: MSCPBandCounts]`
    /// for persistence in `summary.json`.
    ///
    /// Skips baselines with zero total devices (no data seen for that baseline's EA).
    static func mscpBandsMap(from results: [MSCPComplianceService.BaselineResult]) -> [String: MSCPBandCounts] {
        var out: [String: MSCPBandCounts] = [:]
        for result in results {
            guard result.totalDevices > 0 else { continue }
            out[result.name] = bandCountsFromBands(result.bands, noData: result.noDataCount)
        }
        return out
    }

    /// Map `MSCPComplianceService.BaselineResult` array → `[baselineName: failuresCountColumn]`,
    /// parallel to `mscpBandsMap`. The column is the stable identity that lets
    /// `MSCPChartDataBuilder` bridge a later baseline rename in multi-baseline orgs.
    ///
    /// Only baselines with at least one device (present in `mscpBandsMap`) get an
    /// entry; the column is looked up from config (`baselines`) by name, falling
    /// back to the result's own `failuresCountColumn`.
    static func mscpBandColumnsMap(
        from results: [MSCPComplianceService.BaselineResult],
        baselines: [ComplianceBaselineConfig]
    ) -> [String: String] {
        let colByName = Dictionary(
            baselines.map { ($0.name, $0.failuresCountColumn) },
            uniquingKeysWith: { first, _ in first })
        var out: [String: String] = [:]
        for result in results where result.totalDevices > 0 {
            out[result.name] = colByName[result.name] ?? result.failuresCountColumn
        }
        return out
    }

    /// Extract raw integer counts from `[ComplianceBand]` (which carries computed pct
    /// alongside count). Band order matches `ComplianceBandingService.Band.allCases`:
    /// pass, low, medLow, medium, high, noData.
    private static func bandCountsFromBands(
        _ bands: [ComplianceBand],
        noData: Int
    ) -> MSCPBandCounts {
        // bands is always 6 elements in Band.allCases order: pass, low, medLow, medium, high, noData.
        // Index them defensively.
        func count(at index: Int) -> Int { index < bands.count ? bands[index].count : 0 }
        return MSCPBandCounts(
            pass: count(at: 0),
            low: count(at: 1),
            medLow: count(at: 2),
            medium: count(at: 3),
            high: count(at: 4),
            noData: noData
        )
    }

    /// Compute OS-currency percentage from SOFA macOS rows and the fleet OS histogram.
    ///
    /// A device is "current" when its full OS version tuple is >= the latest release for
    /// its own major version in the SOFA feed (e.g., a Sequoia device is current iff on
    /// 15.7.7; a Tahoe device iff on 26.5.1). Devices on a major that SOFA does not
    /// track are excluded from both the numerator and denominator, so a transition fleet
    /// with devices on two majors still returns a meaningful percentage.
    ///
    /// Returns nil when `macOSRows` is empty (SOFA cache absent) or `totalDevices` is 0.
    ///
    /// Exposed as `static` for unit testability — callers pass in the data rather than
    /// relying on `self.dataDir`, so tests need no temp dir.
    static func osCurrentPercent(
        macOSRows: [SOFAFeedService.OSFamilyRow],
        osCounts: [String: Int],
        totalDevices: Int
    ) -> Double? {
        // A Mac with no measured version is in neither the numerator nor the denominator.
        let unmeasured = osCounts.filter { !OSVersionName.isMeasured($0.key) }
            .values.reduce(0, +)
        let measuredDevices = totalDevices - unmeasured
        guard !macOSRows.isEmpty, measuredDevices > 0 else { return nil }
        // Latest version per major, greatest version winning where two rows share
        // a major. Shared with the Overview's macOS Distribution card, so the card's
        // "on current" share and this percentage use one definition of current.
        let latestByMajor = SOFAFeedService.latestByMajor(macOSRows)
        guard !latestByMajor.isEmpty else { return nil }
        // Count devices whose version >= their major's SOFA latest.
        // fleetCurrency internally filters osCounts to the given major, so
        // iterating all entries and summing onLatest cannot double-count a device
        // (each device OS version maps to exactly one major).
        var currentCount = 0
        for (_, familyLatest) in latestByMajor {
            let (onLatest, _) = SOFAFeedService.fleetCurrency(
                latestVersion: familyLatest, osCounts: osCounts)
            currentCount += onLatest
        }
        // A count above the fleet (mixed sources) must not read past 100%.
        return Double(min(currentCount, measuredDevices)) / Double(measuredDevices) * 100.0
    }

    private func pct(of count: Int?, total: Int) -> Double? {
        guard let count, total > 0 else { return nil }
        return Double(count) / Double(total) * 100
    }

    private func parsePercentString(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
        return Double(trimmed)
    }

    private func round1(_ value: Double) -> Double { Self.round1(value) }

    private static func round1(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    // MARK: - Chart sheet rendering

    /// Render trend charts from daily summary snapshots and embed in a "Charts" worksheet.
    ///
    /// Reads `DailySummary` JSON files from `summariesDir`. With 2+ data points produces
    /// line/stacked-area charts. With 1 point produces a bar chart.
    ///
    /// Respects:
    /// - `charts.os_adoption.per_major_charts` — draws the OS adoption chart, one bar per major
    ///   OS version (each version in its `ChartPalette` colour). On when the key is absent, as
    ///   the Customize screen shows it; `false` turns it off.
    /// - `charts.compliance_trend.enabled: false` leaves the mSCP/STIG band trend chart out
    ///   (absent is on); the donuts stay.
    /// - `charts.device_state_trend.enabled` — renders managed/stale trend line chart.
    /// - `compliance.baselines` — when configured, appends mSCP/STIG compliance donut(s) and
    ///   a band trend stackplot (first baseline with data) even when the summaries dir is empty (first-run case).
    ///
    /// - Parameters:
    ///   - workbook: Workbook to append the "Charts" sheet to.
    ///   - summariesDir: Directory containing `summary_*.json` files.
    ///   - pngOutputDir: When non-nil, standalone PNG files are written here alongside
    ///     the xlsx using `ExportNaming` conventions.
    ///   - profile: Profile slug used in `ExportNaming` filenames. Defaults to "".
    func renderChartSheet(
        workbook: Workbook,
        summariesDir: URL,
        pngOutputDir: URL? = nil,
        profile: String = ""
    ) {
        // The Trends screen's patch figure: a day recorded under the per-title mean takes the
        // device-weighted figure from that day's snapshot, so the line does not step at the
        // upgrade.
        let patched = TrendStore.resolvingPatch(
            SummaryJSONParser.parseDirectory(summariesDir), dataDir: dataDir)
        let summaries = TrendStore.resolvingStale(
            patched, rule: config.staleRule, dataDir: dataDir,
            computersMaxAgeHours: ReportConfig.cacheAgeHours(config))
            .sorted { $0.parsedDate < $1.parsedDate }
        let baselines = config.compliance?.resolvedBaselines ?? []

        // Load the mSCP baseline data for the current snapshot — needed even when
        // summaries is empty (first-run case: ea-results exists, summary not yet written).
        let eaSnapshot = try? Self.loadLatestSnapshot(kind: "ea-results", dataDir: dataDir)
        let eaDecoded = eaSnapshot.map { EAResultRow.decodeNewest($0.data) }
        if let eaDecoded, eaDecoded.rows == nil {
            // `.notice` (not `.debug`) so the shape surfaces without verbose logging;
            // `reason` is keys-only (PII-safe).
            AppLogger.platform.notice(
                "ReportEngine.renderChartSheet: ea-results undecodable — \(eaDecoded.reason, privacy: .private)"
            )
        }
        let eaRows = eaDecoded?.rows
        let mscpResults: [MSCPComplianceService.BaselineResult] = {
            guard !baselines.isEmpty, let rows = eaRows else { return [] }
            return MSCPComplianceService.evaluate(rows: rows, baselines: baselines)
        }()
        let hasMSCPData = mscpResults.contains { $0.devicesWithData > 0 }

        // Only open the sheet when there's something to render.
        guard !summaries.isEmpty || hasMSCPData else { return }

        let ws = workbook.addSheet(Self.chartsSheetName)
        ws.setColumnWidth(0, 0, 30)
        var embedRow = 0

        // --- Fleet size trend ---
        if !summaries.isEmpty {
            let fleetPoints = summaries.compactMap { s -> (date: Date, value: Double)? in
                guard s.totalDevices > 0 else { return nil }
                return (s.parsedDate, Double(s.totalDevices))
            }
            if !fleetPoints.isEmpty {
                let series = Self.chartSeries(
                    "Total Computers", .managedDevices, points: fleetPoints, in: summaries,
                    scopeOnly: true)
                if let png = ChartRenderer.lineChart(
                    series: [series], yAxis: .count, title: "Fleet Size Trend", yLabel: "Macs",
                    footnote: ChartRenderer.storyNote([series], yAxis: .count,
                                                       format: config.percentFormat,
                                                       story: config.chartStory),
                    asOf: ChartRenderer.newestPointDate([series])) {
                    ws.insertImage(row: embedRow, col: 0, data: png, filename: "fleet_trend.png",
                                   description: "Line chart of fleet size over time, in Macs.")
                    embedRow += 20
                    writePNG(png, kind: "fleet-trend", profile: profile, to: pngOutputDir)
                }
            }

            // --- FileVault / patch trend (security metrics) ---
            let fvPoints = summaries.compactMap { s -> (date: Date, value: Double)? in
                guard let pct = s.fileVaultPct else { return nil }
                return (s.parsedDate, pct)
            }
            let patchPoints = summaries.compactMap { s -> (date: Date, value: Double)? in
                guard let pct = s.patchPct else { return nil }
                return (s.parsedDate, pct)
            }
            var secSeries: [ChartSeries] = []
            if !fvPoints.isEmpty {
                secSeries.append(Self.chartSeries(
                    "FileVault %", .fileVault, points: fvPoints, in: summaries, scopeOnly: true))
            }
            if !patchPoints.isEmpty {
                secSeries.append(Self.chartSeries(
                    "Patch %", .patch, points: patchPoints, in: summaries))
            }
            if !secSeries.isEmpty {
                if let png = ChartRenderer.lineChart(
                    series: secSeries, yAxis: .percent, title: "Security Metric Trends",
                    yLabel: "Percent of Macs",
                    footnote: ChartRenderer.storyNote(secSeries, yAxis: .percent,
                                                       format: config.percentFormat,
                                                       story: config.chartStory),
                    asOf: ChartRenderer.newestPointDate(secSeries)) {
                    ws.insertImage(
                        row: embedRow, col: 0, data: png, filename: "security_trend.png",
                        description: "Line chart of security controls over time, in % of Macs.")
                    embedRow += 20
                    writePNG(png, kind: "security-trend", profile: profile, to: pngOutputDir)
                }
            }

            // --- Device state trend (managed / stale) ---
            if config.charts?.deviceStateTrend?.enabled == true {
                let stalePoints = summaries.compactMap { s -> (date: Date, value: Double)? in
                    s.staleCount.map { (s.parsedDate, Double($0)) }
                }
                if !stalePoints.isEmpty {
                    let series = Self.chartSeries(
                        "Stale Devices", .stale, points: stalePoints, in: summaries, scopeOnly: true)
                    if let png = ChartRenderer.lineChart(
                        series: [series], yAxis: .count, title: "Stale Device Count Trend",
                        yLabel: "Macs",
                        footnote: ChartRenderer.storyNote([series], yAxis: .count,
                                                           format: config.percentFormat,
                                                           story: config.chartStory),
                        asOf: ChartRenderer.newestPointDate([series])) {
                        ws.insertImage(
                            row: embedRow, col: 0, data: png, filename: "stale_trend.png",
                            description: "Line chart of stale Macs over time.")
                        embedRow += 20
                        writePNG(png, kind: "stale-trend", profile: profile, to: pngOutputDir)
                    }
                }
            }

            // --- OS adoption (on unless per_major_charts is false, like the Customize screen) ---
            if config.charts?.osAdoption?.perMajorCharts ?? ChartsOptions.defaults.perMajorCharts,
               let os = osAdoptionBarData(summaries: summaries),
               let png = ChartRenderer.barChart(data: os.data, yAxis: .percent,
                                                title: OSAdoptionChart.title,
                                                yLabel: OSAdoptionChart.yLabel,
                                                footnote: os.footnote,
                                                asOf: os.asOf) {
                ws.insertImage(row: embedRow, col: 0, data: png, filename: "os_adoption.png",
                               description: "Chart of macOS version adoption over time.")
                embedRow += 20
                writePNG(png, kind: "os-adoption", profile: profile, to: pngOutputDir)
            }
        }

        if hasMSCPData, let note = BoundedFile.partialSentence(kind: "ea-results") {
            ws.write(note, row: embedRow, col: 0, format: .cell)
            embedRow += 2
        }

        // --- mSCP/STIG compliance charts (appended after existing 5) ---
        embedRow = renderMSCPCharts(
            workbook: workbook, ws: ws, embedRow: embedRow,
            mscpResults: mscpResults, baselines: baselines, summaries: summaries,
            eaResultsDate: eaSnapshot?.date,
            trendEnabled: config.charts?.complianceTrend?.isEnabled ?? true,
            profile: profile, pngOutputDir: pngOutputDir
        )
        _ = embedRow  // final row count not needed outside this scope
    }

    /// A Charts-sheet line with the days its definition changed, as the Trends screen marks
    /// them. Patch carries every basis change it always did. A Mac line (`scopeOnly`) is marked
    /// only where a day carries the scope marker, so a workspace with the switch off draws the
    /// sheet as before even across a stale-rule change, which Trends marks on its own screen.
    /// Every line of the sheet is made here.
    static func chartSeries(
        _ label: String, _ metric: TrendSeries.Metric, points: [(date: Date, value: Double)],
        in summaries: [DailySummary], scopeOnly: Bool = false
    ) -> ChartSeries {
        let marked = !scopeOnly || summaries.contains { $0.fleetScope != nil }
        return ChartSeries(
            label: label, color: ChartPalette.cgColor(forMetric: metric), points: points,
            definitionChanges: marked
                ? TrendStore.definitionChangeDates(of: metric, in: summaries) : [],
            definitionChangeReason: marked
                ? TrendStore.definitionChangeReason(of: metric, in: summaries) : nil)
    }

    /// The OS adoption chart's bars: one per macOS major from the newest `inventory-summary`,
    /// named and judged against the cached SOFA feed (`OSAdoptionChart`). Without inventory,
    /// the newest summary's OS-current share as two bars, as before.
    func osAdoptionBarData(
        summaries: [DailySummary]
    ) -> (data: BarChartData, footnote: String?, asOf: Date?)? {
        if let inventory = try? Self.loadLatestSnapshot(kind: "inventory-summary", dataDir: dataDir),
           let rows = try? JSONDecoder().decode(
               [InventorySummaryRow].self, from: inventory.data.nullAsEmptyList) {
            let sofaRows = SOFAFeedService.load(dataDir: dataDir).rows
            guard let (bars, hasFeed) = OSAdoptionChart.figures(rows: rows, sofaRows: sofaRows)
            else { return nil }
            return (OSAdoptionChart.chartData(bars),
                    OSAdoptionChart.footnote(bars, hasFeed: hasFeed), inventory.date)
        }
        guard let pct = summaries.last?.osCurrentPct else { return nil }
        let other = max(0, 100 - pct)
        let data = BarChartData(
            categories: ["On the latest release", "Other"], values: [pct, other],
            colors: ChartPalette.hexes(for: .version, keys: ["Current", "Other"], scheme: .light)
                .map(ChartPalette.cgColor(hex:)),
            valueLabels: [PercentFormat.whole.text(pct), PercentFormat.whole.text(other)])
        return (data, "From the newest daily summary; no inventory summary collected.",
                summaries.last?.parsedDate)
    }

    /// Renders mSCP/STIG compliance charts and embeds them in `ws`.
    ///
    /// Separated from `renderChartSheet` to keep line count per function ≤100.
    /// Returns the updated `embedRow` value so the caller can continue appending.
    private func renderMSCPCharts(
        workbook: Workbook,
        ws: Worksheet,
        embedRow startRow: Int,
        mscpResults: [MSCPComplianceService.BaselineResult],
        baselines: [ComplianceBaselineConfig],
        summaries: [DailySummary],
        eaResultsDate: Date?,
        trendEnabled: Bool,
        profile: String,
        pngOutputDir: URL?
    ) -> Int {
        var embedRow = startRow
        guard !mscpResults.isEmpty else { return embedRow }

        for (idx, result) in mscpResults.enumerated() {
            guard result.devicesWithData > 0 else { continue }

            // Build donut slices (No Data → Pass → Low → Med-Low → Medium → High).
            let slices = MSCPChartDataBuilder.toDonutSlices(result: result)
            // Skip when no slice has any count (baseline produced purely empty data).
            guard slices.contains(where: { $0.count > 0 }) else { continue }

            let baseline = idx < baselines.count ? baselines[idx] : nil
            let footer = BoundedFile.withPartialNote(
                ExportText.complianceDonutFooter(
                    total: result.totalDevices, ruleCount: baseline?.ruleCount),
                kind: "ea-results")

            // Per spec: all six legend rows rendered ("No Data: N (P%)", "Pass (0): N (P%)", …).
            let shownName = result.displayName
            let donutTitle = "\(shownName) — compliance bands, all Macs"
            if let png = ChartRenderer.donutChart(slices: slices, title: donutTitle, footer: footer,
                                                  asOf: eaResultsDate) {
                let fname = "mscp-donut-\(idx).png"
                ws.insertImage(row: embedRow, col: 0, data: png, filename: fname,
                               description: "Donut chart: \(donutTitle).")
                embedRow += 20
                writePNG(png, kind: "mscp-donut-\(sanitizeForFilename(result.name))",
                         profile: profile, to: pngOutputDir)
            }
        }

        // Band trend stackplot — the first baseline with data (`evaluate` returns one result
        // per baseline, in order).
        guard trendEnabled,
              let primary = zip(baselines, mscpResults)
                  .first(where: { $0.1.devicesWithData > 0 })
        else { return embedRow }
        let primaryBaseline = primary.0

        let points = MSCPChartDataBuilder.buildSeries(
            baseline: primaryBaseline, dataDir: dataDir, summaries: summaries)
        guard !points.isEmpty else { return embedRow }

        let stackSeries = MSCPChartDataBuilder.toStackedSeries(points: points)
        let shownBaseline = primary.1.displayName
        let trendTitle = "mSCP/STIG Compliance Trend — \(shownBaseline)"
        // The trend leaves No Data out (no area to stack it in); say how many, so its total
        // is not read against the donut's.
        let noData = points.last?.counts.noData ?? 0
        let cutOff = points.contains(where: \.isSalvaged)
            ? "Some days are from a cut-off file and count only the rows read." : nil
        let notes = [ExportText.bandTrendNoDataNote(noData), cutOff].compactMap { $0 }
        let note = notes.isEmpty ? nil : notes.joined(separator: " ")
        if let png = ChartRenderer.stackedAreaChart(
            series: stackSeries, title: trendTitle, yLabel: "Macs", footnote: note,
            asOf: points.map(\.date).max()) {
            ws.insertImage(row: embedRow, col: 0, data: png, filename: "mscp-band-trend.png",
                           description: "Stacked area chart: \(trendTitle).")
            embedRow += 20
            writePNG(png, kind: "mscp-band-trend", profile: profile, to: pngOutputDir)
        }

        return embedRow
    }

    /// Write a PNG to `dir` using `ExportNaming` conventions.
    /// No-ops when `dir` is nil. Logs a warning on write failure; xlsx embed is unaffected.
    private func writePNG(_ png: Data, kind: String, profile: String, to dir: URL?) {
        guard let dir else { return }
        let name = ExportNaming.filename(kind: kind, profile: profile, ext: "png")
        let url = dir.appendingPathComponent(name)
        do {
            try png.write(to: url, options: .atomic)
        } catch {
            AppLogger.report.warning(
                "[warn] PNG export failed for \(kind, privacy: .public): \(error.englishDescription, privacy: .private)"
            )
        }
    }

    private func sanitizeForFilename(_ s: String) -> String {
        ExportNaming.sanitize(s).prefix(32).description
    }

    /// Routes through `WorkspacePaths.historicalDir(for:)` so that
    /// config-supplied absolute paths are subject to the same containment check
    /// as all other workspace-relative paths. Returns nil and logs when the
    /// profile is invalid or the path escapes the workspace — both are non-fatal
    /// because the summary is a best-effort post-write side effect.
    private func resolvedHistoricalDir(
        profile: String,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> URL? {
        do {
            return try WorkspacePaths.historicalDir(for: profile)
        } catch {
            // Fixed wording: the raw error carries config.yaml text a peer can write.
            let why = WorkspacePaths.refusal(
                of: error, workspace: ProfileService.workspaceURL(for: profile))
            let msg = "[warn] could not resolve historical_csv_dir for '\(profile)': " +
                      "\(why) — summary skipped"
            AppLogger.report.warning("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            return nil
        }
    }

    private func resolvedSummariesDir(
        profile: String,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> URL? {
        if let msg = WorkspacePaths.mistypedHistoryLine(for: profile) {
            AppLogger.report.warning("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            return try? WorkspacePaths.summariesDir(for: profile)
        }
        return resolvedHistoricalDir(profile: profile, onLine: onLine).flatMap {
            WorkspacePaths.confinedFolderOrWarn(
                ["summaries"], under: $0, onLine: onLine ?? CLIBridge.noOpOnLine)
        }
    }

    /// Routes through `WorkspacePaths.archiveDir(for:)` so that config-supplied
    /// absolute archive paths are subject to the workspace containment check.
    /// Nil, with one `[warn]`, when the folder is refused: rotation is skipped rather than
    /// moving reports into a folder the path rules did not confine.
    private func resolvedArchiveDir(
        profile: String,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> URL? {
        do {
            return try WorkspacePaths.archiveDir(for: profile)
        } catch {
            // Fixed wording: the raw error carries config.yaml text a peer can write.
            let why = WorkspacePaths.refusal(
                of: error, workspace: ProfileService.workspaceURL(for: profile))
            let msg = "[warn] could not resolve archive_dir for '\(profile)': " +
                      "\(why) — run rotation skipped"
            AppLogger.report.warning("\(msg, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: msg))
            return nil
        }
    }

    private func stemFromURL(_ url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        // Strip trailing _YYYY-MM-DD or _YYYY-MM-DD_HHmmss timestamp to recover stem.
        let patterns = [
            #/_\d{4}-\d{2}-\d{2}T\d{6}$/#,
            #/_\d{4}-\d{2}-\d{2}_\d{6}$/#,
            #/_\d{8}$/#,
            #/_\d{4}-\d{2}-\d{2}$/#,
        ]
        for pattern in patterns {
            if let match = name.firstMatch(of: pattern) {
                name = String(name[..<match.range.lowerBound])
                break
            }
        }
        return name
    }

    /// One formatter per `dateFromFilename` pattern, in the same order.
    private static let filenameDateFormatters: [DateFormatter] = [
        "yyyy-MM-dd'T'HHmmss", "yyyy-MM-dd'T'HH_mm_ss", "yyyy-MM-dd'T'HH-mm-ss",
        "yyyy-MM-dd_HHmmss", "yyyyMMdd", "yyyy-MM-dd",
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = format
        return formatter
    }

    private func dateFromFilename(_ url: URL, fm: FileManager) -> Date {
        let name = url.deletingPathExtension().lastPathComponent
        // Patterns ordered from most-specific to least-specific.
        // Supports 6 variants:
        //   YYYY-MM-DDTHHMMSS     — compact ISO-8601 (original)
        //   YYYY-MM-DDTHH_MM_SS   — Jamf export default (underscores in time)
        //   YYYY-MM-DDTHH-MM-SS   — hyphen-separated time (some exporter versions)
        //   YYYY-MM-DD_HHMMSS     — underscore separator, compact time
        //   YYYYMMDD              — compact date only
        //   YYYY-MM-DD            — ISO date only
        let patterns: [Regex<Substring>] = [
            #/\d{4}-\d{2}-\d{2}T\d{6}$/#,
            #/\d{4}-\d{2}-\d{2}T\d{2}_\d{2}_\d{2}$/#,
            #/\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}$/#,
            #/\d{4}-\d{2}-\d{2}_\d{6}$/#,
            #/\d{8}$/#,
            #/\d{4}-\d{2}-\d{2}$/#,
        ]
        for (pattern, formatter) in zip(patterns, Self.filenameDateFormatters) {
            guard let match = name.firstMatch(of: pattern) else { continue }
            if let date = formatter.date(from: String(match.0)) { return date }
        }
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        return (attrs?[.modificationDate] as? Date) ?? .distantPast
    }

    // MARK: - Public API: collect

    /// Run all jamf-cli pro collect commands and save JSON snapshots to `dataDir`.
    ///
    /// Mirrors the Python `cmd_collect` function. Each jamf-cli command is run via
    /// subprocess (jamf-cli is a Go binary — not Python). Results are saved as named
    /// JSON files under `dataDir/<kind>/`.
    ///
    /// - Parameters:
    ///   - profile: jamf-cli profile slug.
    ///   - workspacePaths: Typed path constants for the workspace.
    ///   - onLine: Progress callback; receives log lines in real time.
    /// Per-device commands that hit every device under management and are
    /// expensive on on-prem Jamf servers. The Settings "Skip expensive
    /// collections" toggle filters these out of the manual refresh path.
    /// Scheduled collects (run via the background item → HeadlessRun.swift) ignore the
    /// toggle and always include them.
    /// Kinds that ran this cycle and served stale cache: present in `outcomes`
    /// (so they were actually attempted, not filtered out by tier or cadence)
    /// but absent from `savedKinds` (so nothing was written). Sorted for a
    /// stable log line.
    ///
    /// The rule is deliberately about the snapshot, not the exit code. An
    /// earlier version also filtered on `exitCode != 0 && != 7`, which mutation
    /// testing showed to be both redundant and wrong: redundant because exit 7
    /// normally *does* save (so `savedKinds` already excludes it), and wrong
    /// because when exit 7 returns empty or non-JSON output nothing is saved and
    /// the operator is genuinely being served stale cache. Exit 0 with unusable
    /// output has the same shape. "Did data land?" is the only question the
    /// `[partial]` marker is answering, so it is the only one asked here.
    static func degradedKinds(
        outcomes: [CollectOutcome], savedKinds: Set<String>
    ) -> [String] {
        outcomes
            .map(\.kind)
            .filter { !savedKinds.contains($0) }
            .sorted()
    }

    /// Exit codes worth one immediate in-run retry.
    ///
    /// 1 is jamf-cli's generic failure — on on-prem Jamf Pro that is
    /// overwhelmingly a request timeout on a heavy per-device query, and it
    /// clears on a second attempt often enough to be worth 3 seconds. 6 is
    /// HTTP 429, which is a retry instruction by definition.
    ///
    /// Deliberately excluded: 2 (usage — deterministic, a caller bug), 3 (401)
    /// and 5 (403) (credential/privilege state won't change in 3 seconds, and
    /// hammering an auth endpoint risks lockout), 4 (404 — the resource does
    /// not exist), 7 (partial success, already saved), and `exitCodeTimedOut`: a call that
    /// stalled for the whole limit is not a blip, and a second wait would hold the tick lock
    /// for another `collectKindTimeout`. The next run retries it like any other failed kind.
    static let retryableExitCodes: Set<Int32> = [1, CLIBridge.exitCodeRateLimited]

    /// Seconds one collect kind's jamf-cli call gets before it is stopped and recorded failed
    /// (`exitCodeTimedOut`). A stalled on-prem `ea-results --all` is slow but legitimate well
    /// inside this; the limit only keeps a wedged call from holding the tick lock for good.
    static let collectKindTimeout: TimeInterval = 60 * 60

    /// Seconds one patch-definition call gets (one title; it makes a few requests).
    static let patchDefinitionTimeout: TimeInterval = 180

    /// Seconds the auth confirmation probe gets, the allowance of `ConnectionCheck`'s calls.
    static let authProbeTimeout: TimeInterval = JamfCLIProbe.defaultTimeout

    /// How a failed attempt's exit code reads in a log line.
    /// Why one title's definitions did not land, for its `[warn]` line: a run that never
    /// started, an exit code (worded by `exitText`), or exit 0 with nothing on stdout.
    static func patchDefinitionFailureText(_ result: (Int32, Data)?) -> String {
        guard let (code, data) = result else { return "failed (jamf-cli did not start)" }
        if code == CLIBridge.exitCodeTimedOut { return "timed out" }
        if code == 0 && data.isEmpty { return "failed (no data returned)" }
        return "failed (\(exitText(code)))"
    }

    static func exitText(_ code: Int32) -> String {
        code == CLIBridge.exitCodeTimedOut
            ? "timed out (no answer within the time limit)"
            : "exit \(code)"
    }

    /// Delay before the single in-run retry. Long enough for a transient
    /// server-side blip to clear, short enough not to stretch a 30-kind
    /// collect meaningfully when several kinds fail.
    static let retryDelayNanoseconds: UInt64 = 3_000_000_000

    static let expensivePerDeviceKinds: Set<String> = [
        "ea-results",
        "patch-device-failures",
        "update-device-failures",
        "device-compliance",
        // 2.8.0 per-device scan phase (ReportEngine+DeviceScan).
        "ddm-device-status",
        "mdm-command-health",
    ]

    /// Kinds served only by the Jamf Platform API. On a Jamf Pro instance
    /// profile (`auth-method: oauth2`) these four fail on every run forever —
    /// silently before 2.7.0, and as a permanently red health strip plus an
    /// hourly retry loop after it. The views that render them are already
    /// gated on the profile's auth method (`JamfCLIProfile.auth`); collect agrees.
    static let platformOnlyKinds: Set<String> = [
        "compliance-devices",
        "compliance-rules",
        "ddm-status",
        "blueprint-status",
        platformAuditKind,
    ]

    /// The Jamf Protect and Jamf Security Cloud sources: each runs as a login of its own, so a
    /// not-due skip of one proves that login, never the Jamf Pro one.
    static let addOnKinds: Set<String> = Set(
        (protectCommandMatrix(profile: "") + securityCommandMatrix(profile: "")).map(\.kind))

    /// Starts the plan line that names the profile the Platform kinds run as, when it is not the
    /// Jamf Pro one. `CollectHonestyWatcher` reads it to tell a Platform kind's not-due skip
    /// (another credential) from a Jamf Pro one.
    static let platformRunsAsPlanPrefix = "[plan] Platform API kinds run as "

    /// `pro audit --checks platform` run as `profiles.platform`: the Platform checks a Jamf Pro
    /// (OAuth2) login skips, collected only when the Platform kinds run as another profile.
    static let platformAuditKind = "audit-platform"
    /// The kinds `pro audit` writes; with no findings it prints nothing and exits 0.
    static let auditKinds: Set<String> = ["audit", platformAuditKind]

    /// Kinds whose empty list is `[]`, never `null`: the app writes the file (the failure scans,
    /// the per-device scan, the merged benchmark payload), saves the command's empty answer as
    /// `[]` (`auditPayload`), or the command was captured printing `[]` for no rows (the Jamf Pro
    /// computer list, captured 2026-12-20, and `pro report duplicate-serials`, captured
    /// 2026-12-21; both at `jamf-cli-json-shapes.md:21`, "An empty list"). A saved `null` there
    /// is a damaged or unfinished file, so no reader takes it as no rows or as checks that
    /// completed with no findings, and a fleet is never read as 0 Macs from it. A kind with no
    /// capture of its empty form (`group-tools-analyze`, source only) keeps the default that
    /// `null` is no rows.
    static let emptyIsNeverNullKinds: Set<String> = auditKinds.union([
        "patch-device-failures", "update-device-failures", "ddm-device-status",
        "mdm-command-health", "compliance-devices", "compliance-rules",
        "computers", "computers-list", "computers_list", "duplicate-serials",
    ])

    /// `data` for a decode of the list a snapshot of `kinds` holds: a `null` file reads as no rows
    /// except for a kind in `emptyIsNeverNullKinds`, which keeps its bytes and fails the decode.
    static func listBytes(_ data: Data, kinds: [String]) -> Data {
        kinds.contains(where: emptyIsNeverNullKinds.contains)
            ? data.unwrappingResults : data.nullAsEmptyList
    }

    /// Kinds Jamf Account cannot grant a tenant-level Platform API integration: it offers neither
    /// the Compliance Benchmarks nor the Blueprints permission at that level.
    static let environmentLevelKinds: Set<String> = [
        "compliance-devices",
        "compliance-rules",
        "blueprint-status",
    ]

    /// The profile's auth method when it positively rules out
    /// `platformOnlyKinds`; nil for a platform profile and — deliberately —
    /// for an unknown method. Unknown fails toward collecting: never skip a
    /// kind because we could not ask.
    static func platformSlotApplies(
        separateProfile: Bool, profileAuthIsPlatform: Bool, platformSlotSet: Bool,
        source: EnvironmentProfiles.Source
    ) -> Bool {
        // Under a block the Platform kinds run only through the slot, which may name the
        // workspace's own profile (a Platform API workspace).
        separateProfile || (source == .profilesBlock && platformSlotSet)
            || (profileAuthIsPlatform && source == .legacyKeys)
    }

    static func nonPlatformAuthMethod(_ authMethod: String?) -> String? {
        guard let method = JamfCLIAuthMethod(raw: authMethod), !method.isPlatform else {
            return nil
        }
        return method.rawValue
    }

    /// Every snapshot kind `collect` produces, in the order the engine
    /// fetches them. PR-22 T-1: used by `CollectionTier` tests to verify
    /// every kind has a tier assignment, and (T-8) as the iteration
    /// surface when filtering by tier + cadence. Must stay in sync with
    /// the `commands` array inside `collect(profile:...)` —
    /// `CollectionTierLookupTests.testEveryTieredKindIsKnownToReportEngine`
    /// enforces this in CI.
    static let knownCollectKinds: [String] = [
        "overview",
        "security",
        "patch-status",
        "patch-device-failures",
        "update-status",
        "update-device-failures",
        "inventory-summary",
        "device-compliance",
        "policy-status",
        "classic-macos-profiles",
        "app-status",
        "software-installs",
        "computer-extension-attributes",
        "ea-results",
        "profile-status",
        "mobile-devices-list",
        "compliance-devices",
        "compliance-rules",
        "ddm-status",
        "blueprint-status",
        "computers",
        // Per-Mac sections Management Health reads (jamf-cli 1.38.0+), reduced before disk.
        computerCertificatesKind,
        computerLocalAccountsKind,
        computerStorageKind,
        "policies",
        "scripts",
        "packages",
        "smart-computer-groups",
        "groups",
        "sites",
        "buildings",
        "departments",
        "advanced-mobile-device-searches",
        "classic-computer-groups",
        "classic-mobile-device-groups",
        "categories",
        "classic-ios-profiles",
        "device-enrollment-instances",
        // Health audit — cheap single call; see collect command matrix entry above.
        "audit",
        "audit-platform",
        // Duplicate-serial records (v1.23.0+) — data-integrity aggregate query.
        "duplicate-serials",
        // Server-health (jamf-cli 1.38.0+): the built-in CA's expiry.
        "certificate-authority",
        // Server-health: Jamf Pro's own notifications, by type.
        "jamf-pro-notifications",
        // Server-health: volume purchasing token expiry and licence counts.
        "volume-purchasing-locations",
        // Server-health: the newest ADE sync state per instance.
        "device-enrollment-syncs",
        // The server's version, which "Jamf binary behind" compares each Mac with.
        "jamf-pro-version",
        // Management settings (jamf-cli 1.38.0+): read as facts, with their last change.
        "sso-settings",
        // Server-health: the SSO signing certificate's expiry (1.38.0+).
        "sso-certificate",
        "client-check-in",
        "re-enrollment",
        "log-flushing",
        // The enrollment safety net (jamf-cli 1.38.0+): ADE assignments and prestage membership.
        "ade-devices",
        "computer-prestage-scope",
        // How many apps the server restricts (jamf-cli 1.38.0+); the count only is saved.
        "restricted-software",
        // Admin hygiene counts (jamf-cli 1.38.0+), collected only when opted in.
        "laps-pending-rotations",
        "admin-accounts",
        "api-integrations",
        // The mass-action log (jamf-cli 1.40.0+), opt-in; counts only.
        actionLogsKind,
        // Deployment health (jamf-cli 1.35.0+): App Installers deployments and patch policies.
        "app-installers-deployments",
        "patch-policies",
        // Patch titles and their packages (jamf-cli 1.38.0+), read beside patch policies.
        "patch-title-configurations",
        // jamf-cli's cross-product HTML dashboard (1.31.0+), saved as `.html`.
        "dashboard",
        // SOFA OS currency and patch release dates — post-loop steps, not argv-matrix.
        "sofa",
        "patch-release-dates",
        // 2.8.0 per-device scan phase — written by ReportEngine+DeviceScan, not the argv matrix.
        "ddm-device-status",
        "mdm-command-health",
    ]

    /// Fetch jamf-cli snapshots for `profile`, filtered by:
    ///
    /// - `tiers` (PR-22 T-9): which tier(s) to fetch. Default is all three
    ///   (Refresh + Inventory + Scan). Snapshot-only schedule mode (T-10)
    ///   narrows to `[.refresh]` so only cheap KPI commands run.
    /// - `skipExpensive` (PR-16): when true, removes the four cold-tier
    ///   per-device commands regardless of cadence. Settings toggle.
    /// - `force`: when `false` (the default), skips the entire collection loop
    ///   if a valid `summary_<today>.json` already exists for the profile —
    ///   i.e., a full collect already completed today. Passes `force: true` for
    ///   ad-hoc Refresh so manual refreshes are never skipped.
    /// - Cadence: per-report time-since-last-run check; uses
    ///   `CadenceResolver.cadence(forReport:)` for the fixed cloud cadence and
    ///   `StateFileStore` for the last-success timestamp. State is written on
    ///   successful save so a crashed/skipped run does not advance the boundary.
    ///   A `force: true` call bypasses the cadence check entirely.
    ///
    /// Log-prefix conventions for skip lines (operators read these in the
    /// Runs view to understand why a report didn't update):
    ///
    /// - `[skip] <kind>: tier <t> not selected` — tier filter
    /// - `[skip] <kind>: not due (last: ..., cadence: ...)` — cadence check
    /// - `[info] skipping per-device commands (...)` — PR-16 skipExpensive
    /// - `[info] already collected today — skipping (use Refresh to force)` — once-per-day guard
    /// One jamf-cli command's outcome in the collect loop, for the auth-dead verdict.
    struct CollectOutcome: Equatable, Sendable {
        let kind: String
        let exitCode: Int32
        /// A refusal or "not set up" answer of a server-health kind: advice, not a failure,
        /// so the loop keeps it out of every verdict.
        var advisory = false
        /// The failed attempt's classified cause; nil for successes and launch failures.
        var cause: FailureCause.Kind? = nil
    }

    /// The server-health sources: credentials and server-side processes that fail quietly.
    static let serverHealthKinds: Set<String> = Set([
        "certificate-authority", "jamf-pro-notifications", "volume-purchasing-locations",
        "device-enrollment-syncs",
    ]).union(serverHealthOptInKinds).union(serverStateKinds)
    /// How the server is set up (wave A's reversal, 2.13 amendment): read as facts, never
    /// graded, but with every server-health rule (quiet refusal, call limit, reduction).
    static let serverStateKinds: Set<String> = [
        "sso-settings", "sso-certificate", "client-check-in", "re-enrollment", "log-flushing",
        patchTitleConfigurationsKind,
        "ade-devices", "computer-prestage-scope", restrictedSoftwareKind,
    ]
    /// Patch titles with their packages, read beside `patch-policies` (2.13 amendment, part 2).
    static let patchTitleConfigurationsKind = "patch-title-configurations"
    /// The server-health sources that need a privilege reaching secrets or accounts: off until
    /// `jamf_cli.collect_opt_in` lists them (`SharedConfigPin.collectOptIn`).
    static let serverHealthOptInKinds: Set<String> = [
        "laps-pending-rotations", "admin-accounts", "api-integrations", actionLogsKind,
    ]
    /// The Jamf Pro log of mass actions (jamf-cli 1.40.0+), read as counts. Opt-in, and it keeps the
    /// run's kind limit: `--all` walks a log that only grows.
    static let actionLogsKind = "action-logs"
    /// The arguments one kind's read runs with, for the collect and for its timing: only the
    /// action log depends on the run's time.
    static func runArguments(kind: String, _ base: [String], now: Date) -> [String] {
        kind == actionLogsKind ? actionLogsArguments(base, now: now) : base
    }
    /// The action log walk bounded server-side: rows created since the day before the reduction's
    /// window opens, or not in a finished status, so a waiting action of any age is still read.
    /// `out=` lists the finished statuses the server accepts on every release (a filter naming
    /// PROCESSING or AWAITING_APPROVAL is a 400 on 11.34), so a status a later release adds reads
    /// as unfinished. RSQL: a comma is or. The reduction still cuts the window itself. A finished row
    /// the server holds with no `createdTime` is most likely not matched by `ge`, so it is not read.
    static func actionLogsArguments(_ base: [String], now: Date) -> [String] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'00:00:00.000'Z'"
        let since = formatter.string(
            from: now.addingTimeInterval(-Double(ServerHealth.ActionLogs.windowDays + 1) * 86_400))
        return base + ["--filter",
                       "createdTime=ge=\(since),status=out=(COMPLETED,FAILED,MIXED,CANCELED)"]
    }
    /// These calls are small; a hung one must not hold the run for the 60-minute kind limit.
    static let serverHealthTimeout: TimeInterval = 180
    /// The deployment-health lists (wave C), judged per row against the organization's levels.
    static let deploymentKinds: Set<String> = ["app-installers-deployments", "patch-policies"]
    /// The limit for one kind's call: the small server-health and deployment lists get
    /// `serverHealthTimeout`, everything else the run's kind limit.
    /// The ADE device list is the size of the fleet and the action log only grows, so both keep
    /// the run's kind limit.
    static func callTimeout(for kind: String, kindTimeout: TimeInterval) -> TimeInterval {
        (serverHealthKinds.contains(kind) || deploymentKinds.contains(kind)
            || kind == jamfProVersionKind) && kind != adeDevicesKind && kind != actionLogsKind
            ? min(kindTimeout, serverHealthTimeout) : kindTimeout
    }
    /// The server's version: one small call the Platform API also serves, so it is not a
    /// server-health kind (those are skipped on a Platform login).
    static let jamfProVersionKind = "jamf-pro-version"
    /// Kinds whose exit 4 means the feature is not set up on this server, not a fault.
    static let notSetUpOnExit4Kinds: Set<String> =
        serverHealthKinds.union(["app-installers-deployments"])
    /// Of those, the kinds quiet on exit 4 only until they first land: a Jamf Cloud server that
    /// answered once and later says not found has a real fault, not a feature that went away.
    static let untilFirstLandingKinds: Set<String> =
        Set(["app-installers-deployments"]).union(serverStateKinds)

    /// Whether a collect's per-command outcomes mean the profile's credentials are
    /// dead (vs a partial failure that should fall back to cache).
    ///
    /// Auth-dead requires no kind to have landed this run (`savedKinds.isEmpty`) and
    /// at least one `exit 3` (HTTP 401 — expired/revoked). A landed kind proves the
    /// credentials work, so a co-occurring 401 is transient/per-endpoint and falls
    /// back to cache. An exit code alone proves nothing — some commands exit 0 after
    /// a failed fetch (spec §13.2) — so `savedKinds` is the only evidence of success.
    /// An empty outcome set is never auth-dead. When Platform kinds ran on a profile of their
    /// own, the caller passes the Jamf Pro group (`jamfProGroup`).
    static func isCollectAuthDead(_ outcomes: [CollectOutcome], savedKinds: Set<String>) -> Bool {
        guard !outcomes.isEmpty, savedKinds.isEmpty else { return false }
        return outcomes.contains(where: isCredentialRejection)
    }

    static func isCredentialRejection(_ outcome: CollectOutcome) -> Bool {
        FailureCause.isRejectedSignIn(exitCode: outcome.exitCode, cause: outcome.cause)
    }

    /// Whether a collect's per-command outcomes represent a total outage where live
    /// calls were attempted but ALL failed with zero successes and no HTTP 401 signals.
    ///
    /// This catches the case where the server is unreachable, jamf-cli is broken, or
    /// every call exits non-zero for reasons unrelated to auth (exit 1 network error,
    /// exit 4 not-found, exit 5 permission denied, exit 6 rate-limited). Without this
    /// guard such a run would fall through to SOFA + `emitSummaryJSON`, writing a
    /// today-stamped summary built entirely from stale cache and marking the run as
    /// success. Auth-dead (`isCollectAuthDead`) is checked first at the call site, so
    /// this function is only reached when no 401 was present.
    ///
    /// Field defect (production, jamf-cli 1.21.1, 2026-07): a freshness collect that
    /// skipped every healthy kind as "not due" (fresh cache from a prior run) and then
    /// only attempted the chronically-failing residue — Platform-API 404s (exit 1) plus
    /// `duplicate-serials` on a pre-1.23 binary (exit 2, unrecognized subcommand) — was
    /// misdiagnosed as a total outage even though the server was demonstrably reachable
    /// a minute earlier. Two refinements fix that without weakening the real-outage case:
    ///
    /// - `skippedNotDueCount`: a cadence "not due" skip is recent proof the server and
    ///   jamf-cli both work, so any skip at all vetoes the dead verdict for this run.
    /// - exit 2 (`CLIBridge.exitCodeUsage` — bad flags / unrecognized subcommand, e.g. a
    ///   too-new command on an old binary) says nothing about server reachability and is
    ///   excluded from the "failure" evidence; an all-exit-2 run is a broken invocation,
    ///   not an outage, and only warns per-kind.
    ///
    /// The caller passes the Jamf Pro group (`jamfProGroup`) when Platform kinds ran on their
    /// own profile.
    ///
    /// Returns false for an empty outcome set, when any kind landed a snapshot this run, when
    /// at least one kind was skipped as not due, and for a failure set that is exit-2-only.
    /// An exit code is not evidence of success: `pro report update-status` exits 0 after both
    /// its fetches fail (connection-access spec §13.2), so success means data reached disk.
    static func isCollectDead(
        _ outcomes: [CollectOutcome], savedKinds: Set<String>, skippedNotDueCount: Int = 0
    ) -> Bool {
        guard !outcomes.isEmpty, savedKinds.isEmpty else { return false }
        guard skippedNotDueCount == 0 else { return false }
        return outcomes.contains { $0.exitCode != CLIBridge.exitCodeUsage }
    }

    /// Causes that show Jamf answered: a missing permission (a 403, exit 5, or a patch
    /// `fetch_error` 403), Jamf Pro's own 503 for Managed Software Update Plans turned off,
    /// and benchmark titles the tenant's listing does not contain. An exit code alone is not
    /// enough: `update-status` exits 0 after its fetches fail (spec §13.2).
    static let causesShowingJamfAnswered: Set<FailureCause.Kind> = [
        .missingPermission, .softwareUpdatePlansOff, .noConfiguredBenchmark,
    ]

    /// Whether a dead run still runs the device scan before it fails (#207 G17): every call
    /// that counts toward the verdict failed with a cause in `causesShowingJamfAnswered`. The
    /// scan reads the cached `computers`, not those reports.
    static func deadRunAllowsDeviceScan(_ outcomes: [CollectOutcome]) -> Bool {
        outcomes.filter { $0.exitCode != CLIBridge.exitCodeUsage }.allSatisfy {
            $0.cause.map(causesShowingJamfAnswered.contains) ?? false
        }
    }

    /// The outcomes and landed kinds the dead verdicts judge (spec 7.2, D20): those that ran as
    /// the Jamf Pro profile. Platform-only kinds on a profile of their own are another
    /// credential: they never make the run dead, and never keep a dead Jamf Pro run alive.
    static func jamfProGroup(
        outcomes: [CollectOutcome], savedKinds: Set<String>, platformSeparate: Bool
    ) -> (outcomes: [CollectOutcome], savedKinds: Set<String>) {
        guard platformSeparate else { return (outcomes, savedKinds) }
        return (outcomes.filter { !platformOnlyKinds.contains($0.kind) },
                savedKinds.subtracting(platformOnlyKinds))
    }

    /// What a dead run's failures say, for its message (spec §9.6).
    enum DeadRunCause: Equatable, Sendable {
        case outage
        /// Every failure was a missing permission: Jamf answered, nothing was readable.
        case noPermission
        /// A failure named a rejected scope ID. One is enough: Jamf Pro commands on a gateway
        /// profile drop the 404 body (spec §14.1), so they never name it themselves.
        case rejectedID
        /// A failure was a locked login keychain: every call fails the same way, exit 1, so it
        /// would otherwise read as an outage.
        case keychainLocked
        /// Every call was refused at sign-in (exit 3, not a connection failure): a rotated or
        /// expired secret or key. Only a caller with no auth-dead probe asks for it
        /// (`deadRunCause`).
        case credentialsRejected
    }

    /// Exit-2 outcomes are left out, as in `isCollectDead`: a usage error says nothing about
    /// access.
    ///
    /// `countsSignInRejection` is for School and Protect, which have no auth-dead probe. Jamf Pro
    /// leaves it off: its probe judges rejected credentials (`authExpired`), and a dead verdict
    /// the probe let through is not overruled here.
    static func deadRunCause(
        _ outcomes: [CollectOutcome], countsSignInRejection: Bool = false
    ) -> DeadRunCause {
        let judged = outcomes.filter { $0.exitCode != CLIBridge.exitCodeUsage }
        let causes = judged.map(\.cause)
        if causes.contains(.keychainLocked) { return .keychainLocked }
        if causes.contains(where: { $0 == .scopeRejected || $0 == .unknownEnvironment }) {
            return .rejectedID
        }
        if !causes.isEmpty, causes.allSatisfy({ $0 == .missingPermission }) {
            return .noPermission
        }
        // `.other` is the classifier's "exit 3 and nothing more specific"; no cause on record is
        // one that was lost, which cannot be told from an unreachable server.
        if countsSignInRejection, !judged.isEmpty,
           judged.allSatisfy({ isCredentialRejection($0) && $0.cause == .other }) {
            return .credentialsRejected
        }
        return .outage
    }

    /// The cause of a Protect-only run's dead verdict, from what this run's calls answered. A
    /// kind that landed, even signature or installer metadata, shows the login works, so the
    /// verdict is an outage.
    static func protectDeadRunCause(
        attempts: [CollectOutcome], landed: [String]
    ) -> DeadRunCause {
        landed.isEmpty ? deadRunCause(attempts, countsSignInRejection: true) : .outage
    }

    /// What a Protect collect's calls answered, for a caller that sets `protectAttempts`.
    final class OutcomeCollector: Sendable {
        private let list = Mutex<[CollectOutcome]>([])
        func append(_ outcome: CollectOutcome) { list.withLock { $0.append(outcome) } }
        var outcomes: [CollectOutcome] { list.withLock { $0 } }
    }

    @TaskLocal static var protectAttempts: OutcomeCollector?

    /// Confirmation probe run before honoring an `isCollectAuthDead` verdict — one
    /// cheap `pro auth token` call, checked for exit 0. Injectable for tests; defaults
    /// to `defaultAuthConfirmationProbe`, which spawns the real jamf-cli.
    ///
    /// Field defect (production, jamf-cli 1.21.1, 2026-07): a scan-tier run made
    /// exactly ONE live call — `patch-device-failures`, the most API-expensive
    /// command — which 401'd, while the same morning's freshness run had already
    /// collected six other kinds successfully on the same profile and a direct
    /// `jamf-cli doctor` HEAD probe passed. `isCollectAuthDead` correctly reads
    /// "zero successes + a 401 in this run's outcomes" — but that single endpoint's
    /// 401 is not proof the credentials themselves are dead; a long-running
    /// per-device command can 401 mid-flight (token expiry inside the call, or a
    /// server-side token quirk on that endpoint) while the stored credentials
    /// remain valid. This probe disproves the "dead" hypothesis before the app
    /// aborts a run — and, on a weekly schedule, sticks a Failing banner for a week.
    ///
    /// Invariant this probe depends on: `collect` (and therefore this probe)
    /// must never run for a Jamf School profile — School authenticates with
    /// an API key, not OAuth2, so `pro auth token` has no School equivalent
    /// and a probe against one would be meaningless. Callers are responsible
    /// for keeping that true (e.g. `CollectRouter` dispatches School profiles
    /// to `schoolCollect` instead). It runs unconditionally here rather than
    /// gating a second time on product type — there is no School-side
    /// auth-confirmation call to substitute.
    typealias AuthConfirmationProbe = @Sendable (
        _ profile: String,
        _ bin: URL
    ) async -> AuthProbeResult

    /// What the confirmation probe found. `unconfirmed` is a probe that gave no answer (it
    /// timed out): neither proof that the credentials work nor proof that they are dead.
    /// A Bool literal reads as `alive` or `rejected`.
    enum AuthProbeResult: Equatable, Sendable, ExpressibleByBooleanLiteral {
        case alive
        case rejected
        case unconfirmed

        init(booleanLiteral value: Bool) { self = value ? .alive : .rejected }
    }

    /// Production `AuthConfirmationProbe`: runs `pro auth token` and treats exit 0
    /// as alive and another exit as `rejected`, which throws. A call that got no answer from
    /// the server (timed out, unreachable, or jamf-cli did not start) is `unconfirmed`, which
    /// does not.
    static let defaultAuthConfirmationProbe: AuthConfirmationProbe =
        authConfirmationProbe(timeout: authProbeTimeout)

    /// `--refresh` forces an exchange; plain `auth token` echoes the cached token file.
    static func authRefreshArguments(profile: String) -> [String] {
        ["-p", profile, "pro", "auth", "token", "--refresh", "--output", "json", "--no-input"]
    }

    /// The real probe with a limit.
    static func authConfirmationProbe(timeout: TimeInterval) -> AuthConfirmationProbe {
        { profile, bin in
            let probeBridge = CLIBridge()
            let stderr = StderrSignalWatcher()
            guard let (exitCode, stdout) = try? await probeBridge.runAndCapture(
                executable: bin,
                arguments: authRefreshArguments(profile: profile),
                environment: CLIBridge.environmentForJamfCLI(),
                timeout: timeout,
                onLine: stderr.forwarding(to: { _ in })
            ) else {
                return .unconfirmed
            }
            if exitCode == CLIBridge.exitCodeTimedOut { return .unconfirmed }
            if exitCode != 0, stderr.connection.reading(stdout).isOutage { return .unconfirmed }
            return exitCode == 0 ? .alive : .rejected
        }
    }

    /// What `collect` must do once an `isCollectAuthDead(outcomes, savedKinds:)`
    /// verdict has been resolved with the confirmation probe.
    enum AuthDeadDecision: Equatable {
        /// The probe confirmed credentials are alive — warn (naming the 401'd
        /// kinds) and let the run continue as an ordinary partial failure.
        case confirmedAlive(warnedKinds: [String])
        /// The probe could not confirm auth is alive — abort as before.
        case confirmedDead(failedCount: Int)
        /// The probe timed out: nothing is known about the credentials. Not auth-dead, so the
        /// run goes on to the outage guard and the kinds keep the result they got.
        case unconfirmed(warnedKinds: [String])
    }

    /// Resolves the auth-dead branch: runs the confirmation `probe` ONLY when
    /// `isCollectAuthDead(outcomes, savedKinds:)` is true (never for a healthy run
    /// or one with no 401 evidence), and returns `nil` when there is nothing to
    /// resolve. Isolated from the process-spawning `collect` loop so it is directly
    /// testable with a spy probe — no jamf-cli binary required.
    static func evaluateAuthDead(
        outcomes: [CollectOutcome],
        savedKinds: Set<String>,
        profile: String,
        bin: URL,
        probe: AuthConfirmationProbe
    ) async -> AuthDeadDecision? {
        guard Self.isCollectAuthDead(outcomes, savedKinds: savedKinds) else { return nil }
        let authFailedKinds = outcomes.filter(isCredentialRejection).map(\.kind)
        switch await probe(profile, bin) {
        case .alive: return .confirmedAlive(warnedKinds: authFailedKinds)
        case .rejected: return .confirmedDead(failedCount: authFailedKinds.count)
        case .unconfirmed: return .unconfirmed(warnedKinds: authFailedKinds)
        }
    }

    /// Whether a `collect` call that returned normally actually ran its loop.
    ///
    /// The two early returns collected nothing, and a caller chaining more work
    /// onto the collect must not treat them as a run: `CollectRouter` runs Jamf
    /// Protect only after `.collected`, so a Mac that stood down for a peer does
    /// not fetch Protect while the peer holds the workspace claim.
    enum CollectDisposition: Equatable, Sendable {
        /// The collect loop ran to the end (whatever landed, failed or was not due).
        case collected
        /// Skipped by the once-per-day guard: a full collect already ran today.
        case alreadyCollected
        /// Stood down for another Mac working in this shared workspace.
        case stoodDown
    }

    /// What the collect gate decided for an environment.
    enum EnvironmentGate: Equatable, Sendable {
        case proceed(holdsClaim: Bool, coordinating: Bool)
        case stop(CollectDisposition)
    }

    /// The once-per-day guard, then `coordinationGate`: `CollectRouter` asks before any product
    /// runs, so a stop covers Jamf Pro, Jamf School and Jamf Protect alike. The caller releases
    /// the claim when `holdsClaim` is true and stamps activity when `coordinating` is.
    static func environmentGate(
        workspace: WorkspaceID, workspacePaths: WorkspacePaths.Type, tiers: Set<CollectionTier>,
        force: Bool, now: Date,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) -> EnvironmentGate {
        // Once-per-day collect guard: skip the expensive jamf-cli loop when a valid
        // summary for today already exists, unless the caller passes force: true.
        // Placed before the jamf-cli binary check so it short-circuits without
        // requiring jamf-cli to be installed (testable without the binary).
        // Mirrors the emitSummaryJSON first-run-of-day check (required keys: date,
        // totalDevices, source). Ad-hoc Refresh paths pass force: true so they are
        // never gated by a prior scheduled collect.
        //
        // Only a FULL collect (all tiers) is gated here. A tier-scoped collect (e.g.
        // the weekly managed-scan run, tiers [.scan]) must fall through to the
        // per-kind cadence check below, or its tier — skipped by the daily freshness
        // run that already wrote today's summary — would never be collected. The
        // per-kind cadence check already prevents redundant work, so dropping the
        // coarse day-guard for tier subsets is safe.
        let isFullCollect = tiers == Set(CollectionTier.allCases)
        // The tick's same-day retry skips the guard: today's summary is what the failed run wrote,
        // and the per-kind cadence below still fetches only what has not landed.
        if !force, !isSameDayRetry, isFullCollect,
           let summariesDir = try? workspacePaths.summariesDir(for: workspace.name) {
            let today = SummaryJSONParser.dateFormatter.string(from: now)
            let summaryFile = summariesDir.appendingPathComponent("summary_\(today).json")
            if let data = try? BoundedFile.read(
                   summaryFile, limit: SummaryJSONParser.maxSummaryFileBytes,
                   followSymlinks: false),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               obj["date"] != nil, obj["totalDevices"] != nil, obj["source"] != nil {
                let msg = "[info] already collected today — skipping (use Refresh to force)"
                AppLogger.collect.info("\(msg, privacy: .private)")
                onLine(.init(timestamp: Date(), level: .info, text: msg))
                return .stop(.alreadyCollected)
            }
        }

        // Shared-workspace coordination, placed beside the once-per-day guard
        // and BEFORE the jamf-cli check. "Should I collect" belongs ahead of
        // "can I collect": a teammate's Mac already collecting is a reason to
        // stand down that has nothing to do with whether this Mac has jamf-cli
        // installed. Keeping the whole decision here also makes it reachable
        // without the binary, which is the only way it can be tested.
        let coordination = Self.coordinationGate(profile: workspace.name, force: force)
        switch coordination {
        case .standDown(let reason):
            // Marked `[partial]`, not `[info]`: this run collected nothing, so
            // Run History must not show it as a clean success next to a run
            // that actually fetched the fleet.
            let line = Self.standDownLine(reason: reason)
            AppLogger.collect.info("\(line, privacy: .private)")
            onLine(.init(timestamp: Date(), level: .warn, text: line))
            return .stop(.stoodDown)
        case .proceed(let state, let notes):
            for note in notes {
                AppLogger.collect.warning("\(note, privacy: .private)")
                onLine(.init(timestamp: Date(), level: .warn, text: note))
            }
            return .proceed(holdsClaim: state.holdsClaim, coordinating: state.coordinating)
        }
    }

    /// True inside the tick's same-day retry of a run that failed or came back incomplete.
    @TaskLocal static var isSameDayRetry = false

    /// The environment the router resolved and applied `EnvironmentProfiles.refusal` to, so
    /// `collect` routes the Platform kinds from it and not from a second read of config.yaml.
    @TaskLocal static var routedEnvironment: EnvironmentProfiles?

    /// False while `CollectRouter` runs an unforced collect: Jamf Protect and Security Cloud,
    /// which ride after the MDM collect, then keep the refresh cadence and the timeout hold
    /// (`planAddOn`). True for a direct caller and a Protect-only environment, which collect
    /// every source as before.
    @TaskLocal static var addOnCollectForced = true

    /// Asked before each source of a scheduled run: non-nil stops the run there, leaving what
    /// is left due for the next one (`RunStop`). nil outside a scheduled run.
    @TaskLocal static var runStop: (@Sendable () -> RunStop?)?
    /// Set by a scheduled run around its collect; `collectPlanLines` and `stopsRun` record into it.
    @TaskLocal static var runProgress: RunProgress?
    /// True only inside a scheduled or headless collect (`asScheduledRun`): the change log's
    /// history build runs there and nowhere else. `runStop` cannot say, since in-app collects bind
    /// it too.
    @TaskLocal static var scheduledRun = false

    /// The Platform route for this run (spec 3.2, D19), from the config `collect` loaded.
    static func platformRoute(config: ReportConfig?, workspace: WorkspaceID) -> PlatformRoute {
        platformRoute(
            environment: EnvironmentProfiles.resolve(config: config, workspace: workspace.name),
            workspace: workspace)
    }

    /// The pin is a full check on the name this run would use; it matters only once a block
    /// names the slot.
    static func platformRoute(
        environment: EnvironmentProfiles, workspace: WorkspaceID
    ) -> PlatformRoute {
        let allowed = environment.source != .profilesBlock
            || SharedConfigPin.platformAllowed(
                profile: workspace.name, name: environment.platform ?? "")
        return environment.platformRoute(
            workspace: workspace.name, platformPinAllows: allowed,
            recordUnreadable: !allowed && SharedConfigPin.isUnreadable(
                profile: workspace.name, appSupport: AppSupport.directory()))
    }

    /// Where the Platform kinds run and what skips them, resolved once per run.
    struct PlatformRun {
        var profile: String
        var unavailable: String?
        var nonPlatformAuth: String?
        var tenantLevel: Bool
    }

    /// The profile the Platform kinds run as, why they are skipped when they are, and the auth
    /// method and level of the profile they run as. A separate profile that reaches another
    /// Jamf Pro (spec 3.1) skips them and `profile` stands in, so `platformProfile != profile`
    /// still means "the Platform kinds ran on another profile". An organization-level one
    /// skips them too, but `profile` stays the named one, which its verdicts then judge.
    static func resolvePlatformRun(
        environment: EnvironmentProfiles, workspace: WorkspaceID, profile: String,
        profileAuth: ProfileAuthMethod.Resolved?, bin: URL,
        platformHosts: PlatformHostCheck.Lookup,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> PlatformRun {
        var run = PlatformRun(profile: profile, unavailable: nil, nonPlatformAuth: nil,
                              tenantLevel: false)
        func warn(_ text: String) {
            onLine(.init(timestamp: Date(), level: .warn, text: text))
        }
        var platformAuth: ProfileAuthMethod.Resolved?
        switch platformRoute(environment: environment, workspace: workspace) {
        case .workspaceProfile: break
        case .unavailable(let reason): run.unavailable = reason.reason
        case .profile(let named) where named == profile: break
        case .profile(let named):
            run.profile = named
            platformAuth = ProfileAuthMethod.resolve(profile: named, binary: bin)
            // Only a profile that can serve Platform kinds is worth a probe; an unresolved one
            // fails toward collecting, as everywhere.
            let usable = platformAuth.map {
                nonPlatformAuthMethod($0.authMethod) == nil && !$0.isOrganizationLevel
            } ?? true
            guard usable else { break }
            let hosts = platformHosts(profile, named, bin)
            switch PlatformHostCheck.verdict(
                jamfProURL: hosts.jamfPro, platformJamfProURL: hosts.platform) {
            case .different:
                run.profile = profile
                // Profile names, never the hosts: a custom domain is in no redaction seed.
                run.unavailable = "profiles.platform (\(ConfigSchema.displayText(named))) reaches "
                    + "a different Jamf Pro than profiles.jamf_pro "
                    + "(\(ConfigSchema.displayText(profile)))"
                warn("[warn] Platform API not collected: \(run.unavailable ?? "")")
            case .unknown:
                warn("[warn] could not confirm that profiles.platform reaches the same "
                    + "Jamf Pro as profiles.jamf_pro; collecting the Platform API anyway")
            case .same: break
            }
        }
        // The Platform kinds' own profile decides their auth-method and level skips.
        if run.profile == profile { platformAuth = profileAuth }
        run.nonPlatformAuth = nonPlatformAuthMethod(platformAuth?.authMethod)
        run.tenantLevel = platformAuth?.isTenantLevel == true
        // Spec 3.1: an organization-level profile reaches no Jamf Pro report.
        if run.profile != profile, platformAuth?.isOrganizationLevel == true {
            run.unavailable = EnvironmentProfiles.organizationLevelPlatformReason
        }
        return run
    }

    /// Collects the Jamf Pro sources into `workspace`, which names every folder the run reads or
    /// writes. `profile` is the jamf-cli profile the commands run as (`-p`):
    /// `EnvironmentProfiles.jamfPro`, which `CollectRouter` resolves.
    @discardableResult
    static func collect(
        workspace: WorkspaceID,
        profile: String,
        workspacePaths: WorkspacePaths.Type,
        tiers: Set<CollectionTier> = Set(CollectionTier.allCases),
        skipExpensive: Bool = false,
        force: Bool = false,
        authConfirmationProbe: @escaping AuthConfirmationProbe = defaultAuthConfirmationProbe,
        locateJamfCLI: @Sendable () -> URL? = { ExecutableLocator.locate("jamf-cli") },
        platformHosts: PlatformHostCheck.Lookup = PlatformHostCheck.live,
        refreshSOFA: @escaping SOFARefresh = defaultSOFARefresh,
        kindTimeout: TimeInterval = collectKindTimeout,
        deviceLimits: DeviceCallLimits = DeviceCallLimits(),
        patchDefinitionLimits: DeviceCallLimits = DeviceCallLimits(
            timeout: patchDefinitionTimeout),
        scanBudget: TimeInterval? = nil,
        scanStop: (@Sendable (Int) -> Bool)? = nil,
        now: Date = Date(),
        clock: @Sendable () -> Date = { Date() },
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> CollectDisposition {
        guard ProfileService.isValid(profile) else {
            throw ReportEngineError.invalidProfile(profile)
        }
        // The day is fixed at the start: the guard below and the summary at the end must name
        // the same one, or a collect that crosses midnight leaves the next day looking done.
        let collectDay = now

        rewriteLostModeTextOnce(
            profile: workspace.name, workspacePaths: workspacePaths, onLine: onLine)

        // Test seam. Production callers omit it and get the real locator; a test
        // passes a stub so the whole collect body below is reachable without a
        // real jamf-cli. The stub must NOT be named `jamf-cli` — CLIBridge's
        // codesign gate keys on exactly that filename and would refuse to launch
        // an unsigned one, which is what made this path untestable before.
        guard let bin = locateJamfCLI() else {
            throw ReportEngineError.jamfCLINotFound
        }

        let dataDir = try workspacePaths.dataDir(for: workspace.name)
        // Respect use_cached_data: when false, a failed collect is fatal for that kind.
        // File-missing is a legitimate first-run state and defaults to true.
        // File-exists-but-unparseable is fatal — throw so the caller surfaces the error
        // rather than silently proceeding with stale cache.
        let useCachedData: Bool
        let loadedConfig: ReportConfig?
        let configURL = WorkspacePaths.workspaceURL(for: workspace)
            .appendingPathComponent("config.yaml")
        if ConfigLoader.isPresent(configURL) {
            let config = try ConfigLoader.load(from: configURL)
            useCachedData = config.jamfCli?.isCachedDataEnabled ?? true
            loadedConfig = config
        } else {
            useCachedData = true
            loadedConfig = nil
        }

        // 2.6 accuracy track: when jamf_cli.require_manifest is set, stamp each
        // saved snapshot's sibling manifest.json so the strict-mode gate
        // (preflightStrictManifestCheck) has something to verify against.
        let recordManifest = loadedConfig?.jamfCli?.isManifestRequired == true
        // Resolved once, through the pin, so one run never mixes both behaviours.
        let keepAccountNames = SharedConfigPin.keepAccountNames(
            loadedConfig?.jamfCli?.keepsAccountNames ?? false, profile: workspace.name)

        // Resolved once per run; the dashboard and quiet-flag gates below key on it.
        let (detectedVersion, profileAuth) = try await collectPreflight(
            profile: profile, binary: bin, onLine: onLine)
        let platformRun = Self.resolvePlatformRun(
            environment: routedEnvironment
                ?? EnvironmentProfiles.resolve(config: loadedConfig, workspace: workspace.name),
            workspace: workspace, profile: profile,
            profileAuth: profileAuth, bin: bin, platformHosts: platformHosts, onLine: onLine)
        let platformProfile = platformRun.profile
        let platformUnavailable = platformRun.unavailable
        let commands = Self.collectCommandMatrix(
            profile: profile, platformProfile: platformProfile,
            staleDays: loadedConfig?.thresholds?.resolvedStaleDays ?? 30)

        // Cadence state store: persists per-kind last-success timestamps so
        // the cadence filter skips reports that aren't due yet.
        let stateStore: StateFileStore? = (try? workspacePaths.stateDir(for: workspace.name))
            .map(StateFileStore.init(directory:))
        // The run's one clock: same-day rules and state stamps read the day the summary is
        // written for, so a run that crosses midnight does not split between two days.
        let collectStart = collectDay

        // --no-hints/--no-version-check only on a binary known to meet the floor: a pre-1.18
        // binary exits 1 on them and skips every snapshot, and an unknown version may be one.
        // They are global flags: `schoolCollect` passes them under the same gate.
        let supportsQuietFlags = detectedVersion.map {
            !JamfCLIInstaller.isBelowMinimumSupported($0)
        } ?? false

        // The fleet as the last overview counted it: a side with no devices is not collected.
        let fleet = FleetState.load(dataDir: dataDir, now: collectStart)
        let collectSkip = SharedConfigPin.collectSkip(
            configured: loadedConfig?.jamfCli?.collectSkip, profile: workspace.name,
            fleet: fleet)

        // Every skip decision is made here, once, before the first command: the `[plan]`
        // lines and the loop below both read this list.
        var planInputs = CollectPlanInputs(
            tiers: tiers, force: force, skipExpensive: skipExpensive,
            nonPlatformAuth: platformRun.nonPlatformAuth, tenantLevel: platformRun.tenantLevel,
            collectSkip: collectSkip, installedVersion: detectedVersion, now: collectStart)
        planInputs.platformUnavailable = platformUnavailable
        planInputs.skippedSides = fleet.skipped
        planInputs.optInKinds = SharedConfigPin.collectOptIn(
            configured: loadedConfig?.jamfCli?.collectOptIn, profile: workspace.name)
        planInputs.workspaceAuthIsPlatform =
            JamfCLIAuthMethod(raw: profileAuth?.authMethod)?.isPlatform == true
        // `resolvePlatformRun` keeps `profile` when the Platform kinds do not run elsewhere.
        planInputs.platformRunsSeparately = platformProfile != profile
        let lastDuration: (String) -> Int? = { stateStore?.lastDuration(for: $0) }
        let plan = Self.slowLast(
            Self.planCollect(
                commands: commands, inputs: planInputs,
                timeoutHold: { stateStore?.timeoutHoldUntil(report: $0, now: collectStart) },
                advisoryHold: { kind in
                    guard let store = stateStore,
                          let until = store.advisoryHoldUntil(report: kind, now: collectStart),
                          collectStart < until else { return nil }
                    return store.cause(for: kind)?.kind == .notConfiguredOnServer
                        ? .notConfigured : .notPermitted
                },
                lastRun: { stateStore?.lastRun(report: $0) }
            ), lastDuration: lastDuration)
        let scanPlan = Self.planDeviceScan(
            tiers: tiers, skipExpensive: skipExpensive, force: force, collectSkip: collectSkip,
            skippedSides: fleet.skipped, stateStore: stateStore, now: collectStart)
        let afterMatrix = Self.sourcesAfterMatrix(
            tiers: tiers, collectSkip: collectSkip, skippedSides: fleet.skipped)
        // The scan kinds turned off here get the same plan and skip lines as the after-matrix ones.
        let scanKindsOff = [.tierNotSelected, .turnedOff, .noComputers].contains(scanPlan)
            ? [] : Self.scanKindsTurnedOff(collectSkip)
        Self.logCollectPlan(
            profile: profile, plan: plan, afterMatrix: afterMatrix,
            afterMatrixSkipped: Self.skippedAfterMatrix(
                tiers: tiers, collectSkip: collectSkip, skippedSides: fleet.skipped)
                + scanKindsOff,
            afterMatrixFleetSkipped: Self.fleetSkippedAfterMatrix(
                tiers: tiers, skippedSides: fleet.skipped),
            deviceScan: scanPlan, onLine: onLine)
        if let line = Self.slowLastLine(plan, lastDuration: lastDuration) {
            onLine(.init(timestamp: Date(), level: .info, text: line))
        }
        // A Platform kind that is not due is named too: its skip proves its own profile, not the
        // Jamf Pro one, and the honesty watcher needs the line to know that.
        if platformProfile != profile, platformUnavailable == nil,
           plan.contains(where: {
               ($0.skip == nil || $0.skip?.isNotDue == true)
                   && Self.platformOnlyKinds.contains($0.kind)
           }) {
            onLine(.init(timestamp: Date(), level: .info,
                         text: "\(Self.platformRunsAsPlanPrefix)\(platformProfile)"))
        }

        let bridge = CLIBridge()
        var outcomes: [CollectOutcome] = []
        // Tracks kinds where saveSnapshot actually wrote a file this run.
        // Used to build liveKinds for R4 provenance — exit-0 non-JSON output
        // (Cobra help) passes the exitCode==0 filter but must NOT be "live".
        var savedKinds: Set<String> = []
        // Cadence "not due" skips only — NOT tier-filter skips, which say nothing
        // about server reachability. Feeds isCollectDead's veto: a run that skipped
        // fresh-cache kinds and failed only the chronic residue is not an outage.
        // Listed at most once per run, by whichever compliance kind runs first.
        var benchmarkDiscovery: BenchmarkDiscovery?
        var stoppedEarly = false
        // A stopped run starts nothing after the matrix, so a stop inside it leaves these too.
        let leftAfterMatrix = (scanPlan == .due ? ["device scan"] : []) + afterMatrix
        func left(from index: Int) -> [String] {
            plan[index...].filter { $0.skip == nil }.map(\.kind) + leftAfterMatrix
        }
        // Written once, before the first slow source or the device scan, so Trends advance in
        // the run's first minutes; the end of the run rebuilds it with what landed later.
        var wroteEarlySummary = false
        func writeEarlySummary() async {
            guard Self.mayWriteEarly(wrote: wroteEarlySummary, outcomes: outcomes),
                  let config = loadedConfig else { return }
            wroteEarlySummary = true
            await Self.writeEarlySummary(
                config: config, workspace: workspace, bin: bin, dataDir: dataDir,
                outcomes: outcomes, savedKinds: savedKinds, workspacePaths: workspacePaths,
                day: collectDay, run: clock(), onLine: onLine)
        }
        for (index, planned) in plan.enumerated() {
            let (args, kind) = (planned.args, planned.kind)
            if planned.skip == nil, (lastDuration(kind) ?? 0) > Self.slowSourceThreshold {
                await writeEarlySummary()
            }
            if planned.skip == nil, Self.stopsRun(
                left: left(from: index), onLine: onLine) {
                stoppedEarly = true
                break
            }
            // A skipped kind is recorded nowhere: a kind this profile's API cannot serve, the
            // operator turned off or is not due is not a failure, so it must not advance a
            // failure counter, reach `degradedKinds`, or count toward the outage guard.
            if let skip = planned.skip {
                if let detail = skip.skipDetail {
                    onLine(.init(
                        timestamp: Date(), level: .info, text: "[skip] \(kind): \(detail)"))
                }
                continue
            }

            // Every kind that got this far produces an outcome, launch failures
            // included — see `launchFailureExitCode` for why that matters.
            var result: KindCollectResult
            if Self.benchmarkReportKinds.contains(kind) {
                result = try await Self.collectBenchmarkReport(
                    kind: kind, profile: platformProfile, arguments: args,
                    configuredTitles: loadedConfig?.platform?.benchmarkTitles ?? [],
                    discovery: &benchmarkDiscovery,
                    supportsQuietFlags: supportsQuietFlags, bin: bin, bridge: bridge,
                    dataDir: dataDir, recordManifest: recordManifest,
                    useCachedData: useCachedData, stateStore: stateStore,
                    collectStart: collectStart, onLine: onLine
                )
            } else if kind == Self.dashboardKind {
                let dashboardProtect = await Self.dashboardProtect(
                    Self.dashboardProtectProfile(config: loadedConfig, workspace: workspace),
                    bin: bin, collectSkip: collectSkip, onLine: onLine)
                result = try await Self.collectDashboard(
                    profile: profile,
                    arguments: Self.dashboardArguments(
                        base: args, profile: profile, protect: dashboardProtect),
                    supportsQuietFlags: supportsQuietFlags, bin: bin, bridge: bridge,
                    dataDir: dataDir, recordManifest: recordManifest,
                    useCachedData: useCachedData, stateStore: stateStore,
                    collectStart: collectStart, onLine: onLine
                )
            } else if kind == Self.adeDevicesKind {
                let walk = try await Self.collectADEDevices(
                    profile: profile, supportsQuietFlags: supportsQuietFlags, bin: bin,
                    bridge: bridge, dataDir: dataDir, recordManifest: recordManifest,
                    keepAccountNames: keepAccountNames, useCachedData: useCachedData,
                    stateStore: stateStore, collectStart: collectStart,
                    kindTimeout: kindTimeout, onLine: onLine)
                guard case .result(let walked) = walk else {
                    if case .skipped = walk { continue }
                    // Stopped between instances: nothing saved or recorded.
                    stoppedEarly = Self.stopsRun(left: left(from: index), onLine: onLine)
                    break
                }
                result = walked
            } else if kind == "patch-status",
                      let until = stateStore?.patchByTitleUntil(), collectStart < until {
                // The patch report timed out on this server recently: go straight to titles.
                onLine(.init(timestamp: Date(), level: .info, text:
                    "[info] patch-status: the patch report timed out on this server; "
                        + "collecting title by title until \(collectLogDateLabel(until))"))
                guard let walked = try await Self.collectPatchStatusByTitle(
                    profile: profile, bin: bin, bridge: bridge, dataDir: dataDir,
                    recordManifest: recordManifest, stateStore: stateStore,
                    collectStart: collectStart, limits: patchDefinitionLimits,
                    afterReportTimeout: false, onLine: onLine) else {
                    stoppedEarly = Self.stopsRun(
                        left: left(from: index), onLine: onLine)
                    break
                }
                result = walked
            } else {
                // The log names the profile the command ran as (its argv carries it).
                guard let collected = try await Self.collectOneKind(
                    kind: kind,
                    profile: Self.platformOnlyKinds.contains(kind) ? platformProfile : profile,
                    arguments: Self.runArguments(kind: kind, args, now: collectStart),
                    supportsQuietFlags: supportsQuietFlags, bin: bin, bridge: bridge,
                    dataDir: dataDir, recordManifest: recordManifest,
                    keepAccountNames: keepAccountNames,
                    useCachedData: useCachedData, stateStore: stateStore,
                    collectStart: collectStart, kindTimeout: kindTimeout, onLine: onLine
                ) else {
                    // Stopped between a source's own calls: nothing saved or recorded.
                    stoppedEarly = Self.stopsRun(left: left(from: index), onLine: onLine)
                    break
                }
                result = collected
                if kind == "patch-status" {
                    if result.saved {
                        stateStore?.clearPatchByTitle()
                    } else if result.outcome.exitCode == CLIBridge.exitCodeTimedOut
                                || stateStore?.cause(for: kind)?.isTimeout == true {
                        // The one request behind the report never answered. The title list and
                        // the per-title summaries are separate, small requests.
                        if let walked = try await Self.collectPatchStatusByTitle(
                            profile: profile, bin: bin, bridge: bridge, dataDir: dataDir,
                            recordManifest: recordManifest, stateStore: stateStore,
                            collectStart: collectStart, limits: patchDefinitionLimits,
                            afterReportTimeout: true, onLine: onLine) {
                            // A walk that failed too leaves the report's own outcome.
                            if walked.saved { result = walked }
                        } else {
                            outcomes.append(result.outcome)
                            stoppedEarly = Self.stopsRun(
                                left: left(from: index),
                                onLine: onLine)
                            break
                        }
                    }
                }
            }
            if !result.outcome.advisory { outcomes.append(result.outcome) }
            if result.saved { savedKinds.insert(kind) }
        }

        let platformSeparate = platformProfile != profile
        let judged = Self.jamfProGroup(
            outcomes: outcomes, savedKinds: savedKinds, platformSeparate: platformSeparate)
        // A "not due" skip proves the credential that ran it; Platform skips prove nothing
        // about Jamf Pro when they ran as another profile.
        let judgedNotDue = plan.filter {
            $0.skip?.isNotDue == true
                && (!platformSeparate || !Self.platformOnlyKinds.contains($0.kind))
        }.count
        let deadAfterScan = try await Self.enforceCollectVerdicts(
            outcomes: outcomes, savedKinds: savedKinds, judged: judged,
            skippedNotDueCount: judgedNotDue, profile: profile, bin: bin,
            authConfirmationProbe: authConfirmationProbe, onLine: onLine
        )

        // Judged before the scan phase adds its kinds, on the Jamf Pro group. The scan works
        // from the cached `computers` snapshot and lands an EMPTY ddm-device-status for a fleet
        // with no DDM-enabled Mac, so its kinds cannot show that this run's own sources landed.
        // Nothing landed when the run attempted something and none landed, or (spec 7.2, D20)
        // Jamf Pro attempted and none of it landed: Platform kinds that landed must not date
        // cached Mac figures today. Jamf Pro not due plus Platform landing is not nothing.
        let nothingLandedReason: String? =
            (!outcomes.isEmpty && savedKinds.isEmpty) ? Self.noSourceLandedReason
            : (!judged.outcomes.isEmpty && judged.savedKinds.isEmpty)
            ? Self.noJamfProSourceLandedReason : nil

        // 2.8.0: per-device scan phase. After the verdicts (so an auth-dead or outage
        // run never starts a fleet-wide fan-out) and before finalize (so its kinds count
        // as live in today's summary).
        if scanPlan == .due, deadAfterScan == nil { await writeEarlySummary() }
        // A stopped run starts nothing else: the scan and the release-date walk stay due.
        if !stoppedEarly, scanPlan == .due || !afterMatrix.isEmpty {
            stoppedEarly = Self.stopsRun(
                left: leftAfterMatrix, onLine: onLine)
        }
        let scanSaved = await Self.runDeviceScanPhase(
            profile: profile, bin: bin, dataDir: dataDir,
            plan: stoppedEarly && scanPlan == .due ? .notDue(lastAttempt: nil) : scanPlan,
            recordManifest: recordManifest, collectSkip: collectSkip,
            stateStore: stateStore, collectStart: collectStart,
            authConfirmationProbe: authConfirmationProbe, limits: deviceLimits, force: force,
            scanBudget: scanBudget ?? TimeInterval(60 * (loadedConfig?.jamfCli?
                .resolvedScanBudgetMinutes ?? JamfCLIConfig.defaultScanBudgetMinutes)),
            scanStop: scanStop, onLine: onLine
        )
        savedKinds.formUnion(scanSaved)
        // P9-R1: Platform-only kinds count under `platform` when they ran through profiles.platform,
        // or (no profiles: block) a Jamf Pro profile that logs in with the Platform API.
        let environment = EnvironmentProfiles.resolve(config: loadedConfig, workspace: workspace.name)
        let platformSlot = platformSlotApplies(
            separateProfile: platformSeparate,
            profileAuthIsPlatform: profileAuth?.method?.isPlatform == true,
            platformSlotSet: environment.platform != nil, source: environment.source)
        let platformLanded = savedKinds.intersection(platformOnlyKinds)
        landedSources?.record(
            .jamfPro, platformSlot ? savedKinds.subtracting(platformLanded) : savedKinds)
        landedSources?.record(.platform, platformSlot ? platformLanded : [])
        if let deadAfterScan { throw Self.reportDeadCollect(deadAfterScan, onLine: onLine) }

        await Self.finalizeCollect(
            workspace: workspace, profile: profile, stoppedEarly: stoppedEarly,
            afterMatrix: stoppedEarly ? [] : afterMatrix, bin: bin,
            dataDir: dataDir, savedKinds: savedKinds, nothingLandedReason: nothingLandedReason,
            loadedConfig: loadedConfig, refreshSOFA: refreshSOFA,
            workspacePaths: workspacePaths, stateStore: stateStore,
            patchDefinitionLimits: patchDefinitionLimits, day: collectDay, clock: clock,
            onLine: onLine
        )
        recordSiteScope(
            workspacePaths: workspacePaths, profile: profile, auth: profileAuth?.method,
            dataDir: dataDir, savedKinds: savedKinds, now: collectDay, onLine: onLine)

        return .collected
    }

    /// The three post-loop honesty checks, in the order they have to run:
    /// dead credentials first (actionable: re-authenticate), then a total
    /// outage, then the `[partial]` marker for a run where only some kinds
    /// landed. Both dead verdicts abort BEFORE any summary is written, so a run that
    /// fetched nothing can never promote stale cache as fresh data. A dead run whose
    /// failures all show Jamf answered is returned instead of thrown, for the caller to
    /// throw once the device scan has run (`deadRunAllowsDeviceScan`). The dead verdicts judge
    /// `judged`, the outcomes that ran as the Jamf Pro profile (`jamfProGroup`, spec 7.2); the
    /// `[partial]` line covers every outcome.
    private static func enforceCollectVerdicts(
        outcomes: [CollectOutcome],
        savedKinds: Set<String>,
        judged: (outcomes: [CollectOutcome], savedKinds: Set<String>),
        skippedNotDueCount: Int,
        profile: String,
        bin: URL,
        authConfirmationProbe: AuthConfirmationProbe,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) async throws -> ReportEngineError? {
        // Auth-dead guard: every live jamf-cli call failed and at least one returned
        // 401 (exit 3) → the profile's credentials are expired/revoked. Checked FIRST
        // so a total outage with 401s surfaces as an auth error (actionable: re-auth)
        // rather than as a generic dead-collect. Surface as a throw so the scheduled-run
        // catch records exit 1 (not a silent success serving stale cache), and abort
        // BEFORE SOFA/summary so no degraded snapshot is written. A single 401 among
        // successes does not reach here — it took the cache-fallback branch above.
        // Skipped when use_cached_data=false (that path already threw collectFailed on
        // the first failure).
        // Confirmation probe (see AuthConfirmationProbe's doc comment for the field
        // defect this fixes): one endpoint's 401 is not proof credentials are dead.
        // evaluateAuthDead only calls the probe when isCollectAuthDead is true.
        if let decision = await Self.evaluateAuthDead(
            outcomes: judged.outcomes, savedKinds: judged.savedKinds, profile: profile, bin: bin,
            probe: authConfirmationProbe
        ) {
            switch decision {
            case .confirmedAlive(let warnedKinds):
                let msg = "[warn] auth confirmation probe succeeded for '\(profile)' — " +
                    "credentials are valid. \(warnedKinds.joined(separator: ", ")) " +
                    "returned 401, but a direct `pro auth token` check passed, so this " +
                    "reads as endpoint-specific (a mid-command token expiry or a " +
                    "server-side token quirk on that command) rather than dead " +
                    "credentials. Updating jamf-cli may resolve it. Continuing."
                AppLogger.collect.warning("\(msg, privacy: .private)")
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
            case .unconfirmed(let warnedKinds):
                let msg = "[warn] auth check got no answer for '\(profile)' (timed out, or the "
                    + "server or jamf-cli could not be reached); could not confirm whether the "
                    + "credentials are valid. \(warnedKinds.joined(separator: ", ")) "
                    + "returned 401. Not treated as expired credentials; each source keeps "
                    + "the result it got."
                AppLogger.collect.warning("\(msg, privacy: .private)")
                onLine(.init(timestamp: Date(), level: .warn, text: msg))
            case .confirmedDead(let failedCount):
                let msg = "[error] auth failed for '\(profile)': \(failedCount) live call(s) " +
                    "returned 401 and none succeeded — re-authenticate " +
                    "(jamf-cli -p \(ProfileName.shellWord(profile)) pro auth token). " +
                    "No snapshot written."
                AppLogger.collect.error("\(msg, privacy: .private)")
                onLine(.init(timestamp: Date(), level: .fail, text: msg))
                throw ReportEngineError.authExpired(profile: profile, failedCount: failedCount)
            }
        }

        // Total-outage guard: all live calls failed, no 401 signals, no successes, no
        // "not due" cadence skips this run, and at least one failure isn't a bare exit-2
        // usage error → server unreachable or jamf-cli broken. Without this guard the run
        // falls through to SOFA + emitSummaryJSON and records Success while serving
        // entirely stale cache. Abort BEFORE SOFA/summary for the same reason as
        // auth-dead: no degraded snapshot should be promoted as fresh data. See
        // isCollectDead's doc comment for the field defect this veto set fixes.
        if Self.isCollectDead(
            judged.outcomes, savedKinds: judged.savedKinds, skippedNotDueCount: skippedNotDueCount
        ) {
            let error = ReportEngineError.collectDead(
                profile: profile, failedCount: judged.outcomes.count,
                cause: Self.deadRunCause(judged.outcomes)
            )
            if Self.deadRunAllowsDeviceScan(judged.outcomes) { return error }
            throw Self.reportDeadCollect(error, onLine: onLine)
        }

        // Degraded-run summary. A run where some kinds fell back to cache is not
        // a success, but it is not a total outage either — the guards above only
        // fire when EVERYTHING failed, so before this a 1-of-30 survivor exited 0
        // and Run History showed a green pill. The `[partial]` prefix is the
        // marker `RunHistoryService.isPartialRun` scans for, so a snapshot-only
        // run (where this is the tail of the log) reports Partial instead of OK.
        // Launch failures reach this list too, via `launchFailureExitCode`.
        let unsavedKinds = Self.degradedKinds(outcomes: outcomes, savedKinds: savedKinds)
        if !unsavedKinds.isEmpty {
            let msg = Self.unlandedSourcesLine(unsavedKinds, attempted: outcomes.count)
            AppLogger.collect.warning("\(msg, privacy: .private)")
            onLine(.init(timestamp: Date(), level: .warn, text: msg))
        }
        return nil
    }

    /// The checks before any jamf-cli source runs, shared by the Jamf Pro collect and a
    /// Protect-only one: a binary below the floor, and a login `config list` does not name.
    /// Returns the version and the resolved auth method the run keys on.
    static func collectPreflight(
        profile: String, binary bin: URL, onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) async throws -> (version: String?, auth: ProfileAuthMethod.Resolved?) {
        let detectedVersion = await JamfCLIInstaller.installedVersionOffMain(at: bin)
        // Older binaries exit 2 on the 1.29 resource names, so every source would fail one by one.
        if let detectedVersion, JamfCLIInstaller.isBelowMinimumSupported(detectedVersion) {
            onLine(.init(timestamp: Date(), level: .fail,
                         text: JamfCLIInstaller.floorLine(installed: detectedVersion, profile: profile)))
            throw ReportEngineError.jamfCLITooOld(installed: detectedVersion)
        }
        // Resolved once per run, not per kind — it spawns `config list`.
        let profileAuth = ProfileAuthMethod.resolve(profile: profile, binary: bin)
        if profileAuth == nil, ProfileAuthMethod.isAbsent(profile: profile, binary: bin) {
            throw Self.reportDeadCollect(.profileNotFound(profile), onLine: onLine)
        }
        return (detectedVersion, profileAuth)
    }

    /// Logs a dead collect's `[error]` line and returns the error for the caller to throw.
    private static func reportDeadCollect(
        _ error: ReportEngineError, onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> ReportEngineError {
        let msg = "[error] " + (error.errorDescription ?? "collect failed")
        AppLogger.collect.error("\(msg, privacy: .private)")
        onLine(.init(timestamp: Date(), level: .fail, text: msg))
        return error
    }

    /// One `[warn]` per snapshot this report could not read, for its size or for another reason
    /// (a folder where the file should be, a link, a read error) or read only up to a cut, and a
    /// Needs attention item per reason, naming the kinds (`keepUnread` says which and when a
    /// name goes). A tab left out is a skip, not a `[partial]` run, so the reason is a `[warn]`.
    /// `artifact` is what the data was left out of.
    static func reportSizeRefusals(
        artifact: String, onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        // The data is omitted; a tab that also reads other snapshots may still be written.
        func warn(_ sentence: String) {
            let text = "[warn] \(sentence)"
            AppLogger.report.warning("\(text, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: text))
        }
        let others = BoundedFile.allOtherRefusals
        let refusals = BoundedFile.allSizeRefusals
        let partials = BoundedFile.allPartialReads
        let left = ": its data is left out of the \(artifact)"
        for other in others { warn(other.sentence + left) }
        for refusal in refusals { warn(refusal.sentence + left) }
        for partial in partials { warn(partial.sentence + ": the figures from it are partial") }
        // A run started from a button in the app keeps no log to send anyone to.
        let keepsNoLog = AttentionLog.current?.usesAppRecord == true
        let why = keepsNoLog
            ? ". Collect again, or check the files in the data folder."
            : ". See the run log for why."
        keepUnread(
            .snapshotNotRead, now: others.map(\.kind),
            lead: "Not read, so left out of reports: ", tail: why)
        keepUnread(
            .snapshotTooLarge, now: refusals.map(\.kind),
            lead: "Too large to read, so left out of reports: ",
            tail: keepsNoLog
                ? ". Check their sizes in the data folder." : ". See the run log for sizes.")
        keepUnread(
            .snapshotReadInPart, now: partials.map(\.kind),
            lead: "Read only in part: ", tail: why)
    }

    /// One rule for every report: it raises `code` for the kinds `now`, and drops a kind the
    /// open item names only when this report read that kind and found it readable. A kind no
    /// report of the run read stays, and one a report of the run could not use stays through
    /// that run. One item per file: a kind the open custom EA item calls unreadable is not
    /// listed as not read or too large too, whichever report or run found it.
    private static func keepUnread(
        _ code: AttentionCode, now: [String], lead: String, tail: String
    ) {
        let eaItem = code == .snapshotReadInPart
            ? nil : AttentionLog.openItem(.eaSnapshotUnreadable)?.message
        // A status file can be another Mac's: that item hides only its own two kinds.
        let eaNamed = Set((eaItem ?? "").split(separator: " ").map(String.init))
            .intersection(["ea-results", "computer-extension-attributes"])
        let own = now.filter { !eaNamed.contains($0) }
        let open = AttentionLog.openItem(code)
        // The stored names, when the item has them: the message can be cut short of one.
        let listed = open.map {
            $0.kinds.map(kindNames) ?? namedKinds(in: $0.message, after: lead)
        } ?? []
        let failed = AttentionLog.unusable(adding: own, for: code)
        let kept = listed.filter {
            !eaNamed.contains($0)
                && (failed.contains($0)
                    || !AttentionLog.wasReadable(anyOf: CoreDashboard.spellings(of: $0)))
        }
        let all = Set(own).union(kept).sorted()
        if all.isEmpty {
            if open != nil { AttentionLog.clear(code) }
        } else if !own.isEmpty || kept != (open?.kinds ?? listed) {
            let message = AttentionItem.message(naming: all.joined(separator: ", ")) {
                lead + $0 + tail
            }
            AttentionLog.raise(code, message, kinds: all)
        }
    }

    /// The kind names a `keepUnread` message lists, for an item written without
    /// `AttentionItem.kinds`: a cut message gives its whole names only.
    private static func namedKinds(in message: String, after lead: String) -> [String] {
        guard message.hasPrefix(lead) else { return [] }
        let rest = message.dropFirst(lead.count)
        let names: [Substring]
        if let end = rest.range(of: ". ") {
            // A list cut before the last sentence ends in part of a name, which is not one.
            let list = rest[..<end.lowerBound]
            let parts = list.split(separator: ",")
            names = list.hasSuffix("…") ? Array(parts.dropLast()) : parts
        } else {
            names = Array(rest.split(separator: ",").dropLast())
        }
        return kindNames(names.map { $0.trimmingCharacters(in: .whitespaces) })
    }

    /// What this app could have named a refused file with, at most 100 of them: a file or folder
    /// name as `displayText` leaves it. A link or a path a status file carries is not one.
    private static func kindNames(_ names: [String]) -> [String] {
        Array(names.lazy.filter { name in
            !name.isEmpty && !name.contains("/") && !name.contains(":")
                && ConfigSchema.displayText(name) == name
        }.prefix(100))
    }

    /// Fetches the SOFA feeds when the plan lists `sofa`, records the outcome in the state
    /// store and logs it. A failed fetch is a `[warn]`, never `[partial]`: the cached feed
    /// stays in use. Shared by the Jamf Pro and Jamf School collects.
    static func fetchSOFAIfPlanned(
        afterMatrix: [String], profile: String, dataDir: URL, refreshSOFA: SOFARefresh,
        stateStore: StateFileStore?, now: Date, onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) async -> Bool {
        guard afterMatrix.contains(Self.sofaKind) else { return false }
        onLine(.init(timestamp: Date(), level: .info,
                     text: "[info] collecting sofa for \(profile)"))
        let (sofaSnapshot, sofaWarnings) = await refreshSOFA(dataDir)
        for w in sofaWarnings {
            onLine(.init(timestamp: Date(), level: .warn, text: "[warn] \(w)"))
        }
        let succeeded = !sofaSnapshot.rows.isEmpty
        stateStore?.record(succeeded ? .landed : .failed(exitCode: nil), report: "sofa", at: now)
        onLine(.init(timestamp: Date(), level: succeeded ? .ok : .warn,
                     text: succeeded
                        ? "[ok] sofa: feeds refreshed"
                        : "[warn] sofa: no feed data — kept the previous cache"))
        return succeeded
    }

    /// The early summary is written once, and an empty outcome list is not an attempt: it must
    /// not spend that one write.
    static func mayWriteEarly(wrote: Bool, outcomes: [CollectOutcome]) -> Bool {
        !wrote && !outcomes.isEmpty
    }

    /// Today's summary from the sources that have landed so far, before the run's slow part.
    /// Only when every source attempted so far landed: a run with a failure waits for the
    /// verdicts at the end, so a dead run can never date cached figures today. Silent unless it
    /// wrote; the end of the run reports a summary that could not be written.
    private static func writeEarlySummary(
        config: ReportConfig, workspace: WorkspaceID, bin: URL, dataDir: URL,
        outcomes: [CollectOutcome], savedKinds: Set<String>,
        workspacePaths: WorkspacePaths.Type, day: Date, run: Date,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async {
        guard !outcomes.isEmpty, outcomes.allSatisfy({ savedKinds.contains($0.kind) }),
              let summariesDir = try? workspacePaths.summariesDir(for: workspace.name)
        else { return }
        let provenance = await Provenance.current(
            profile: workspace.name, jamfCLIURL: bin, dataDir: dataDir)
        var early = ReportEngine(config: config, dataDir: dataDir)
        early.turnedOffKinds = SharedConfigPin.collectSkip(
            configured: config.jamfCli?.collectSkip, profile: workspace.name,
            fleet: FleetState.load(dataDir: dataDir))
        let outcome = early.emitSummaryJSON(
            summariesDir: summariesDir, provenance: provenance,
            liveKinds: buildLiveKinds(savedKinds: savedKinds, sofaRefreshed: false),
            day: day, run: run, onLine: { _ in })
        if outcome == .wrote {
            onLine(.init(timestamp: Date(), level: .info, text: earlySummaryWrittenLine))
        }
    }

    /// The post-collect work that turns saved snapshots into something the
    /// dashboards read: the SOFA feeds, the merged patch release dates, and
    /// the day's summary. Reached only once the verdicts above have passed.
    private static func finalizeCollect(
        workspace: WorkspaceID,
        profile: String,
        stoppedEarly: Bool = false,
        afterMatrix: [String],
        bin: URL,
        dataDir: URL,
        savedKinds: Set<String>,
        nothingLandedReason: String?,
        loadedConfig: ReportConfig?,
        refreshSOFA: SOFARefresh,
        workspacePaths: WorkspacePaths.Type,
        stateStore: StateFileStore?,
        patchDefinitionLimits: DeviceCallLimits,
        day: Date,
        clock: @Sendable () -> Date,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async {
        // SOFA OS currency: refresh all 4 platform feeds when the "sofa" kind
        // is in the requested tiers. Light network fetch — always in the Refresh tier
        // so snapshot-only and full runs both capture it.
        //
        // Both kinds below bypass the per-kind loop, so they must stamp the
        // state store themselves: without a `.last` the freshness strip reads
        // them as "never landed" and reports them far behind schedule after
        // every successful collect, and self-remediation re-collects the whole
        // refresh tier hourly for nothing.
        let sofaRefreshSucceeded = await fetchSOFAIfPlanned(
            afterMatrix: afterMatrix, profile: profile, dataDir: dataDir,
            refreshSOFA: refreshSOFA, stateStore: stateStore, now: day, onLine: onLine)

        // Patch release dates: collect per-title definitions after patch-status.
        // Gated on the "patch-release-dates" kind being in the requested tiers
        // AND patch-status having been collected (so the title list exists).
        if afterMatrix.contains(Self.patchReleaseDatesKind) {
            onLine(.init(timestamp: Date(), level: .info,
                         text: "[info] collecting patch-release-dates for \(profile)"))
            if let result = await collectPatchReleaseDates(
                profile: profile, bin: bin, dataDir: dataDir,
                refreshAfter: patchVersionRefreshInterval(
                    workspace: workspace, config: loadedConfig),
                limits: patchDefinitionLimits, onLine: onLine
            ) {
                switch result {
                case .landed:
                    stateStore?.record(.landed, report: "patch-release-dates", at: day)
                case .failed(let exitCode, let cause):
                    stateStore?.record(
                        .failed(exitCode: exitCode), report: "patch-release-dates", at: day,
                        cause: cause)
                    onLine(.init(timestamp: Date(), level: .warn, text: Self.unlandedSourcesLine(
                        [Self.patchReleaseDatesKind], attempted: 1)))
                }
            }
        }

        // PR-20: also emit summary.json from collect so the snapshot-only schedule
        // mode populates Trends without requiring a workbook generation. Skipped
        // when config is missing (fresh workspace pre-init) — generate() is the
        // only other site that produces these files, so the trend chart will
        // simply not advance until the next configured run.
        let unwritten: String?
        if let nothingLandedReason, loadedConfig != nil {
            // Every attempted source failed: a summary now would stamp cached numbers
            // with today's date and chart them as a fresh trend point.
            unwritten = nothingLandedReason
        } else if let config = loadedConfig,
           let summariesDir = try? workspacePaths.summariesDir(for: workspace.name) {
            let prov = await Provenance.current(
                profile: workspace.name,
                jamfCLIURL: bin,
                dataDir: dataDir
            )
            var engine = ReportEngine(config: config, dataDir: dataDir)
            engine.turnedOffKinds = SharedConfigPin.collectSkip(
                configured: config.jamfCli?.collectSkip, profile: workspace.name,
                fleet: FleetState.load(dataDir: dataDir))
            // R4: kinds where saveSnapshot succeeded this run → "live" in summary.
            let liveKinds = Self.buildLiveKinds(savedKinds: savedKinds,
                                                sofaRefreshed: sofaRefreshSucceeded)
            unwritten = engine.emitSummaryJSON(
                summariesDir: summariesDir, provenance: prov,
                liveKinds: liveKinds, day: day, run: clock(),
                changes: ScopedChanges { scope in
                    Self.landedSources.flatMap {
                        Self.fleetChanges(
                            landed: $0, dataDir: dataDir, config: config, scope: scope,
                            onLine: onLine)
                    }
                },
                onLine: onLine
            ).partialReason
        } else if loadedConfig == nil {
            unwritten = "no config.yaml to summarize from"
        } else {
            unwritten = "the summaries directory could not be resolved"
        }

        // A collect that ends with no summary for today did not advance Trends,
        // whatever its exit code said. An all-exit-2 run is the reachable case:
        // `isCollectDead` deliberately forgives a bare usage error, so the run
        // reaches here having fetched nothing and would otherwise report a clean
        // "Trends updated". The marker belongs here rather than inside
        // `emitSummaryJSON` because `generate` calls that after any workbook,
        // where having no jamf-cli snapshots is the normal, correct state.
        if let unwritten, stoppedEarly {
            // The run was stopped, not failed: its retry collects the rest and writes the
            // summary, so this is not Partial.
            onLine(.init(timestamp: Date(), level: .info, text:
                "[info] summary not written yet: \(unwritten) — the run stopped before its "
                    + "sources were done"))
        } else if let unwritten {
            let msg = "\(Self.summaryNotWrittenMarker) \(unwritten) — Trends did not advance"
            AppLogger.collect.warning("\(msg, privacy: .private)")
            onLine(.init(timestamp: Date(), level: .warn, text: msg))
        }
    }

    /// Inventory sections `collect` asks `pro computers list` for. Without
    /// `--section` jamf-cli returns General, Hardware and OS only, so assigned
    /// user, email and the security columns stayed empty on jamf-cli-only
    /// workspaces (2.8.0 field pass). The flag exists on every supported
    /// jamf-cli — verified live on 1.18.0 and 1.29.0. PURCHASING feeds the report's purchase
    /// cohorts; `reducingComputers` removes the rest of that section before it is saved.
    static let computerInventorySections = [
        "GENERAL", "HARDWARE", "OPERATING_SYSTEM",
        "USER_AND_LOCATION", "SECURITY", "DISK_ENCRYPTION", "PURCHASING",
    ].joined(separator: ",")

    /// Sections `collect` asks `pro mobile-devices list` for, each as its own `--section`.
    /// Without the flag jamf-cli returns GENERAL (plus HARDWARE from 1.29), so the security
    /// flags and assigned user the mobile screens and the workbook read stayed empty,
    /// and so did serial and model before 1.29.
    /// APPLICATIONS is left out: about 20 KB per device for a managed-apps count nothing
    /// shows. The flag is on 1.18 through 1.29; the layout on 1.18 was not verified.
    static let mobileInventorySections = [
        "GENERAL", "HARDWARE", "SECURITY", "USER_AND_LOCATION",
    ]

    /// `pro audit`'s arguments. `--days` is the stale check-in threshold (jamf-cli's own default
    /// is 14); the app passes `thresholds.stale_device_days` so the audit's stale finding, the
    /// Stale tiles and Offline Outreach all use one threshold. Below 1 it reads as 1, as the
    /// check would otherwise flag every Mac.
    static func auditArguments(
        profile: String, staleDays: Int, category: String? = nil
    ) -> [String] {
        var args = ["-p", profile, "pro", "audit", "--output", "json", "--no-input",
                    "--days", String(max(staleDays, 1))]
        if let category, !category.isEmpty { args += ["--checks", category] }
        return args
    }

    /// The School kind that reads the Platform API (`planSchoolCollect` gates it).
    static let schoolBlueprintsKind = "school-blueprints"

    /// The commands a Jamf School collect runs, in order (`schoolCollect`; Data Sources lists
    /// them through `CollectSourcesPlan`).
    static func schoolCommandMatrix(profile: String) -> [(args: [String], kind: String)] {
        [
            (["-p", profile, "school", "overview", "--output", "json"], "school-overview"),
            (["-p", profile, "school", "devices", "list", "--output", "json"], "school-devices"),
            (["-p", profile, "school", "device-groups", "list", "--output", "json"],
             "school-device-groups"),
            (["-p", profile, "school", "users", "list", "--output", "json"], "school-users"),
            (["-p", profile, "school", "groups", "list", "--output", "json"],
             SchoolFleetService.userGroupsKind),
            (["-p", profile, "school", "classes", "list", "--output", "json"], "school-classes"),
            (["-p", profile, "school", "apps", "list", "--output", "json"], "school-apps"),
            (["-p", profile, "school", "profiles", "list", "--output", "json"], "school-profiles"),
            (["-p", profile, "school", "locations", "list", "--output", "json"], "school-locations"),
            (["-p", profile, "school", "ibeacons", "list", "--output", "json"], "school-ibeacons"),
            (["-p", profile, "school", "dep-devices", "list", "--output", "json"], "school-dep-devices"),
            // Experimental: reaches the Platform API, so it needs the profile's Platform fields.
            (["-p", profile, "school", "blueprints", "list", "--output", "json"],
             schoolBlueprintsKind),
        ]
    }

    /// The commands a Jamf Protect collect runs, in order (`protectCollect`).
    static func protectCommandMatrix(profile: String) -> [(args: [String], kind: String)] {
        [
            (["-p", profile, "protect", "overview", "--output", "json"], "protect-overview"),
            (["-p", profile, "protect", "alerts", "list", "--output", "json"], "protect-alerts"),
            (["-p", profile, "protect", "computers", "list", "--output", "json"], "protect-computers"),
            (["-p", profile, "protect", "plans", "list", "--output", "json"], "protect-plans"),
            (["-p", profile, "protect", "threat-prevention-versions", "list", "--output", "json"],
             protectSignatureVersionsKind),
            (["-p", profile, "protect", "downloads", "summary", "--output", "json"],
             protectInstallerKind),
            (["-p", profile, "protect", "analytic-sets", "list", "--output", "json"],
             protectAnalyticSetsKind),
            (["-p", profile, "protect", "removable-storage-control-sets", "list", "--output", "json"],
             protectStorageControlSetsKind),
            (["-p", profile, "protect", "prevent-list-sets", "list", "--output", "json"],
             protectPreventListSetsKind),
            (["-p", profile, "protect", "data-forwarding", "get", "--output", "json"],
             protectDataForwardingKind),
            (["-p", profile, "protect", "data-retention", "get", "--output", "json"],
             protectDataRetentionKind),
            (["-p", profile, "protect", "config-freeze", "get", "--output", "json"],
             protectConfigFreezeKind),
        ]
    }

    /// The jamf-cli commands `collect` fetches and the snapshot kind each
    /// one writes, in fetch order. A data table, lifted out of `collect` so the
    /// function reads as the flow it is. Must stay in sync with
    /// `knownCollectKinds` — `CollectionTierLookupTests` enforces that in CI.
    /// The Platform-only kinds take `platformProfile` for `-p` (every row's `-p` value is
    /// `args[1]`), so one environment can collect Jamf Pro and Platform data through two logins.
    static func collectCommandMatrix(
        profile: String, platformProfile: String? = nil, staleDays: Int
    ) -> [(args: [String], kind: String)] {
        let matrix = jamfProCommandMatrix(profile: profile, staleDays: staleDays)
        guard let platformProfile, platformProfile != profile else { return matrix }
        return matrix.map { command in
            guard platformOnlyKinds.contains(command.kind) else { return command }
            var args = command.args
            args[1] = platformProfile
            return (args, command.kind)
        }
    }

    private static func jamfProCommandMatrix(
        profile: String, staleDays: Int
    ) -> [(args: [String], kind: String)] {
        let mobileSections = mobileInventorySections.flatMap { ["--section", $0] }
        return [
            (["-p", profile, "pro", "overview", "--output", "json"], "overview"),
            (["-p", profile, "pro", "report", "security", "--output", "json"], "security"),
            (["-p", profile, "pro", "report", "patch-status", "--output", "json"], "patch-status"),
            (["-p", profile, "pro", "report", "patch-status", "--scan-failures",
              "--output", "json"], "patch-device-failures"),
            (["-p", profile, "pro", "report", "update-status", "--output", "json"],
             "update-status"),
            (["-p", profile, "pro", "report", "update-status", "--scan-failures",
              "--output", "json"], "update-device-failures"),
            (["-p", profile, "pro", "report", "inventory-summary", "--output", "json"],
             "inventory-summary"),
            (["-p", profile, "pro", "report", "device-compliance", "--output", "json"],
             "device-compliance"),
            (["-p", profile, "pro", "report", "policy-status", "--output", "json"],
             "policy-status"),
            // Command renamed upstream (classic-macos-profiles → …-config-profiles);
            // the snapshot key stays stable. Python already calls the new name.
            (["-p", profile, "pro", "classic-macos-config-profiles", "list", "--output", "json"],
             "classic-macos-profiles"),
            (["-p", profile, "pro", "report", "app-status", "--output", "json"], "app-status"),
            (["-p", profile, "pro", "report", "software-installs", "--output", "json"],
             "software-installs"),
            (["-p", profile, "pro", "computer-extension-attributes", "list", "--output", "json"],
             "computer-extension-attributes"),
            (["-p", profile, "pro", "report", "ea-results", "--all", "--output", "json"],
             "ea-results"),
            (["-p", profile, "pro", "report", "profile-status", "--output", "json"],
             "profile-status"),
            // One fetch feeds every mobile reader.
            (["-p", profile, "pro", "mobile-devices", "list"] + mobileSections
             + ["--output", "json"], "mobile-devices-list"),
            (["-p", profile, "pro", "report", "compliance-devices", "--output", "json"],
             "compliance-devices"),
            (["-p", profile, "pro", "report", "compliance-rules", "--output", "json"],
             "compliance-rules"),
            (["-p", profile, "pro", "report", "ddm-status", "--output", "json"],
             "ddm-status"),
            (["-p", profile, "pro", "report", "blueprint-status", "--output", "json"],
             "blueprint-status"),
            (["-p", profile, "pro", "computers", "list",
              "--section", computerInventorySections, "--output", "json"], "computers"),
            // jamf-cli 1.38.0+: one section each, reduced to counts and dates before disk.
            (["-p", profile, "pro", "computers", "list", "--section", "CERTIFICATES",
              "--output", "json"], computerCertificatesKind),
            (["-p", profile, "pro", "computers", "list", "--section", "LOCAL_USER_ACCOUNTS",
              "--output", "json"], computerLocalAccountsKind),
            (["-p", profile, "pro", "computers", "list", "--section", "STORAGE",
              "--output", "json"], computerStorageKind),
            // `pro policies` has never existed (1.24 and 1.28 verified); the Classic
            // API command is the only policy list. The on-disk kind stays "policies".
            (["-p", profile, "pro", "classic-policies", "list", "--output", "json"],
             "policies"),
            (["-p", profile, "pro", "scripts", "list", "--output", "json"], "scripts"),
            (["-p", profile, "pro", "packages", "list", "--output", "json"], "packages"),
            (["-p", profile, "pro", "computer-groups-smart-groups", "list", "--output", "json"],
             "smart-computer-groups"),
            (["-p", profile, "pro", "groups", "list", "--output", "json"], "groups"),
            (["-p", profile, "pro", "sites", "list", "--output", "json"], "sites"),
            (["-p", profile, "pro", "buildings", "list", "--output", "json"], "buildings"),
            (["-p", profile, "pro", "departments", "list", "--output", "json"], "departments"),
            (["-p", profile, "pro", "advanced-mobile-device-searches", "list", "--output", "json"],
             "advanced-mobile-device-searches"),
            (["-p", profile, "pro", "classic-computer-groups", "list", "--output", "json"],
             "classic-computer-groups"),
            (["-p", profile, "pro", "classic-mobile-device-groups", "list", "--output", "json"],
             "classic-mobile-device-groups"),
            (["-p", profile, "pro", "categories", "list", "--output", "json"],
             "categories"),
            (["-p", profile, "pro", "classic-mobile-config-profiles", "list", "--output", "json"],
             "classic-ios-profiles"),
            // The kind keeps the name jamf-cli used for the resource before 1.29.
            (["-p", profile, "pro", "device-enrollments", "list", "--output", "json"],
             "device-enrollment-instances"),
            // Health audit — single cheap server call; matches CLIBridge.audit() shape that
            // AuditView and WorkspaceStore+Refresh all consume as "audit".
            (auditArguments(profile: profile, staleDays: staleDays), "audit"),
            // Its Platform checks, which only a Platform API login runs (`AuditRows.merged`).
            (auditArguments(profile: profile, staleDays: staleDays, category: "platform"),
             platformAuditKind),
            // v1.23.0+ only. Observed behavior on jamf-cli 1.21.1 (production, 2026-07):
            // an older binary exits 2 (usage — unrecognized subcommand), NOT Cobra's
            // exit-0-with-parent-help; exit 2 falls through the exit-0/exit-7 success
            // check below and is never saved. The jsonPayload guard is kept as
            // defense-in-depth for any jamf-cli build that does print help at exit 0
            // (see the classic-macos-profiles rename comment), but the real-world
            // failure mode on old binaries is a clean non-zero exit.
            (["-p", profile, "pro", "report", "duplicate-serials", "--output", "json"],
             "duplicate-serials"),
            // jamf-cli 1.38.0+; `collect` skips it on an older binary.
            (["-p", profile, "pro", "certificate-authority", "active", "--output", "json"],
             "certificate-authority"),
            (["-p", profile, "pro", "jamf-pro-notifications", "list", "--output", "json"],
             "jamf-pro-notifications"),
            (["-p", profile, "pro", "volume-purchasing-locations", "list", "--output", "json"],
             volumePurchasingKind),
            (["-p", profile, "pro", "device-enrollments", "syncs", "--output", "json"],
             "device-enrollment-syncs"),
            (["-p", profile, "pro", "jamf-pro-version", "list", "--output", "json"],
             jamfProVersionKind),
            // jamf-cli 1.38.0+: the three with a history also read their newest change
            // (`fillingSettingsHistory`).
            (["-p", profile, "pro", "sso-settings", "get", "--output", "json"], "sso-settings"),
            (["-p", profile, "pro", "sso-settings", "cert", "get", "--output", "json"],
             "sso-certificate"),
            (["-p", profile, "pro", "client-check-in", "get", "--output", "json"],
             "client-check-in"),
            (["-p", profile, "pro", "re-enrollment", "get", "--output", "json"], "re-enrollment"),
            (["-p", profile, "pro", "log-flushing", "list", "--output", "json"], "log-flushing"),
            // jamf-cli 1.38.0+: one call per ADE instance (`collectADEDevices` adds the id), so
            // it follows `device-enrollments list` in the plan.
            (["-p", profile, "pro", "device-enrollments", "devices", "--output", "json"],
             adeDevicesKind),
            (["-p", profile, "pro", "computer-prestages", "scope", "--output", "json"],
             "computer-prestage-scope"),
            (["-p", profile, "pro", "classic-restricted-software", "list", "--output", "json"],
             restrictedSoftwareKind),
            // Opt-in (`collect_opt_in`): counts only, reduced before they are saved.
            (["-p", profile, "pro", "local-admin-password", "pending-rotations",
              "--output", "json"], "laps-pending-rotations"),
            (["-p", profile, "pro", "accounts", "list", "--output", "json"], "admin-accounts"),
            (["-p", profile, "pro", "api-integrations", "list", "--output", "json"],
             "api-integrations"),
            // jamf-cli 1.40.0+; counts of action type by status, never a name. `--all` walks
            // every page, since the newest rows are not the only open ones.
            (["-p", profile, "pro", "action-logs", "list", "--all", "--output", "json"],
             actionLogsKind),
            // jamf-cli 1.35.0+; `collect` skips both on an older or unknown binary.
            (["-p", profile, "pro", "app-installers-deployments", "list", "--output", "json"],
             "app-installers-deployments"),
            (["-p", profile, "pro", "patch-policies", "list", "--output", "json"],
             "patch-policies"),
            // jamf-cli 1.38.0+: whether a policy's target version has a package.
            (["-p", profile, "pro", "patch-software-title-configurations", "list",
              "--output", "json"], patchTitleConfigurationsKind),
            // jamf-cli 1.31.0+: one self-contained HTML page of fleet aggregates, which
            // the HTML report embeds. `collectDashboard` adds `--out-file` and any Protect
            // profile; `collect` skips the row on an older binary. `--output json` only
            // shapes the error envelope on stdout; the page itself is always HTML.
            (["-p", profile, "dashboard", "--output", "json"], dashboardKind),
        ]
    }

    /// Stand-in exit code recorded for a kind whose process never launched.
    ///
    /// Deliberately not 0 (which reads as success to every verdict below), not
    /// `CLIBridge.exitCodeUsage` (which `isCollectDead` excludes as saying
    /// nothing about the server), and not `exitCodeUnauthorized` (a launch
    /// failure is not a credential signal). Before this, a launch failure
    /// appended no outcome at all, so a run where jamf-cli failed to launch for
    /// EVERY kind produced an empty outcome set — and an empty set is not dead,
    /// so the run fell through to a summary built entirely from stale cache and
    /// recorded a green exit 0.
    static let launchFailureExitCode: Int32 = -1

    /// What one kind's attempt produced: the outcome that feeds the post-loop
    /// verdicts, and whether a snapshot actually reached disk.
    struct KindCollectResult: Sendable {
        let outcome: CollectOutcome
        let saved: Bool
    }

    /// One kind's whole attempt — invoke, retry once when it is worth it,
    /// salvage the payload, save it, and record the bookkeeping.
    ///
    /// Lifted out of `collect`'s loop so that function is readable; the tier and
    /// cadence filters stay in the loop because they decide whether to call this
    /// at all. Throws exactly what the inline version threw: a `saveSnapshot`
    /// failure, and `collectFailed` under `use_cached_data: false`.
    private static func collectOneKind(
        kind: String,
        profile: String,
        arguments: [String],
        supportsQuietFlags: Bool,
        bin: URL,
        bridge: CLIBridge,
        dataDir: URL,
        recordManifest: Bool,
        keepAccountNames: Bool,
        useCachedData: Bool,
        stateStore: StateFileStore?,
        collectStart: Date,
        kindTimeout: TimeInterval,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> KindCollectResult? {
        AppLogger.collect.debug("collect kind=\(kind, privacy: .public)")
        onLine(.init(
            timestamp: Date(), level: .info,
            text: "[info] collecting \(kind) for \(profile)"
        ))
        let stderrWatcher = StderrSignalWatcher()
        let attemptStart = Date()
        let captureResult = await Self.invokeWithRetry(
            kind: kind, arguments: arguments, supportsQuietFlags: supportsQuietFlags,
            bin: bin, bridge: bridge,
            timeout: callTimeout(for: kind, kindTimeout: kindTimeout),
            onLine: stderrWatcher.forwarding(to: onLine),
            beforeRetry: { stderrWatcher.reset() }
        )

        let seconds = Int(Date().timeIntervalSince(attemptStart).rounded())
        onLine(.init(timestamp: Date(), level: .info, text: "[info] \(kind) took \(seconds)s"))
        stateStore?.recordDuration(report: kind, seconds: seconds)

        guard let (exitCode, data) = captureResult else {
            // Both launches failed. The failure counter carries the fact into
            // the next run, and the sentinel outcome carries it to this run's
            // own verdicts — a launch outage is an outage.
            stateStore?.record(.failed(exitCode: nil), report: kind, at: collectStart)
            return KindCollectResult(
                outcome: CollectOutcome(kind: kind, exitCode: Self.launchFailureExitCode),
                saved: false
            )
        }
        let outcome = CollectOutcome(kind: kind, exitCode: exitCode)
        // A reduced count from a partial list would look complete, so exit 7 is a failure here.
        let isPartialFailure = exitCode == CLIBridge.exitCodePartialFailure
            && !serverHealthKinds.contains(kind) && !deploymentKinds.contains(kind)
        // A failed blueprint listing exits non-zero, so exit 0 with jamf-cli's
        // "No blueprints found." line is a real empty answer, not lost output.
        let noBlueprints = exitCode == 0 && data.isEmpty && stderrWatcher.sawNoBlueprints
        if noBlueprints {
            onLine(.init(
                timestamp: Date(), level: .info,
                text: "[info] \(kind): jamf-cli found no blueprints — saving an empty list"
            ))
        }
        let emptyUpdates = exitCode == 0 && data.isEmpty && stderrWatcher.sawNoUpdateData
            ? Self.emptyUpdateReport(kind: kind) : nil
        if emptyUpdates != nil {
            onLine(.init(
                timestamp: Date(), level: .info,
                text: "[info] \(kind): Jamf Pro has no managed software update data — "
                    + "saving an empty report"
            ))
        }
        // `pro audit` with no findings: exit 0, nothing on stdout, "All checks passed" on stderr.
        let noFindings = exitCode == 0 && data.isEmpty && stderrWatcher.sawNoAuditFindings
            && auditKinds.contains(kind)
        if noFindings {
            onLine(.init(
                timestamp: Date(), level: .info,
                text: "[info] \(kind): jamf-cli found nothing to report — saving an empty list"
            ))
        }
        let payload = noBlueprints || noFindings ? Data("[]".utf8) : (emptyUpdates ?? data)
        guard exitCode == 0 || isPartialFailure, !payload.isEmpty else {
            return try Self.recordUnlandedAttempt(
                kind: kind, exitCode: exitCode, data: data,
                sawForbidden: stderrWatcher.sawForbidden,
                sawNoDeclarationData: stderrWatcher.sawNoDeclarationData,
                sawSoftwareUpdatePlansOff: stderrWatcher.sawSoftwareUpdatePlansOff,
                sawKeychainLocked: stderrWatcher.sawKeychainLocked,
                stderrSignals: stderrWatcher.connection,
                useCachedData: useCachedData,
                dataDir: dataDir, stateStore: stateStore, collectStart: collectStart,
                onLine: onLine
            )
        }
        var saving = payload
        if kind == Self.volumePurchasingKind {
            let detail = try await Self.fillingVolumePurchasingDetails(
                payload: payload, profile: profile, supportsQuietFlags: supportsQuietFlags,
                bin: bin, bridge: bridge, kindTimeout: kindTimeout, useCachedData: useCachedData,
                dataDir: dataDir, stateStore: stateStore, collectStart: collectStart,
                onLine: onLine)
            // The `get` calls are part of this source's time; a stopped walk's is cut short, so
            // it is not recorded.
            func recordWalk() {
                stateStore?.recordDuration(
                    report: kind, seconds: Int(Date().timeIntervalSince(attemptStart).rounded()))
            }
            switch detail {
            case .payload(let filled): recordWalk(); saving = filled
            case .unlanded(let result): recordWalk(); return result
            case .stopped: return nil
            }
        }
        if settingsHistoryKinds.contains(kind) {
            saving = await Self.fillingSettingsHistory(
                kind: kind, getPayload: payload, profile: profile,
                supportsQuietFlags: supportsQuietFlags, bin: bin, bridge: bridge,
                kindTimeout: kindTimeout, onLine: onLine)
            stateStore?.recordDuration(
                report: kind, seconds: Int(Date().timeIntervalSince(attemptStart).rounded()))
        }
        return try Self.saveCollectedPayload(
            kind: kind, data: saving, outcome: outcome,
            isPartialFailure: isPartialFailure, dataDir: dataDir,
            recordManifest: recordManifest, keepAccountNames: keepAccountNames,
            stateStore: stateStore, collectStart: collectStart, onLine: onLine
        )
    }

    /// The report `pro report update-status` would print for a server with no update statuses
    /// and no plans. The failures kind carries the two scan lists, so it still reads as a scan.
    static func emptyUpdateReport(kind: String) -> Data? {
        let base = #""total":0,"status_summary":[],"plan_total":0,"plan_state_summary":[]"#
        switch kind {
        case "update-status": return Data("[{\(base)}]".utf8)
        case "update-device-failures":
            return Data("[{\(base),\"error_devices\":[],\"failed_plans\":[]}]".utf8)
        default: return nil
        }
    }

    /// What a collect that landed nothing says about the cache. Only claims "using cached" when a
    /// cached snapshot for this kind exists, otherwise the generate step has nothing to fall back
    /// to and the copy would mislead. The kind folder is confined like the snapshot writer's, so a
    /// link planted at its name is refused with one `[warn]`; a link planted at the newest stamp
    /// is named, not read as "none". Shared by every failed-attempt path.
    static func cacheNote(
        kind: String, dataDir: URL, onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> String {
        let fileExtension = kind == Self.dashboardKind ? "html" : "json"
        guard let dir = WorkspacePaths.confinedFolderOrWarn([kind], under: dataDir, onLine: onLine)
        else { return "no cached snapshot available" }
        if let planted = FileManager.plantedNewestSnapshot(in: dir, fileExtension: fileExtension) {
            return "cached snapshot not used (\(planted))"
        }
        let cached = fileExtension == "html"
            ? FileManager.newestHTMLSnapshot(in: dir) : FileManager.newestJSONFile(in: dir)
        return cached != nil ? "skipped (using cached)" : "no cached snapshot available"
    }

    /// An attempt that produced nothing to save: classify it, count it, say why, and keep the
    /// cache, or fail the run under `use_cached_data: false`. Shared with the per-benchmark
    /// reports.
    static func recordUnlandedAttempt(
        kind: String,
        exitCode: Int32,
        data: Data,
        sawForbidden: Bool = false,
        sawNoDeclarationData: Bool = false,
        sawSoftwareUpdatePlansOff: Bool = false,
        sawKeychainLocked: Bool = false,
        stderrSignals: ConnectionSignals = ConnectionSignals(),
        exit4MayBeNotSetUp: Bool = true,
        useCachedData: Bool,
        dataDir: URL,
        stateStore: StateFileStore?,
        collectStart: Date,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) throws -> KindCollectResult {
        // Exit 4 on a server-health command means the feature is not set up on the server;
        // `classify` cannot tell which kind it is, so the caller says so. A kind that is quiet
        // only until it first lands is classified normally once it has landed.
        let landedBefore = untilFirstLandingKinds.contains(kind)
            && stateStore?.lastRun(report: kind) != nil
        // `exit4MayBeNotSetUp` is false for a per-item call: one item gone is not the feature.
        let cause = exit4MayBeNotSetUp && notSetUpOnExit4Kinds.contains(kind) && !landedBefore
            && exitCode == CLIBridge.exitCodeNotFound
            ? FailureCause(kind: .notConfiguredOnServer, names: [], hint: nil, exitCode: exitCode)
            : FailureCause.classify(
                exitCode: exitCode, stdout: data, sawForbiddenOnStderr: sawForbidden,
                sawNoDeclarationDataOnStderr: sawNoDeclarationData,
                sawSoftwareUpdatePlansOffOnStderr: sawSoftwareUpdatePlansOff,
                sawKeychainLockedOnStderr: sawKeychainLocked,
                stderrSignals: stderrSignals)
        var outcome = CollectOutcome(kind: kind, exitCode: exitCode, cause: cause.kind)
        stateStore?.record(.failed(exitCode: exitCode), report: kind, at: collectStart,
                           cause: cause)
        // Decided after the failure is recorded and before the `use_cached_data` abort, so a
        // refusal never fails a run that asked for live data only.
        if stateStore?.isAdvisory(kind: kind) == true {
            onLine(.init(timestamp: Date(), level: .info, text: advisoryLine(kind, cause)))
            outcome.advisory = true
            return KindCollectResult(outcome: outcome, saved: false)
        }
        guard useCachedData else {
            onLine(.init(
                timestamp: Date(), level: .fail,
                text: "[error] \(kind): \(Self.exitText(exitCode))\(Self.causeSuffix(cause)) "
                    + "— failing (use_cached_data=false)"
            ))
            throw ReportEngineError.collectFailed(kind: kind, exitCode: exitCode)
        }
        let cacheNote = Self.cacheNote(kind: kind, dataDir: dataDir, onLine: onLine)
        // jamf-cli's own reason beats a bare exit code in Run History.
        let reason = Self.jamfCLIErrorMessage(in: data).map { " (\($0))" } ?? ""
        onLine(.init(timestamp: Date(), level: .warn,
                     text: "[warn] \(kind): \(Self.exitText(exitCode))\(reason) — \(cacheNote)"
                        + Self.causeSuffix(cause)))
        return KindCollectResult(outcome: outcome, saved: false)
    }

    /// The `[info]` line for a refused or not-set-up server-health kind.
    private static func advisoryLine(_ kind: String, _ cause: FailureCause) -> String {
        if cause.kind == .notConfiguredOnServer {
            return "[info] \(kind): not set up on this Jamf Pro server"
        }
        // jamf-cli's hint names the privilege; with none, the app's own supplement does, and with
        // neither the line says only that it is refused.
        let named = cause.names.isEmpty
            ? CommandCatalog.supplementalNames(forKind: kind) : cause.names
        let names = named.isEmpty ? "" : " (\(named.joined(separator: ", ")))"
        return "[info] \(kind): not permitted for this login\(names); see Config Doctor"
    }

    /// One kind's jamf-cli invocation plus the single in-run retry. nil means
    /// the process never launched — twice.
    ///
    /// Split out of `collectOneKind` for length only; a pure move.
    static func invokeWithRetry(
        kind: String,
        arguments: [String],
        supportsQuietFlags: Bool,
        bin: URL,
        bridge: CLIBridge,
        timeout: TimeInterval? = collectKindTimeout,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void,
        beforeRetry: @Sendable () -> Void = {}
    ) async -> (Int32, Data)? {
        // --no-hints suppresses interactive usage tips; --no-version-check
        // suppresses the "new version available" banner that jamf-cli 1.18+
        // emits on stderr. Both keep Runs-screen output signal-to-noise clean
        // during automated collects. Only appended when the binary meets the floor
        // (see `supportsQuietFlags` at the call site).
        let invokeArgs = supportsQuietFlags
            ? arguments + ["--no-hints", "--no-version-check"]
            : arguments
        @Sendable func invoke() async -> (Int32, Data)? {
            do {
                return try await bridge.runAndCapture(
                    executable: bin, arguments: invokeArgs,
                    environment: CLIBridge.environmentForJamfCLI(),
                    timeout: timeout, onLine: onLine
                )
            } catch {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): launch failed — \(error.englishDescription)"))
                return nil
            }
        }

        var captureResult = await invoke()
        // Self-remediation, attempt 1: one immediate retry for a transient
        // exit. On-prem Jamf Pro times out heavy per-device queries under
        // load, and before this a single timeout meant the kind waited a
        // whole tier cadence (up to a week) for its next chance.
        let firstExit = captureResult?.0
        // jamf-cli already waited out its own limit at every page size; a second try in this
        // run would hold the lock for as long again. The next run retries it.
        if let first = captureResult, first.0 != 0, FailureCause.isServerTimeout(stdout: first.1) {
            return captureResult
        }
        if firstExit == nil || Self.retryableExitCodes.contains(firstExit ?? 0) {
            let reason = firstExit.map { "exit \($0)" } ?? "launch failure"
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] \(kind): \(reason) — retrying once"))
            try? await Task.sleep(nanoseconds: Self.retryDelayNanoseconds)
            beforeRetry()
            if let retried = await invoke() { captureResult = retried }
        }
        return captureResult
    }

    /// The exit-0 (and exit-7) half of one kind's attempt: salvage the payload,
    /// write the snapshot, and record the bookkeeping.
    ///
    /// Split out of `collectOneKind` only for length; the two together are the
    /// original loop body verbatim, in the original order. Not `async` — every
    /// step here is synchronous file work.
    /// `pro overview` exits 0 when the server cannot be reached, printing Health Status
    /// `offline` and `N/A` for every figure; saving it would count as a landed source.
    static func isOfflineOverview(_ payload: Data) -> Bool {
        guard let rows = try? JSONSerialization.jsonObject(
            with: payload.unwrappingResults) as? [Any] else { return false }
        let offline = rows.contains {
            guard let row = $0 as? [String: Any] else { return false }
            return row["resource"] as? String == "Health Status"
                && (row["value"] as? String)?.lowercased() == "offline"
        }
        return offline
            && SiteScope.fleetTotal(rows, resource: "Managed Computers") == nil
            && SiteScope.fleetTotal(rows, resource: "Managed Devices") == nil
    }

    /// `school overview` and `protect overview` exit 0 when every call they make fails, a
    /// refused credential and a dead network alike, and print "N/A" for each figure; saved, that
    /// file replaces yesterday's figures and dates the screen today. One figure read keeps it,
    /// since a tenant can lack a privilege or a product for some rows. Rows under "Platform"
    /// (School's Blueprints, read with the Platform API credential) say nothing about School and
    /// are not counted; were jamf-cli to rename that section, every row would count again.
    static func isUnreadOverview(kind: String, _ payload: Data) -> Bool {
        guard kind == "school-overview" || kind == "protect-overview",
              let rows = try? JSONSerialization.jsonObject(with: payload.unwrappingResults)
                  as? [[String: Any]]
        else { return false }
        let own = rows.filter { $0["section"] as? String != "Platform" }
        return !own.isEmpty && own.allSatisfy { $0["value"] as? String == "N/A" }
    }

    static func saveCollectedPayload(
        kind: String,
        data: Data,
        outcome: CollectOutcome,
        isPartialFailure: Bool,
        dataDir: URL,
        recordManifest: Bool,
        keepAccountNames: Bool = false,
        stateStore: StateFileStore?,
        collectStart: Date,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) throws -> KindCollectResult {
        // Exit 7 that printed only the error envelope returned no data at all.
        if isPartialFailure, jsonPayload(from: data) == nil,
           JamfCLIErrorEnvelope.parse(data) != nil {
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] \(kind): exit 7 (partial failure) — no data returned, "
                    + "snapshot not saved"))
            stateStore?.record(.failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                cause: FailureCause.classify(exitCode: outcome.exitCode, stdout: data))
            return KindCollectResult(outcome: outcome, saved: false)
        }
        if isPartialFailure {
            // exit 7 (v1.19.0+): some sub-operations failed, but stdout
            // contains valid JSON for the successful subset. Save it and
            // log a warning so the operator knows to check the full log.
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] \(kind): exit 7 (partial failure) — partial data returned"))
        }
        // Cobra prints the parent help and exits 0 for an unknown
        // subcommand — saving that as a snapshot poisons the cache
        // (a renamed command filled classic-macos-profiles with help
        // text). Python's bridge json.loads()es output, so this
        // guard keeps the engines equivalent.
        // patch-status --scan-failures prints several ── section ──
        // blocks; only one of them is this kind. Selected before the
        // generic guard, because the generic path would otherwise file
        // the compliance section under patch-device-failures on any
        // tenant with no failures.
        let salvaged: Data?
        if sectionedCollectKinds.contains(kind) {
            switch Self.patchDeviceFailurePayload(from: data) {
            case .rows(let rows):
                salvaged = rows
            case .noDeviceSection where Self.patchFetchError(in: data) == nil:
                // The fetch_error path's recorder, so the cause, the [warn] wording and the
                // run's [partial] line are the same; saving [] would read as no failures.
                return Self.recordSectionFetchError(
                    kind: kind, section: "device_failures",
                    error: "no device_failures section in jamf-cli output",
                    exitCode: outcome.exitCode, stateStore: stateStore,
                    collectStart: collectStart, onLine: onLine)
            case .noDeviceSection, .unreadable:
                salvaged = nil
            }
        } else {
            salvaged = jsonPayload(from: data)
        }
        guard let payload = salvaged else {
            if sectionedCollectKinds.contains(kind), let fetch = Self.patchFetchError(in: data) {
                return Self.recordSectionFetchError(
                    kind: kind, section: fetch.section, error: fetch.error,
                    exitCode: outcome.exitCode, stateStore: stateStore,
                    collectStart: collectStart, onLine: onLine
                )
            }
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] \(kind): output is not JSON (renamed/unsupported "
                    + "command on this jamf-cli?) — snapshot not saved"))
            // Exit 0 with unusable output is a failure for this kind even
            // though the process succeeded — count it, or a renamed command
            // stays permanently invisible behind a green run.
            stateStore?.record(.failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                cause: .unexpectedOutput)
            return KindCollectResult(outcome: outcome, saved: false)
        }
        if kind == "overview", isOfflineOverview(payload) {
            onLine(.init(timestamp: Date(), level: .warn,
                text: "[warn] overview: jamf-cli could not reach the server (Health Status "
                    + "offline, no fleet counts) — snapshot not saved"))
            let cause = FailureCause(
                kind: .serverUnreachable, names: [], hint: nil, exitCode: outcome.exitCode)
            stateStore?.record(.failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                cause: cause)
            var failed = outcome
            failed.cause = .serverUnreachable
            return KindCollectResult(outcome: failed, saved: false)
        }
        if payload.count != data.count {
            let note = sectionedCollectKinds.contains(kind)
                ? "of section headings and other sections jamf-cli printed alongside it"
                : "of non-JSON text printed before the payload"
            onLine(.init(timestamp: Date(), level: .info,
                text: "[info] \(kind): dropped \(data.count - payload.count) byte(s) "
                    + note))
        }
        var saved = payload
        if kind == MobileFleetService.deviceKind {
            guard let stripped = Self.droppingLostModeText(
                payload, removingAccountNames: !keepAccountNames) else {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): lost-mode text"
                        + (keepAccountNames ? "" : " and account names")
                        + " could not be removed from the payload — snapshot not saved"))
                AttentionLog.raise(
                    .lostModeStripFailed,
                    fixed: LK("Mobile device list not saved: lost-mode text not removed"))
                stateStore?.record(
                    .failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                    cause: .unexpectedOutput)
                return KindCollectResult(outcome: outcome, saved: false)
            }
            AttentionLog.clear(.lostModeStripFailed)
            saved = stripped
        } else if deploymentKinds.contains(kind) {
            // Always reduced to the keys a reader uses; a list that is not of objects saves
            // nothing rather than a guess.
            guard let reduced = DeploymentSourceReduction.reduce(kind: kind, payload: payload)
            else {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): unexpected payload shape — snapshot not saved"))
                stateStore?.record(
                    .failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                    cause: .unexpectedOutput)
                return KindCollectResult(outcome: outcome, saved: false)
            }
            saved = reduced
        } else if serverHealthKinds.contains(kind) {
            // Always reduced, whatever `keep_account_names` says: nothing here is a person.
            guard let reduced = ServerHealthReduction.reduce(
                kind: kind, payload: payload, now: collectStart) else {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): unexpected payload shape — snapshot not saved"))
                stateStore?.record(
                    .failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                    cause: .unexpectedOutput)
                return KindCollectResult(outcome: outcome, saved: false)
            }
            saved = reduced
        } else if inventorySectionKinds.contains(kind) {
            // Always reduced, whatever `keep_account_names` says: no account field is kept.
            guard let reduced = MacSectionReduction.reduce(kind: kind, payload: payload) else {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): unexpected payload shape — snapshot not saved"))
                stateStore?.record(
                    .failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                    cause: .unexpectedOutput)
                return KindCollectResult(outcome: outcome, saved: false)
            }
            saved = reduced
        } else if Self.scriptBodyKinds.contains(kind) {
            // Whatever `keep_account_names` says: a script is not an account name.
            guard let stripped = Self.droppingAccountNames(
                payload, table: ["*": ["scriptContents"]]) else {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): script text could not be removed from the "
                        + "payload — snapshot not saved"))
                stateStore?.record(
                    .failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                    cause: .unexpectedOutput)
                return KindCollectResult(outcome: outcome, saved: false)
            }
            saved = stripped
        } else if kind == "computers" {
            guard let stripped = Self.reducingComputers(
                payload, keepAccountNames: keepAccountNames) else {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): purchasing details"
                        + (keepAccountNames ? "" : " and account names")
                        + " could not be removed from the payload — snapshot not saved"))
                stateStore?.record(
                    .failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                    cause: .unexpectedOutput)
                return KindCollectResult(outcome: outcome, saved: false)
            }
            saved = stripped
        } else if Self.statusReportKinds.contains(kind), !keepAccountNames {
            guard let stripped = Self.droppingAccountNames(
                payload, table: Self.statusReportAccountNameKeys) else {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): account names could not be removed from the "
                        + "payload — snapshot not saved"))
                stateStore?.record(
                    .failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                    cause: .unexpectedOutput)
                return KindCollectResult(outcome: outcome, saved: false)
            }
            saved = stripped
        } else if kind == Self.enrollmentInstancesKind, !keepAccountNames {
            guard let stripped = Self.keepingEnrollmentIdentity(payload) else {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): contact details could not be removed from the "
                        + "payload — snapshot not saved"))
                stateStore?.record(
                    .failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                    cause: .unexpectedOutput)
                return KindCollectResult(outcome: outcome, saved: false)
            }
            saved = stripped
        }
        do {
            let file = try saveSnapshot(
                data: saved, kind: kind, dataDir: dataDir,
                recordManifest: recordManifest, onLine: onLine
            )
            Self.landedSources?.noteSaved(kind: kind, file: file)
        } catch {
            // The throw aborts the whole collect, so without this the kind
            // that caused it would be the one kind with no record of having
            // failed — and its cadence boundary would stay wherever the last
            // success left it.
            stateStore?.record(.failed(exitCode: outcome.exitCode), report: kind, at: collectStart,
                cause: .snapshotNotWritten(exitCode: outcome.exitCode))
            onLine(.init(timestamp: Date(), level: .fail,
                text: "[fail] \(kind): snapshot could not be written — "
                    + error.englishDescription))
            throw error
        }
        // T-8: advances the cadence boundary and clears the failure
        // streak — see StateFileStore.record for why both live there.
        stateStore?.record(.landed, report: kind, at: collectStart)
        if !isPartialFailure {
            onLine(.init(timestamp: Date(), level: .ok,
                         text: "[ok] \(kind): \(data.count) bytes"))
        }
        return KindCollectResult(outcome: outcome, saved: true)
    }

    /// Whether this workspace is coordinated, and whether this run holds the claim.
    struct CoordinationState: Equatable, Sendable {
        let coordinating: Bool
        let holdsClaim: Bool
    }

    /// The whole "should this Mac collect right now" decision.
    enum CoordinationOutcome: Equatable, Sendable {
        /// Go ahead. `notes` carries anything the operator should see but that
        /// is not a reason to stop (a stale claim taken over, a peer working
        /// alongside a forced run).
        case proceed(CoordinationState, notes: [String])
        /// Do not collect; the string explains why, in the operator's terms.
        case standDown(String)
    }

    /// Decide whether to collect, and claim the workspace if so.
    ///
    /// Deliberately reads config itself rather than taking the already-loaded
    /// value: it runs before the main config load and before the jamf-cli
    /// check, so the decision never depends on the binary being installed. A
    /// config that fails to decode still coordinates when its raw
    /// `shared_workspace.enabled` is true, else by the storage, with default
    /// limits; the real load reports the decode error properly.
    static func coordinationGate(
        profile: String,
        force: Bool,
        operation: String = "collect",
        checkFreshness: Bool = true,
        now: Date = Date()
    ) -> CoordinationOutcome {
        let idle = CoordinationState(coordinating: false, holdsClaim: false)
        guard let workspace = ProfileService.workspaceURL(for: profile) else {
            return .proceed(idle, notes: [])
        }
        let config = ConfigLoader.loadBestEffort(
            from: workspace.appendingPathComponent("config.yaml"),
            defaultsEffect: "the shared workspace limits read as their defaults")
        var shared = config?.sharedWorkspace ?? SharedWorkspaceConfig()
        // A file with a typo elsewhere still says it is shared, as the pin reads it; a raw false
        // falls back to the storage, so a broken file never coordinates less than it says.
        if config == nil, SharedConfigPin.current(workspace: workspace, profile: nil)?.sharedEnabled == "true" {
            shared.enabled = true
        }
        guard SharedWorkspace.isEffectivelyShared(workspace: workspace, config: shared) else {
            return .proceed(idle, notes: [])
        }

        // Freshness: a scheduled run stands down when another machine collected
        // recently — one collect per interval across the team, not one per Mac.
        // An explicit Refresh is a deliberate operator action and proceeds.
        if checkFreshness, !force,
           let recent = SharedWorkspace.newestOtherCollect(profile: profile),
           case .skipCollectedElsewhere(let host, let at) = SharedWorkspace.freshness(
               lastCollectHost: recent.host,
               lastCollectAt: recent.at,
               me: SharedWorkspace.currentHost,
               minInterval: shared.minCollectInterval,
               now: now
           ) {
            return .standDown(
                "[info] skipping collect — \(host.display) collected "
                    + "\(Self.approximateAge(since: at, now: now)) "
                    + "(shared workspace; use Refresh to collect anyway)"
            )
        }

        switch SharedWorkspace.acquire(
            profile: profile, operation: operation, ttl: shared.claimTTL, now: now
        ) {
        case .acquire:
            return .proceed(
                CoordinationState(coordinating: true, holdsClaim: true), notes: []
            )
        case .takeOverExpired(let stale):
            return .proceed(
                CoordinationState(coordinating: true, holdsClaim: true),
                notes: ["[warn] taking over an expired claim from \(stale.host.display) "
                    + "(last written "
                    + "\(Self.approximateAge(since: stale.startedAt, now: now)))"]
            )
        case .blocked(let live):
            // Advisory only: a human who asked for this run wins, and is told
            // what they are running alongside. A scheduled run defers.
            let note = "[warn] \(live.host.display) is running \(live.operation) in this "
                + "workspace until \(Self.approximateAge(until: live.expiresAt, now: now))"
            guard force else {
                return .standDown(note + " — \(liveClaimStandDownSuffix)")
            }
            return .proceed(
                CoordinationState(coordinating: true, holdsClaim: false), notes: [note]
            )
        }
    }

    /// Rough human phrasing for a past instant ("12 minutes ago", "2 days ago").
    /// Deliberately coarse — these strings sit in log lines an operator skims,
    /// not in anything a decision is made from.
    static func approximateAge(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        return "\(Self.durationPhrase(seconds)) ago"
    }

    /// Rough human phrasing for a future instant ("in about 20 minutes").
    static func approximateAge(until date: Date, now: Date = Date()) -> String {
        let seconds = max(0, date.timeIntervalSince(now))
        return seconds < 60 ? "shortly" : "in about \(Self.durationPhrase(seconds))"
    }

    private static func durationPhrase(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        if minutes < 1 { return "less than a minute" }
        if minutes < 60 { return "\(minutes) minute\(minutes == 1 ? "" : "s")" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) hour\(hours == 1 ? "" : "s")" }
        let days = hours / 24
        return "\(days) day\(days == 1 ? "" : "s")"
    }

    // MARK: - Patch release date collection

    /// Fetch per-title patch definitions from jamf-cli and write the merged
    /// `patch-release-dates_<ts>.json` snapshot.
    ///
    /// Reads the current patch-status snapshot for the title list, then runs
    static func patchDefinitionArguments(profile: String, titleId: String) -> [String] {
        ["-p", profile, "pro", "patch-software-title-configurations",
         "definitions", titleId, "--page-size", "100", "--output", "json"]
    }

    /// `pro patch-software-title-configurations definitions <id>` for each title.
    /// A title that fails is warned and skipped. Calls that time out `limits.stopAfterTimeouts`
    /// times in a row, or an exit every later title would repeat (`repeatingTitleExits`), end
    /// the walk as failed, as in the patch summaries; a walk where no title answered is failed,
    /// never an empty snapshot.
    static func collectPatchReleaseDates(
        profile: String,
        bin: URL,
        dataDir: URL,
        refreshAfter: TimeInterval,
        limits: DeviceCallLimits = DeviceCallLimits(timeout: patchDefinitionTimeout),
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async -> PatchReleaseResult? {
        // Returns nil when nothing was attempted (no patch-status to walk),
        // `.landed` when the merged snapshot was written, `.failed` when it was not.
        // Read patch-status snapshot to get title list.
        guard let patchData = try? loadLatestSnapshotData(kind: "patch-status", dataDir: dataDir),
              let patchItems = try? JSONDecoder().decode(
                  [PatchStatusRow].self, from: patchData.unwrappingResults)
        else {
            // A `null` patch-status stays unread here: an empty title list would write an empty
            // patch-release-dates file and drop every carried patch-version-dates row.
            onLine(.init(timestamp: Date(), level: .warn,
                         text: "[warn] patch-release-dates: no patch-status snapshot; skipping"))
            return nil
        }

        let bridge = CLIBridge()
        var merged: [[String: String]] = []
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        let ts = formatter.string(from: Date())
        var timeoutStreak = 0
        var attempted = 0
        var answered = 0
        var lastFailure: Int32?
        /// The stderr and stdout of the call `lastFailure` came from, which classify the record.
        var lastFailureStderr: StderrSignalWatcher?
        var lastFailureOutput = Data()
        // Every definition of each title whose body parsed, for `patch-version-dates`.
        var versionRows: [String: [PatchVersionDate]] = [:]
        var currentTitles: [String: String] = [:]

        for patchItem in patchItems {
            let titleId = patchItem.id.trimmingCharacters(in: .whitespacesAndNewlines)
            currentTitles[titleId] = patchItem.title
            // titleId is server-supplied and lands in a bare positional argv
            // slot below — refuse a leading dash exactly like singleDeviceDetail
            // already refuses one. The rejected value is not echoed.
            guard CLIBridge.isSafeDeviceIdentifier(titleId) else {
                onLine(.init(timestamp: Date(), level: .warn,
                             text: "[warn] patch-definitions: skipping title with an unsafe id"))
                continue
            }
            attempted += 1
            let args = patchDefinitionArguments(profile: profile, titleId: titleId)
            let stderr = StderrSignalWatcher()
            let captureResult = try? await bridge.runAndCapture(
                executable: bin, arguments: args,
                environment: CLIBridge.environmentForJamfCLI(),
                timeout: limits.timeout, onLine: stderr.forwarding(to: { _ in }))
            let exit = captureResult.map {
                FailureCause.exitCountingServerTimeout($0.0, stdout: $0.1)
            }
            timeoutStreak = exit == CLIBridge.exitCodeTimedOut ? timeoutStreak + 1 : 0
            guard let (exitCode, data) = captureResult, exitCode == 0, !data.isEmpty else {
                let what = Self.patchDefinitionFailureText(captureResult.map { ($0.0, $0.1) })
                onLine(.init(timestamp: Date(), level: .warn,
                             text: "[warn] patch-definitions: title \(titleId) \(what) — skipping"))
                lastFailure = exit ?? launchFailureExitCode
                lastFailureStderr = stderr
                lastFailureOutput = captureResult?.1 ?? Data()
                if let exit, repeatingTitleExits.contains(exit) {
                    onLine(.init(
                        timestamp: Date(), level: .warn,
                        text: "[warn] stopped \(patchReleaseDatesKind): \(exitText(exit)), which "
                            + "every later title would repeat"))
                    return .failed(
                        exitCode: exit,
                        cause: walkFailureCause(exit, stdout: lastFailureOutput, stderr: stderr))
                }
                if timeoutStreak >= limits.stopAfterTimeouts {
                    onLine(.init(
                        timestamp: Date(), level: .warn,
                        text: "[warn] stopped \(patchReleaseDatesKind): \(timeoutStreak) calls in "
                            + "a row timed out after \(Int(limits.timeout)) s"))
                    return .failed(exitCode: CLIBridge.exitCodeTimedOut)
                }
                continue
            }

            answered += 1
            // Extract latest definition date.
            guard let definitions = try? JSONSerialization.jsonObject(with: data)
                    as? [[String: Any]]
            else { continue }
            // Definitions with no usable version are not an answer of "no versions": the
            // title keeps its earlier rows. Only a literal `[]` is.
            let rows = PatchReleaseDateService.versionRows(
                fromDefinitions: definitions, titleId: titleId, title: patchItem.title)
            if definitions.isEmpty || !rows.isEmpty { versionRows[titleId] = rows }
            let (version, releaseDate) = PatchReleaseDateService.latestDefinitionDate(
                definitions: definitions, latestVersion: patchItem.latest)
            guard !releaseDate.isEmpty else { continue }
            merged.append([
                "title_id": titleId,
                "title": patchItem.title,
                "latest_version": version,
                "release_date": releaseDate,
            ])
        }

        if attempted > 0, answered == 0 {
            onLine(.init(timestamp: Date(), level: .warn,
                         text: "[warn] \(patchReleaseDatesKind): no title answered — not written"))
            return .failed(
                exitCode: lastFailure,
                cause: lastFailure.flatMap {
                    walkFailureCause($0, stdout: lastFailureOutput, stderr: lastFailureStderr)
                })
        }
        // Write merged snapshot.
        do {
            try writePatchReleaseDates(merged, stamp: ts, dataDir: dataDir)
            onLine(.init(timestamp: Date(), level: .ok,
                         text: "[ok] patch-release-dates: \(merged.count) title(s)"))
            updatePatchVersionDates(
                answered: versionRows, currentTitles: currentTitles,
                refreshAfter: refreshAfter,
                dataDir: dataDir, onLine: onLine)
            return .landed
        } catch {
            onLine(.init(timestamp: Date(), level: .warn,
                         text: "[warn] patch-release-dates: could not write snapshot — " +
                               error.englishDescription))
            return .failed(exitCode: nil, cause: .snapshotNotWritten(exitCode: 0))
        }
    }

    /// Writes one `patch-release-dates` snapshot. Atomic, so a symlink planted at the name on a
    /// shared folder is replaced rather than followed to its target.
    @discardableResult
    static func writePatchReleaseDates(
        _ merged: [[String: String]], stamp: String, dataDir: URL
    ) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        return try writePatchKind(
            patchReleaseDatesKind, data: encoder.encode(merged), stamp: stamp, dataDir: dataDir)
    }

    /// Writes one `patch-version-dates` sidecar with the bytes `patchVersionDatesUpdate` encoded.
    @discardableResult
    static func writePatchVersionDates(_ data: Data, stamp: String, dataDir: URL) throws -> URL {
        try writePatchKind(
            PatchReleaseDateService.versionDatesKind, data: data, stamp: stamp, dataDir: dataDir)
    }

    /// One dated file in a patch kind folder: 0700 folder, 0600 file, written atomically, as
    /// `saveSnapshot` writes every snapshot.
    private static func writePatchKind(
        _ kind: String, data: Data, stamp: String, dataDir: URL
    ) throws -> URL {
        let outDir = try WorkspacePaths.confinedFolder([kind], under: dataDir)
        try FileManager.default.createDirectory(
            at: outDir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let outFile = outDir.appendingPathComponent("\(kind)_\(stamp).json")
        try AtomicInstall.write(data, to: outFile, mode: 0o600)
        return outFile
    }

    /// After `patch-release-dates` lands: merge this walk's definitions with the newest
    /// sidecar and write a new one only when it changed or the newest has aged past
    /// `refreshAfter`. A failure is one `[warn]`; the walk's own result stands.
    static func updatePatchVersionDates(
        answered: [String: [PatchVersionDate]], currentTitles: [String: String],
        refreshAfter: TimeInterval, dataDir: URL, now: Date = Date(),
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        let kind = PatchReleaseDateService.versionDatesKind
        // An unreadable newest file is replaced, carrying rows from the newest readable one.
        let read = PatchReleaseDateService.newestAndCarryable(dataDir: dataDir, now: now)
        let newestUnreadable: Bool
        if case .unreadable = read.newest { newestUnreadable = true } else { newestUnreadable = false }
        let update = PatchReleaseDateService.patchVersionDatesUpdate(
            answered: answered, currentTitles: currentTitles,
            previous: read.carryable, now: now, refreshAfter: refreshAfter)
        let titles = Set(update.rows.map(\.titleId)).count
        guard update.changed || newestUnreadable else {
            onLine(.init(timestamp: now, level: .info,
                         text: "[info] \(kind): \(titles) title(s), unchanged"))
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        do {
            try writePatchVersionDates(
                update.data, stamp: formatter.string(from: now), dataDir: dataDir)
            onLine(.init(timestamp: now, level: .ok, text: "[ok] \(kind): \(titles) title(s)"))
        } catch {
            onLine(.init(timestamp: now, level: .warn,
                         text: "[warn] \(kind): could not write snapshot — "
                             + error.englishDescription))
        }
    }

    /// The effective retention of the collect's own workspace and loaded config (never the
    /// `-p` profile, which can name another slot's login), with the shared-config pin applied
    /// as the sweep applies it.
    private static func patchVersionRefreshInterval(
        workspace: WorkspaceID, config: ReportConfig?
    ) -> TimeInterval {
        PatchReleaseDateService.patchVersionRefreshInterval(SharedConfigPin.effectiveRetention(
            config?.retention, check: SharedConfigPin.check(profile: workspace.name)))
    }

    /// How `collectPatchReleaseDates` ended when it attempted the walk.
    enum PatchReleaseResult {
        case landed
        case failed(exitCode: Int32?, cause: FailureCause? = nil)
    }

    // MARK: - Public API: inventoryCSV

    /// Export a wide computer inventory CSV from cached jamf-cli data.
    ///
    /// Mirrors the Python `cmd_inventory_csv` function. Reads the computers list
    /// snapshot and emits one row per device with all available fields.
    ///
    /// - Parameters:
    ///   - profile: jamf-cli profile slug.
    ///   - workspacePaths: Typed path constants.
    ///   - outputURL: Destination `.csv` file path.
    static func inventoryCSV(
        profile: String,
        workspacePaths: WorkspacePaths.Type,
        outputURL: URL
    ) async throws {
        guard ProfileService.isValid(profile) else {
            throw ReportEngineError.invalidProfile(profile)
        }
        // The computers and EA snapshots a confirmed Protect-only workspace keeps are from before
        // it dropped Jamf Pro: no export is built from them.
        if EnvironmentProfiles.showsProtectOnlyReport(workspace: profile) {
            throw ReportEngineError.noJamfPro(profile: profile, operation: "The inventory CSV")
        }
        let dataDir = try workspacePaths.dataDir(for: profile)

        // Load the latest computers snapshot.
        let data = try loadLatestSnapshotData(
            kind: "computers",
            dataDir: dataDir
        )
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        } catch {
            throw ReportEngineError.snapshotParseError("computers: \(error.englishDescription)")
        }
        // The computer list prints `[]` when empty, so a `null` file is a damaged one, and an empty
        // CSV would read as a fleet of no Macs (`emptyIsNeverNullKinds`). The export fails with the
        // workbook's own sentence and writes no file.
        if raw is NSNull { throw SnapshotHoldsNullError(names: ["computers"]) }
        guard var rows = recordRows(of: raw) else {
            throw ReportEngineError.snapshotParseError("computers: unexpected JSON shape")
        }

        // Merge EA results snapshot when available.
        // Groups EA results by device name (Python uses computer_id; the fixture
        // and live CLI output both have device names and may have computer_id).
        rows = mergeEAResults(into: rows, dataDir: dataDir).map(flattenedInventoryRow)

        // Collect base inventory columns first, then sorted EA columns.
        var baseCols: [String] = []
        var eaCols: Set<String> = []
        var seen: Set<String> = []
        for row in rows {
            for key in row.keys where !seen.contains(key) {
                seen.insert(key)
                if key.hasPrefix("ea:") {
                    eaCols.insert(key)
                } else {
                    baseCols.append(key)
                }
            }
        }
        baseCols.sort()
        let columns = baseCols + eaCols.sorted()

        // Build CSV text.
        var lines: [String] = []
        lines.append(columns.map { column in
            StaleDeviceService.csvField(column.hasPrefix("ea:") ? String(column.dropFirst(3)) : column)
        }.joined(separator: ","))
        for row in rows {
            let cells = columns.map { col -> String in
                let str = row[col] as? String ?? ""
                return StaleDeviceService.csvField(str)
            }
            lines.append(cells.joined(separator: ","))
        }

        let csv = lines.joined(separator: "\n")
        try ReportWriteFailure.naming(outputURL) {
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try csv.write(to: outputURL, atomically: true, encoding: .utf8)
        }
    }

    /// Since 2.8.0 the `computers` rows nest their fields in sections, so a CSV of the
    /// top-level keys left every column but `id` and `udid` blank. Scalar leaves become
    /// `section.key` strings; arrays and empty values are dropped.
    static func flattenedInventoryRow(_ row: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        func visit(_ value: Any, _ path: String) {
            switch value {
            case let dict as [String: Any]:
                for (key, inner) in dict { visit(inner, path.isEmpty ? key : "\(path).\(key)") }
            case let s as String:
                if !s.isEmpty { out[path] = s }
            case let n as NSNumber:
                // JSON booleans bridge to NSNumber; CFBoolean is the only way to tell them apart.
                out[path] = CFGetTypeID(n) == CFBooleanGetTypeID()
                    ? (n.boolValue ? "true" : "false") : n.stringValue
            default:
                break
            }
        }
        for (key, value) in row { visit(value, key) }
        return out
    }

    // MARK: - Public API: generateHTML

    /// Generate a self-contained HTML instance report from cached jamf-cli data.
    ///
    /// Mirrors the Python `cmd_html` function. Reads cached JSON snapshots from
    /// `dataDir` and writes a single self-contained `.html` file.
    ///
    /// - Parameters:
    ///   - config: Parsed `ReportConfig`.
    ///   - dataDir: Directory containing cached jamf-cli JSON snapshots.
    ///   - outputURL: Destination `.html` file path.
    ///   - template: The `ReportTemplate` controlling which HTML sections are included.
    ///               Defaults to `FullInstanceTemplate()`.
    @discardableResult
    static func generateHTML(
        config: ReportConfig,
        dataDir: URL,
        outputURL: URL,
        workspace: WorkspaceID? = nil,
        template: any ReportTemplate = FullInstanceTemplate(),
        aiNarrative: String? = nil,
        locateJamfCLI: @Sendable () -> URL? = { ExecutableLocator.locate("jamf-cli") },
        now: Date = Date(),
        clock: @Sendable () -> Date = { Date() },
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) async throws -> HtmlReport.Written {
        let run = clock()
        // PR-10 / threat-model T-11: strict-mode pre-flight applies to HTML
        // generation too — otherwise the GUI's "Require snapshot manifest"
        // toggle would be a false promise for users who generate HTML reports.
        try preflightStrictManifestCheck(config: config, dataDir: dataDir)
        BoundedFile.resetSizeRefusals()
        let report = htmlReport(
            config: config, dataDir: dataDir, workspace: workspace, template: template,
            aiNarrative: aiNarrative, expandAll: false, locateJamfCLI: locateJamfCLI,
            now: now, run: run, onLine: onLine)
        let configProfile = workspace?.name ?? ""
        if let note = EnvironmentProfiles.reportRefusalNote(
            config: config, workspace: configProfile) {
            onLine?(.init(timestamp: Date(), level: .warn, text: note))
        }
        let written = try await report.generate(
            outputURL: outputURL, profileName: configProfile,
            sections: htmlSections(of: template, config: config, workspace: workspace)
        )
        // Never clears: the workbook of the same run may have raised it for another source.
        reportSizeRefusals(artifact: "sections", onLine: onLine)
        // The report says each of these in its own sections; the run says it too, so a log that
        // is read without the file does. The caller decides what that does to the run.
        if !written.unreadSources.isEmpty {
            onLine?(.init(timestamp: Date(), level: .warn, text: "[warn] HTML report: "
                + written.unreadSources.map(\.logName).joined(separator: ", ")
                + " could not be read"))
        }
        // Write SHA-256 manifest alongside the HTML artifact.
        writeManifestStatic(for: outputURL, profile: configProfile, template: template.identifier)
        // T-13 integrity envelope: surface the embedded fingerprint via the log
        // stream so the GUI can show it in the "Report ready" toast.
        onLine?(sha256LogLine(hash: written.digest, artifact: outputURL))
        return written
    }

    /// The sections the HTML report and the PDF render. A confirmed Protect-only workspace keeps
    /// the template's Protect sections and the ones that read no Jamf Pro file: every other
    /// section builds from a Jamf Pro snapshot the workspace no longer reports on. A template
    /// that lists no Protect section gets them all, or its report would hold nothing.
    static func htmlSections(
        of template: any ReportTemplate, config: ReportConfig, workspace: WorkspaceID?
    ) -> [SectionID] {
        guard let workspace, EnvironmentProfiles.showsProtectOnlyReport(
            config: config, workspace: workspace.name) else { return template.htmlSections }
        let kept: Set<SectionID> = [.needsAttention, .protectAlerts, .protectAgents, .auditAppendix]
        let shown = template.htmlSections.filter(kept.contains)
        if shown.contains(.protectAlerts) || shown.contains(.protectAgents) { return shown }
        return FullInstanceTemplate().htmlSections.filter(kept.contains)
    }

    /// The HTML report for `template`: its display name for the header, the groups it opens,
    /// and the installed jamf-cli's version. `expandAll` renders every group open, for the
    /// PDF export.
    private static func htmlReport(
        config: ReportConfig,
        dataDir: URL,
        workspace: WorkspaceID?,
        template: any ReportTemplate,
        aiNarrative: String? = nil,
        expandAll: Bool,
        locateJamfCLI: @Sendable () -> URL?,
        now: Date = Date(),
        run: Date? = nil,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) -> HtmlReport {
        var report = HtmlReport(
            config: config, dataDir: dataDir, aiNarrative: aiNarrative, onLine: onLine)
        report.workspace = workspace
        report.templateName = template.displayName
        report.openSections = Set(template.htmlOpenSections)
        report.expandAll = expandAll
        report.now = now
        report.run = run
        report.jamfCLIVersion = locateJamfCLI()
            .flatMap { JamfCLIInstaller.installedVersion(at: $0) }
        return report
    }

    // MARK: - Public API: generatePDF

    /// Generate a self-contained PDF instance report from cached jamf-cli data.
    ///
    /// Builds the same HTML content as `generateHTML`, then converts it to a
    /// paginated PDF using `PDFExporter` (WebKit's print operation). The PDF is
    /// suitable for compliance evidence files — it is paginated to US Letter and
    /// honors `@media print` CSS overrides in the HTML template.
    ///
    /// PDF pagination follows `template.pdfPagination`:
    /// - `.compact` — minimal page breaks, low page count for NOC/daily ops.
    /// - `.standard` — one page break between major sections (general management).
    /// - `.sectionPerPage` — the summary on the first page, then each detail group from a
    ///   new page (formal auditor packages).
    ///
    /// - Parameters:
    ///   - config: Parsed `ReportConfig`.
    ///   - dataDir: Directory containing cached jamf-cli JSON snapshots.
    ///   - outputURL: Destination `.pdf` file path.
    ///   - workspace: The workspace the report is for (its name heads the report).
    ///   - template: The `ReportTemplate` controlling sections and pagination strategy.
    ///   - limits: How long WebKit may take to load the HTML and to print it.
    /// - Returns: The sources the PDF says it could not read, as `generateHTML` reports them.
    @MainActor
    @discardableResult
    static func generatePDF(
        config: ReportConfig,
        dataDir: URL,
        outputURL: URL,
        workspace: WorkspaceID? = nil,
        template: any ReportTemplate = FullInstanceTemplate(),
        limits: PDFExporter.PrintLimits = .standard,
        locateJamfCLI: @Sendable () -> URL? = { ExecutableLocator.locate("jamf-cli") },
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) async throws -> [UnreadSource] {
        // PR-10 / threat-model T-11: strict-mode pre-flight applies to PDF
        // generation too. PDF is built on top of HTML; the underlying snapshot
        // data must be verified before either artifact is produced.
        try preflightStrictManifestCheck(config: config, dataDir: dataDir)
        // The HTML appendix lists the refusals of this run, not an earlier one's.
        BoundedFile.resetSizeRefusals()
        if let note = EnvironmentProfiles.reportRefusalNote(
            config: config, workspace: workspace?.name ?? "") {
            onLine?(.init(timestamp: Date(), level: .warn, text: note))
        }
        // The HTML goes to a temp file first; the PDF is rendered from its text.
        let tmpDir = FileManager.default.temporaryDirectory
        let tmpHTML = tmpDir.appendingPathComponent(
            "jamf_report_pdf_\(UUID().uuidString).html"
        )
        // The PDF renderer runs no script, so every group is rendered open rather than
        // left for a print handler, and the expand and collapse buttons are left out.
        var report = htmlReport(
            config: config, dataDir: dataDir, workspace: workspace,
            template: template, expandAll: true, locateJamfCLI: locateJamfCLI)
        report.pdfFileName = outputURL.lastPathComponent
        let written = try await report.generate(
            outputURL: tmpHTML,
            profileName: workspace?.name ?? "",
            sections: htmlSections(of: template, config: config, workspace: workspace)
        )
        defer { try? FileManager.default.removeItem(at: tmpHTML) }
        reportSizeRefusals(artifact: "PDF", onLine: onLine)

        // Apply pagination strategy by injecting CSS page-break rules into the HTML
        // before passing to PDFExporter. WKWebView honors `page-break-after` in print.
        let htmlContent = try String(contentsOf: tmpHTML, encoding: .utf8)
        let paginatedHTML = applyPagination(
            html: htmlContent,
            strategy: template.pdfPagination
        )
        try await PDFExporter.export(htmlString: paginatedHTML, to: outputURL, limits: limits)
        // Write SHA-256 manifest alongside the PDF artifact, and log its digest like the
        // other formats do so the Generate sheet lists the file.
        let digest = writeManifestStatic(
            for: outputURL, profile: workspace?.name ?? "", template: template.identifier)
        if let digest { onLine?(sha256LogLine(hash: digest, artifact: outputURL)) }
        return written.unreadSources
    }

    // MARK: - Pagination helper

    /// Inject CSS page-break rules into an HTML document based on the pagination strategy.
    ///
    /// The rules name `main > section`, the report's top-level blocks (its figures, attention
    /// list, dashboard, detail groups and appendix), so a section nested inside one, such as
    /// the security tiles, never takes a page break of its own.
    ///
    /// - `.compact` — No modifications; minimal page count.
    /// - `.standard` — Adds a `<style>` block with `main > section { page-break-after: auto; }`
    ///   so the browser engine places natural breaks between major sections.
    /// - `.sectionPerPage` — Adds `page-break-before: always` to each detail group except the
    ///   jamf-cli dashboard note, so At a glance, Needs attention and that note share the
    ///   first pages.
    ///   This produces one section per page regardless of content height, suitable for formal
    ///   auditor deliverables.
    ///
    /// Implementation note: CSS `page-break-after` is the CSS2.1 property WebKit's print
    /// operation applies. The CSS3 `break-after` alias also works but `page-break-after`
    /// has wider WKWebView support across macOS versions.
    static func applyPagination(html: String, strategy: PaginationStrategy) -> String {
        switch strategy {
        case .compact:
            return html
        case .standard:
            let style = "<style>main > section { page-break-after: auto; }</style>"
            return html.replacingOccurrences(of: "</head>", with: "\(style)\n</head>")
        case .sectionPerPage:
            let style = """
            <style>
            main > section.group-section:has(> details.group:not(.dashboard)) {
              page-break-before: always;
            }
            </style>
            """
            return html.replacingOccurrences(of: "</head>", with: "\(style)\n</head>")
        }
    }

    // MARK: - Public API: schoolCollect

    /// Run all jamf-cli school collect commands and save JSON snapshots.
    ///
    /// Mirrors the Python `cmd_school_collect` function.
    ///
    /// Throws `ReportEngineError.collectDead` when commands were attempted and none
    /// succeeded, so a dead School tenant does not silently record Success forever.
    /// Partial failures (≥1 success) warn and continue — the same fallback-to-cache
    /// policy as the Jamf Pro collect path. Folders are `workspace`'s; `profile` is the Jamf
    /// School login the commands run as (`EnvironmentProfiles.jamfSchool`).
    static func schoolCollect(
        workspace: WorkspaceID,
        profile: String,
        workspacePaths: WorkspacePaths.Type,
        tiers: Set<CollectionTier> = Set(CollectionTier.allCases),
        force: Bool = false,
        locateJamfCLI: @Sendable () -> URL? = { ExecutableLocator.locate("jamf-cli") },
        refreshSOFA: SOFARefresh = defaultSOFARefresh,
        now: Date = Date(),
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws {
        guard let bin = locateJamfCLI() else {
            throw ReportEngineError.jamfCLINotFound
        }
        guard ProfileService.isValid(profile) else {
            throw ReportEngineError.invalidProfile(profile)
        }
        let dataDir = try workspacePaths.dataDir(for: workspace.name)

        let stateStore = WorkspacePaths
            .confinedFolderOrWarn(["state"], under: dataDir, onLine: onLine)
            .map(StateFileStore.init(directory:))
        if stateStore != nil,
           let summariesDir = try? workspacePaths.summariesDir(for: workspace.name) {
            backfillSchoolHistoryOnce(
                dataDir: dataDir, summariesDir: summariesDir,
                staleDays: { schoolStaleDays(profile: workspace.name, onLine: onLine) }, now: now,
                onLine: onLine)
        }
        // nil (could not ask) collects: only a profile known to lack Platform fields skips.
        let resolved = ProfileAuthMethod.resolve(profile: profile, binary: bin)
        if resolved == nil, ProfileAuthMethod.isAbsent(profile: profile, binary: bin) {
            throw Self.reportDeadCollect(.profileNotFound(profile), onLine: onLine)
        }
        let collectSkip = schoolCollectSkip(profile: workspace.name)
        let scanPlan = landedSources?.schoolScanPlan ?? planSchoolDeviceScan(
            tiers: tiers, collectSkip: collectSkip, stateStore: stateStore, now: now)
        let lastDuration: (String) -> Int? = { stateStore?.lastDuration(for: $0) }
        // One read serves the version gate and the quiet flags below.
        let installedVersion = await JamfCLIInstaller.installedVersionOffMain(at: bin)
        let plan = slowLast(planSchoolCollect(
            profile: profile, tiers: tiers, force: force, collectSkip: collectSkip,
            installedVersion: installedVersion,
            platformFieldsMissing: resolved.map { !$0.hasTenantID } ?? false,
            scanDue: scanPlan == .due,
            timeoutHold: { stateStore?.timeoutHoldUntil(report: $0, now: now) }) {
            stateStore?.lastRun(report: $0)
        }, lastDuration: lastDuration)
        let afterMatrix = Self.sourcesAfterMatrix(tiers: tiers, collectSkip: collectSkip)
            .filter { $0 == sofaKind }
        let afterMatrixSkipped = Self.skippedAfterMatrix(tiers: tiers, collectSkip: collectSkip)
            .filter { $0 == sofaKind }
        for line in collectPlanLines(
            profile: profile, fixedPlan: plan, afterMatrix: afterMatrix,
            afterMatrixSkipped: afterMatrixSkipped) {
            onLine(.init(timestamp: Date(), level: .info, text: line))
        }
        onLine(.init(timestamp: Date(), level: .info, text: "[plan] \(scanPlan.planText)"))
        if let line = slowLastLine(plan, lastDuration: lastDuration) {
            onLine(.init(timestamp: Date(), level: .info, text: line))
        }
        for kind in plan.filter({ $0.skip == .collectSkip }).map(\.kind) + afterMatrixSkipped {
            onLine(.init(
                timestamp: Date(), level: .info,
                text: "[skip] \(kind): \(CollectSkipReason.collectSkip.skipDetail ?? "")"))
        }
        // A source not due proves the login only when every source this run plans to attempt
        // (a run that stops early still counts the ones it did not reach) never landed: one that landed before and now fails keeps the run dead, as a revoked key
        // would (School has no 401 probe). The one `vetoable` is read by the not-due lines below
        // and by `isCollectDead`, so `CollectHonestyWatcher` reaches the same verdict.
        let vetoable = plan.filter { $0.skip == nil }
            .allSatisfy { stateStore?.lastRun(report: $0.kind) == nil }
        // A source this jamf-cli cannot serve says so with the version it found. A source not
        // due gets the Jamf Pro loop's per-kind line too when `vetoable`: the watcher reads it
        // as proof the server answered, so the one always-due kind failing alone is Partial.
        // The other skips (tier, timeout hold, no Platform fields) stay in the `[plan]` lines.
        for item in plan {
            guard let skip = item.skip, let detail = skip.skipDetail else { continue }
            if case .needsJamfCLI = skip {} else if !skip.isNotDue || !vetoable { continue }
            onLine(.init(timestamp: Date(), level: .info, text: "[skip] \(item.kind): \(detail)"))
        }
        // Same gate as the Pro loop.
        let quiet = installedVersion.map { !JamfCLIInstaller.isBelowMinimumSupported($0) } ?? false
        let commands = plan.filter { $0.skip == nil }.map {
            (args: quiet ? $0.args + ["--no-hints", "--no-version-check"] : $0.args, kind: $0.kind)
        }

        let bridge = CLIBridge()
        let collectStart = now
        var schoolOutcomes: [CollectOutcome] = []
        var schoolSaved: Set<String> = []
        var unlanded: [String] = []
        var stopped = false
        for (index, (args, kind)) in commands.enumerated() {
            if stopsRun(left: commands[index...].map(\.kind), onLine: onLine) {
                stopped = true
                break
            }
            onLine(.init(timestamp: Date(), level: .info,
                         text: "[info] collecting \(kind) for \(profile)"))
            let schoolResult: (Int32, Data)?
            let stderrWatcher = StderrSignalWatcher()
            let attemptStart = Date()
            // Recorded, not logged: `slowLast` orders the next run by it.
            defer {
                stateStore?.recordDuration(
                    report: kind, seconds: Int(Date().timeIntervalSince(attemptStart).rounded()))
            }
            do {
                schoolResult = try await bridge.runAndCapture(
                    executable: bin, arguments: args,
                    environment: CLIBridge.environmentForJamfCLI(),
                    timeout: collectKindTimeout, onLine: stderrWatcher.forwarding(to: onLine)
                )
            } catch {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): launch failed — \(error.englishDescription)"))
                schoolResult = nil
            }
            guard let (exitCode, data) = schoolResult else {
                unlanded.append(kind)
                schoolOutcomes.append(CollectOutcome(kind: kind, exitCode: launchFailureExitCode))
                stateStore?.record(.failed(exitCode: nil), report: kind, at: collectStart)
                continue
            }
            schoolOutcomes.append(CollectOutcome(kind: kind, exitCode: exitCode))
            if exitCode == 0, !data.isEmpty {
                // Cobra prints the parent help and exits 0 for an unknown
                // subcommand — saving that as a snapshot poisons the cache.
                // See the matching guard in the Pro collect loop above.
                guard let payload = jsonPayload(from: data) else {
                    onLine(.init(timestamp: Date(), level: .warn,
                        text: "[warn] \(kind): output is not JSON (renamed/unsupported "
                            + "command on this jamf-cli?) — snapshot not saved"))
                    unlanded.append(kind)
                    stateStore?.record(.failed(exitCode: exitCode), report: kind, at: collectStart,
                cause: .unexpectedOutput)
                    continue
                }
                if isUnreadOverview(kind: kind, payload) {
                    onLine(.init(timestamp: Date(), level: .warn,
                        text: "[warn] \(kind): every figure is N/A, so nothing was read — "
                            + "snapshot not saved"))
                    unlanded.append(kind)
                    stateStore?.record(
                        .failed(exitCode: exitCode), report: kind, at: collectStart,
                        cause: FailureCause(
                            kind: .other, names: [], hint: nil, exitCode: exitCode))
                    continue
                }
                try saveRecordingFailure(
                    payload, kind: kind, dataDir: dataDir, exitCode: exitCode,
                    stateStore: stateStore, at: collectStart, onLine: onLine)
                schoolSaved.insert(kind)
                if kind == SchoolFleetService.devicesKind { landedSources?.schoolDevices = payload }
                stateStore?.record(.landed, report: kind, at: collectStart)
                onLine(.init(timestamp: Date(), level: .ok,
                             text: "[ok] \(kind): \(data.count) bytes"))
            } else {
                // The cause lets the same-day retry leave a permanent failure (a 403) alone.
                let cause = FailureCause.classify(
                    exitCode: exitCode, stdout: data, sawForbiddenOnStderr: stderrWatcher.sawForbidden,
                    sawKeychainLockedOnStderr: stderrWatcher.sawKeychainLocked,
                    stderrSignals: stderrWatcher.connection)
                onLine(.init(timestamp: Date(), level: .warn,
                             text: "[warn] \(kind): exit \(exitCode) — skipped"
                                + causeSuffix(cause)))
                unlanded.append(kind)
                schoolOutcomes[schoolOutcomes.count - 1].cause = cause.kind
                stateStore?.record(
                    .failed(exitCode: exitCode), report: kind, at: collectStart, cause: cause)
            }
        }

        // Total-outage guard for School: commands were attempted but none succeeded.
        // Without this, a dead School tenant silently records Success on every run.
        // Checked after the full loop (same as Jamf Pro collect) so partial failures
        // still warm the cache. A launch failure (nil schoolResult) counts as
        // `launchFailureExitCode`, as in the Pro loop: an all-launch-failure run is an
        // outage, not a Partial run with exit 0.
        // A source skipped as not due proves the credential, as in the Pro loop: the kind that
        // never landed is always due, so alone it must not read as a dead tenant. Only when
        // every attempted kind is such a kind (`vetoable`, above).
        let judgedNotDue = vetoable ? plan.filter { $0.skip?.isNotDue == true }.count : 0
        if Self.isCollectDead(
            schoolOutcomes, savedKinds: schoolSaved, skippedNotDueCount: judgedNotDue
        ) {
            let failedCount = schoolOutcomes.count
            let deadCause = Self.deadRunCause(schoolOutcomes, countsSignInRejection: true)
            let error = ReportEngineError.collectDead(
                profile: profile, failedCount: failedCount, cause: deadCause)
            let msg = deadCause != .outage
                ? "[error] " + (error.errorDescription ?? "collect failed")
                : "[error] all \(failedCount) live jamf-cli school call(s) failed for " +
                    "'\(profile)' — server unreachable or credentials broken. No snapshot written."
            AppLogger.collect.error("\(msg, privacy: .private)")
            onLine(.init(timestamp: Date(), level: .fail, text: msg))
            throw error
        }
        // Before the summary, so the same run's OS currency can read the feed. Past the outage
        // guard, as in the Pro path: a dead tenant fetches nothing.
        _ = await fetchSOFAIfPlanned(
            afterMatrix: afterMatrix, profile: profile, dataDir: dataDir,
            refreshSOFA: refreshSOFA, stateStore: stateStore, now: now, onLine: onLine)
        landedSources?.record(.jamfSchool, schoolSaved)
        writeSchoolSummaryAfterCollect(
            profile: workspace.name, dataDir: dataDir, workspacePaths: workspacePaths,
            landedKinds: schoolSaved, day: now, onLine: onLine)
        reportUnlanded(unlanded, attempted: commands.count, onLine: onLine)
        // The Jamf Pro collect's nothing-landed line: `writeSchoolSummary` writes nothing and
        // says nothing when no device landed, and the run would otherwise read as partial. A
        // stopped run is continued, not failed, as in the Jamf Pro collect.
        if !stopped, !schoolOutcomes.isEmpty, schoolSaved.isEmpty {
            onLine(.init(timestamp: Date(), level: .warn, text: "\(summaryNotWrittenMarker) "
                + "\(noSourceLandedReason) — Trends did not advance"))
        }
    }

    /// `jamf_cli.collect_skip` lists the School device scan.
    static func schoolScanTurnedOff(profile: String) -> Bool {
        schoolCollectSkip(profile: profile).contains(schoolDeviceDetailKind)
    }

    /// The kinds this Mac turns off for `profile` (`SharedConfigPin.collectSkip`); config.yaml
    /// absent or unreadable lists none (`schoolStaleDays` already warns about the latter).
    private static func schoolCollectSkip(profile: String) -> Set<String> {
        let typed = ProfileService.workspaceURL(for: profile)
            .flatMap {
                ConfigLoader.loadBestEffort(
                    from: $0.appendingPathComponent("config.yaml"),
                    defaultsEffect: "no School scan kind is turned off")
            }?.jamfCli?.collectSkip
        return SharedConfigPin.collectSkip(configured: typed, profile: profile)
    }

    /// `thresholds.stale_device_days` for a School summary; 30 when config.yaml will not load,
    /// with a `[warn]`, since the summary should still advance.
    static func schoolStaleDays(
        profile: String, onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> Int {
        var staleDays = 30
        if let workspace = ProfileService.workspaceURL(for: profile) {
            let configURL = workspace.appendingPathComponent("config.yaml")
            if ConfigLoader.isPresent(configURL) {
                do {
                    staleDays = try ConfigLoader.load(from: configURL)
                        .thresholds?.resolvedStaleDays ?? 30
                } catch {
                    onLine(.init(timestamp: Date(), level: .warn,
                        text: "[warn] School summary: config.yaml did not load "
                            + "(\(ConfigLoader.unreadableText(for: error))); stale cut-off is 30 days"))
                }
            }
        }
        return staleDays
    }

    /// The School daily summary: Trends history for a workspace that writes no other. The stale
    /// cut-off is `thresholds.stale_device_days`; a config.yaml that will not load is named in
    /// a `[warn]` and the default 30 applies, since the summary should still advance.
    private static func writeSchoolSummaryAfterCollect(
        profile: String, dataDir: URL, workspacePaths: WorkspacePaths.Type,
        landedKinds: Set<String>, day: Date,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) {
        let staleDays = schoolStaleDays(profile: profile, onLine: onLine)
        guard let summariesDir = try? workspacePaths.summariesDir(for: profile) else {
            if landedKinds.contains(SchoolFleetService.devicesKind) {
                onLine(.init(timestamp: Date(), level: .warn, text: "\(summaryNotWrittenMarker) "
                    + "the summaries directory could not be resolved"))
            }
            return
        }
        // An unreadable config.yaml counts the whole fleet; `schoolStaleDays` has named it above
        // and `FleetScope.load` logs it.
        writeSchoolSummary(
            dataDir: dataDir, summariesDir: summariesDir, landedKinds: landedKinds,
            staleDays: staleDays, scope: FleetScope.load(profile: profile),
            day: day, onLine: onLine)
    }

    /// The `[partial]` line for sources a School or Protect collect did not land, so the run
    /// reads as Partial and not as a clean success. No line when everything landed.
    static func reportUnlanded(
        _ kinds: [String], attempted: Int,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) {
        guard !kinds.isEmpty else { return }
        let msg = unlandedSourcesLine(kinds, attempted: attempted)
        AppLogger.collect.warning("\(msg, privacy: .private)")
        onLine(.init(timestamp: Date(), level: .warn, text: msg))
    }

    // MARK: - Public API: protectCollect

    /// Run all jamf-cli protect collect commands and save JSON snapshots.
    ///
    /// Mirrors the Python protect collection flow. Only runs when `protect.enabled`
    /// is true in config. The Protect CLI uses a separate named profile (`protect.profile`);
    /// its snapshots land in their own `protect-*` kind directories under the same
    /// `jamf_cli.data_dir` as Pro's.
    ///
    /// - Parameters:
    ///   - profile: jamf-cli protect profile slug.
    ///   - dataDir: Directory under which snapshots are written.
    ///   - readVersion: The installed jamf-cli's version, for the gated sources
    ///     (`minimumJamfCLI`); asked only when one of them would run. Tests inject it.
    ///   - onLine: Progress callback for log lines.
    /// - Returns: The kinds of the Protect sources that landed.
    @discardableResult
    static func protectCollect(
        profile: String,
        dataDir: URL,
        collectSkip: Set<String> = [],
        locateJamfCLI: @Sendable () -> URL? = { ExecutableLocator.locate("jamf-cli") },
        readVersion: @Sendable (URL) async -> String? = {
            await JamfCLIInstaller.installedVersionOffMain(at: $0)
        },
        now: Date = Date(),
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async throws -> [String] {
        guard let bin = locateJamfCLI() else {
            throw ReportEngineError.jamfCLINotFound
        }
        guard ProfileService.isValid(profile) else {
            throw ReportEngineError.invalidProfile(profile)
        }

        // The state folder sits under the data folder, which is all this call is given.
        let stateStore = WorkspacePaths
            .confinedFolderOrWarn(["state"], under: dataDir, onLine: onLine)
            .map(StateFileStore.init(directory:))
        let collectStart = now
        let matrix = protectCommandMatrix(profile: profile)
        let asksVersion = matrix.contains {
            minimumJamfCLI[$0.kind] != nil && !collectSkip.contains($0.kind)
        }
        let installedVersion = asksVersion ? await readVersion(bin) : nil
        let commands = announcing(
            planAddOn(
                commands: matrix, collectSkip: collectSkip, installedVersion: installedVersion,
                stateStore: stateStore, now: collectStart),
            profile: profile, onLine: onLine)

        let bridge = CLIBridge()
        var unlanded: [String] = []
        var stoppedAt: Int?
        // Kept in memory for the dead verdict: a failure record that cannot be written still
        // counts.
        func saw(_ kind: String, _ exitCode: Int32, _ cause: FailureCause.Kind? = nil) {
            protectAttempts?.append(CollectOutcome(kind: kind, exitCode: exitCode, cause: cause))
        }
        for (index, (args, kind)) in commands.enumerated() {
            if stopsRun(left: commands[index...].map(\.kind), onLine: onLine) {
                stoppedAt = index
                break
            }
            onLine(.init(timestamp: Date(), level: .info,
                         text: "[info] collecting \(kind) for \(profile)"))
            let protectResult: (Int32, Data)?
            let stderrWatcher = StderrSignalWatcher()
            do {
                protectResult = try await bridge.runAndCapture(
                    executable: bin, arguments: args,
                    environment: CLIBridge.environmentForJamfCLI(),
                    timeout: collectKindTimeout, onLine: stderrWatcher.forwarding(to: onLine)
                )
            } catch {
                onLine(.init(timestamp: Date(), level: .warn,
                    text: "[warn] \(kind): launch failed — \(error.englishDescription)"))
                protectResult = nil
            }
            guard let (exitCode, data) = protectResult else {
                unlanded.append(kind)
                saw(kind, launchFailureExitCode)
                stateStore?.record(.failed(exitCode: nil), report: kind, at: collectStart)
                continue
            }
            if exitCode == 0, !data.isEmpty {
                // Cobra prints the parent help and exits 0 for an unknown
                // subcommand — saving that as a snapshot poisons the cache.
                // See the matching guard in the Pro collect loop above.
                guard let payload = jsonPayload(from: data) else {
                    onLine(.init(timestamp: Date(), level: .warn,
                        text: "[warn] \(kind): output is not JSON (renamed/unsupported "
                            + "command on this jamf-cli?) — snapshot not saved"))
                    unlanded.append(kind)
                    saw(kind, exitCode, .unexpectedOutput)
                    stateStore?.record(.failed(exitCode: exitCode), report: kind,
                                       at: collectStart, cause: .unexpectedOutput)
                    continue
                }
                if isUnreadOverview(kind: kind, payload) {
                    onLine(.init(timestamp: Date(), level: .warn,
                        text: "[warn] \(kind): every figure is N/A, so nothing was read — "
                            + "snapshot not saved"))
                    unlanded.append(kind)
                    saw(kind, exitCode, .other)
                    stateStore?.record(
                        .failed(exitCode: exitCode), report: kind, at: collectStart,
                        cause: FailureCause(
                            kind: .other, names: [], hint: nil, exitCode: exitCode))
                    continue
                }
                // A reduced kind saves only its keep-list; a payload that cannot be reduced is
                // not saved on a guess.
                let saved: Data
                if reducedProtectKinds[kind] != nil || protectSetKinds.contains(kind)
                    || protectSettingsKinds.contains(kind) {
                    guard let reduced = reducingProtect(kind: kind, data: payload) else {
                        onLine(.init(timestamp: Date(), level: .warn,
                            text: "[warn] \(kind) not saved: unexpected shape"))
                        unlanded.append(kind)
                        saw(kind, exitCode, .unexpectedOutput)
                        stateStore?.record(
                            .failed(exitCode: exitCode), report: kind, at: collectStart,
                            cause: .unexpectedOutput)
                        continue
                    }
                    saved = reduced
                } else {
                    saved = payload
                }
                try saveRecordingFailure(
                    saved, kind: kind, dataDir: dataDir, exitCode: exitCode,
                    stateStore: stateStore, at: collectStart, onLine: onLine)
                stateStore?.record(.landed, report: kind, at: collectStart)
                onLine(.init(timestamp: Date(), level: .ok,
                             text: "[ok] \(kind): \(saved.count) bytes"))
            } else {
                // The cause lets the same-day retry leave a permanent failure (a 403) alone.
                let cause = FailureCause.classify(
                    exitCode: exitCode, stdout: data,
                    sawForbiddenOnStderr: stderrWatcher.sawForbidden,
                    sawKeychainLockedOnStderr: stderrWatcher.sawKeychainLocked,
                    stderrSignals: stderrWatcher.connection)
                onLine(.init(timestamp: Date(), level: .warn,
                             text: "[warn] \(kind): exit \(exitCode) — skipped"
                                + causeSuffix(cause)))
                unlanded.append(kind)
                saw(kind, exitCode, cause.kind)
                stateStore?.record(
                    .failed(exitCode: exitCode), report: kind, at: collectStart, cause: cause)
            }
        }
        let attempted = commands.prefix(stoppedAt ?? commands.count).map(\.kind)
        reportUnlanded(unlanded, attempted: attempted.count, onLine: onLine)
        return attempted.filter { !unlanded.contains($0) }
    }

    // MARK: - Public API: schoolGenerate

    /// Build a Jamf School Excel report from cached jamf-cli school data.
    ///
    /// Mirrors the Python `cmd_school_generate` function.
    ///
    /// - Parameter now: The run's start, for the sheets' "Generated" stamp and check-in ages.
    /// - Returns: A list of `SheetFailure` entries for school sheets that encountered
    ///            unexpected errors. Absent snapshots (`SchoolDashboardError.noCachedData`)
    ///            are graceful skips and are not included.
    @discardableResult
    static func schoolGenerate(
        config: ReportConfig,
        dataDir: URL,
        outputURL: URL,
        workspace: WorkspaceID? = nil,
        csvFolder: Bool = false,
        now: Date = Date(),
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) async throws -> [SheetFailure] {
        try await schoolGenerateReport(
            config: config, dataDir: dataDir, outputURL: outputURL, workspace: workspace,
            csvFolder: csvFolder, now: now, onLine: onLine).failures
    }

    /// `schoolGenerate`, also naming the CSV folder it wrote (nil when none).
    static func schoolGenerateReport(
        config: ReportConfig,
        dataDir: URL,
        outputURL: URL,
        workspace: WorkspaceID? = nil,
        csvFolder: Bool = false,
        now: Date = Date(),
        clock: @Sendable () -> Date = { Date() },
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) async throws -> GeneratedReport {
        let run = clock()
        // PR-10 / threat-model T-11: strict-mode pre-flight applies to School
        // generation too. School snapshots live under the same workspace data
        // dir and share the manifest discipline; integrity violations here
        // should abort the run, not silently render against tampered data.
        try preflightStrictManifestCheck(config: config, dataDir: dataDir)
        BoundedFile.resetSizeRefusals()
        let accent = (config.branding ?? BrandingConfig()).sanitizedAccentColor
        let workbook = Workbook(accentColor: accent, percentFormat: config.percentFormat)
        // The workspace's daily summaries feed the Trends tab; none leaves it out.
        // Stale counts under today's threshold; School counts the last check-in alone.
        let summaries = TrendStore.resolvingStale(
            workspace.flatMap { try? WorkspacePaths.summariesDir(for: $0.name) }
                .map(SummaryJSONParser.parseDirectory) ?? [],
            rule: StaleRule(days: config.staleRule.days), dataDir: nil)
        let protect = CoreDashboard(
            config: config, dataDir: dataDir, workbook: workbook, onLine: onLine, now: now,
            run: run)
        var core = SchoolDashboard(
            config: config, dataDir: dataDir, workbook: workbook, summaries: summaries,
            now: now, collectSkip: workspace.map {
                SharedConfigPin.collectSkip(
                    configured: config.jamfCli?.collectSkip, profile: $0.name)
            } ?? [])
        core.run = run
        core.protect = protect
        let sheets = sheetSettings(config, tabs: core.sheetPlan.map(\.name), onLine: onLine)
        let (written, ran) = core.writeAll(sheets: sheets, onLine: onLine)
        // As in the Jamf Pro engine: a damaged agents file no tab threw for still ends partial.
        let damaged = protect.damagedProtectAgentsFailure(alreadyNamed: ran)
        if let damaged { SheetRegistry.emit(damaged, onLine: onLine) }
        let schoolFailures = ran + [damaged].compactMap { $0 }
        reportSizeRefusals(artifact: "tabs", onLine: onLine)
        // Nothing to write, as in the Jamf Pro engine: a workbook with no tab would count as the
        // newest report.
        if written.isEmpty, ran.isEmpty {
            throw ReportEngineError.noCachedData(dataDir, refused: BoundedFile.refusalSummary)
        }

        try workbook.arrange(by: sheets, leavingOut: schoolFailures)
        // As in the Jamf Pro engine: a workbook with no tab does not open.
        guard workbook.firstSheet != nil else {
            throw BoundedFile.refusalSummary.map {
                ReportEngineError.noCachedData(dataDir, refused: $0)
            } ?? ReportEngineError.noTabs
        }
        workbook.noteLeftOut(schoolFailures)
        try workbook.write(to: outputURL)
        let folder = writeCSVFolder(
            of: workbook, besideWorkbook: outputURL, requested: csvFolder, config: config,
            onLine: onLine)
        // T-13 integrity envelope: write `<basename>.xlsx.sha256` sidecar.
        _ = writeSHA256Sidecar(for: outputURL)
        if let workspace {
            ReportEngine(config: config, dataDir: dataDir, workspace: workspace)
                .rotateRuns(besides: outputURL, profile: workspace.name, onLine: onLine)
        }
        return GeneratedReport(failures: schoolFailures, csvFolder: folder)
    }

    // MARK: - Convenience: timestamped output path

    /// Return a timestamped output URL based on config `output` settings.
    ///
    /// Mirrors the Python timestamping logic in `cmd_generate`:
    /// `<output_dir>/<stem>_<YYYY-MM-DD_HHmmss>.xlsx`, in `workspace`'s report folder (with
    /// none, `output_dir` as typed).
    ///
    /// - Parameter stem: Base filename stem (without extension).
    /// - Parameter onLine: Receives the `[warn]` line when `output_dir` is refused.
    func resolveOutputURL(
        stem: String, onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) throws -> URL {
        let outDir = try outputDirectory(onLine: onLine)

        // Include the workspace in the filename so reports remain attributable
        // to their tenant once moved out of the workspace folder.
        // `report_prod_2026-06-01_120000.xlsx`, not `report_2026-06-01_120000.xlsx`.
        let namedStem: String = {
            guard let workspace else { return stem }
            let part = ExportNaming.profilePart(workspace.name)
            return part.isEmpty ? stem : "\(stem)_\(part)"
        }()

        let shouldTimestamp = config.output?.timestampOutputs ?? true
        if shouldTimestamp {
            return outDir.appendingPathComponent("\(namedStem)_\(Self.workbookTimestamp()).xlsx")
        } else {
            return outDir.appendingPathComponent("\(namedStem).xlsx")
        }
    }

    /// The stamp a workbook's file name ends in: `ExportNaming.timestamp`, `yyyy-MM-dd_HHmmss`
    /// in this Mac's zone, so the workbook, its CSV folder, the inventory CSV and the run
    /// manifest carry the same time as the HTML, PDF and PNGs beside them, and the time
    /// `dateFromFilename` reads back. The Config screen's example comes from here.
    static func workbookTimestamp(_ date: Date = Date()) -> String {
        ExportNaming.timestamp(date)
    }

    /// The report folder from `WorkspacePaths.reportsDir`, so every report writer agrees on it.
    /// With no workspace, the value is used as typed (relative to the working directory), as
    /// before; a workspace whose folder cannot be resolved throws.
    private func outputDirectory(
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) throws -> URL {
        if let workspace {
            guard let dir = WorkspacePaths.reportsDir(for: workspace.name, onLine: onLine) else {
                throw ReportEngineError.reportFolderUnavailable(workspace.name)
            }
            return dir
        }
        let rawDir = config.output?.resolvedOutputDir ?? WorkspacePaths.generatedReportsDirName
        return rawDir.hasPrefix("/") ? URL(fileURLWithPath: rawDir)
            : URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent(rawDir)
    }

    // MARK: - Workspace init helper

    /// Initialize a workspace directory for `profile` under `workspacesRoot`.
    ///
    /// Creates the standard subdirectory tree (`WorkspacePaths.createWorkspaceFolders`, which
    /// refuses a link at a subfolder) and, when none exists, the minimal `config.yaml` onboarding
    /// writes (`ScaffoldService.writeMinimalConfig`), with the `profiles:` block for what
    /// jamf-cli says the profile is (D3), so binding the new workspace writes nothing. No example
    /// agents, EAs or compliance columns: setup and Config Doctor walk people through those.
    /// Returns whether this call wrote the config.yaml: false when one was already there, a peer's
    /// synced copy that landed meanwhile included.
    @discardableResult
    static func initializeWorkspace(
        profile: String,
        workspacesRoot: URL,
        kind: ProfilesConfigWriter.NewWorkspace? = nil,
        onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) throws -> Bool {
        let workspace = WorkspacePaths.workspaceURL(
            for: try WorkspaceID(validating: profile), under: workspacesRoot)
        let isNew = WorkspacePaths.isNewWorkspace(workspace)
        try WorkspacePaths.createWorkspaceFolders(at: workspace)

        // Kept out of Spotlight from the start, as onboarding's workspaces are; a workspace that
        // has a config.yaml keeps whatever its owner chose.
        if isNew { WorkspaceMigration.dropNeverIndexMarker(at: workspace) }

        let configURL = workspace.appendingPathComponent("config.yaml")
        // Exclusive, so a config.yaml (or a link) already there, or one a peer's sync lands
        // meanwhile, is kept, never replaced.
        var wrote = false
        if let written = try ScaffoldService.createMinimalConfigIfAbsent(
            at: configURL, profile: profile, workspace: kind ?? .of(profile)) {
            SharedConfigPin.confirmWrittenConfig(written, at: configURL, profile: profile)
            wrote = true
        }
        onLine(.init(timestamp: Date(), level: .ok,
                     text: "[ok] workspace initialized: \(workspace.lastPathComponent)"))
        return wrote
    }

    // MARK: - Private helpers

    /// Assembles the liveKinds set for R4 provenance from the kinds that were
    /// actually saved this run. `sofa` is added when the SOFA refresh returned rows.
    /// Pure function — testable without subprocess dependencies.
    static func buildLiveKinds(savedKinds: Set<String>, sofaRefreshed: Bool) -> Set<String> {
        var result = savedKinds
        if sofaRefreshed { result.insert("sofa") }
        return result
    }

    /// True when `data` parses as JSON. Snapshot saves are gated on this:
    /// Cobra's unknown-subcommand help text arrives with exit 0 and must
    /// never be cached as a .json snapshot.
    /// jamf-cli's own explanation for a failure, when it emitted one.
    ///
    /// A non-zero exit is accompanied by a JSON object carrying `message`
    /// (alongside `error`/`exitCode`/`exitCodeName`). Surfacing it turns an
    /// opaque number into the actual problem — and it stays useful for reasons
    /// this app has never heard of, which an exit-code table cannot.
    ///
    /// Truncated to keep one bad call from flooding a run log.
    static func jamfCLIErrorMessage(in data: Data, limit: Int = 300) -> String? {
        guard let message = JamfCLIErrorEnvelope.parse(data)?.message else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count > limit ? String(trimmed.prefix(limit)) + "…" : trimmed
    }

    /// The cause and jamf-cli's whole hint for a Run History line (spec §10.3). The 300-character
    /// cap applies to jamf-cli's message, not to this.
    static func causeSuffix(_ cause: FailureCause) -> String {
        var suffix = cause.kind == .other ? "" : " — cause: \(cause.label)"
        if let hint = cause.hint {
            suffix += " — hint: " + hint.components(separatedBy: .newlines).joined(separator: " ")
        }
        return suffix
    }

    /// The JSON payload in `data`, tolerating decorative text printed ahead of it.
    ///
    /// `--output json` is supposed to put nothing but JSON on stdout, and
    /// mostly does. But jamf-cli 1.24+ prints a section header before the array
    /// for `pro report patch-status --scan-failures`:
    ///
    ///     ── Patch Title Compliance ──
    ///     [ { ... } ]
    ///
    /// which made the whole snapshot unparseable and silently dropped the Patch
    /// Failures sheet on a live tenant. Rather than pattern-match that one
    /// banner, skip to the first `[` or `{` and parse from there — the same
    /// repair works for whatever decoration a future release adds.
    ///
    /// This only forgives a *prefix*, and jamf-cli's error envelope after the
    /// payload. Anything that still fails to parse is still rejected, so a
    /// genuinely broken or truncated payload is never promoted to a snapshot.
    /// Snapshot kinds whose jamf-cli command emits several `── section ──`
    /// blocks on stdout rather than one document. Only `patch-status
    /// --scan-failures` does this: its sibling `update-status --scan-failures`
    /// guards structured output and returns one object with named keys, which
    /// is why `update-device-failures` needs nothing here.
    static let sectionedCollectKinds: Set<String> = ["patch-device-failures"]

    /// Splits a sectioned jamf-cli stream into its parseable JSON documents.
    ///
    /// `--output json` is supposed to put only the document on stdout, but
    /// `patch-status --scan-failures` prints a `── Heading ──` line before each
    /// of up to three arrays. Sections are separated on those heading lines, so
    /// nothing depends on the heading text itself.
    static func jsonSections(from data: Data) -> [Data] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var sections: [Data] = []
        var current = ""
        func flush() {
            let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
            current = ""
            guard !trimmed.isEmpty, let chunk = trimmed.data(using: .utf8) else { return }
            if (try? JSONSerialization.jsonObject(with: chunk, options: [])) != nil {
                sections.append(chunk)
            } else if chunk.first == UInt8(ascii: "[") || chunk.first == UInt8(ascii: "{"),
                      let values = jsonValues(in: chunk) {
                // A failing exit prints jamf-cli's error envelope after the last document.
                sections.append(contentsOf: values)
            }
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("\u{2500}\u{2500}") {
                flush()
            } else {
                current += line + "\n"
            }
        }
        flush()
        return sections
    }

    /// What `patch-status --scan-failures` gave for the device-failures kind.
    enum PatchFailurePayload: Equatable {
        /// The device rows; `[]` is a real "no failures".
        case rows(Data)
        /// JSON with no device-failures section (or a fetch error): not an answer, so it is
        /// recorded as not landed rather than saved as a clean zero.
        case noDeviceSection
        /// Nothing parsed.
        case unreadable
    }

    /// Picks the device-failure rows out of a `patch-status --scan-failures` stream: a 1.29
    /// envelope of `{section, data, fetch_error}` objects, or older `── section ──` arrays whose
    /// device rows carry `device_id`. Taking the first or last parseable document would file
    /// compliance rows under `patch-device-failures`, so devices are found by section name or
    /// field. Output that parsed but carried no device section is `.noDeviceSection`: saving
    /// it as `[]` would read, against an earlier scan, as every failure clearing at once.
    static func patchDeviceFailurePayload(from data: Data) -> PatchFailurePayload {
        let sections = jsonSections(from: data)
        guard !sections.isEmpty else { return .unreadable }
        for section in sections {
            guard let rows = try? JSONSerialization.jsonObject(with: section, options: [])
                    as? [[String: Any]], let first = rows.first else { continue }
            if first["section"] != nil {
                return envelopeDeviceRows(rows).map(PatchFailurePayload.rows) ?? .noDeviceSection
            }
            if first["device_id"] != nil { return .rows(section) }
        }
        return .noDeviceSection
    }

    /// The device rows from jamf-cli 1.29's `--scan-failures` document: one array
    /// of `{section, data, fetch_error}` objects. A non-empty `fetch_error` on
    /// either failures section means upstream could not ask (device rows depend
    /// on policy rows), which is not a clean zero — nil lets the caller record
    /// the kind as not landed, with `patchFetchError` saying why.
    ///
    /// With no fetch error, a device section whose `data` is null or absent is
    /// the same healthy zero as `[]`: Go encodes a nil slice as null and
    /// drops it under `omitempty`. Only a missing section, or `data` of some
    /// other type, is output this cannot read.
    private static func envelopeDeviceRows(_ sections: [[String: Any]]) -> Data? {
        guard sectionFetchError(in: sections) == nil else { return nil }
        guard let device = sections.first(where: { $0["section"] as? String == "device_failures" })
        else { return nil }
        guard let value = device["data"], !(value is NSNull) else { return Data("[]".utf8) }
        guard let rows = value as? [[String: Any]] else { return nil }
        return try? JSONSerialization.checkedData(withJSONObject: rows, options: [])
    }

    /// The first failures section a jamf-cli 1.29 `--scan-failures` document could not fetch.
    static func patchFetchError(in data: Data) -> (section: String, error: String)? {
        for chunk in jsonSections(from: data) {
            guard let sections = try? JSONSerialization.jsonObject(with: chunk, options: [])
                    as? [[String: Any]],
                  sections.first?["section"] != nil,
                  let found = sectionFetchError(in: sections) else { continue }
            return found
        }
        return nil
    }

    private static func sectionFetchError(
        in sections: [[String: Any]]
    ) -> (section: String, error: String)? {
        for section in sections {
            guard let name = section["section"] as? String,
                  name == "policy_failures" || name == "device_failures",
                  let error = section["fetch_error"] as? String, !error.isEmpty else { continue }
            return (name, error)
        }
        return nil
    }

    /// Records a section jamf-cli could not fetch as the kind's cause, in one Run History line,
    /// rather than calling the output unreadable.
    static func recordSectionFetchError(
        kind: String, section: String, error: String, exitCode: Int32,
        stateStore: StateFileStore?, collectStart: Date,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) -> KindCollectResult {
        let cause = FailureCause.fetchError(error, exitCode: exitCode)
        stateStore?.record(
            .failed(exitCode: exitCode), report: kind, at: collectStart, cause: cause)
        onLine(.init(
            timestamp: Date(), level: .warn,
            text: "[warn] \(kind): jamf-cli could not fetch \(section) — snapshot not saved"
                + Self.causeSuffix(cause)
        ))
        return KindCollectResult(
            outcome: CollectOutcome(kind: kind, exitCode: exitCode, cause: cause.kind),
            saved: false
        )
    }

    /// Lost-mode text jamf-cli returns in each mobile record's SECURITY section. No reader
    /// uses it, and the snapshot can sync to a shared folder; `lostModeEnabled` stays.
    static let lostModeTextKeys: Set<String> = [
        "lostModePhoneNumber", "lostModeLocation", "lostModeMessage", "lostModeFootnote",
    ]

    /// Account names and contact details no reader opens, by the key of the object holding
    /// them, in a `computers` row. `username` and `email` stay for Offline Outreach. The camel
    /// and snake spellings jamf-cli and the Jamf Pro API use are both listed.
    static let computerAccountNameKeys: [String: Set<String>] = [
        "mdmCapable": ["capableUsers", "userManagementInfo"],
        "general": [
            "lastLoggedInUsernameBinary", "lastLoggedInUsernameMdm",
            "lastLoggedInUsernameSelfService",
        ],
        "diskEncryption": ["fileVault2EnabledUserNames"],
        "remoteManagement": ["managementUsername"],
        "userAndLocation": userContactKeys,
        // Older rows; the Devices list reads the username, email, department and building here.
        "location": userContactKeys,
    ]

    /// The same for a `mobile-devices-list` row and a `pro mobile-devices get` record. `*` holds
    /// keys removed under any parent, which no reader opens: Shared iPad user lists, and the
    /// phone number, at the top of a flat row and under `network` in one with sections.
    static let mobileAccountNameKeys: [String: Set<String>] = [
        "general": ["lastLoggedInUsernameSelfService"],
        "userAndLocation": userContactKeys,
        // `pro mobile-devices get` nests the same contact details under `location`.
        "location": userContactKeys,
        "purchasing": [allKeys],
        "*": ["sharedUsers", "userProfiles", "residentUsers", "mdmCapableUsers", "phoneNumber"],
    ]

    /// In a removal table, every key of the object: no reader opens a mobile device's
    /// purchasing contact, price, PO number or vendor.
    private static let allKeys = "**"

    /// `profile-status` and `app-status` rows naming the device's user, which no reader opens
    /// (they decode `summary` and `failures`).
    static let statusReportAccountNameKeys: [String: Set<String>] = [
        "device_failures": ["username"], "device_pending": ["username"],
    ]
    static let statusReportKinds: Set<String> = ["app-status", "profile-status"]

    /// Kinds whose rows carry a whole script, which no reader opens.
    static let scriptBodyKinds: Set<String> = ["scripts", "computer-extension-attributes"]

    /// The payload with the `table` keys removed at any depth. `null` and an empty list are
    /// valid empty answers. Nil when it does not parse or cannot be written back.
    static func droppingAccountNames(
        _ data: Data, table: [String: Set<String>], sortedKeys: Bool = false
    ) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(
            with: data, options: [.fragmentsAllowed]) else { return nil }
        guard object is [Any] || object is [String: Any] || object is NSNull else { return nil }
        var removed = false
        let stripped = removingKeys(object, removing: table) { removed = true }
        guard removed else { return data }
        return try? JSONSerialization.checkedData(
            withJSONObject: stripped, options: writing(sortedKeys))
    }

    /// `sortedKeys` makes a reducer's bytes a function of the content alone (see
    /// `droppingLostModeText`); collect leaves it off, so its output is as it was.
    private static func writing(_ sortedKeys: Bool) -> JSONSerialization.WritingOptions {
        sortedKeys ? [.sortedKeys] : []
    }

    private static let userContactKeys: Set<String> = [
        "realname", "realName", "phone", "phoneNumber", "position", "room",
    ]

    /// `device-enrollment-instances` rows keep these keys when account names are not kept: the
    /// token expiry is read, the rest is the administrator's and the organization's contact.
    static let enrollmentInstancesKind = "device-enrollment-instances"
    static let enrollmentIdentityKeys: Set<String> = [
        "id", "name", "serverName", "tokenExpirationDate",
    ]

    /// `value` with each key in `removing[parentKey]` removed from the object under `parentKey`,
    /// at any depth; `onRemoval` is told when one was.
    private static func removingKeys(
        _ value: Any, removing: [String: Set<String>], onRemoval: () -> Void
    ) -> Any {
        func strip(_ value: Any, parent: String?) -> Any {
            if let dict = value as? [String: Any] {
                let drop = (parent.flatMap { removing[$0] } ?? []).union(removing["*"] ?? [])
                var kept: [String: Any] = [:]
                for (key, child) in dict {
                    if drop.contains(key) || drop.contains(allKeys) {
                        onRemoval(); continue
                    }
                    kept[key] = strip(child, parent: key)
                }
                return kept
            }
            if let array = value as? [Any] { return array.map { strip($0, parent: parent) } }
            return value
        }
        return strip(value, parent: nil)
    }

    /// The payload with every `lostModeTextKeys` key removed at any depth, and with
    /// `removingAccountNames` the `mobileAccountNameKeys` too. Returned unchanged when it holds
    /// none of them. Nil, so the caller saves nothing, when it does not parse or cannot be
    /// written back after removal: the text must not reach disk on a guess.
    /// `sortedKeys` makes the bytes a function of the content alone, so a pass that stamps a
    /// manifest before writing can be repeated after a crash and land on the same hash.
    static func droppingLostModeText(
        _ data: Data, sortedKeys: Bool = false, removingAccountNames: Bool = false
    ) -> Data? {
        // jamf-cli prints an empty list as `null`: a valid, empty answer, saved as it is.
        guard let object = try? JSONSerialization.jsonObject(
            with: data, options: [.fragmentsAllowed]) else { return nil }
        if object is NSNull { return data }
        guard object is [Any] || object is [String: Any] else { return nil }
        var removed = false
        func strip(_ value: Any) -> Any {
            if let dict = value as? [String: Any] {
                var kept: [String: Any] = [:]
                for (key, child) in dict {
                    if lostModeTextKeys.contains(key) { removed = true; continue }
                    kept[key] = strip(child)
                }
                return kept
            }
            if let array = value as? [Any] { return array.map(strip) }
            return value
        }
        var stripped = strip(object)
        if removingAccountNames {
            stripped = removingKeys(stripped, removing: mobileAccountNameKeys) { removed = true }
        }
        guard removed else { return data }
        return try? JSONSerialization.checkedData(
            withJSONObject: stripped, options: sortedKeys ? [.sortedKeys] : [])
    }

    /// The payload with each `purchasing` object cut down to `poDate`, the one key a report
    /// reads, and, unless `keepAccountNames`, the `computerAccountNameKeys` removed. Price, PO
    /// number, vendor, contact and account names stay out of a snapshot that can sync to a
    /// shared folder. Returned unchanged when there is nothing to remove; nil when the result
    /// cannot be written back, so the caller saves nothing rather than the full section.
    static func reducingComputers(
        _ data: Data, keepAccountNames: Bool = false, sortedKeys: Bool = false
    ) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(
            with: data, options: [.fragmentsAllowed]) else { return nil }
        var removed = false
        func strip(_ value: Any) -> Any {
            if let dict = value as? [String: Any] {
                var kept: [String: Any] = [:]
                for (key, child) in dict {
                    if key == "purchasing", let purchasing = child as? [String: Any] {
                        if purchasing.keys.contains(where: { $0 != "poDate" }) { removed = true }
                        kept[key] = purchasing.filter { $0.key == "poDate" }
                    } else {
                        kept[key] = strip(child)
                    }
                }
                return kept
            }
            if let array = value as? [Any] { return array.map(strip) }
            return value
        }
        var stripped = strip(object)
        if !keepAccountNames {
            stripped = removingKeys(stripped, removing: computerAccountNameKeys) { removed = true }
        }
        guard removed else { return data }
        return try? JSONSerialization.checkedData(
            withJSONObject: stripped, options: writing(sortedKeys))
    }

    /// The enrollment instance list with each row cut to `enrollmentIdentityKeys`, whether it
    /// is a bare list or the `results` of an envelope. `null` (jamf-cli's empty list) and `[]`
    /// are valid empty answers. Unchanged when every row already holds only those keys; nil
    /// when it is anything else or cannot be written back, so nothing is saved on a guess.
    static func keepingEnrollmentIdentity(_ data: Data, sortedKeys: Bool = false) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(
            with: data, options: [.fragmentsAllowed]) else { return nil }
        if object is NSNull { return data }
        var removed = false
        func reduce(_ rows: [Any]) -> [Any]? {
            var reduced: [Any] = []
            for row in rows {
                guard let dict = row as? [String: Any] else { return nil }
                if dict.keys.contains(where: { !enrollmentIdentityKeys.contains($0) }) {
                    removed = true
                }
                reduced.append(dict.filter { enrollmentIdentityKeys.contains($0.key) })
            }
            return reduced
        }
        guard let rows = pageRows(of: object), let reduced = reduce(rows) else { return nil }
        var result: Any = reduced
        if var envelope = object as? [String: Any] {
            envelope["results"] = reduced
            result = envelope
        }
        guard removed else { return data }
        return try? JSONSerialization.checkedData(
            withJSONObject: result, options: writing(sortedKeys))
    }

    /// Labels `pro device` and `pro mobile-devices get` print for a person's contact details in
    /// the flat `{section, resource, value}` rows, which carry no JSON key names.
    static let deviceDetailContactLabels: Set<String> = [
        "full name", "real name", "phone", "phone number", "position", "room",
    ]

    /// The payload a single-device lookup may cache: the same reduction a snapshot gets, plus
    /// the flat rows `pro device` prints (no JSON key to match): contact rows, and logged-in-user
    /// rows, outside the history sections. `username` and email rows stay. Nil when the payload
    /// cannot be reduced or an array holds anything but objects, so the caller caches nothing;
    /// the live data is not touched.
    static func reducingDeviceDetail(
        _ data: Data, mobile: Bool, keepAccountNames: Bool, sortedKeys: Bool = false
    ) -> Data? {
        let keyed = mobile
            ? droppingLostModeText(
                data, sortedKeys: sortedKeys, removingAccountNames: !keepAccountNames)
            : reducingComputers(data, keepAccountNames: keepAccountNames, sortedKeys: sortedKeys)
        guard let keyed else { return nil }
        guard !keepAccountNames else { return keyed }
        guard let object = try? JSONSerialization.jsonObject(
            with: keyed, options: [.fragmentsAllowed]) else { return nil }
        guard let elements = object as? [Any] else { return keyed }
        var kept: [[String: Any]] = []
        for element in elements {
            guard let row = element as? [String: Any] else { return nil }
            if !isAccountNameRow(row) { kept.append(row) }
        }
        guard kept.count != elements.count else { return keyed }
        return try? JSONSerialization.checkedData(
            withJSONObject: kept, options: writing(sortedKeys))
    }

    /// A flat device-detail row that names a person's contact details or logged-in user.
    private static func isAccountNameRow(_ row: [String: Any]) -> Bool {
        guard let resource = row["resource"] as? String else { return false }
        let section = ((row["section"] as? String) ?? "").lowercased()
        if section.hasPrefix("mdm command history") || section.hasPrefix("policy history") {
            return false
        }
        let label = resource.trimmingCharacters(in: .whitespaces).lowercased()
        let loggedIn = (label.contains("logged in") || label.contains("logged-in"))
            && label.contains("user")
        return deviceDetailContactLabels.contains(label) || loggedIn
    }

    static func jsonPayload(from data: Data) -> Data? {
        let payload: Data
        if (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil {
            payload = data
        } else {
            // After the payload only jamf-cli's error envelope is forgiven: with `--output json`
            // a failing exit (exit 7's partial data, `config validate`) prints it there
            // (`formatErrorTo`).
            guard let values = jsonValues(in: data), let first = values.first,
                  values.dropFirst().allSatisfy(isErrorEnvelope) else { return nil }
            payload = first
        }
        // An envelope alone (exit 7 with no data) is no payload to save as a snapshot.
        return isErrorEnvelope(payload) ? nil : payload
    }

    /// The top-level arrays and objects in `data`, in order, after any text before the first one;
    /// nil when anything but whitespace sits between or after them, or one of them does not parse.
    static func jsonValues(in data: Data) -> [Data]? {
        let bytes = [UInt8](data)
        let opens: Set<UInt8> = [UInt8(ascii: "["), UInt8(ascii: "{")]
        guard var index = bytes.firstIndex(where: opens.contains) else { return nil }
        var values: [Data] = []
        while index < bytes.count {
            if [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) {
                index += 1
                continue
            }
            guard opens.contains(bytes[index]), let end = jsonValueEnd(bytes, from: index) else {
                return nil
            }
            let value = Data(bytes[index..<end])
            guard (try? JSONSerialization.jsonObject(with: value)) != nil else { return nil }
            values.append(value)
            index = end
        }
        return values
    }

    /// One past the bracket that closes the array or object opening at `start`, or nil.
    private static func jsonValueEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var depth = 0
        var inString = false
        var escaped = false
        for i in start..<bytes.count {
            let byte = bytes[i]
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 { return i + 1 }
            default: break
            }
        }
        return nil
    }

    /// jamf-cli's error envelope, which always carries `error` and `exitCode`.
    static func isErrorEnvelope(_ value: Data) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: value)) as? [String: Any]
        else { return false }
        return object["error"] is String && object["exitCode"] is NSNumber
    }

    @discardableResult
    static func saveSnapshot(
        data: Data,
        kind: String,
        dataDir: URL,
        fileExtension: String = "json",
        recordManifest: Bool = false,
        onLine: @Sendable (CLIBridge.LogLine) -> Void = CLIBridge.noOpOnLine
    ) throws -> URL {
        // A kind folder that is a symlink would send the snapshot wherever a peer pointed it.
        let dir = try WorkspacePaths.confinedFolder([kind], under: dataDir)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let ts = formatter.string(from: Date())
        let file = dir.appendingPathComponent("\(kind)_\(ts).\(fileExtension)")
        // Atomic (temp file + rename) so a same-second collision, crash, or
        // full disk mid-write never leaves a torn snapshot on disk — mirrors
        // CLIBridge.saveJSONSnapshot's S-01 discipline. The 0600 setAttributes
        // below still runs on the final path regardless, so this does not
        // change the permission it ends up with.
        try AtomicInstall.write(data, to: file, mode: 0o600)
        // 2.6 accuracy track: stamp the sibling manifest.json so strict-mode
        // verification (SnapshotManifest.verify) becomes reachable for
        // app-collected snapshots. Gated on jamf_cli.require_manifest by the
        // caller. Best-effort — a manifest-write failure must NOT fail the
        // collect (worst case: verify() reads .absent/.omitted, never .verified).
        if recordManifest {
            do {
                try SnapshotManifest.record(snapshotFile: file, data: data)
            } catch {
                // .error, not .warning — under require_manifest this snapshot will
                // now verify as .omitted instead of .verified, quietly degrading
                // the "no unverified data" promise. Also surfaced on the collect
                // stream (onLine) so it lands in Run History, not just Console.app.
                AppLogger.collect.error(
                    "saveSnapshot: manifest write failed for \(file.lastPathComponent, privacy: .private): \(error.englishDescription, privacy: .private)"
                )
                onLine(.init(
                    timestamp: Date(), level: .warn,
                    text: "[warn] snapshot manifest write failed for \(kind) — this snapshot has no checksum on record"
                ))
            }
        }
        return file
    }

    /// Thrown by `loadLatestSnapshotData` when the newest snapshot for `kind`
    /// is older than the `max_cache_age_hours` limit. Callers treat this like
    /// ABSENT data (skip the kind, warn) — never a hard failure.
    struct SnapshotCacheExpired: Error { let kind: String; let ageHours: Int; let limitHours: Int }

    /// Load the newest snapshot for `kind`. When `maxCacheAgeHours > 0` and the
    /// newest file is older than the limit, throws `SnapshotCacheExpired` so the
    /// caller can treat stale cache as absent instead of silently serving it.
    /// `maxCacheAgeHours <= 0` disables the age check (keep-forever).
    ///
    /// The age gate is deliberately asymmetric: only the daily summary/digest
    /// path passes a non-zero `maxCacheAgeHours`. Report sheets pass 0 and render
    /// whatever cache exists, carrying their own "data as of" subtitles — a stale
    /// but complete report is more useful than an empty one.
    /// `saveSnapshot` for the School, Protect and Security Cloud loops, which the Jamf Pro
    /// loop's rule covers too: the throw aborts the collect, so the kind is recorded failed
    /// first, or it would be the one kind with no record of having failed.
    static func saveRecordingFailure(
        _ data: Data, kind: String, dataDir: URL, exitCode: Int32,
        stateStore: StateFileStore?, at collectStart: Date,
        onLine: @Sendable (CLIBridge.LogLine) -> Void
    ) throws {
        do {
            try saveSnapshot(data: data, kind: kind, dataDir: dataDir)
        } catch {
            stateStore?.record(.failed(exitCode: exitCode), report: kind, at: collectStart,
                cause: .snapshotNotWritten(exitCode: exitCode))
            onLine(.init(timestamp: Date(), level: .fail,
                text: "[fail] \(kind): snapshot could not be written — "
                    + error.englishDescription))
            throw error
        }
    }

    static func loadLatestSnapshotData(
        kind: String,
        dataDir: URL,
        maxCacheAgeHours: Int = 0,
        now: Date = Date()
    ) throws -> Data {
        try loadLatestSnapshot(
            kind: kind, dataDir: dataDir, maxCacheAgeHours: maxCacheAgeHours, now: now).data
    }

    /// Whether `error`, from loading the newest snapshot of `kind`, means a file that is there and
    /// was refused (`BoundedFile` turned it away, or its folder is unusable), as opposed to no file.
    static func snapshotWasRefused(kind: String, error: Error, dataDir: URL) -> Bool {
        if error is BoundedFile.Failure { return true }
        guard case ReportEngineError.snapshotParseError = error else { return false }
        return CoreDashboard.hasUnusableSnapshotFolder(
            names: CoreDashboard.spellings(of: kind), dataDir: dataDir)
    }

    /// One pick's bytes, date and file, so what dates or names the data does not look the file
    /// up again and get another.
    struct LoadedSnapshot {
        let data: Data
        let date: Date?
        let url: URL
    }

    static func loadLatestSnapshot(
        kind: String,
        dataDir: URL,
        maxCacheAgeHours: Int = 0,
        now: Date = Date()
    ) throws -> LoadedSnapshot {
        let url = try latestSnapshotURL(
            kind: kind, dataDir: dataDir, maxCacheAgeHours: maxCacheAgeHours, now: now)
        // Recorded under the loader's kind, so a refused newest file is not read as an absent one.
        let data = try BoundedFile.readNewestSnapshotResult(
            url, kind: CoreDashboard.spellings(of: kind), inside: dataDir).get()
        return LoadedSnapshot(
            data: data, date: FileManager.snapshotDate(of: url, now: now), url: url)
    }

    /// Whole hours from `earlier` to `later`, truncated: the one age that `max_cache_age_hours`
    /// is compared against, by `latestSnapshotURL` and by `inventoryWithheldHours`.
    static func wholeHours(from earlier: Date, to later: Date) -> Int {
        Int(later.timeIntervalSince(earlier) / 3600)
    }

    /// The newest snapshot `loadLatestSnapshotData` would read, with its age check, without
    /// reading it: an age test on a 13 MB `computers` file needs only the name.
    static func latestSnapshotURL(
        kind: String,
        dataDir: URL,
        maxCacheAgeHours: Int = 0,
        now: Date = Date()
    ) throws -> URL {
        // Order and age snapshots by the timestamp encoded in the FILENAME
        // (mtime fallback for non-canonical names), matching newestSnapshotFile
        // and the chart/drift builders. On synced storage (iCloud/SharePoint)
        // mtimes lie — the file provider re-stamps them on sync — so an
        // mtime-ordered pick here would disagree with every filename-ordered
        // reader: the digest could report a kind absent (or serve older
        // content) while Compliance Posture shows full data from the same dir.
        // Selection uses the one shared rule (`FileSystemHelpers`), which drops
        // the sibling manifest.json, `.partial` staging files and a provider's
        // sync-conflict copy before ordering. The conflict copy matters most
        // here: it carries the SAME filename stamp as its original, so ordering
        // alone resolves the tie by directory-enumeration order and can return
        // the copy — and this picker feeds the day's summary.json.
        // The pick is the workbook's and the HTML report's (`CoreDashboard.newestSnapshot`): the
        // newest file across every spelling the report is saved under and both layouts, so a
        // kind saved as `computers-list` by one jamf-cli and `computers` by another is one pick.
        guard let url = CoreDashboard.newestSnapshot(
            names: CoreDashboard.spellings(of: kind), dataDir: dataDir)
        else {
            throw ReportEngineError.snapshotParseError(kind)
        }
        try requireWithinCacheAge(url, kind: kind, maxCacheAgeHours: maxCacheAgeHours, now: now)
        return url
    }

    /// The `max_cache_age_hours` check on a chosen snapshot (`<= 0` is no limit), dated by its
    /// filename stamp: the one test `latestSnapshotURL` applies, and the daily summary's
    /// `device-compliance` pick (`CoreDashboard.newestComplianceSnapshot`) the same way.
    static func requireWithinCacheAge(
        _ url: URL, kind: String, maxCacheAgeHours: Int, now: Date
    ) throws {
        guard maxCacheAgeHours > 0 else { return }
        let ageHours = wholeHours(from: MSCPChartDataBuilder.dateFromSnapshotFilename(url), to: now)
        if ageHours > maxCacheAgeHours {
            throw SnapshotCacheExpired(kind: kind, ageHours: ageHours, limitHours: maxCacheAgeHours)
        }
    }

    /// Merge `ea-results` snapshot into computer rows.
    ///
    /// EA result rows are grouped by device identifier (computer_id → name fallback).
    /// Each unique EA name becomes a column prefixed `ea:` to avoid collision with base keys.
    /// Devices with no EA results are left unchanged.
    private static func mergeEAResults(
        into rows: [[String: Any]],
        dataDir: URL
    ) -> [[String: Any]] {
        guard let eaData = try? loadLatestSnapshotData(kind: "ea-results", dataDir: dataDir),
              let eaRaw = try? JSONSerialization.jsonObject(with: eaData.unwrappingResults),
              let eaRows = eaRaw as? [[String: Any]] else {
            return rows
        }

        // Build a lookup: device name → [ea_name: value]
        var eaByDevice: [String: [String: String]] = [:]
        for eaRow in eaRows {
            let deviceKey = (eaRow["computer_id"] as? String)
                ?? (eaRow["device"] as? String)
                ?? (eaRow["computerName"] as? String)
                ?? ""
            guard !deviceKey.isEmpty,
                  let eaName = eaRow["ea_name"] as? String else { continue }
            let value: String
            switch eaRow["value"] {
            case let s as String: value = s
            case let n as Int: value = "\(n)"
            case let b as Bool: value = b ? "true" : "false"
            default: value = ""
            }
            eaByDevice[deviceKey, default: [:]][eaName] = value
        }

        return rows.map { row -> [String: Any] in
            // Every candidate is tried: the id first, then the name (top level, or under
            // `general` in the sectioned rows), since an EA row may carry either.
            let general = row["general"] as? [String: Any]
            let candidates = [
                row["id"] as? String, (row["id"] as? Int).map { "\($0)" },
                row["name"] as? String, general?["name"] as? String,
            ]
            guard let eas = candidates.compactMap({ $0 }).lazy
                .compactMap({ eaByDevice[$0] }).first else { return row }
            var merged = row
            for (eaName, value) in eas {
                merged["ea:\(eaName)"] = value
            }
            return merged
        }
    }

    // MARK: - SHA-256 manifest helpers (Finding #8)

    /// Instance-method shim that forwards to the static implementation.
    private func writeManifest(
        for artifactURL: URL, profile: String, template: String = "", hash: String? = nil
    ) {
        Self.writeManifestStatic(
            for: artifactURL, profile: profile, template: template, hash: hash)
    }

    /// T-13 integrity envelope: write a `<file>.sha256` sidecar in
    /// `shasum -a 256` output format so recipients can verify the artifact
    /// with `shasum -a 256 -c <basename>.sha256` from the file's directory.
    ///
    /// Format: ``<64hex><two-spaces><basename><LF>`` — two spaces and the
    /// basename only are required for `shasum -c` to succeed.
    ///
    /// Returns the hex digest on success or `nil` if the artifact could not
    /// be read or the sidecar could not be written. Errors are logged and
    /// swallowed — a sidecar write must never abort artifact delivery.
    @discardableResult
    static func writeSHA256Sidecar(for artifactURL: URL, hash: String? = nil) -> String? {
        guard let hex = hash ?? BoundedFile.sha256Hex(artifactURL) else {
            fputs("[warn] sha256 sidecar: could not read \(artifactURL.lastPathComponent)\n",
                  stderr)
            return nil
        }
        let sidecarURL = artifactURL.appendingPathExtension("sha256")
        let line = "\(hex)  \(artifactURL.lastPathComponent)\n"
        do {
            try line.write(to: sidecarURL, atomically: true, encoding: .utf8)
            return hex
        } catch {
            fputs("[warn] sha256 sidecar: could not write \(sidecarURL.lastPathComponent): "
                + "\(error.englishDescription)\n", stderr)
            return nil
        }
    }

    /// Compute SHA-256 of `artifactURL` and write a `.manifest.txt` sibling file.
    ///
    /// Format (one key: value per line):
    /// ```
    /// filename: jamf_report_prod_2026-05-07_103045.xlsx
    /// sha256:   8f4c2a...
    /// generated_at: 2026-05-07T10:30:45Z
    /// generator: <ProductName.token> <version>
    /// profile: prod
    /// template: Executive
    /// ```
    ///
    /// Failures are logged to stderr and silently swallowed — a manifest write
    /// failure must never abort artifact delivery. Returns the artifact's SHA-256, nil when
    /// the artifact could not be read.
    @discardableResult
    static func writeManifestStatic(
        for artifactURL: URL,
        profile: String,
        template: String = "",
        hash: String? = nil
    ) -> String? {
        guard let hex = hash ?? BoundedFile.sha256Hex(artifactURL) else {
            fputs("[warn] manifest: could not read \(artifactURL.lastPathComponent)\n", stderr)
            return nil
        }

        let now = ISO8601Time.string(Date())

        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String ?? "dev"
        let generatorLabel = "\(ProductName.token) \(appVersion)"

        let manifest = [
            "filename: \(artifactURL.lastPathComponent)",
            "sha256:   \(hex)",
            "generated_at: \(now)",
            "generator: \(generatorLabel)",
            "profile: \(profile.isEmpty ? "(none)" : profile)",
            "template: \(template.isEmpty ? "(default)" : template)",
        ].joined(separator: "\n") + "\n"

        let manifestURL = artifactURL.appendingPathExtension("manifest.txt")
        do {
            try manifest.write(to: manifestURL, atomically: true, encoding: .utf8)
        } catch {
            fputs("[warn] manifest: could not write \(manifestURL.lastPathComponent): "
                + "\(error.englishDescription)\n", stderr)
        }
        return hex
    }

    /// The `[ok] sha256: <hash> <file>` line the Generate sheet turns into an integrity row
    /// (`GenerateSheetState.parseSHA256LogLine` reads it back).
    static func sha256LogLine(hash: String, artifact: URL) -> CLIBridge.LogLine {
        .init(timestamp: Date(), level: .ok,
              text: "[ok] sha256: \(hash) \(artifact.lastPathComponent)")
    }

    /// The same line for a file hashed from disk; nil when the file cannot be read.
    static func sha256LogLine(for artifact: URL) -> CLIBridge.LogLine? {
        guard let hex = BoundedFile.sha256Hex(artifact) else { return nil }
        return sha256LogLine(hash: hex, artifact: artifact)
    }

    // MARK: - PR-10 / threat-model T-11: strict-manifest pre-flight

    /// When `jamf_cli.require_manifest: true`, scan the workspace's snapshot
    /// directories and abort the whole report run if any newest snapshot
    /// fails SHA-256 verification (`.mismatch` or `.corrupt`). `.absent` and
    /// `.omitted` results don't trigger — legacy snapshots without a
    /// manifest and partial collects cannot be retroactively verified.
    ///
    /// **Static helper** so every report-generation entry point (the
    /// instance `generate()`, plus static `generateHTML`, `generatePDF`,
    /// `schoolGenerate`) can enforce the gate without duplicating logic.
    /// Each entry point must call this before reading any snapshot data —
    /// per-sheet checks would land in `SheetSkippable` handling and just
    /// skip the offending sheet, not abort the run.
    ///
    /// Closes the gap (security-reviewer 2nd review) where only XLSX
    /// generation enforced strict mode — HTML, PDF, and School paths were
    /// silently exempt, defeating the "GUI false-promise" fix.
    static func preflightStrictManifestCheck(
        config: ReportConfig,
        dataDir: URL
    ) throws {
        guard config.jamfCli?.isManifestRequired == true else { return }
        let summary = SnapshotManifest.scanWorkspace(dataDir: dataDir)
        if summary.mismatch > 0 || summary.corrupt > 0 {
            throw ReportEngineError.snapshotIntegrityViolation(
                summary: summary,
                dataDir: dataDir
            )
        }
    }
}

// MARK: - Errors

enum ReportEngineError: Error, LocalizedError {
    /// Nothing in `URL` could be written. `refused` is what the read refused, kept at the moment
    /// the run ended: the shared record belongs to the next report, which clears it as it starts.
    case noCachedData(URL, refused: String?)
    /// Every sheet failed and none left a note, so no workbook was saved. The sheets in workbook
    /// order.
    case noSheetWritten([String])
    /// No sheet failed and none had a row to list, so no workbook was saved.
    case noTabs
    /// No report folder for `profile`: its workspace is missing, or `Generated Reports` in it is a
    /// link or otherwise refused.
    case reportFolderUnavailable(String)
    case jamfCLINotFound
    /// The installed jamf-cli is older than `JamfCLIInstaller.minimumSupportedVersion`.
    case jamfCLITooOld(installed: String)
    case invalidProfile(String)
    case snapshotParseError(String)
    /// jamf-cli has no profile of this name (`ProfileAuthMethod.isAbsent`); thrown before any
    /// command runs.
    case profileNotFound(String)
    /// Raised during collect when `use_cached_data=false` and a live call fails.
    case collectFailed(kind: String, exitCode: Int32)
    /// Raised at the end of collect when every live jamf-cli call failed and at
    /// least one returned HTTP 401 (exit 3) — the profile's credentials are dead
    /// (expired or revoked) and need re-auth. Surfaces the run as non-success so a
    /// scheduled job records exit 1 (not a silent success serving stale cache), and
    /// is thrown BEFORE summary emission so no degraded snapshot is written. A 401
    /// among successful calls is NOT this — that falls back to cache per
    /// `use_cached_data`. Chronic non-auth failures (Platform-API 404 → exit 1 on
    /// on-prem) carry no 401 and cannot trip this on their own.
    case authExpired(profile: String, failedCount: Int)
    /// Raised at the end of collect when live calls were attempted, ALL failed
    /// (any non-zero exit code), and none returned HTTP 401 — the server is
    /// unreachable, jamf-cli is broken, or every endpoint returned a non-auth
    /// error. Like `authExpired`, this is thrown BEFORE SOFA refresh and
    /// `emitSummaryJSON` so no stale-cache summary is promoted as fresh data.
    /// Partial failures (≥1 success) do NOT reach this — they warm the cache
    /// and the run continues normally.
    case collectDead(profile: String, failedCount: Int, cause: ReportEngine.DeadRunCause = .outage)
    /// A Protect-only run whose `profiles.protect` is a shared value not yet confirmed here.
    case protectNotConfirmed(String)
    /// An export that reads Jamf Pro snapshots, asked of a confirmed Protect-only workspace.
    case noJamfPro(profile: String, operation: String)
    /// PR-10 / threat-model T-11: raised at run start when
    /// `jamf_cli.require_manifest: true` and at least one snapshot directory's
    /// newest JSON fails SHA-256 verification (mismatch or corrupt manifest).
    /// Aborts the whole generate run before any sheet writes start — matches
    /// the Python `--strict-manifest` `RuntimeError` semantics. `.absent` and
    /// `.omitted` results don't trigger this (legacy snapshots and partial
    /// collects can't be retroactively verified).
    case snapshotIntegrityViolation(
        summary: SnapshotManifest.WorkspaceVerificationSummary,
        dataDir: URL
    )

    /// A folder for a message: a folder name is a peer's text, so control characters and line
    /// breaks come out (`ConfigSchema.fullDisplayText`, as the other messages that name a path).
    private static func shown(_ folder: URL) -> String {
        ConfigSchema.fullDisplayText(folder.path).text
    }

    var errorDescription: String? {
        switch self {
        case .noCachedData(let dir, let refused):
            // A snapshot the read refused is not a missing one: collecting again will not fix it.
            if let refused {
                return L("No cached jamf-cli data could be read in \(Self.shown(dir)): \(refused).")
            }
            return L("No cached jamf-cli data found in \(Self.shown(dir)). Run 'collect' first.")
        case .noTabs:
            return L("None of the chosen sheets had anything to list, so no workbook was written.")
        case .noSheetWritten(let sheets):
            return L("No sheet of this report could be written: \(sheets.joined(separator: ", ")). The run log says why.")
        case .reportFolderUnavailable(let profile):
            return "No usable report folder for profile '\(ConfigSchema.displayText(profile))': "
                + "output.output_dir was refused and \(WorkspacePaths.generatedReportsDirName) in "
                + "the workspace is missing or is a link. Nothing was written."
        case .jamfCLINotFound:
            return "jamf-cli not found on PATH. Install it via Homebrew or from GitHub."
        case .jamfCLITooOld(let installed):
            return "jamf-cli \(installed) is older than "
                + "\(JamfCLIInstaller.minimumSupportedVersion), the oldest \(ProductName.display) can run. "
                + "Update jamf-cli in Settings."
        case .invalidProfile(let p):
            return "Invalid profile name '\(ConfigSchema.displayText(p))'."
        case .snapshotParseError(let kind):
            return "No cached snapshot found for '\(kind)'. Run collect first."
        case .profileNotFound(let p):
            return "jamf-cli has no profile named '\(ConfigSchema.displayText(p))', so nothing "
                + "was collected. Finish this workspace's setup from Add workspace or product, "
                + "or remove its folder."
        case .collectFailed(let kind, let code):
            return "Collect failed for '\(kind)' (exit \(code)). Set use_cached_data: true to allow fallback."
        case .authExpired(let p, let n):
            return "Authentication failed for profile '\(p)': all \(n) live Jamf Pro call(s) " +
                "returned 401 (expired or revoked credentials) and none succeeded. " +
                "Re-authenticate with: jamf-cli -p \(ProfileName.shellWord(p)) pro auth token. " +
                "No snapshot was written."
        case .protectNotConfirmed(let reason):
            return reason
        case .noJamfPro(let profile, let operation):
            return "'\(ConfigSchema.displayText(profile))' holds only a Jamf Protect profile; "
                + "\(operation) needs Jamf Pro."
        case .collectDead(let p, let n, let cause):
            switch cause {
            case .outage:
                return "All \(n) live jamf-cli call(s) failed for profile '\(p)' (server " +
                    "unreachable or jamf-cli broken). No snapshot was written. Check network " +
                    "connectivity and jamf-cli health, then re-run collect."
            case .noPermission:
                return "All \(n) live jamf-cli call(s) failed for profile '\(p)': the connection " +
                    "reached Jamf but cannot read any data source. No snapshot was written. " +
                    "Grant read permissions to the profile's API role or integration; the " +
                    "Permissions & Access wiki page lists them per report area."
            case .rejectedID:
                return "All \(n) live jamf-cli call(s) failed for profile '\(p)': the Jamf " +
                    "Platform gateway rejected the profile's environment or tenant ID. No " +
                    "snapshot was written. Correct the ID with Update credentials in Data Sources."
            case .keychainLocked:
                return "All \(n) live jamf-cli call(s) failed for profile '\(p)': " +
                    CLIBridge.keychainLockedDetail + " No snapshot was written."
            case .credentialsRejected:
                return "Authentication failed for profile '\(p)': all \(n) live jamf-cli " +
                    "call(s) returned 401 (expired or revoked credentials) and none " +
                    "succeeded. Update the credentials in Data Sources. No snapshot was written."
            }
        case .snapshotIntegrityViolation(let summary, let dataDir):
            var parts: [String] = []
            if summary.mismatch > 0 { parts.append("\(summary.mismatch) hash mismatch") }
            if summary.corrupt > 0 { parts.append("\(summary.corrupt) corrupt manifest") }
            let breakdown = parts.joined(separator: ", ")
            return "Snapshot integrity violation in \(Self.shown(dataDir)): \(breakdown). " +
                "jamf_cli.require_manifest is enabled, so this report was not written. A " +
                "collect that saves a newer snapshot of the kind that failed lets it run " +
                "again: use Refresh all or '\(ProductName.command) collect --profile <name> " +
                "--force', since an ordinary collect waits until that source is due."
        }
    }
}

/// PR-22 T-8: render a `lastRun` Date for the "not due" log line.
/// `nil` becomes `"never"` so operators reading the run log immediately
/// see "first fetch was skipped because cadence=never" without needing to
/// cross-reference the state file. Byte-stable ISO-8601 UTC matches
/// `StateFileStore`'s on-disk format so logs and files agree literally.
///
/// `date` as the collect log writes it, or "never". Shared by the `[skip]` and `[plan]` lines.
func collectLogDateLabel(_ date: Date?) -> String {
    guard let date else { return "never" }
    return ISO8601Time.string(date)
}

