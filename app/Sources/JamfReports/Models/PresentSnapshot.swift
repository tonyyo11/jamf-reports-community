import Foundation

/// What Present shows, frozen when it opens. Every field is an aggregate a daily summary, the
/// demo data or an inventory summary already holds; nothing here names a device, user, host,
/// tenant or credential. A figure added to the app later is not here until someone adds it.
/// Present never reads `OverviewLiveData`, which holds device rows.

enum PresentKind: Equatable, Sendable {
    case jamfPro, school, protectOnly
    /// Security Cloud-only and Platform-only environments.
    case otherProducts
}

enum PresentStep: Int, CaseIterable, Sendable {
    case stand, changes, overTime

    var title: String {
        switch self {
        case .stand: L("Where we stand")
        case .changes: L("What changed")
        case .overTime: L("Over time")
        }
    }
}

struct DeviceCounts: Equatable, Sendable {
    let computers: Int
    let mobile: Int?
}

struct PresentTile: Equatable, Identifiable {
    let figure: ScoreCardFigure
    let caption: String?
    var id: String { figure.metric.id }
}

struct AdoptionFigures: Equatable, Sendable {
    let bars: [OSAdoptionChart.Bar]
    let hasFeed: Bool
    /// The inventory file's date.
    let asOf: Date
    /// Drawn from the demo workspace's rows, so its image says demo data.
    var demo = false
}

/// The School device counts, from a snapshot read once: no device list is kept.
struct SchoolTileValues: Equatable, Sendable {
    struct PlatformCount: Equatable, Sendable {
        let platform: String
        let count: Int
    }

    let total: Int
    let platformCounts: [PlatformCount]
    let managed: MobileSummary.Share?
    let supervised: MobileSummary.Share?
    /// Devices last seen more than `staleDays` ago; nil where no device has a check-in date, a
    /// dash on the tile and never 0.
    let stale: Int?
    /// Devices with no check-in date, counted apart from the stale and the fresh.
    var undated = 0
    let staleDays: Int

    /// A tile's devices in the device list, carrying its count. No platform: a School workspace
    /// holds only School devices.
    func query(_ filter: SchoolDeviceFilter) -> DeviceQuery {
        func shown(_ count: Int?) -> ShownFigure? {
            count.map { ShownFigure(count: $0, figure: .other) }
        }
        switch filter {
        case .all: return DeviceQuery(shown: shown(total))
        case .managed:
            return DeviceQuery(predicates: [.reading(.managed, .on)], shown: shown(managed?.met))
        case .supervised:
            return DeviceQuery(predicates: [.reading(.supervised, .on)], shown: shown(supervised?.met))
        case .stale: return DeviceQuery(predicates: [.reason(.stale)], shown: shown(stale))
        }
    }

    /// The platform words a School device's OS gives (`SchoolFleetService.Device.platform`).
    static let knownPlatforms: Set<String> = ["iOS", "iPadOS", "macOS", "tvOS", "visionOS"]

    /// The counts under `scope`: every figure counts the devices Jamf School does not mark
    /// unmanaged, as the Devices list does with its default chip.
    static func make(
        snapshot all: SchoolFleetService.Snapshot, staleDays: Int, now: Date,
        scope: FleetScope = .whole
    ) -> SchoolTileValues {
        let snapshot = all.scoped(by: scope).snapshot
        // A word not on the list joins "Unknown", so the counts still add up to the total.
        var counts: [String: Int] = [:]
        for row in snapshot.platformCounts {
            counts[knownPlatforms.contains(row.platform) ? row.platform : "Unknown",
                   default: 0] += row.count
        }
        return SchoolTileValues(
            total: snapshot.devices.count,
            platformCounts: counts
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .map { PlatformCount(platform: $0.key, count: $0.value) },
            managed: snapshot.managed, supervised: snapshot.supervised,
            stale: snapshot.undatedCount == snapshot.devices.count
                ? nil : snapshot.staleCount(atDays: staleDays, now: now),
            undated: snapshot.undatedCount, staleDays: staleDays)
    }
}

/// How a part Present leaves out is worded (G3).
enum LeftOutWording: Equatable, Sendable {
    case cannotShow, layoutOff, notWhilePresenting

    var text: String {
        switch self {
        case .cannotShow: L("This workspace can't show it")
        case .layoutOff: L("Your layout turns it off")
        case .notWhilePresenting: L("Not shown while presenting")
        }
    }
}

struct LeftOut: Equatable, Identifiable, Sendable {
    let name: String
    let wording: LeftOutWording
    let detail: String
    var id: String { name }
}

/// A part of step 1, in the order it is drawn.
enum StandPart: Equatable, Sendable {
    case devices, scoreCards, adoption, mobileTiles
}

/// Whether a later step is shown, or drops out with its reason.
enum StepOutcome: Equatable, Sendable {
    case shown
    case dropped(String)
}

/// The off-main read: the private store's snapshot and the aggregate sources step 1 copies from.
struct PresentLoad: Sendable {
    /// Its `summaries` are already through `forPresenting()`.
    var trendSnapshot: TrendStore.TrendSnapshot
    var inventoryRows: [InventorySummaryRow]?
    var inventoryDate: Date?
    var sofaRows: [SOFAFeedService.OSFamilyRow]
    var school: SchoolFleetService.Snapshot?
    /// The saved fleet scope, read in the same off-main step just after the summaries (a later
    /// read of another file, not the same moment). Nil where a caller has none.
    var scope: FleetScope?
}

/// The settings read on the main actor when Present opens.
struct PresentSettings {
    var layout: OverviewLayout
    var products: EnvironmentProducts
    var selectedScoreCards: [TrendSeries.Metric]
    /// `WorkspaceStore.isOffered(_:in:)`, called on the main actor when `make` runs.
    var scoreCardOffered: @MainActor (TrendSeries.Metric, EnvironmentComposition) -> Bool
    /// `complianceIsProxy` is replaced by the private store's.
    var labels: MetricLabelInputs
    var story: ChartStory
    var staleRule: StaleRule
    var percentFormat: PercentFormat
    var aiSupported: Bool
    var alertLevels: [AlertLevel]
    var openingRange: TrendRange
    var metricCandidates: [TrendSeries.Metric]
    /// The demo workspace's profile in demo mode, else nil.
    var demoProfile: String?
    var now: Date
    /// The fleet scope the device counts follow: the in-memory one in demo, else `.whole` until
    /// `PresentController.start` sets the saved one that `PresentLoad.scope` read off the main actor.
    var scope: FleetScope = .whole
    /// `scope` is the saved one `PresentLoad.scope` read, not the opening default. Until it is,
    /// no note compares the scope with a day's run: an unread file says nothing about the switch.
    var scopeIsSaved = false
}

@MainActor
struct PresentSnapshot {
    let asOf: Date
    let demoProfile: String?
    /// Private to Present; empty in demo mode, where every view takes its demo branch.
    let store: TrendStore
    let kind: PresentKind
    let composition: EnvironmentComposition
    let summaryCount: Int
    let devices: DeviceCounts?
    let scoreCards: [PresentTile]
    /// Metric tiles for Protect-only and other environments, and the mobile row on Jamf Pro.
    let tiles: [PresentTile]
    let standParts: [StandPart]
    let changes: OverviewChanges?
    let adoption: AdoptionFigures?
    /// The adoption chart's PNG, drawn once; nil with figures means it could not be drawn.
    let adoptionImage: Data?
    let school: SchoolTileValues?
    let trendMetrics: [TrendSeries.Metric]
    let labels: MetricLabelInputs
    let story: ChartStory
    let notShown: [LeftOut]
    let changesStep: StepOutcome
    let overTimeStep: StepOutcome
    /// What the fleet scope left out of the figures, and that config.yaml could not be read;
    /// empty with the switch off.
    var scopeNotes: [FleetScopeNote] = []

    var isDemo: Bool { demoProfile != nil }

    /// The steps Present walks, in order: step 1 always, the others when they are shown.
    var steps: [PresentStep] {
        [.stand]
            + (changesStep == .shown ? [.changes] : [])
            + (overTimeStep == .shown ? [.overTime] : [])
    }

    func outcome(_ step: PresentStep) -> StepOutcome {
        switch step {
        case .stand: .shown
        case .changes: changesStep
        case .overTime: overTimeStep
        }
    }

    /// `load` is nil in demo mode, where every source is the demo one.
    static func make(
        load: PresentLoad?, store: TrendStore, settings: PresentSettings
    ) -> PresentSnapshot {
        PresentSnapshotBuilder(load: load, store: store, settings: settings).build()
    }
}
