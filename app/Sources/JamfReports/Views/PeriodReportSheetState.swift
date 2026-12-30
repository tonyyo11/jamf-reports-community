import SwiftUI

/// What the Period report sheet holds and does, apart from the view so a test can drive it.
@MainActor @Observable
final class PeriodReportSheetState {
    private(set) var catalog: [PeriodMetric] = []
    var selected: Set<String> = []
    private(set) var advisories: [String: String] = [:]
    private(set) var syncedProvider: CloudStorage.Provider?
    private(set) var messages = PeriodReportMessages()
    private(set) var resultPath: String?
    private(set) var isGenerating = false
    /// Nothing has been read yet, so there is no list to show.
    private(set) var isLoading = true
    /// A period is being read, so the warnings on screen may be another period's.
    private(set) var isReading = false
    /// The sheet is gone, so what a Generate ends with is said in a toast.
    var isClosed = false
    /// Set by a preview, which has nothing to read.
    var isPreview = false

    /// Read once, on the main thread: there a read measures no old snapshot again
    /// (`TrendStore+StaleRecount`), so the figures are the ones this sheet has always used.
    private var summaries: [DailySummary]?
    private var cache = PeriodEACache()
    private let readings = ReadSequence()
    private var hasSelection = false

    func load(profile: String, kind: ReportPeriod.Kind) async {
        guard !isPreview, !Task.isCancelled else { return }
        let ticket = readings.begin()
        isReading = true
        let summaries = self.summaries ?? TrendStore.readSummaries(profile: profile)
        self.summaries = summaries
        guard let reading = await PeriodReportService.reading(
                  profile: profile, kind: kind, summaries: summaries, cache: cache),
              !Task.isCancelled, readings.isLatest(ticket)
        else { return }
        cache = reading.cache
        catalog = reading.catalog
        syncedProvider = reading.syncedProvider
        advisories = catalog.reduce(into: [:]) { result, metric in
            guard let name = metric.unconfiguredEAName, let found = reading.cardinality[name]
            else { return }
            result[metric.id] = Self.advisoryText(for: found)
        }
        // Say why a list is short or empty.
        messages.catalogNote = PeriodReportMessages.catalogNote(
            protectOnly: reading.isProtectOnly, attributesUnread: reading.attributesUnread)
        // Picked once: a later reading never brings back what was unticked.
        selected = Set(hasSelection
            ? PeriodReportService.pruneSelection(Array(selected), available: catalog)
            : PeriodReportService.defaultSelection(from: catalog))
        hasSelection = true
        isLoading = false
        isReading = false
    }

    /// The task writing the workbook; nil when this Generate did not start.
    @discardableResult
    func generate(kind: ReportPeriod.Kind, in workspace: WorkspaceStore) -> Task<Void, Never>? {
        messages.startGenerate()
        // A collect or another report replaces the files this one reads.
        if let refusal = workspace.generateRefusal() {
            messages.notice = WorkspaceStore.generateRefusalMessage(refusal)
            return nil
        }
        let profile = workspace.profile
        guard workspace.setRunInProgress(for: profile) else {
            messages.notice = L(
                "Another run is already in progress for profile '\(profile)' — skipped")
            return nil
        }
        isGenerating = true
        resultPath = nil
        let ids = Array(selected)
        let cache = cache
        return Task {
            defer {
                workspace.clearRunInProgress(for: profile)
                isGenerating = false
            }
            do {
                let url = try await CLIBridge.holdingGenerate {
                    // Once per Generate, on the main thread for the reason `summaries` gives.
                    let summaries = TrendStore.readSummaries(profile: profile)
                    return try await PeriodReportService.generateOffMain(
                        profile: profile, kind: kind, metricIDs: ids,
                        summaries: summaries, cache: cache)
                }
                finished(url, profile: profile, in: workspace)
            } catch {
                failed(error, in: workspace)
            }
        }
    }

    private func finished(_ url: URL, profile: String, in workspace: WorkspaceStore) {
        resultPath = url.lastPathComponent
        if let note = SharedConfigPin.outputFolderNote(
            profile: profile, folder: url.deletingLastPathComponent()) {
            workspace.toast = Toast(message: note, style: .warning)
        } else if isClosed {
            workspace.toast = Toast(
                message: L("Saved to \(url.lastPathComponent)"), style: .success)
        }
    }

    private func failed(_ error: Error, in workspace: WorkspaceStore) {
        let text = error.localizedDescription
        let refused = CLIBridgeError.isCollectRefusal(error)
        if refused { messages.notice = text } else { messages.error = text }
        if isClosed { workspace.toast = Toast(message: text, style: refused ? .info : .danger) }
    }

    /// Names an attribute whose values are near-unique per device, which is the shape of a
    /// serial or hostname rather than a status.
    private static func advisoryText(for cardinality: (devices: Int, distinct: Int)) -> String? {
        guard PeriodMetricCatalog.looksLikeIdentifier(
            distinct: cardinality.distinct, devices: cardinality.devices)
        else { return nil }
        return L("Nearly one value per device — this looks like an identifier, so including it puts per-device data in the workbook.")
    }
}

#if DEBUG
extension PeriodReportSheetState {
    /// A sheet's state with no workspace behind it: still reading, a list with attributes, or a
    /// list short of them with its note.
    static func preview(isLoading: Bool, note: String? = nil) -> PeriodReportSheetState {
        let state = PeriodReportSheetState()
        state.isPreview = true
        state.isLoading = isLoading
        guard !isLoading else { return state }
        state.messages.catalogNote = note
        state.catalog = [
            PeriodMetric(id: "totalDevices", label: "Macs", unit: .count, source: .fleet),
            PeriodMetric(
                id: "fileVaultPct", label: "FileVault encrypted", unit: .percent, source: .fleet)
        ]
        state.selected = ["totalDevices", "fileVaultPct"]
        guard note == nil else { return state }
        state.catalog.append(PeriodMetric(
            id: "ea:Asset Tag", label: "Asset Tag", unit: .distribution,
            source: .extensionAttribute(name: "Asset Tag", match: nil)))
        state.advisories["ea:Asset Tag"] = advisoryText(for: (devices: 40, distinct: 40))
        return state
    }
}
#endif
