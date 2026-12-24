import Foundation

// MARK: - SheetSkippable

/// Marker protocol for errors that represent absent-but-expected data.
///
/// When a sheet writer throws a `SheetSkippable` error the loop treats it as
/// a graceful skip — the sheet is omitted from the workbook but the run is
/// **not** marked partial. This mirrors Python's `RuntimeError`-skip semantics:
/// `CoreDashboardError.noCachedData` and `SchoolDashboardError.noCachedData`
/// both conform so tenants without specific jamf-cli snapshots don't generate
/// spurious partial-success reports.
///
/// Genuine unexpected failures (decode bugs, type mismatches, I/O errors on
/// data that *is* present) should not conform — they land in `SheetFailure`
/// and trigger the `[partial]` log line.
///
/// Every conformer states its reason in plain words (`skipReason`, no default), so a `[skip]`
/// line never prints an enum case or a generic "The operation couldn't be completed"
/// (`SheetRegistry.skipLine(sheet:error:)` is the one formatter).
protocol SheetSkippable: Error {
    var skipReason: String { get }
}

// MARK: - SheetFailure

/// Records a sheet that failed with an unexpected error during a generate run.
///
/// The `error` string follows the Python convention `"<ErrorType>: <message>"`
/// so downstream consumers (log parsers, run-summary readers) can handle both
/// engines uniformly.
struct SheetFailure: Sendable {
    /// The sheet name as it appears in `sheetPlan`.
    let sheet: String
    /// Serialized error: `"\(type(of: error)): \(error.englishDescription)"`.
    let error: String
    /// The error's own sentence, for a failure the run reports itself: its `[fail]` line is not an
    /// unexpected error, and says so in plain words.
    var plain: String? = nil
    /// The writer wrote its own tab with the sentence that says what it could not read and then
    /// threw (`LeavesNoteTab`), so the saved workbook keeps that tab. A failed sheet without it
    /// is left out of the saved workbook, half-written or not (`SheetsConfig.leavingOut`).
    var keepsTab = false
}

/// The one signal that a failed sheet's tab stays in the saved workbook: the error a writer
/// throws after it wrote the tab's own note ("could not be read, so ... is not listed"), so a
/// reader of the workbook alone learns what the run log says. Every other error leaves the
/// sheet's tab out, since rows written before the throw would read as the whole answer.
protocol LeavesNoteTab: Error {}

extension SheetsConfig {
    /// These lists with each failed sheet that keeps no tab added to `skip`, for
    /// `Workbook.arrange(by:)`: the tab of a sheet that failed is left out of the saved workbook,
    /// and `only`, `order` and the names of every other tab stay as configured. A failure the run
    /// itself reports (`plain`) names a file: a custom EA's tab can have that name and is no
    /// failed sheet.
    func leavingOut(_ failures: [SheetFailure]) -> SheetsConfig {
        let dropped = failures.filter { !$0.keepsTab && $0.plain == nil }.map(\.sheet)
        guard !dropped.isEmpty else { return self }
        return SheetsConfig(only: only, skip: (skip ?? []) + dropped, order: order)
    }
}

extension Workbook {
    /// The last step before a save, for the Jamf Pro and the Jamf School workbook: the configured
    /// lists, less the sheets that failed. When that leaves no tab it throws, so a run whose every
    /// sheet failed saves no file: one with nothing in it would count as the newest report.
    func arrange(by sheets: SheetsConfig, leavingOut failures: [SheetFailure]) throws {
        arrange(by: sheets.leavingOut(failures))
        // A failure the run itself reports (`plain`) is a damaged file, not a sheet.
        let failed = failures.filter { $0.plain == nil }.map(\.sheet)
        guard worksheets.isEmpty, !failed.isEmpty else { return }
        throw ReportEngineError.noSheetWritten(failed)
    }

    /// Names the sheets a partial run left out, on the front page, for a reader who has the file
    /// and not the run log: one row under its table, only when a sheet was left out. The front
    /// page is the Cover, or School Overview in a Jamf School workbook. When the settings leave
    /// it out nothing is written: under another tab's rows a sentence would read as one of them.
    /// A failure that may keep its tab is named when there is none: some writers throw it before
    /// they add one.
    func noteLeftOut(_ failures: [SheetFailure]) {
        let names = failures.filter {
            $0.plain == nil && !($0.keepsTab && sheet(named: $0.sheet) != nil)
        }.map(\.sheet)
        guard !names.isEmpty,
              let front = sheet(named: "Cover") ?? sheet(named: "School Overview") else { return }
        front.write(
            "Not in this workbook: \(names.joined(separator: ", ")) (could not be built in this "
                + "run; the run log says why)",
            row: (front.cells.map(\.row).max() ?? 0) + 2, col: 0, format: .cell)
    }
}

// MARK: - SheetRegistry

/// Maps `SheetID` values to the write closures exposed by `CoreDashboard.sheetPlan`.
///
/// The registry is built once per generate run from the dashboard's `sheetPlan` —
/// a flat list of `(name: String, write: () throws -> Void)` tuples. The registry
/// indexes those closures by `SheetID.rawValue` so the engine can iterate
/// `template.includedSheets` and dispatch in template order rather than plan order.
///
/// Unknown IDs (i.e., `SheetID` values not present in the plan) are skipped with
/// a warning. This is the expected path for template entries that reference sheets
/// planned for a future sprint — graceful degradation keeps the workbook valid.
/// - Note: `@unchecked Sendable` because the stored closures are plain
///   `() throws -> Void` (not `@Sendable`). Safety is guaranteed by construction:
///   the registry is built once synchronously, then used read-only within a single
///   structured-concurrency task. No concurrent access occurs.
struct SheetRegistry: @unchecked Sendable {

    /// The failure entry for a sheet that threw an unexpected error. The label carries the
    /// readable message; `String(reflecting:)` goes to the private log so a decoding error keeps
    /// its coding path.
    static func failure(sheet: String, error: any Error) -> SheetFailure {
        AppLogger.report.error(
            "sheet \(sheet, privacy: .public) failed: \(String(reflecting: error), privacy: .private)")
        return SheetFailure(
            sheet: sheet, error: failureText(error), keepsTab: error is LeavesNoteTab)
    }

    /// The text `failure(sheet:error:)` carries, for a caller that compares before it logs one.
    static func failureText(_ error: any Error) -> String {
        "\(type(of: error)): \(error.englishDescription)"
    }

    /// The `[fail]` line of a failure, to the run log when there is one, else to stdout. One
    /// formatter for a sheet that threw and for a failure the run itself reports.
    static func emit(_ failure: SheetFailure, onLine: (@Sendable (CLIBridge.LogLine) -> Void)?) {
        let text = "  [fail] \(failure.sheet): " + (failure.plain
            ?? "unexpected error — \(failure.error)")
        if let onLine {
            onLine(.init(timestamp: Date(), level: .fail, text: text))
        } else {
            print(text)
        }
    }

    /// `[skip] <sheet>: <reason>`, shared by the Jamf Pro and Jamf School sheet loops.
    static func skipLine(sheet: String, error: any SheetSkippable) -> String {
        "[skip] \(sheet): \(error.skipReason)"
    }

    // MARK: - Types

    /// A write closure captured from `CoreDashboard.sheetPlan`.
    ///
    /// Not marked `@Sendable` because `sheetPlan` returns plain `() throws -> Void`
    /// closures that capture a copy of the `Sendable` struct. These are used
    /// synchronously within a single structured-concurrency task — no cross-actor
    /// boundary is crossed during dispatch.
    typealias WriteAction = () throws -> Void

    // MARK: - Storage

    // `@unchecked Sendable` is safe here: actions are write-once at init, read-only
    // after construction, and only invoked from the engine's async task.
    private let actions: [String: WriteAction]

    // MARK: - Init

    /// Build a registry from a sheet plan array.
    ///
    /// - Parameter plan: The `sheetPlan` from `CoreDashboard` — ordered tuples of
    ///   `(name: String, write: () throws -> Void)`. The registry indexes by name,
    ///   so order in `plan` does not matter here; template sheet order governs output.
    init(plan: [(name: String, write: () throws -> Void)]) {
        var map: [String: WriteAction] = [:]
        for (name, action) in plan {
            map[name] = action
        }
        self.actions = map
    }

    // MARK: - Dispatch

    /// Write the sheets listed in `template.includedSheets`, in template order, less the ones
    /// `sheets` (config.yaml) leaves out, so a skipped sheet never runs and cannot fail the run.
    ///
    /// For each `SheetID` in `template.includedSheets`:
    /// - If the registry contains a matching write action, it is called.
    /// - If the action throws a `SheetSkippable` error (e.g. `noCachedData`),
    ///   the sheet is left out with an `[skip]` line naming the missing snapshot (to `onLine`
    ///   too, so the app's run log shows it) — expected-absent data is not a failure.
    /// - If the action throws any other error, the sheet is recorded in `failures`
    ///   and a `[fail]` line is printed — unexpected errors surface as partial-success.
    /// - If the `SheetID.rawValue` has no entry in the registry, a warning is
    ///   printed and the ID is added to the returned `unimplemented` list.
    ///
    /// Returns the names of all sheets successfully written, any that failed
    /// unexpectedly, and any `SheetID`s with no registered writer.
    @discardableResult
    func writeSelected(
        template: any ReportTemplate, sheets: SheetsConfig = SheetsConfig(),
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) -> (written: [String], failures: [SheetFailure], unimplemented: [SheetID]) {
        var written: [String] = []
        var failures: [SheetFailure] = []
        var unimplemented: [SheetID] = []
        let planned = template.includedSheets.map { (name: $0.rawValue, write: $0) }
        for sheetID in sheets.applyTo(planned).map(\.write) {
            let name = sheetID.rawValue
            guard let action = actions[name] else {
                let text = "[warn] SheetRegistry: no writer registered for SheetID '\(name)' " +
                    "(template: \(template.identifier)). Add a sheet writer to CoreDashboard."
                if let onLine {
                    onLine(.init(timestamp: Date(), level: .warn, text: text))
                } else {
                    print(text)
                }
                unimplemented.append(sheetID)
                continue
            }
            do {
                try action()
                written.append(name)
            } catch let skippable as SheetSkippable {
                // Data absent or expected-missing — omit sheet, not a failure.
                let msg = SheetRegistry.skipLine(sheet: name, error: skippable)
                // The run log carries it when there is one; printing it too doubled it in the CLI.
                if let onLine {
                    onLine(.init(timestamp: Date(), level: .info, text: msg))
                } else {
                    print("  " + msg)
                }
            } catch {
                let failure = SheetRegistry.failure(sheet: name, error: error)
                failures.append(failure)
                SheetRegistry.emit(failure, onLine: onLine)
            }
        }
        return (written, failures, unimplemented)
    }
}
