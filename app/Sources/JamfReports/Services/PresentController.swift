import AppKit
import Foundation
import Observation

/// The main windows Present minimizes. Minimizing is a convenience on top of the cover, which
/// carries the privacy guarantee; SwiftUI has no minimize call on macOS 15.
@MainActor
protocol MainWindowRegistry: AnyObject {
    func register(_ window: NSWindow)
    func miniaturizeAll()
}

@MainActor
final class AppKitWindowRegistry: MainWindowRegistry {
    private struct Entry { weak var window: NSWindow? }
    private var entries: [Entry] = []

    func register(_ window: NSWindow) {
        entries.removeAll { $0.window == nil || $0.window === window }
        entries.append(Entry(window: window))
    }

    func miniaturizeAll() {
        for window in entries.compactMap(\.window) where !window.isMiniaturized {
            // Draw the cover first, so the Dock's thumbnail of the window shows it.
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            window.miniaturize(nil)
        }
    }
}

/// One Present showing, from open until its window closes or the workspace changes.
@MainActor
@Observable
final class PresentSession {
    enum State {
        case checking, nothingToPresent, preparing
        /// Summary files exist but none could be read.
        case unreadable
        case ready(PresentSnapshot)
    }

    var state: State = .checking
    var step: PresentStep = .stand
    var metric: TrendSeries.Metric?
    /// Changes only the private store's range; the Trends tab's range and saved default stay.
    var range: TrendRange {
        didSet { snapshot?.store.setRange(range) }
    }
    /// Set on open; `scope` is replaced once when the load has read the saved one.
    var settings: PresentSettings
    @ObservationIgnored let profile: String
    @ObservationIgnored let demoMode: Bool

    init(settings: PresentSettings, profile: String, demoMode: Bool) {
        self.settings = settings
        self.range = settings.openingRange
        self.profile = profile
        self.demoMode = demoMode
    }

    var snapshot: PresentSnapshot? {
        if case .ready(let snapshot) = state { snapshot } else { nil }
    }

    /// Step 3's chart, from the private store (or the demo series) and the settings read on open.
    var heroModel: TrendsHeroModel? {
        guard let snapshot, let metric else { return nil }
        return TrendsHeroModel.make(
            store: snapshot.store, metric: metric, range: range, story: snapshot.story,
            labels: snapshot.labels, alertLevels: settings.alertLevels,
            demoProfile: snapshot.demoProfile, demoScope: settings.scope,
            percentFormat: settings.percentFormat)
    }

    var canGoBack: Bool { stepIndex.map { $0 > 0 } ?? false }
    var canGoForward: Bool {
        guard let snapshot, let index = stepIndex else { return false }
        return index < snapshot.steps.count - 1
    }

    func move(by offset: Int) {
        guard let steps = snapshot?.steps, let index = stepIndex,
              steps.indices.contains(index + offset) else { return }
        step = steps[index + offset]
    }

    private var stepIndex: Int? { snapshot?.steps.firstIndex(of: step) }
}

/// Opens, covers for and ends Present (spec §3, §4). Nothing here is written to disk.
@MainActor
@Observable
final class PresentController {
    enum EndReason { case workspaceChanged }

    private(set) var session: PresentSession?
    /// True from the first session that finds a summary until "Stop presenting" (D1).
    private(set) var windowsCovered = false

    @ObservationIgnored let registry: MainWindowRegistry
    @ObservationIgnored private let summaryCheck: @Sendable (String) async -> Bool
    @ObservationIgnored private let loader: @Sendable (String, Bool) async -> PresentLoad
    @ObservationIgnored private var watched: WorkspaceStore?
    /// The running open, for tests to await.
    @ObservationIgnored private(set) var startTask: Task<Void, Never>?
    /// Set when the cover goes up; the first cover to appear minimizes the main windows.
    @ObservationIgnored private(set) var minimizePending = false

    init(
        registry: MainWindowRegistry = AppKitWindowRegistry(),
        summaryCheck: @escaping @Sendable (String) async -> Bool = { profile in
            await Task.detached(priority: .userInitiated) {
                TrendStore.hasDailySummary(profile: profile)
            }.value
        },
        loader: @escaping @Sendable (String, Bool) async -> PresentLoad = { profile, isSchool in
            await Task.detached(priority: .userInitiated) {
                PresentController.load(profile: profile, isSchool: isSchool)
            }.value
        }
    ) {
        self.registry = registry
        self.summaryCheck = summaryCheck
        self.loader = loader
    }

    /// View > Present. A session already open is kept; the menu then only brings its window up.
    func open(workspace: WorkspaceStore) {
        guard session == nil else { return }
        let session = PresentSession(
            settings: .capture(workspace), profile: workspace.profile,
            demoMode: workspace.demoMode)
        self.session = session
        watch(workspace)
        startTask = Task { await start(session) }
    }

    /// The Present window showing `closed` went away, however it closed (CUJ 4b): the cover
    /// stays. A newer session opened meanwhile is left alone.
    func presentWindowClosed(_ closed: PresentSession?) {
        if session === closed { session = nil }
    }

    func stopPresenting() {
        session = nil
        windowsCovered = false
        minimizePending = false
    }

    /// A main window's cover is in its window. The registry draws each window before it
    /// minimizes it, so the Dock and Mission Control show the cover, never the screen under it.
    func coverAppeared() {
        guard windowsCovered, minimizePending else { return }
        minimizePending = false
        registry.miniaturizeAll()
    }

    func end(reason: EndReason) {
        switch reason {
        case .workspaceChanged: session = nil
        }
    }

    private func start(_ session: PresentSession) async {
        let demo = session.settings.demoProfile != nil
        if !demo {
            let found = await summaryCheck(session.profile)
            guard self.session === session else { return }
            guard found else {
                session.state = .nothingToPresent
                return
            }
        }
        cover()
        session.state = .preparing
        let load = demo ? nil : await loader(session.profile, session.settings.products.isSchool)
        guard self.session === session else { return }
        if let load, load.trendSnapshot.summaries.isEmpty {
            session.state = .unreadable
            return
        }
        if let scope = load?.scope {
            session.settings.scope = scope
            session.settings.scopeIsSaved = true
        }
        let store = TrendStore()
        if let load {
            let generation = store.beginLoading()
            // A fixed token: nothing reads the private store's profile, so it holds no name.
            store.apply(
                load.trendSnapshot, profile: "present", range: session.range,
                generation: generation)
        }
        let snapshot = PresentSnapshot.make(load: load, store: store, settings: session.settings)
        session.metric = snapshot.trendMetrics.first
        session.state = .ready(snapshot)
    }

    /// Covers the main windows; they minimize once a cover appears (`coverAppeared`). Under a
    /// cover still up from an earlier session, nothing more happens.
    private func cover() {
        guard !windowsCovered else { return }
        windowsCovered = true
        minimizePending = true
    }

    /// Ends the session when the workspace or demo mode changes, with or without a main window.
    private func watch(_ workspace: WorkspaceStore) {
        guard watched !== workspace else { return }
        watched = workspace
        arm(workspace)
    }

    private func arm(_ workspace: WorkspaceStore) {
        withObservationTracking {
            _ = workspace.profile
            _ = workspace.demoMode
        } onChange: { [weak self, weak workspace] in
            Task { @MainActor [weak self, weak workspace] in
                guard let self, let workspace, self.watched === workspace else { return }
                if let session = self.session,
                   session.profile != workspace.profile || session.demoMode != workspace.demoMode {
                    self.end(reason: .workspaceChanged)
                }
                self.arm(workspace)
            }
        }
    }

    /// The off-main read (spec §3): the Trends tab's loader steps, every summary through
    /// `forPresenting()`, then the aggregate sources step 1 copies from.
    nonisolated static func load(profile: String, isSchool: Bool) -> PresentLoad {
        AppLogger.signpost("PresentLoad") {
            var trend = TrendStore.computeSnapshot(profile: profile)
            trend.summaries = TrendStore.resolvingMobile(
                TrendStore.resolvingAgentCoverage(trend.summaries, profile: profile),
                profile: profile
            ).map { $0.forPresenting() }
            let dataDir = try? WorkspacePaths.dataDir(for: profile)
            let inventory = dataDir.flatMap {
                try? ReportEngine.loadLatestSnapshot(kind: "inventory-summary", dataDir: $0)
            }
            let rows = inventory.flatMap {
                try? JSONDecoder().decode([InventorySummaryRow].self, from: $0.data.nullAsEmptyList)
            }
            return PresentLoad(
                trendSnapshot: trend, inventoryRows: rows, inventoryDate: inventory?.date,
                sofaRows: dataDir.map {
                    SOFAFeedService.load(dataDir: $0, recording: false).rows
                } ?? [],
                school: isSchool ? SchoolFleetService.load(profile: profile) : nil,
                // Read the saved file, never an unsaved toggle, and after the summaries.
                scope: FleetScope.load(profile: profile))
        }
    }
}

extension PresentSettings {
    /// The settings Present reads once, on the main actor, when it opens.
    @MainActor
    static func capture(
        _ workspace: WorkspaceStore, defaults: UserDefaults = AppSupport.defaults,
        now: Date = Date()
    ) -> PresentSettings {
        PresentSettings(
            layout: workspace.overviewLayout, products: workspace.environmentProducts,
            selectedScoreCards: workspace.selectedScoreCards,
            scoreCardOffered: { workspace.isOffered($0, in: $1) },
            labels: MetricLabelInputs(
                benchmarkLabel: workspace.complianceBenchmarkLabel,
                edrAgentName: workspace.edrAgentName, complianceIsProxy: false,
                staleDays: workspace.configState.staleRule.days,
                agentNames: workspace.configuredAgentNames),
            story: workspace.chartStory, staleRule: workspace.configState.staleRule,
            percentFormat: workspace.percentFormat,
            aiSupported: ModelAvailability.platformSupported,
            alertLevels: workspace.alertLevels,
            openingRange: defaults.string(forKey: "defaultTrendRange")
                .flatMap(TrendRange.init(rawValue:)) ?? .w4,
            metricCandidates: workspace.availableMetrics,
            demoProfile: workspace.demoMode ? workspace.profile : nil, now: now,
            // A live workspace's saved scope is read off the main actor with the summaries
            // (`PresentController.load`); `capture` reads no file.
            scope: workspace.demoMode ? workspace.demoFleetScope : .whole)
    }
}
