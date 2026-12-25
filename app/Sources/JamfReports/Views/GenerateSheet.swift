import SwiftUI
import AppKit
import Combine

// GenerateOutputType is defined in Models/Models.swift.

// MARK: - Sheet state (extracted for testability)

/// Observable model backing GenerateSheet. Extracted so it can be unit-tested
/// without instantiating a SwiftUI view.
@MainActor
@Observable
final class GenerateSheetState {
    var selectedTypes: Set<GenerateOutputType> = [.xlsx]
    var collectFresh: Bool = true
    /// Set once the user toggles Collect fresh, so the freshness check leaves it alone.
    private var collectFreshChosen = false
    /// When true, run a Health Audit before generating so audit-derived
    /// workbook content reflects this run. Persisted via the same UserDefaults
    /// key OverviewView's quick "Generate Report" button reads, so the
    /// preference applies consistently to both generate flows.
    var includeAudit: Bool = AppSupport.defaults.bool(forKey: GenerateSheetState.includeAuditKey) {
        didSet { AppSupport.defaults.set(includeAudit, forKey: GenerateSheetState.includeAuditKey) }
    }
    nonisolated static let includeAuditKey = "includeAuditInGenerate"
    var customOutputDir: URL? = nil
    /// Where the generators write with no folder chosen: `output.output_dir` as
    /// `WorkspacePaths.reportsDir` resolves it. Nil until the sheet has read it.
    var configuredOutputDir: URL? = nil
    /// `html.with_workbook` as config.yaml holds it. False until the sheet has read it.
    var htmlWithWorkbook: Bool = false
    /// `output.csv_folder` as config.yaml holds it. False until the sheet has read it.
    var csvFolderConfigured: Bool = false
    /// `output.file_prefix`, read with the other output options, for "What will be written".
    var filePrefix: String = ExportNaming.defaultFilePrefix
    var folderPickerError: String? = nil
    var logLines: [CLIBridge.LogLine] = []
    var isRunning: Bool = false
    var completedCount: Int = 0
    var completedFiles: [URL] = []
    var errorMessage: String? = nil
    /// `errorMessage` is the note that a report was written without some sheets, not a failure:
    /// shown as a warning with no Retry.
    var errorIsPartialNote = false

    /// T-13 integrity envelope: hashes captured from the run log, keyed by
    /// artifact basename. Populated by `appendLine` when it sees a sentinel
    /// `[ok] sha256: <64hex> <basename>` line emitted by the engine.
    /// Surfaced in the completion banner and exposed to copy-to-clipboard.
    var generatedHashes: [String: String] = [:]

    /// Identifier of the currently selected report template.
    /// Kept for the sheet's lifetime; each open starts on Full Instance, or School.
    var selectedTemplateID: String = FullInstanceTemplate().identifier

    /// A Jamf School workspace (2.10): the School template is the only one with data there,
    /// and it writes a workbook (and its CSV folder) only: there is no School HTML, PDF or
    /// inventory CSV report.
    var schoolWorkspace = false {
        didSet {
            guard schoolWorkspace else { return }
            selectedTemplateID = SchoolTemplate().identifier
            selectedTypes = [.xlsx]
        }
    }

    /// A Protect-only environment (no Jamf Pro): the Jamf Pro templates and `pro audit` have no
    /// data there, so only the Custom template (which can pick the Protect sheets) is offered.
    nonisolated static let customTemplateID = "custom"
    /// A Jamf School workspace has no Jamf Pro either, but keeps its School template.
    var noJamfPro = false {
        didSet {
            guard noJamfPro, !schoolWorkspace else { return }
            selectedTemplateID = Self.customTemplateID
        }
    }

    /// The engine will write the Cover and Protect workbook only: a Protect-only workspace whose
    /// `profiles.protect` this Mac has confirmed (`EnvironmentProfiles.showsProtectOnlyReport`,
    /// the engine's own test). Not `noJamfPro`: that is also true of an unconfirmed peer edit and
    /// of a Platform-only workspace, whose workbook is the full one.
    var protectOnlyWorkbook = false

    var offeredTypes: [GenerateOutputType] {
        schoolWorkspace ? [.xlsx, .csvFolder]
            : protectOnlyWorkbook ? GenerateOutputType.allCases.filter { $0 != .csv }
            : Array(GenerateOutputType.allCases)
    }

    var offeredTemplates: [any ReportTemplate] {
        schoolWorkspace ? [SchoolTemplate()]
            : noJamfPro ? TemplateResolver.allTemplates.filter { $0.identifier == Self.customTemplateID } : TemplateResolver.allTemplates
    }

    /// The sheet groups the Custom template's checklist lists. A Protect-only workbook
    /// lists the sheets it can hold (`CoreDashboard.protectOnlySheetIDs`): a Jamf Pro
    /// sheet picked there would be left out of the workbook.
    var offeredSheetGroups: [CustomSheetGroup] {
        guard protectOnlyWorkbook, !schoolWorkspace else { return CustomSheetGroup.allGroups }
        let kept = Set(CoreDashboard.protectOnlySheetIDs)
        return CustomSheetGroup.allGroups.compactMap { group in
            let sheets = group.sheets.filter(kept.contains)
            return sheets.isEmpty ? nil : CustomSheetGroup(name: group.name, sheets: sheets)
        }
    }

    /// Custom sheet selection for the "custom" template, persisted across app launches
    /// via UserDefaults. Stored, not computed over UserDefaults, so `@Observable` sees a
    /// tap. The serialized order is rawValue-alphabetical (`.sorted()`), not tap order.
    var customSelectedSheets: Set<SheetID> = GenerateSheetState.savedCustomSelection() {
        didSet {
            let raw = customSelectedSheets.map(\.rawValue).sorted().joined(separator: ",")
            AppSupport.defaults.set(raw, forKey: Self.customSheetsKey)
        }
    }

    nonisolated static let customSheetsKey = "generateSheetCustomSelection"

    /// The ticked sheets the checklist offers. A pick saved in another workspace stays saved,
    /// but a Protect-only workbook cannot hold it.
    var pickedSheets: Set<SheetID> {
        customSelectedSheets.intersection(offeredSheetGroups.flatMap(\.sheets))
    }

    /// The line under a format's name. A Protect-only workbook holds no other sheets.
    func description(of type: GenerateOutputType) -> String {
        type == .xlsx && protectOnlyWorkbook && !schoolWorkspace
            ? L("Cover and Protect sheets") : type.description
    }

    nonisolated static func savedCustomSelection() -> Set<SheetID> {
        let raw = AppSupport.defaults.string(forKey: customSheetsKey) ?? ""
        return Set(raw.split(separator: ",").compactMap { SheetID(rawValue: String($0)) })
    }

    /// The resolved template for the current selection. Always a known template —
    /// unknown identifiers fall back to Executive via `TemplateResolver`. Custom lists its
    /// sheets in the stored rawValue order: the engine writes them in template order.
    var resolvedTemplate: any ReportTemplate {
        if selectedTemplateID == "custom" {
            return TemplateResolver.resolveCustom(
                sheets: pickedSheets.sorted { $0.rawValue < $1.rawValue })
        }
        return TemplateResolver.resolve(identifier: selectedTemplateID)
    }

    /// True when generation can proceed: output type selected, not running, no folder error,
    /// and if custom template is selected, at least one sheet is chosen.
    var canGenerate: Bool {
        let hasOutputType = !selectedTypes.isEmpty
        let notRunning = !isRunning
        let noFolderError = folderPickerError == nil
        let customSelectionValid = selectedTemplateID != "custom" || !pickedSheets.isEmpty

        return hasOutputType && notRunning && noFolderError && customSelectionValid
    }

    /// The sheet closes while idle only: a run would carry on out of sight.
    var canDismiss: Bool { !isRunning }

    func toggleCollectFresh() {
        collectFresh.toggle()
        collectFreshChosen = true
    }

    /// Sets Collect fresh the way the Overview decides to collect: off while the snapshots
    /// are fresh, on when they are stale or absent. A choice the user already made stands.
    func applySnapshotFreshness(_ decision: SnapshotFreshness.Decision) {
        guard !collectFreshChosen, !isRunning else { return }
        if case .fresh = decision {
            collectFresh = false
        } else {
            collectFresh = true
        }
    }

    /// What one Generate press asks for, read from the controls when it is pressed.
    struct Request: Sendable {
        let types: Set<GenerateOutputType>
        let template: any ReportTemplate
        let collectFirst: Bool
        let runsAudit: Bool
        let outputDir: URL?
        /// The School template's workbook comes from the School generator.
        let schoolMode: Bool
        /// The narrative describes Jamf Pro snapshots, which a School report does not read.
        let asksForNarrative: Bool
    }

    func request() -> Request {
        let school = schoolMode
        return Request(
            types: selectedTypes, template: resolvedTemplate, collectFirst: collectFresh,
            // `pro audit` is a Jamf Pro command; the School workbook reads no audit.
            runsAudit: includeAudit && !school && !noJamfPro, outputDir: customOutputDir,
            schoolMode: school, asksForNarrative: !school)
    }

    /// True for the School template, whose workbook the School generator writes.
    var schoolMode: Bool { selectedTemplateID == SchoolTemplate().identifier }

    /// True when this run writes the HTML report because `html.with_workbook` is on: a Jamf Pro
    /// workbook is written (asked for, or the one the CSV folder comes from) and HTML is not
    /// asked for, since a chosen HTML format is the one HTML report.
    var writesHTMLWithWorkbook: Bool {
        htmlWithWorkbook && !selectedTypes.isDisjoint(with: [.xlsx, .csvFolder])
            && !selectedTypes.contains(.html) && !schoolMode
    }

    /// True when this run writes the CSV folder because `output.csv_folder` is on: a workbook is
    /// asked for and the format is not ticked (ticked, it has its own line).
    var writesCSVFolderFromConfig: Bool {
        csvFolderConfigured && selectedTypes.contains(.xlsx) && !selectedTypes.contains(.csvFolder)
    }

    /// The "What will be written" line for the HTML report that goes with the workbook.
    nonisolated static func htmlWithWorkbookLine(
        profile: String, prefix: String = ExportNaming.defaultFilePrefix
    ) -> String {
        let stem = ExportNaming.stem(for: .xlsx, profile: profile, schoolMode: false, prefix: prefix)
        return L("\(stem)_<date>.html (the HTML report, written with every workbook)")
    }

    /// What one format writes, as "What will be written" lists it: the stem the generators
    /// write (`ExportNaming.stem`) and what they write beside it.
    nonisolated static func writtenFiles(
        for type: GenerateOutputType, profile: String, schoolMode: Bool,
        prefix: String = ExportNaming.defaultFilePrefix
    ) -> String {
        let stem = ExportNaming.stem(
            for: type, profile: profile, schoolMode: schoolMode, prefix: prefix)
        let name = "\(stem)_<date>.\(type.rawValue.lowercased())"
        switch type {
        case .csvFolder: return L("\(stem)_<date>_csv/ (one .csv per workbook tab, with the workbook)")
        case .xlsx where schoolMode: return L("\(name) + integrity sidecar (.sha256)")
        case .xlsx: return L("\(name) + integrity sidecar (.sha256, manifest)")
        case .html, .pdf: return L("\(name) + integrity manifest")
        case .csv: return name
        }
    }

    /// `CLIBridge.generateAll(types:outputDir:profile:schoolMode:template:aiNarrative:onLine:)`,
    /// injected so a test sees what the sheet hands it.
    typealias GenerateAll = @MainActor (
        Set<GenerateOutputType>, URL?, String, Bool, any ReportTemplate, String?,
        @escaping @Sendable (CLIBridge.LogLine) -> Void
    ) async -> GenerateAllResult

    /// Runs `request` in the Overview's order (`CLIBridge.runCollectThenGenerate`): the
    /// collect when asked for, then the narrative, which reads the snapshots that collect
    /// wrote, then every format. A refused or failed collect generates nothing and says why.
    static func perform(
        _ request: Request,
        profile: String,
        onLine: @escaping @Sendable (CLIBridge.LogLine) -> Void,
        collect: () async throws -> Int32,
        narrative: @escaping () async -> String?,
        generateAll: GenerateAll
    ) async -> (count: Int, message: String?, isPartialNote: Bool) {
        var result: GenerateAllResult?
        var collectExit: Int32?
        do {
            let exit = try await CLIBridge.runCollectThenGenerate(
                collect: {
                    guard request.collectFirst else { return 0 }
                    return try await collect()
                },
                narrative: request.asksForNarrative ? narrative : nil,
                collectStopped: { collectExit = $0 },
                generate: { aiNarrative in
                    let generated = await generateAll(
                        request.types, request.outputDir, profile, request.schoolMode,
                        request.template, aiNarrative, onLine)
                    result = generated
                    return generated.exitCode
                }
            )
            if let result { return summarize(result) }
            let reason = CLIBridge.explainExit(collectExit ?? exit, operation: L("Collect"))
            return (0, Self.withCachedSnapshotsHint(reason), false)
        } catch {
            let reason = CLIBridge.explainOperationError(error, operation: L("Collect"))
            // A refusal never started a collect; the cached-snapshot hint applies to failures.
            guard !CLIBridgeError.isCollectRefusal(error) else { return (0, reason, false) }
            return (0, Self.withCachedSnapshotsHint(reason), false)
        }
    }

    private static func withCachedSnapshotsHint(_ text: String) -> String {
        L("\(text) Uncheck \u{201C}Collect fresh data first\u{201D} to generate from cached snapshots.")
    }

    /// Resolved output directory for display: the chosen folder, else the configured one,
    /// else the profile default.
    func resolvedOutputDir(for profile: String) -> URL {
        if let dir = customOutputDir ?? configuredOutputDir { return dir }
        let fallback = ProfileService.workspaceURL(for: profile)
            ?? WorkspaceRootStore.defaultRoot
        return fallback.appendingPathComponent("Generated Reports", isDirectory: true)
    }

    func appendLine(_ line: CLIBridge.LogLine) {
        logLines.append(line)
        // Match `[ok] sha256: <64hex> <basename>` exactly — Engine emits this
        // for every artifact wrapped in a T-13 integrity envelope.
        if let parsed = GenerateSheetState.parseSHA256LogLine(line.text) {
            generatedHashes[parsed.filename] = parsed.hash
        }
    }

    /// Parse a sentinel SHA-256 log line into `(hash, basename)`.
    /// Returns `nil` if the line doesn't match the expected shape so unrelated
    /// log lines (other `[ok]` lines, free-form messages) flow through untouched.
    /// `nonisolated` because the implementation is a pure function over the
    /// input string — callers from any actor context can invoke it.
    nonisolated static func parseSHA256LogLine(_ text: String) -> (hash: String, filename: String)? {
        let prefix = "[ok] sha256: "
        guard text.hasPrefix(prefix) else { return nil }
        let tail = String(text.dropFirst(prefix.count))
        // Expected: <64 hex chars><space><filename>
        guard let spaceIdx = tail.firstIndex(of: " ") else { return nil }
        let hashCandidate = String(tail[..<spaceIdx])
        guard hashCandidate.count == 64,
              hashCandidate.allSatisfy({ $0.isHexDigit }) else { return nil }
        let filename = String(tail[tail.index(after: spaceIdx)...])
            .trimmingCharacters(in: .whitespaces)
        guard !filename.isEmpty else { return nil }
        return (hashCandidate, filename)
    }

    /// What the footer says while something else holds Generate back, or nil when nothing does.
    /// `status` names a collect that set one; otherwise the refusal says what is running.
    nonisolated static func waitingMessage(
        isRunning: Bool, refusal: CLIBridgeError?, status: String?
    ) -> String? {
        guard !isRunning, let refusal else { return nil }
        if let status { return L("Waiting for: \(status)") }
        switch refusal {
        case .generateInProgress: return L("Waiting for: a report to finish")
        case .toolUpdateInProgress: return L("Waiting for: the jamf-cli update to finish")
        case .tickLockHeld: return L("Waiting for: a scheduled run to finish")
        case .mergeInProgress: return L("Waiting for: a workspace merge to finish")
        default: return L("Waiting for: a refresh to finish")
        }
    }

    /// The footer button labels. Done keeps its name while a run goes (the button is disabled
    /// then), so only Generate says Running.
    nonisolated static func footerTitles(isRunning: Bool) -> (dismiss: String, generate: String) {
        (L("Done"), isRunning ? L("Running\u{2026}") : L("Generate"))
    }

    /// The line that closes the health audit run before a generate: `[ok]` after exit 0,
    /// else a `[warn]` naming the cause. The run goes on with the cached audit either way.
    nonisolated static func auditResultLine(exitCode: Int32) -> CLIBridge.LogLine {
        if exitCode == 0 {
            return .init(timestamp: Date(), level: .ok,
                         text: "[ok] health audit finished; the report uses its findings")
        }
        let cause = exitCode == CLIBridge.exitCodePartialFailure
            ? L("health audit finished with partial results (exit 7); some findings may be missing")
            : CLIBridge.explainExit(exitCode, operation: L("health audit"))
        return .init(timestamp: Date(), level: .warn,
                     text: "[warn] \(cause) Continuing with the cached audit data.")
    }

    /// A refusal that starts nothing: it replaces any note of the last run, so a partial run's
    /// amber note does not word it.
    func refuse(_ message: String) {
        errorMessage = message
        errorIsPartialNote = false
    }

    func reset() {
        logLines = []
        isRunning = false
        completedCount = 0
        completedFiles = []
        errorMessage = nil
        errorIsPartialNote = false
        generatedHashes = [:]
    }

    /// What a run says is short in what it wrote: the sheets a workbook lacks (exit 7), and the
    /// sources an HTML report or PDF could not read, one sentence each. A report has no sheets,
    /// so its shortfall is never put as sheets.
    nonisolated private static func partialNote(_ result: GenerateAllResult) -> String {
        var sentences: [String] = []
        if result.workbookLacksSheets,
           result.onlyCSVFolderMissing
            || result.partial.contains(where: { $0 != .html && $0 != .pdf }) {
            sentences.append(CLIBridge.reportPartialNote)
        }
        if !result.unreadSources.isEmpty
            || result.partial.contains(where: { $0 == .html || $0 == .pdf }) {
            sentences += result.unreadSources.isEmpty
                ? [CLIBridge.reportUnreadNote] : result.unreadSources.map(\.sentence)
        }
        return sentences.joined(separator: " ")
    }

    /// Summarise a `GenerateAllResult` into the count and optional message
    /// the UI should display: nil when every format was written; otherwise one
    /// `CLIBridge.explainExit` per exit code naming the formats that ended with it,
    /// after "Generated X, Y." when some were written.
    ///
    /// `nonisolated` — the function is pure over its input; callers from any
    /// actor context can invoke it.
    ///
    /// `isPartialNote` is true when the message only says a written format is short (exit 7, no
    /// format failed): the sheet shows it as a warning, with nothing to retry.
    nonisolated static func summarize(
        _ result: GenerateAllResult
    ) -> (count: Int, message: String?, isPartialNote: Bool) {
        guard !result.failed.isEmpty else {
            guard result.onlyPartial else { return (result.succeeded.count, nil, false) }
            let written = Localization.joined(result.succeeded.map(\.rawValue).sorted().map(LShown))
            return (result.succeeded.count,
                    L("Generated \(written). \(partialNote(result))"), true)
        }
        // The workbook step says why it saved nothing, or no folder; its formats need no exit code
        // beside that.
        let coded = result.workbookFailure == nil && !result.onlyCSVFolderMissing
            ? result.failed : result.failed.filter { $0.type != .xlsx && $0.type != .csvFolder }
        let folder = result.onlyCSVFolderMissing
            ? L("The workbook was written, but its CSV folder was not. This run's log says why.")
            : nil
        var codes: [Int32] = []
        for failure in coded where !codes.contains(failure.exitCode) {
            codes.append(failure.exitCode)
        }
        var causes = ([result.workbookFailure, folder].compactMap { $0 } + codes.map { code in
            let formats = Localization.joined(coded.filter { $0.exitCode == code }
                .map { LShown($0.type.rawValue) })
            return CLIBridge.explainExit(code, operation: L("\(formats) generation"))
        }).joined(separator: " ")
        let note = partialNote(result)
        if !note.isEmpty { causes += " " + note }
        // A workbook written for its folder alone is a file to show, though not asked for.
        guard !result.succeeded.isEmpty else {
            return (result.onlyCSVFolderMissing ? 1 : 0, causes, false)
        }
        let written = Localization.joined(result.succeeded.map(\.rawValue).sorted().map(LShown))
        return (result.succeeded.count, L("Generated \(written). \(causes)"), false)
    }
}

// MARK: - Partial-report note

/// The note after a run whose workbook was written without some sheets, or a report without a
/// source it could not read (exit 7): amber, since the report is on disk, and with no Retry,
/// since running it again builds the same sheets.
struct PartialReportBanner: View {
    let message: String

    var body: some View {
        InlineBanner(icon: "exclamationmark.triangle.fill", tone: .warn) {
            Text(message)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Text.primary)
        }
    }
}

// MARK: - Sign-in warning

/// What the sheet says when the sign-in check did not pass. An unreached server says nothing
/// about the sign-in, so nothing then sends anyone to it.
struct AuthWarning: Equatable {
    let icon: String
    let title: String
    let detail: String?
    let spoken: String

    init(_ status: TokenStatus?, profile: String) {
        if status?.serverUnreachable == true {
            icon = "wifi.slash"
            title = FailureCause.unreachableLabel
            detail = nil
            spoken = FailureCause.unreachableLabel
        } else if status?.keychainLocked == true {
            icon = "key.slash"
            title = L("The login keychain is locked")
            detail = L("Unlock the login keychain (open Keychain Access, or run `security unlock-keychain`), then try again, or disable \u{201C}Collect fresh data first\u{201D}.")
            spoken = L("Warning: the login keychain is locked. Unlock it or disable \u{201C}Collect fresh data first\u{201D}.")
        } else {
            icon = "key.slash"
            title = L("Auth may be expired for profile '\(profile)'")
            detail = L("Collecting fresh data will fail. Re-authenticate or disable \u{201C}Collect fresh data first\u{201D}.")
            spoken = L("Warning: auth may be expired for profile '\(profile)'. Re-authenticate or disable \u{201C}Collect fresh data first\u{201D}.")
        }
    }
}

struct AuthWarningBanner: View {
    let warning: AuthWarning
    let recheck: () -> Void

    var body: some View {
        InlineBanner(
            icon: warning.icon,
            tone: .warn,
            action: InlineBannerAction(label: L("Re-check"), handler: recheck),
            announcement: warning.title
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(warning.title)
                    .font(Theme.Fonts.label.weight(.medium))
                    .foregroundStyle(Theme.Text.primary)
                if let detail = warning.detail {
                    Text(detail)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.Text.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(warning.spoken)
    }
}

#if DEBUG
#Preview("Generate: sign-in warning, server not reached") {
    AuthWarningBanner(
        warning: AuthWarning(.unreachable(profile: "example"), profile: "example"), recheck: {})
        .padding(20)
        .frame(width: 460)
        .background(Theme.Surface.raised)
        .preferredColorScheme(.dark)
}

#Preview("Generate: sign-in warning, expired") {
    AuthWarningBanner(warning: AuthWarning(nil, profile: "example"), recheck: {})
        .padding(20)
        .frame(width: 460)
        .background(Theme.Surface.raised)
        .preferredColorScheme(.dark)
}

/// At the sheet's narrowest width (`minWidth` 460 less its 20 pt padding on both sides).
#Preview("Generate: report written without some sheets") {
    PartialReportBanner(
        message: "Generated HTML, XLSX. \(CLIBridge.reportPartialNote)")
        .padding(20)
        .frame(width: 460)
        .background(Theme.Surface.raised)
        .preferredColorScheme(.dark)
}

/// A confirmed Protect-only workspace: the Custom template alone, no CSV, only the Cover and the
/// Protect sheets in the checklist.
#Preview("Generate: Protect-only workspace") {
    GenerateSheet(
        profile: "preview", bridge: CLIBridge(), freshness: nil, noJamfPro: true,
        protectOnlyWorkbook: true, onGenerated: {})
        .environment(WorkspaceStore(demoMode: true))
        .frame(width: 540, height: 760)
        .background(Theme.Surface.raised)
        .preferredColorScheme(.dark)
}
#endif

// MARK: - Sheet view

/// Report-generation modal: template or custom sheets, formats, collect first, audit.
/// Presented by the Reports screen; `onGenerated` runs after a run that wrote a file.
struct GenerateSheet: View {
    let profile: String
    let bridge: CLIBridge
    let onGenerated: @MainActor () -> Void

    @State private var state: GenerateSheetState
    /// The footer's last read of `generateRefusalOffMain`; Generate re-checks on click.
    @State private var footerRefusal: CLIBridgeError?
    @State private var failedFolderPicks = 0

    /// `freshness`, read by the presenter before the sheet opens, sets Collect fresh from the
    /// first frame; nil (demo mode) leaves it on.
    init(
        profile: String, bridge: CLIBridge, freshness: SnapshotFreshness.Decision?,
        schoolWorkspace: Bool = false, noJamfPro: Bool = false, protectOnlyWorkbook: Bool = false,
        onGenerated: @escaping @MainActor () -> Void
    ) {
        self.profile = profile
        self.bridge = bridge
        self.onGenerated = onGenerated
        let state = GenerateSheetState()
        state.schoolWorkspace = schoolWorkspace
        state.noJamfPro = noJamfPro
        state.protectOnlyWorkbook = protectOnlyWorkbook
        if let freshness { state.applySnapshotFreshness(freshness) }
        _state = State(initialValue: state)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titlebar
            Divider()
            ScrollViewReader { proxy in
                ScrollView { formContent }
                    .onChange(of: state.isRunning) { _, running in
                        scroll(proxy, to: running ? .log : .result)
                    }
                    .onChange(of: state.errorMessage) { _, message in
                        if message != nil, !state.isRunning { scroll(proxy, to: .result) }
                    }
            }
            Divider()
            footer
        }
        .frame(minWidth: 460, idealWidth: 540)
        .frame(minHeight: 440)
        .background(Theme.Surface.raised)
        .interactiveDismissDisabled(!state.canDismiss)
        .task { await readConfiguredOptions() }
    }

    // MARK: Subviews

    private var formContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            formatsSection
            templateSection
            collectToggle
            // `pro audit` has no Jamf School counterpart; `request()` never runs it there.
            if !state.schoolMode, !state.noJamfPro { auditToggle }
            outputFolderRow
            profileRow
            if state.collectFresh, let auth = workspace.authStatus, !auth.isValid {
                authWarningBanner
            }
            if state.isRunning || !state.logLines.isEmpty {
                logPanel.id(ScrollTarget.log)
            }
            if state.errorMessage != nil || (!state.isRunning && state.completedCount > 0) {
                resultSection.id(ScrollTarget.result)
            }
        }
        .padding(20)
    }

    private var resultSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let err = state.errorMessage {
                errorBanner(err).announces(err)
            }
            if !state.isRunning && state.completedCount > 0 {
                completionBanner
            }
        }
    }

    private enum ScrollTarget: Hashable { case log, result }

    /// The log and the result sit below the form, out of sight on a short sheet: a run
    /// brings its log into view, and its end brings the result.
    private func scroll(_ proxy: ScrollViewProxy, to target: ScrollTarget) {
        Task { @MainActor in
            // The target appears in the same update; scroll once it is laid out.
            await Task.yield()
            withMotionSafeAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(target, anchor: target == .log ? .top : .bottom)
            }
        }
    }

    private var titlebar: some View {
        HStack {
            Text("Generate Reports")
                .font(Theme.Fonts.title)
                .foregroundStyle(Theme.Text.primary)
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .font(Theme.Fonts.bodyText)
            }
            .buttonStyle(.plain)
            .disabled(!state.canDismiss)
            .accessibilityLabel("Close Generate Reports sheet")
        }
        .padding(18)
    }

    private var formatsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            FieldLabel(label: L("Output formats"))
            ForEach(state.offeredTypes, id: \.self) { type in
                formatRow(type)
            }

            if !state.selectedTypes.isEmpty {
                artifactsSummary
            }
        }
    }

    private var artifactsSummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What will be written")
                .font(Theme.Fonts.caption.weight(.medium))
                .foregroundStyle(Theme.Text.secondary)
                .padding(.top, 6)

            ForEach(Array(state.selectedTypes.sorted(by: { $0.rawValue < $1.rawValue })), id: \.self) { type in
                Text("• " + GenerateSheetState.writtenFiles(
                    for: type, profile: profile, schoolMode: state.schoolMode,
                    prefix: state.filePrefix))
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }

            if state.writesCSVFolderFromConfig {
                let files = GenerateSheetState.writtenFiles(
                    for: .csvFolder, profile: profile, schoolMode: state.schoolMode,
                    prefix: state.filePrefix)
                Text(L("• \(files) (output.csv_folder is on)"))
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }

            if state.writesHTMLWithWorkbook {
                Text("• " + GenerateSheetState.htmlWithWorkbookLine(
                    profile: profile, prefix: state.filePrefix))
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }

            // Jamf Pro and Jamf School collects both write the day's summary (School since 2.11).
            if state.collectFresh {
                Text("• summary_<date>.json (Trends snapshot)")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))
            }
        }
        .padding(.leading, 4)
    }

    private var templateSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(label: L("Template"))
            Picker("Template", selection: $state.selectedTemplateID) {
                ForEach(state.offeredTemplates, id: \.identifier) { template in
                    Text(LShown(template.displayName)).tag(template.identifier)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .disabled(state.isRunning)
            .accessibilityLabel("Report template selection")

            // Show custom sheet selection when "custom" template is selected
            if state.selectedTemplateID == "custom" {
                customSheetSelection
            } else {
                templateDescriptionPanel(for: state.resolvedTemplate)
            }
        }
    }

    /// Two-line description block + audience line + tier badge for the chosen template.
    private func templateDescriptionPanel(for template: any ReportTemplate) -> some View {
        // The School template's tabs are SchoolDashboard's own, which have no SheetID.
        let sheets = template is SchoolTemplate
            ? SchoolDashboard.sheetNames : template.includedSheets.map(\.rawValue)
        let sheetPreview: String = {
            let names = sheets.prefix(3)
            let listed = Localization.joinedNarrow(Array(names))
            return sheets.count > 3 ? L("\(listed) + \(sheets.count - 3) more") : listed
        }()

        return VStack(alignment: .leading, spacing: 4) {
            Text(LShown(template.description))
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Text.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(sheetPreview)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Text("For: \(LShown(template.audience))")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Text.tertiary(contrast))

                Spacer()

                tierBadge(for: template.recommendedSchedule)
            }
        }
        .padding(.top, 2)
    }

    private func tierBadge(for tier: TemplateDataTier) -> some View {
        Text(tier.rawValue.uppercased())
            .font(.system(.caption2, design: .monospaced).weight(.semibold))
            .foregroundStyle(Theme.Colors.goldBright)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Theme.Colors.gold.opacity(0.15),
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Theme.Colors.gold.opacity(0.35), lineWidth: 0.5)
            )
            .accessibilityLabel("Data tier: \(tier.rawValue)")
    }

    // MARK: - Custom sheet selection

    /// Multi-select sheet picker for the "custom" template option.
    private var customSheetSelection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state.pickedSheets.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.Colors.warn)
                        .font(Theme.Fonts.caption)
                    Text("Select at least one sheet to enable generation")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Colors.warn)
                }
                .padding(.top, 4)
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.Colors.ok)
                        .font(Theme.Fonts.caption)
                    Text(state.pickedSheets.count == 1 ? L("\(state.pickedSheets.count) sheet selected") : L("\(state.pickedSheets.count) sheets selected"))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Text.secondary)
                }
                .padding(.top, 4)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(state.offeredSheetGroups, id: \.name) { group in
                        sheetGroupSection(group)
                    }
                }
            }
            .frame(maxHeight: 280)
            .background(Theme.Surface.quiet, in: RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius)
                    .strokeBorder(Theme.Hairline.standard, lineWidth: 0.5)
            )
        }
    }

    private func sheetGroupSection(_ group: CustomSheetGroup) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(group.name)
                .font(Theme.Fonts.label.weight(.medium))
                .foregroundStyle(Theme.Text.primary)
                .padding(.horizontal, 12)
                .padding(.top, group.name == state.offeredSheetGroups.first?.name ? 8 : 4)

            ForEach(group.sheets, id: \.self) { sheet in
                customSheetRow(sheet)
            }
        }
    }

    private func customSheetRow(_ sheet: SheetID) -> some View {
        let isSelected = state.customSelectedSheets.contains(sheet)
        return Button {
            if isSelected {
                state.customSelectedSheets.remove(sheet)
            } else {
                state.customSelectedSheets.insert(sheet)
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isSelected ? Theme.Colors.gold : Theme.Text.tertiary(contrast))
                    .font(Theme.Fonts.bodyText)

                Text(sheet.rawValue)
                    .font(Theme.Fonts.bodyText)
                    .foregroundStyle(Theme.Text.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 12)
            .background(
                isSelected ? Theme.Colors.gold.opacity(0.06) : Color.clear
            )
        }
        .buttonStyle(.plain)
        .disabled(state.isRunning)
        .accessibilityLabel(isSelected ? L("\(sheet.rawValue) sheet. Selected")
            : L("\(sheet.rawValue) sheet. Not selected"))
    }

    private func formatAccessibilityLabel(_ type: GenerateOutputType) -> String {
        let name = LShown(type.rawValue)
        let detail = state.description(of: type)
        return state.selectedTypes.contains(type)
            ? L("\(name) — \(detail). Selected") : L("\(name) — \(detail). Not selected")
    }

    private func formatRow(_ type: GenerateOutputType) -> some View {
        let isSelected = state.selectedTypes.contains(type)
        return Button {
            if isSelected {
                state.selectedTypes.remove(type)
            } else {
                state.selectedTypes.insert(type)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isSelected ? Theme.Colors.gold : Theme.Text.tertiary(contrast))
                    .font(Theme.Fonts.bodyText)
                Image(systemName: type.icon)
                    .foregroundStyle(isSelected ? Theme.Text.primary : Theme.Text.tertiary(contrast))
                    .font(Theme.Fonts.bodyText)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(LShown(type.rawValue))
                        .font(Theme.Fonts.bodyText.weight(.medium))
                        .foregroundStyle(Theme.Text.primary)
                    Text(state.description(of: type))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                Spacer()
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(
                isSelected ? Theme.Colors.gold.opacity(0.07) : Color.clear,
                in: RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? Theme.Colors.gold.opacity(0.3) : Theme.Hairline.standard,
                        lineWidth: 0.5
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(state.isRunning)
        .accessibilityLabel(formatAccessibilityLabel(type))
    }

    private var collectToggle: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(label: L("Data"))
            Button {
                state.toggleCollectFresh()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: state.collectFresh ? "checkmark.square.fill" : "square")
                        .foregroundStyle(state.collectFresh ? Theme.Colors.gold : Theme.Text.tertiary(contrast))
                        .font(Theme.Fonts.bodyText)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Collect fresh data first")
                            .font(Theme.Fonts.bodyText.weight(.medium))
                            .foregroundStyle(Theme.Text.primary)
                        Text("Uncheck to use cached snapshots without a live jamf-cli call.")
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            .disabled(state.isRunning)
            .accessibilityLabel("Collect fresh data first. \(state.collectFresh ? L("Enabled") : L("Disabled"))")
        }
    }

    private var auditToggle: some View {
        Button {
            state.includeAudit.toggle()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: state.includeAudit ? "checkmark.square.fill" : "square")
                    .foregroundStyle(state.includeAudit ? Theme.Colors.gold : Theme.Text.tertiary(contrast))
                    .font(Theme.Fonts.bodyText)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Include Health Audit")
                        .font(Theme.Fonts.bodyText.weight(.medium))
                        .foregroundStyle(Theme.Text.primary)
                    Text("Run jamf-cli pro audit first so audit findings in the report are current. Adds a few minutes on large fleets.")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
                Spacer()
            }
        }
        .buttonStyle(.plain)
        .disabled(state.isRunning)
        .accessibilityLabel("Include Health Audit. \(state.includeAudit ? L("Enabled") : L("Disabled"))")
    }

    private var outputFolderRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(label: L("Output folder"))
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .foregroundStyle(
                        state.folderPickerError != nil
                            ? Theme.Colors.danger : Theme.Text.tertiary(contrast)
                    )
                    .font(Theme.Fonts.label)
                Text(state.resolvedOutputDir(for: profile).path
                        .replacingOccurrences(
                            of: FileManager.default.homeDirectoryForCurrentUser.path,
                            with: "~"
                        ))
                    .font(Theme.Fonts.mono(11.5))
                    .foregroundStyle(Theme.Text.tertiary(contrast))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                PNPButton(title: L("Choose\u{2026}"), size: .sm) {
                    chooseOutputFolder()
                }
                .disabled(state.isRunning)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.Surface.quiet, in: RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius, style: .continuous)
                    .strokeBorder(
                        state.folderPickerError != nil
                            ? Theme.Colors.danger : Theme.Hairline.standard,
                        lineWidth: 0.5
                    )
            )
            if let err = state.folderPickerError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.Colors.danger)
                        .font(Theme.Fonts.caption)
                    Text(err)
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Colors.danger)
                }
                    .announces(err, event: failedFolderPicks)
            }
        }
    }

    private var profileRow: some View {
        HStack(spacing: 6) {
            Kicker(text: L("Profile"), isHeading: false)
            Text(profile)
                .font(Theme.Fonts.mono(12))
                .foregroundStyle(Theme.Colors.goldBright)
            Text("(active)")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
        }
    }

    private var logPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Kicker(text: L("Live log"))
            RunLogConsoleEmbed(lines: state.logLines, isRunning: state.isRunning)
                .frame(height: 140)
        }
    }

    private var authWarningBanner: some View {
        AuthWarningBanner(warning: AuthWarning(workspace.authStatus, profile: profile)) {
            Task { await workspace.refreshAuthStatus() }
        }
    }

    @ViewBuilder
    private func errorBanner(_ message: String) -> some View {
        if state.errorIsPartialNote {
            PartialReportBanner(message: message)
        } else {
            failureBanner(message)
        }
    }

    private func failureBanner(_ message: String) -> some View {
        InlineBanner(
            icon: "exclamationmark.triangle.fill", tone: .danger,
            action: InlineBannerAction(
                label: L("Retry"), icon: "arrow.clockwise",
                isDisabled: workspace.demoMode || state.isRunning || !state.canGenerate,
                help: workspace.demoMode ? DemoData.liveOnlyHelp : L("Run the same request again.")
            ) {
                guard state.canGenerate else { return }
                Task { await runGenerate() }
            }
        ) {
            Text(message)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.danger)
        }
    }

    private var doneLine: String {
        state.completedCount == 1
            ? L("Done — \(state.completedCount) file generated")
            : L("Done — \(state.completedCount) files generated")
    }

    private var completionBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.Colors.ok)
                Text(doneLine)
                    // The error's banner speaks instead, when both show.
                    .announces(state.errorMessage == nil ? doneLine : nil)
                    .font(Theme.Fonts.bodyText.weight(.medium))
                    .foregroundStyle(Theme.Text.primary)
                Spacer()
                PNPButton(title: L("Reveal in Finder"), icon: "folder", size: .sm) {
                    let dir = state.resolvedOutputDir(for: profile)
                    SystemActions.openFolder(dir, profile: profile)
                }
            }

            // T-13 integrity envelope: list the per-artifact SHA-256 fingerprint
            // with a click-to-copy affordance. Truncated to 12 chars for the row;
            // copying yields the full 64-char hex digest.
            if !state.generatedHashes.isEmpty {
                ForEach(state.generatedHashes.sorted(by: { $0.key < $1.key }), id: \.key) { filename, hash in
                    integrityHashRow(filename: filename, hash: hash)
                }
            }
        }
        .padding(12)
        .background(Theme.Colors.ok.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius)
                .strokeBorder(Theme.Colors.ok.opacity(0.3), lineWidth: 0.5)
        )
    }

    private func integrityHashRow(filename: String, hash: String) -> some View {
        let truncated = hash.count > 12 ? String(hash.prefix(12)) + "\u{2026}" : hash
        return HStack(spacing: 8) {
            Image(systemName: "lock.shield")
                .foregroundStyle(Theme.Text.secondary)
                .font(.caption)
            Text(filename)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Text.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Text("sha256: \(truncated)")
                .font(Theme.Fonts.mono(11))
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .help("Full hash: \(hash)")
            Button {
                SystemActions.copyToClipboard(hash)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .help("Copy full SHA-256 to clipboard")
            .accessibilityLabel("Copy SHA-256 for \(filename)")
        }
    }

    /// Re-read on a timer, off the main actor: a hold in this process and a scheduled run's lock
    /// are not observable, so nothing else redraws the footer when they end.
    private var footer: some View {
        footerRow.task {
            while !Task.isCancelled {
                footerRefusal = await workspace.generateRefusalOffMain()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var footerRow: some View {
        let waiting = GenerateSheetState.waitingMessage(
            isRunning: state.isRunning,
            refusal: state.isRunning ? nil : footerRefusal,
            status: workspace.collectStatus)
        return HStack {
            if let waiting {
                ProgressView().controlSize(.small)
                Text(waiting)
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.fg2)
                    .lineLimit(2)
            }
            Spacer()

            PNPButton(title: GenerateSheetState.footerTitles(isRunning: state.isRunning).dismiss) {
                dismiss()
            }
            .disabled(!state.canDismiss)
            .keyboardShortcut(.cancelAction)

            PNPButton(
                title: GenerateSheetState.footerTitles(isRunning: state.isRunning).generate,
                icon: state.isRunning ? "hourglass" : "play.fill",
                style: .gold
            ) {
                guard state.canGenerate, waiting == nil else { return }
                Task { await runGenerate() }
            }
            .disabled(!state.canGenerate || waiting != nil)
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel(state.isRunning ? L("Running") : L("Generate selected report formats"))
        }
        .padding(14)
    }

    // MARK: Actions

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.title = L("Choose output folder")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = state.resolvedOutputDir(for: profile)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let testURL = url.appendingPathComponent(
            ".jamf-reports-write-test-\(UUID().uuidString)"
        )
        do {
            try Data().write(to: testURL)
            try FileManager.default.removeItem(at: testURL)
            state.customOutputDir = url
            state.folderPickerError = nil
        } catch {
            failedFolderPicks += 1
            state.folderPickerError = L("Cannot write to \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// `output.output_dir` as the generators resolve it, `html.with_workbook` and
    /// `output.csv_folder`, off the main actor: all read config.yaml. Demo mode reads no workspace.
    private func readConfiguredOptions() async {
        guard !workspace.demoMode else { return }
        let profile = profile
        state.configuredOutputDir = await Task.detached(priority: .utility) {
            WorkspacePaths.reportsDir(for: profile, onLine: nil)
        }.value
        state.htmlWithWorkbook = await Task.detached(priority: .utility) {
            HTMLReportConfigLoader.withWorkbook(profile: profile)
        }.value
        state.csvFolderConfigured = await Task.detached(priority: .utility) {
            CSVFolderConfigLoader.isOn(profile: profile)
        }.value
        state.filePrefix = await Task.detached(priority: .utility) {
            ExportNaming.filePrefix(profile: profile)
        }.value
    }


    private func runGenerate() async {
        // A demo profile's name can match a real workspace; the presenter disables Generate too.
        guard !workspace.demoMode else { return }
        if let refusal = workspace.generateRefusal() {
            state.reset()
            state.refuse(WorkspaceStore.generateRefusalMessage(refusal))
            return
        }
        guard workspace.setRunInProgress(for: profile) else {
            state.refuse(
                L("Another run is already in progress for profile '\(profile)' — skipped"))
            return
        }

        state.reset()
        state.isRunning = true
        defer {
            workspace.clearRunInProgress(for: profile)
            state.isRunning = false
        }

        let request = state.request()
        // One sink for the audit, the collect and every format, so a folder warning shows once.
        let onLine = CLIBridge.droppingRepeatedFolderWarnings { line in
            Task { @MainActor in state.appendLine(line) }
        }

        // Opt-in audit-before-generate (v2.2.0): refresh Health Audit data so
        // audit-derived workbook content reflects this run. Failures warn and
        // continue — a stale audit is preferable to no report.
        if request.runsAudit {
            state.appendLine(.init(
                timestamp: Date(), level: .info,
                text: "[info] running health audit before generate"
            ))
            do {
                let code = try await bridge.audit(profile: profile, category: nil, onLine: onLine)
                state.appendLine(GenerateSheetState.auditResultLine(exitCode: code))
            } catch {
                state.appendLine(.init(
                    timestamp: Date(), level: .warn,
                    text: "[warn] audit failed; continuing with cached audit data: \(error.englishDescription)"
                ))
            }
        }

        // The collect is the Overview's (`collectThenGenerate`'s), and the F3 narrative,
        // time-boxed inside makeForGUIGenerate, is asked for after it.
        // One clock for the run: the collect and the report date the day's summary the same.
        let runStart = Date()
        let outcome = await GenerateSheetState.perform(
            request,
            profile: profile,
            onLine: onLine,
            collect: {
                try await WorkspaceStore.recordingCollect(
                    profile: profile, honesty: CollectHonestyWatcher()
                ) { recorded in
                    try await bridge.collect(
                        profile: profile, force: true, now: runStart,
                        onLine: { onLine($0); recorded($0) })
                }.exit
            },
            narrative: { await ReportNarrative.makeForGUIGenerate(profile: profile) },
            generateAll: { types, dir, profile, school, template, narrative, onLine in
                await bridge.generateAll(
                    types: types, outputDir: dir, profile: profile, schoolMode: school,
                    template: template, aiNarrative: narrative, now: runStart, onLine: onLine)
            }
        )
        state.completedCount = outcome.count
        state.errorMessage = outcome.message
        state.errorIsPartialNote = outcome.isPartialNote
        // As every GUI collect path does, so the health banner describes this collect.
        if request.collectFirst { await workspace.refreshDataFreshness() }
        if outcome.count > 0 { onGenerated() }
    }
}

// MARK: - Embedded run log console

/// Minimal terminal-style console embedded in the Generate sheet.
/// Reuses the same line-coloring logic as the popover variant in SchedulesView.
private struct RunLogConsoleEmbed: View {
    let lines: [CLIBridge.LogLine]
    let isRunning: Bool

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isScrolledToBottom = true
    @State private var cursorVisible = true
    private let cursorTick = Timer.publish(every: 0.55, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if lines.isEmpty {
                        HStack(spacing: 0) {
                            Text(isRunning ? L("Starting\u{2026}") : L("No output yet"))
                                .font(Theme.Fonts.mono(11.5))
                                .foregroundStyle(Theme.Text.tertiary(contrast))
                                .accessibilityAddTraits(.updatesFrequently)
                            blinkingCursor
                        }
                    } else {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                            HStack(spacing: 0) {
                                Text(line.text)
                                    .font(Theme.Fonts.mono(11.5))
                                    .foregroundStyle(lineColor(line))
                                    .textSelection(.enabled)
                                    .accessibilityAddTraits(.updatesFrequently)
                                if idx == lines.count - 1 { blinkingCursor }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                        }
                    }
                    Color.clear.frame(height: 1).id("log-bottom")
                }
                .padding(10)
            }
            .background(Theme.Colors.codeBG)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.fieldRadius, style: .continuous)
                    .strokeBorder(Theme.Hairline.strong, lineWidth: 1)
            )
            .onChange(of: lines.count) { _, _ in
                withMotionSafeAnimation(.easeOut(duration: 0.12)) {
                    proxy.scrollTo("log-bottom", anchor: .bottom)
                }
            }
        }
        .onReceive(cursorTick) { _ in cursorVisible.toggle() }
    }

    private var blinkingCursor: some View {
        Rectangle()
            .fill(Theme.Colors.goldBright)
            .frame(width: 6, height: 12)
            .opacity(cursorVisible && isRunning ? 1 : 0)
            .padding(.leading, 2)
    }

    // By level, not by words in the text: kind names such as `patch-device-failures` turned
    // `[ok]` lines red (#273).
    private func lineColor(_ line: CLIBridge.LogLine) -> Color {
        if line.level == .fail || line.isBareError { return Theme.Colors.dangerSoft }
        if line.level == .warn || line.isPartialMarker { return Theme.Colors.warnSoft }
        if line.level == .ok { return Theme.Colors.ok }
        return Theme.Text.secondary
    }
}
