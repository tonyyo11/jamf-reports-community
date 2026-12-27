import Foundation
import Synchronization

/// Errors thrown by `CLIBridge` methods for app-internal pre-spawn failures.
///
/// These cases replace the `-1` sentinel that previously collapsed six distinct
/// failure causes into an undifferentiated exit code. Real jamf-cli exit codes
/// (1–6, with named constants on `CLIBridge`) are unaffected.
///
/// `errorDescription` is intentionally path-safe: no home directory, workspace
/// path, or hostname is interpolated into the user-visible string. The full
/// context is logged via `AppLogger` at the throw site.
enum CLIBridgeError: Error, LocalizedError, Equatable, Sendable {
    /// The requested operation is not yet wired to a live jamf-cli command.
    case notImplemented(String)
    /// jamf-cli's code signature failed verification — the binary may be tampered.
    case codesignRejected
    /// The process launch itself threw (e.g. `Process.run()` failed, bad executable path).
    case launchFailed(reason: String)
    /// The profile slug is invalid (fails `ProfileService.isValid`).
    case invalidProfile(String)
    /// The workspace directory does not exist for the given profile.
    case workspaceMissing(profile: String)
    /// The workspace folder is recorded for `owner`, spelled like `profile` apart
    /// from letter case: on a case-insensitive volume the two share it.
    case profileCaseConflict(profile: String, owner: String)
    /// `config.yaml` exists but could not be parsed. `detail` carries the
    /// decoder's YAML key path + problem (never a filesystem path) so the
    /// user can locate the misconfiguration without log spelunking (#181).
    case configLoadFailed(path: String, detail: String?)
    /// config.yaml read fine but writing `key` was refused (`ConfigService.ConfigError`);
    /// `fix` says what to change. Neither carries a path.
    case configWriteRefused(key: String, fix: String)
    /// jamf-cli executable was not found on the system.
    case executableNotFound
    /// An argument value is invalid (e.g. leading-dash injection risk).
    case invalidArgument(String)
    /// The profile belongs to another product, so a Jamf Pro command was not run; the text is
    /// the refusal (`ProfileAuthMethod.Resolved.proRefusal`).
    case wrongProduct(String)
    /// `jamf_cli.data_dir` is refused, so a run that saves there did not start.
    case dataFolderRefused(WorkspacePaths.RefusalReason)
    /// The named backup's Jamf Pro part failed or was skipped, so it holds at most Jamf Protect
    /// objects.
    case backupWithoutPro(String)
    /// A required directory could not be created or a file move failed.
    /// `path` is for private logging only — never interpolated into user-visible strings.
    /// A full disk is `diskFull`: build this through `folderFailure` where there is an error to
    /// ask, so neither message blames the other's cause.
    case directoryOperationFailed(path: String)
    /// A folder or file could not be written because its volume has no room left.
    case diskFull
    /// The volume of the backups folder has less free than the next backup is expected to need.
    case notEnoughSpace(free: Int64, need: Int64)
    /// Another live process — the bundled `--tick` agent — holds the tick lock, so the
    /// collect did not start. Nothing is queued.
    case tickLockHeld
    /// A collect is already running in this app, for any profile, so this one did not start.
    /// Nothing is queued.
    case collectInProgress
    /// jamf-cli is being installed or updated by this app, so the collect did not start: the
    /// binary changes under it otherwise. Nothing is queued.
    case toolUpdateInProgress
    /// A report is being generated in this app, so the collect (or second report) did not
    /// start: it would replace snapshots under the report. Nothing is queued.
    case generateInProgress
    /// A workspace merge is running in this app, so nothing that reads or writes a workspace
    /// starts. Nothing is queued.
    case mergeInProgress
    /// The Automation card is retiring legacy plists.
    case retireInProgress
    /// Config Doctor's action is removing account names from saved snapshots.
    case reduceInProgress
    /// Data Sources is timing collect commands, so nothing that makes calls at the server starts.
    case timingInProgress

    /// True for the ways a collect or report is turned away before it starts. A refusal is
    /// not a failure: it is shown as information and leaves no Run History record.
    var isCollectRefusal: Bool {
        self == .tickLockHeld || self == .collectInProgress || self == .toolUpdateInProgress
            || self == .generateInProgress || self == .mergeInProgress
            || self == .retireInProgress || self == .reduceInProgress
            || self == .timingInProgress
    }

    /// `isCollectRefusal` for an error of unknown type.
    static func isCollectRefusal(_ error: Error) -> Bool {
        (error as? CLIBridgeError)?.isCollectRefusal == true
    }

    /// The error for a folder or file at `path` that could not be created, moved or written.
    static func folderFailure(path: String, _ error: any Error) -> CLIBridgeError {
        isDiskFull(error) ? .diskFull : .directoryOperationFailed(path: path)
    }

    /// Whether `error`, or the one under it, says the volume or this user's quota has no room.
    static func isDiskFull(_ error: any Error) -> Bool {
        let error = error as NSError
        switch (error.domain, error.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
             (NSPOSIXErrorDomain, Int(ENOSPC)), (NSPOSIXErrorDomain, Int(EDQUOT)):
            return true
        default:
            return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isDiskFull) ?? false
        }
    }

    var errorDescription: String? {
        switch self {
        case .notImplemented(let detail):
            return L("Not implemented: \(detail)")
        case .codesignRejected:
            return L("jamf-cli signature verification failed — reinstall jamf-cli via Homebrew.")
        case .launchFailed:
            // Reason omitted: may contain a system path or sandbox detail.
            return L("Could not launch jamf-cli — check that jamf-cli is installed and the executable is intact.")
        case .invalidProfile(let slug):
            let why = ProfileName.problem(with: slug)?.explanation ?? ""
            return L("Profile name '\(ConfigSchema.displayText(slug))' isn't supported. \(why)")
        case .workspaceMissing(let profile):
            return L("Workspace not found for profile '\(profile)'.")
        case .profileCaseConflict(let profile, let owner):
            return L("The workspace folder for '\(profile)' belongs to profile '\(ConfigSchema.displayText(owner))', which differs from it only by letter case, so nothing runs for '\(profile)'. Use '\(ConfigSchema.displayText(owner))', or add this profile again in jamf-cli under a name that differs by more than case.")
        case .configLoadFailed(_, let detail):
            // Path omitted: may contain the home directory. The detail is a YAML key path from
            // the decoder or one of `ConfigLoader.linkedDetail`'s two fixed sentences (which
            // `LShown` translates), safe to display.
            if let detail {
                return L("config.yaml could not be parsed — \(LShown(detail)). Fix it on the Config page, or restore the default config from there.")
            }
            return L("config.yaml could not be parsed — the file may be corrupt. The Config page can restore the default config.")
        case .configWriteRefused(let key, let fix):
            return L("\(key) was not written to config.yaml: \(fix)")
        case .executableNotFound:
            return L("jamf-cli not found — install via Homebrew: brew install jamf-cli")
        case .invalidArgument(let detail):
            return L("Invalid argument: \(detail)")
        case .wrongProduct(let refusal):
            return refusal
        case .dataFolderRefused(let why):
            return L("jamf_cli.data_dir is not used on this Mac: \(why.shownText).")
        case .backupWithoutPro(let name):
            return L("Backup \(name) has no Jamf Pro part (its Jamf Pro backup failed or was skipped), so there is nothing to compare. Choose two backups that hold a Jamf Pro backup.")
        case .notEnoughSpace(let free, let need):
            return L("Not enough free space for a backup: \(BackupSpace.text(free)) free, about \(BackupSpace.text(need)) needed. Free up space, or remove older backups in Backups.")
        case .directoryOperationFailed:
            // Path omitted: may contain the home directory or workspace layout.
            return L("A required directory could not be created or moved — check the folder permissions.")
        case .diskFull:
            return L("The disk is full. Free up space, or remove older backups in Backups, then try again.")
        case .tickLockHeld:
            return L("A scheduled run is in progress — try again when it finishes")
        case .collectInProgress:
            return L("A refresh is already running — try again when it finishes")
        case .toolUpdateInProgress:
            return L("jamf-cli is being updated — try again when it finishes")
        case .generateInProgress:
            return L("A report is being generated — try again when it finishes")
        case .mergeInProgress:
            return L("A workspace merge is running — try again when it finishes")
        case .retireInProgress:
            return L("Old schedule files are being retired — try again when it finishes")
        case .reduceInProgress:
            return L("Account names are being removed from saved snapshots — try again when it finishes")
        case .timingInProgress:
            return L("Source timing is running — try again when it finishes")
        }
    }
}

/// The files one Generate run wrote, in the order its formats wrote them (the workbook first),
/// and the config the first of them loaded, so `generateAll` seals the run once. The HTML and PDF
/// steps also leave the sources their report could not read (`unread`), which the run's result
/// carries to the Generate sheet.
final class RunArtifacts: Sendable {
    private let state = Mutex<(urls: [URL], config: ReportConfig?, unread: [UnreadSource])>(
        ([], nil, []))

    var urls: [URL] { state.withLock { $0.urls } }
    var config: ReportConfig? { state.withLock { $0.config } }
    var unread: [UnreadSource] { state.withLock { $0.unread } }

    /// Each source once, in the order first read: the HTML report and the PDF of one run say
    /// the same ones.
    func noteUnread(_ sources: [UnreadSource]) {
        state.withLock { for source in sources where !$0.unread.contains(source) {
            $0.unread.append(source)
        } }
    }

    func add(_ urls: [URL], config: ReportConfig) {
        state.withLock {
            $0.urls += urls
            if $0.config == nil { $0.config = config }
        }
    }

    /// `files` added to `run`, or, for a step that runs on its own (no `run`: the Overview's
    /// workbook, onboarding, the Reports screen's PDF and CSV exports), sealed now, so every
    /// report file the app writes is in a manifest.
    static func record(
        _ files: [URL], in run: RunArtifacts?, config: ReportConfig, profile: String,
        copiesLatest: Bool = true, onLine: @Sendable @escaping (CLIBridge.LogLine) -> Void
    ) async {
        if let run {
            run.add(files, config: config)
        } else {
            await ReportEngine.sealRun(
                artifacts: files, config: config, profile: profile, copiesLatest: copiesLatest,
                onLine: onLine)
        }
    }
}

/// Per-type result of a `generateAll` run.
/// Tracks successful and failed output types independently so the UI
/// can report partial success (e.g. "XLSX written, HTML failed").
struct GenerateAllResult: Sendable {
    var succeeded: [GenerateOutputType] = []
    /// The part of `succeeded` written without some sheets (the workbook's exit 7): the file
    /// is there, so it counts as written and its side effects stand, but it is not clean.
    var partial: [GenerateOutputType] = []
    var failed: [(type: GenerateOutputType, exitCode: Int32)] = []
    /// What the written HTML and PDF reports could not read, the HTML beside a workbook too: they
    /// have no sheets, so what they lack is named by source, not counted as sheets. The run is
    /// partial for one, also when every type asked for is whole.
    var unreadSources: [UnreadSource] = []
    /// Whether the workbook itself is short of sheets; false when a run is partial only for what
    /// the HTML beside it could not read.
    var workbookLacksSheets = true
    /// Why no workbook was saved, when the step says it better than its exit code.
    var workbookFailure: String?
    /// The CSV folder was asked for and not written, beside a workbook that was. It is in
    /// `failed`, and no exit code of the run explains it.
    var onlyCSVFolderMissing = false

    var allSucceeded: Bool { failed.isEmpty && partial.isEmpty && unreadSources.isEmpty }
    var anySucceeded: Bool { !succeeded.isEmpty }
    /// Every type was written, some without all their sheets or sources: a note, not a failure.
    var onlyPartial: Bool { failed.isEmpty && !allSucceeded }

    /// The run's exit as `runCollectThenGenerate` carries it: 1 when a type failed, 7 when
    /// every type was written but some without all their sheets or sources, else 0.
    var exitCode: Int32 {
        if allSucceeded { return 0 }
        return onlyPartial ? CLIBridge.exitCodePartialFailure : 1
    }
}

@MainActor
extension CLIBridge {
    /// Generate every requested output type from the cached snapshots. Iterates
    /// through ALL requested types, capturing per-type results — does NOT abort
    /// on first failure. A caller that wants fresh data collects first (the
    /// Generate sheet does, through `runCollectThenGenerate`).
    ///
    /// - Parameter schoolMode: When `true`, XLSX generation calls the school-generate
    ///   CLI command instead of the standard generate command. Other output types
    ///   (HTML, PDF) still use their standard paths — school HTML/PDF are not yet wired.
    /// - Parameter aiNarrative: F3 GUI-only AI executive narrative, threaded to the
    ///   XLSX and HTML generators (school/PDF/CSV paths ignore it). Default nil.
    /// - Note: With `html.with_workbook` on, the XLSX step writes the HTML report too, unless
    ///   `types` has `.html`: that run's HTML comes from the HTML step, once.
    func generateAll(
        types: Set<GenerateOutputType>,
        outputDir: URL?,
        profile: String,
        schoolMode: Bool = false,
        template: any ReportTemplate = FullInstanceTemplate(),
        aiNarrative: String? = nil,
        now: Date = Date(),
        onLine rawOnLine: @Sendable @escaping (LogLine) -> Void
    ) async -> GenerateAllResult {
        // Each format resolves the report folder; a refused `output_dir` is said once per run.
        let onLine = Self.droppingRepeatedFolderWarnings(rawOnLine)
        // Every format adds what it wrote; the run is sealed once, after the last one.
        let written = RunArtifacts()
        workbookFailure = nil
        // The workbook step's `generate` checkpoints too; the run names each drift once.
        // Every format of the run reads the patch history once, against this run's "now".
        let patchHistory = PatchHistoryShare()
        patchHistory.adopt(now: now)
        return await PatchVelocityBuilder.$runShare.withValue(patchHistory) {
          await SharedConfigPin.announcingOnce {
            SharedConfigPin.checkpoint(profile: profile, onLine: onLine)
            var result = await Self.runGenerateAll(
                types: types,
                onLine: onLine,
                generateXLSX: {
                    if schoolMode {
                        return try await self.schoolGenerate(
                            profile: profile, outputDir: outputDir,
                            csvFolder: types.contains(.csvFolder),
                            now: now, written: written, onLine: onLine)
                    }
                    // A chosen HTML format is the run's one HTML report; `html.with_workbook`
                    // would write a second.
                    return try await self.generate(
                        profile: profile, template: template,
                        outputDir: outputDir, aiNarrative: aiNarrative,
                        htmlWithWorkbook: !types.contains(.html),
                        csvFolder: types.contains(.csvFolder), now: now, written: written,
                        onLine: onLine
                    )
                },
                generateHTML: {
                    let outURL = try self.reportFileURL(
                        profile: profile, outputDir: outputDir, type: .html, onLine: onLine)
                    return try await self.generateHTML(
                        profile: profile, outFile: outURL.path, template: template,
                        aiNarrative: aiNarrative, written: written, onLine: onLine
                    )
                },
                generatePDF: {
                    let outURL = try self.reportFileURL(
                        profile: profile, outputDir: outputDir, type: .pdf, onLine: onLine)
                    return try await self.generatePDF(
                        profile: profile, outFile: outURL.path, template: template,
                        written: written, onLine: onLine
                    )
                },
                generateCSV: {
                    // A chosen folder takes the CSV too, so the run's files share one folder.
                    let outURL = try outputDir.map { _ in
                        try self.reportFileURL(
                            profile: profile, outputDir: outputDir, type: .csv, onLine: onLine)
                    }
                    return try await self.exportInventoryCSV(
                        profile: profile, outFile: outURL?.path, written: written, onLine: onLine
                    )
                },
                tighten: { await WorkspacePermissionHardener.tightenOffMain(profile: profile) }
            )
            let files = written.urls
            if !files.isEmpty {
                await ReportEngine.sealRun(
                    artifacts: files, config: written.config, profile: profile, onLine: onLine)
            }
            result.unreadSources = written.unread
            result.workbookLacksSheets = self.workbookLacksSheets
            // One CSV per tab: whole when the workbook is, whatever its HTML lacks.
            if !result.workbookLacksSheets { result.partial.removeAll { $0 == .csvFolder } }
            // The workbook step ends well without the folder, whose own [warn] line says why. A
            // folder that was asked for as a format is not one that was generated.
            if !self.csvFolderWritten, result.succeeded.contains(.csvFolder) {
                result.succeeded.removeAll { $0 == .csvFolder }
                result.partial.removeAll { $0 == .csvFolder }
                result.failed.append((.csvFolder, 1))
                result.onlyCSVFolderMissing = true
            }
            result.workbookFailure = self.workbookFailure?.localizedDescription
            return result
          }
        }
    }

    /// `onLine` with repeats of the folder warnings dropped, so one run that collects and writes
    /// several formats says each once: the refused `output_dir` (`WorkspacePaths.reportsDir`)
    /// and a linked folder (`linkedRunWarning`). State lives in the returned closure, so every
    /// run starts fresh.
    nonisolated static func droppingRepeatedFolderWarnings(
        _ onLine: @Sendable @escaping (LogLine) -> Void
    ) -> @Sendable (LogLine) -> Void {
        let seen = Mutex(Set<String>())
        let linked = Set(WorkspacePaths.linkedRunWarnings.map { "[warn] \($0)" })
        return { line in
            if line.text.hasPrefix("[warn] output.output_dir") || linked.contains(line.text),
               !seen.withLock({ $0.insert(line.text).inserted }) { return }
            onLine(line)
        }
    }

    /// Orchestration core of `generateAll`, with the side-effecting operations
    /// (the XLSX/HTML/PDF/CSV generators, the permission sweep) injected as
    /// closures. `generateAll` wires the real `CLIBridge` methods; tests inject
    /// stubs returning synthetic exit codes to exercise the partial-success
    /// branches without a live jamf-cli.
    ///
    /// Contract: every type in `types` ends up in exactly one of
    /// `result.succeeded` or `result.failed` (a workbook written without some sheets is in
    /// `succeeded`, and in `partial` as well). A generator throw records that
    /// type as failed and execution continues to the next format.
    ///
    /// `CLIBridge` is `final` and its generator methods are intentionally not
    /// behind the `CLICommand`/`CLIExecutor` protocol (ADR-W21 Hybrid scope), so
    /// this closure seam is the minimal injection point — it changes no method
    /// signatures and no call sites (Epic #102, item #3).
    static func runGenerateAll(
        types: Set<GenerateOutputType>,
        onLine: @Sendable @escaping (LogLine) -> Void,
        generateXLSX: () async throws -> Int32,
        generateHTML: () async throws -> Int32,
        generatePDF: () async throws -> Int32,
        generateCSV: () async throws -> Int32,
        tighten: () async -> Void
    ) async -> GenerateAllResult {
        var result = GenerateAllResult()

        // XLSX is the canonical workbook output. The CSV folder is written by the same run
        // from the same tabs, so asking for it runs the workbook step and shares its outcome.
        let workbookTypes = [GenerateOutputType.xlsx, .csvFolder].filter(types.contains)
        if !workbookTypes.isEmpty {
            do {
                let code = try await generateXLSX()
                for type in workbookTypes {
                    if CLIBridge.reportWasWritten(exit: code) {
                        result.succeeded.append(type)
                        if code != 0 { result.partial.append(type) }
                    } else {
                        result.failed.append((type, code))
                    }
                }
            } catch {
                onLine(CLIBridge.LogLine(timestamp: Date(), level: .fail,
                    text: "[fatal] generate failed: \(error.englishDescription)"))
                // -1: no process exit code (pre-spawn failure)
                result.failed.append(contentsOf: workbookTypes.map { ($0, -1) })
                // Continue to next format — do not return.
            }
        }

        // HTML executive summary.
        if types.contains(.html) {
            do {
                let code = try await generateHTML()
                if CLIBridge.reportWasWritten(exit: code) {
                    result.succeeded.append(.html)
                    if code != 0 { result.partial.append(.html) }
                } else {
                    result.failed.append((.html, code))
                }
            } catch {
                onLine(CLIBridge.LogLine(timestamp: Date(), level: .fail,
                    text: "[fatal] html generate failed: \(error.englishDescription)"))
                result.failed.append((.html, -1)) // -1: no process exit code (pre-spawn failure)
            }
        }

        // PDF paginated report.
        if types.contains(.pdf) {
            do {
                let code = try await generatePDF()
                if CLIBridge.reportWasWritten(exit: code) {
                    result.succeeded.append(.pdf)
                    if code != 0 { result.partial.append(.pdf) }
                } else {
                    result.failed.append((.pdf, code))
                }
            } catch {
                onLine(CLIBridge.LogLine(timestamp: Date(), level: .fail,
                    text: "[fatal] pdf generate failed: \(error.englishDescription)"))
                result.failed.append((.pdf, -1)) // -1: no process exit code (pre-spawn failure)
            }
        }

        // CSV inventory export.
        if types.contains(.csv) {
            do {
                let code = try await generateCSV()
                if code == 0 {
                    result.succeeded.append(.csv)
                } else {
                    result.failed.append((.csv, code))
                }
            } catch {
                onLine(CLIBridge.LogLine(timestamp: Date(), level: .fail,
                    text: "[fatal] csv export failed: \(error.englishDescription)"))
                result.failed.append((.csv, -1)) // -1: no process exit code (pre-spawn failure)
            }
        }

        // Tighten permissions on files written above (C-01/C-03/C-04). All paths
        // (ReportEngine XLSX, native HTML, PDF) are now Swift; each respects the
        // process umask, so the sweep normalises any 0644 files to 0600.
        if result.anySucceeded {
            await tighten()
        }

        return result
    }

    /// List the Extension Attributes configured on the active jamf-cli tenant.
    ///
    /// Not yet wired — throws `CLIBridgeError.notImplemented` so callers can surface
    /// a meaningful error instead of silently showing an empty list.
    /// Wire to `jamf-cli -p <profile> pro computer-extension-attributes list --output json`
    /// when that command is available.
    nonisolated func listExtensionAttributes(profile: String) async throws -> [ExtensionAttribute] {
        throw CLIBridgeError.notImplemented(
            L("listExtensionAttributes: wire jamf-cli pro computer-extension-attributes list --output json")
        )
    }

    // MARK: - Private helpers

    /// `<ExportNaming.stem>_<time>.<ext>` in the folder the Generate sheet chose, else in the
    /// folder the workbook goes to (`WorkspacePaths.reportsDir`), so one Generate puts every
    /// file in one place.
    @MainActor
    private func reportFileURL(
        profile: String, outputDir: URL?, type: GenerateOutputType,
        onLine: @Sendable @escaping (LogLine) -> Void
    ) throws -> URL {
        guard let dir = outputDir ?? WorkspacePaths.reportsDir(for: profile, onLine: onLine) else {
            throw ReportEngineError.reportFolderUnavailable(profile)
        }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            let path = dir.path
            let desc = error.englishDescription
            AppLogger.cli.warning("""
                reportFileURL: could not create \(path, privacy: .private): \
                \(desc, privacy: .private)
                """)
        }
        let stem = ExportNaming.stem(
            for: type, profile: profile, schoolMode: false,
            prefix: ExportNaming.filePrefix(profile: profile))
        let ext = type.rawValue.lowercased()
        return dir.appendingPathComponent("\(stem)_\(ExportNaming.timestamp()).\(ext)")
    }

}
