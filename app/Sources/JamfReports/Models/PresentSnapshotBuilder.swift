import Foundation

/// Builds a `PresentSnapshot` from the load and settings, one part at a time.
@MainActor
struct PresentSnapshotBuilder {
    let load: PresentLoad?
    let store: TrendStore
    let settings: PresentSettings

    private var demo: String? { settings.demoProfile }
    private var newest: DailySummary? { store.newestTwoSummaries.newest }

    private var kind: PresentKind {
        let products = settings.products
        if products.isSchool { return .school }
        if products.has(.jamfPro) { return .jamfPro }
        return products.isProtectOnly ? .protectOnly : .otherProducts
    }

    private var composition: EnvironmentComposition {
        if let demo { return DemoData.composition(for: demo) }
        return EnvironmentComposition(
            summary: store.newestTwoSummaries.newest, previous: store.newestTwoSummaries.previous)
    }

    /// The rule the newest day was counted under, as the score tiles word it; demo mode has no
    /// day, so it is the configured one.
    private var countedRule: StaleRule {
        demo == nil
            ? newest?.countedRule(orElse: settings.staleRule) ?? settings.staleRule
            : settings.staleRule
    }

    private var labels: MetricLabelInputs {
        var labels = settings.labels
        labels.complianceIsProxy = demo == nil && store.latestComplianceIsProxy
        // The trend metrics' "Stale Computers (>Nd)" names the days the figures were counted
        // under, not the ones captured with the settings.
        labels.staleDays = countedRule.days
        return labels
    }

    func build() -> PresentSnapshot {
        let kind = kind
        let composition = composition
        let metrics = trendMetrics()
        let summaryCount = load?.trendSnapshot.summaries.count ?? 2
        let adoption = kind == .jamfPro && composition.allowsMacs ? adoption() : nil
        // Drawn once here, under "Preparing…"; a step revisited shows the same image.
        let adoptionImage = adoption.flatMap { SlideImage.render(SlideImage.chart(from: $0)) }
        var left: [LeftOut] = []
        var parts: [StandPart] = []
        var cards: [PresentTile] = []
        var tiles: [PresentTile] = []
        switch kind {
        case .jamfPro:
            let plan = jamfProParts(composition: composition, adoption: adoption)
            parts = plan.parts
            left = plan.left
            cards = plan.cards
            tiles = plan.tiles
        case .protectOnly:
            tiles = tileRow(Self.protectOnlyMetrics)
            left = [LeftOut(
                name: L("Jamf Protect alerts and computers"), wording: .notWhilePresenting,
                detail: L("They list individual computers."))]
        case .otherProducts:
            tiles = tileRow(metrics)
            if tiles.isEmpty {
                left = [LeftOut(
                    name: PresentStep.stand.title, wording: .cannotShow,
                    detail: L("No figure this workspace collects is part of Present yet."))]
            }
        case .school:
            left = Self.schoolLeftOut
            if schoolValues(kind) == nil {
                // A list that is there and did not read is not one never collected.
                let unread = load?.school?.unreadable
                    .contains(SchoolFleetService.devicesKind) == true
                left.insert(LeftOut(
                    name: L("Devices"), wording: .cannotShow,
                    detail: unread
                        ? L("The School device snapshot could not be read")
                        : L("No Jamf School device list collected yet.")), at: 0)
            }
        }
        let changes = changesFigures(kind: kind, composition: composition)
        let twoCollects = L("Needs two collects.")
        let changesStep: StepOutcome = summaryCount < 2 ? .dropped(twoCollects) : changes.outcome
        let overTimeStep: StepOutcome = summaryCount < 2
            ? .dropped(twoCollects)
            : metrics.isEmpty ? .dropped(L("No figure to chart yet.")) : .shown
        // A dropped step is one line among the parts left out, with its reason.
        for (step, outcome) in [(PresentStep.changes, changesStep), (.overTime, overTimeStep)] {
            if case .dropped(let reason) = outcome {
                left.append(LeftOut(name: step.title, wording: .cannotShow, detail: reason))
            }
        }
        return PresentSnapshot(
            // The controller opens a live snapshot only over a summary it could read.
            asOf: demo != nil ? DemoData.referenceDate : newest?.parsedDate ?? settings.now,
            demoProfile: demo, store: store,
            kind: kind, composition: composition, summaryCount: summaryCount,
            devices: kind == .jamfPro ? deviceCounts() : nil, scoreCards: cards, tiles: tiles,
            standParts: parts, changes: changes.figures, adoption: adoption,
            adoptionImage: adoptionImage,
            school: schoolValues(kind),
            trendMetrics: metrics, labels: labels, story: settings.story, notShown: left,
            changesStep: changesStep, overTimeStep: overTimeStep,
            scopeNotes: scopeNotes(kind))
    }

    /// The device counts and score cards come from the newest summary (a School workspace's from
    /// its device list), so the note is that day's, with a flip of the setting since.
    private func scopeNotes(_ kind: PresentKind) -> [FleetScopeNote] {
        let scope = settings.scope
        if let demo, kind != .school {
            return [DemoData.scopeNote(for: demo, scope: scope)].compactMap { $0 }
        }
        guard kind == .school else {
            return FleetScopeNote.forSummary(newest, saved: settings.scopeIsSaved ? scope : nil)
        }
        let school = demo != nil ? DemoData.schoolSnapshot : load?.school
        if scope.unreadable {
            return [school?.unreadableScopeNote ?? scope.unreadableNote].compactMap { $0 }
        }
        guard scope.excludesUnmanaged else { return [] }
        return [school.map { $0.scoped(by: scope).scopeNote }].compactMap { $0 }
    }

    // MARK: Step 1, Jamf Pro

    private func jamfProParts(
        composition: EnvironmentComposition, adoption: AdoptionFigures?
    ) -> (parts: [StandPart], left: [LeftOut], cards: [PresentTile], tiles: [PresentTile]) {
        var parts: [StandPart] = [], left: [LeftOut] = []
        let shownMetrics = OverviewScoreCards.shown(
            selected: settings.selectedScoreCards, composition: composition,
            isOffered: { settings.scoreCardOffered($0, composition) })
        let cards = shownMetrics.map { PresentTile(figure: figure($0), caption: nil) }
        let mobile = tileRow(Self.mobileMetrics.filter { !shownMetrics.contains($0) })
        let plan = OverviewLayout.plan(
            layout: settings.layout, composition: composition, hasJamfPro: true,
            demoMode: demo != nil, aiSupported: settings.aiSupported)
        for planned in plan where planned.section != .changes {
            let section = planned.section
            switch planned.availability {
            case .hiddenByLayout:
                left.append(LeftOut(
                    name: section.title, wording: .layoutOff, detail: section.summary))
            case .leftOut(let reason):
                left.append(LeftOut(name: section.title, wording: .cannotShow, detail: reason))
            case .shown:
                if let part = standPart(section, hasCards: !cards.isEmpty, adoption: adoption) {
                    parts.append(part)
                } else if let reason = Self.unavailableReason(
                    section, hasSelection: !settings.selectedScoreCards.isEmpty,
                    hasAdoption: adoption != nil) {
                    left.append(LeftOut(name: section.title, wording: .cannotShow, detail: reason))
                } else {
                    left.append(Self.excluded(section))
                }
            }
        }
        return (parts, left, cards, mobile)
    }

    private func standPart(
        _ section: OverviewSection, hasCards: Bool, adoption: AdoptionFigures?
    ) -> StandPart? {
        switch section {
        case .managedDevices: .devices
        case .scoreCards: hasCards ? .scoreCards : nil
        case .osDistribution: adoption == nil ? nil : .adoption
        case .mobileDevices: .mobileTiles
        default: nil
        }
    }

    /// The Overview's own reasons for a section that is allowed but has nothing to draw.
    private static func unavailableReason(
        _ section: OverviewSection, hasSelection: Bool, hasAdoption: Bool
    ) -> String? {
        switch section {
        case .scoreCards:
            hasSelection
                ? OverviewUnavailable.noScoreCardApplies : OverviewUnavailable.noScoreCardsSelected
        case .osDistribution:
            hasAdoption ? nil : L("No inventory summary collected yet.")
        default: nil
        }
    }

    /// The sections Present leaves out on purpose (D4 and the privacy rule).
    private static func excluded(_ section: OverviewSection) -> LeftOut {
        let detail = switch section {
        case .aiInsight: L("It is generated text.")
        case .topFailingRules, .securityAgents: L("It comes from device-level data.")
        case .recentActivity: L("It lists individual devices.")
        default: L("It shows this Mac's folders and connection.")
        }
        return LeftOut(name: section.title, wording: .notWhilePresenting, detail: detail)
    }

    private func deviceCounts() -> DeviceCounts? {
        if demo != nil {
            return DeviceCounts(
                computers: DemoData.totalDevices,
                mobile: DemoData.scoped(settings.scope).mobileCount)
        }
        return newest.map { DeviceCounts(computers: $0.totalDevices, mobile: $0.mobileDeviceCount) }
    }

    // MARK: Tiles

    static let mobileMetrics: [TrendSeries.Metric] = [
        .mobileManaged, .mobileSupervised, .mobileOSCurrent, .mobilePasscode,
        .mobileDataProtection, .mobileStale, .mobileJailbroken,
    ]

    static let protectOnlyMetrics: [TrendSeries.Metric] = [
        .protectComputers, .protectOpenAlerts, .protectSignaturesBehind, .protectAgentBehind,
        .protectDisconnected,
    ]

    private func figure(_ metric: TrendSeries.Metric) -> ScoreCardFigure {
        ScoreCardFigures.make(
            metric: metric,
            points: demo == nil ? store.currentPoints(metric: metric) : [],
            demoValues: demo.map {
                DemoData.trends(for: $0, scope: settings.scope)[metric] ?? []
            },
            comparable: demo != nil || store.latestValuesComparable(metric: metric),
            labels: labels, format: settings.percentFormat,
            staleRule: countedRule,
            unaged: demo == nil ? newest?.unagedMacs : nil)
    }

    private func tileRow(_ metrics: [TrendSeries.Metric]) -> [PresentTile] {
        metrics.map { PresentTile(figure: figure($0), caption: caption(for: $0)) }
    }

    private func caption(for metric: TrendSeries.Metric) -> String? {
        switch metric {
        case .protectOpenAlerts: Self.alertCaption(newest?.protectAlertCounts)
        case .mobileManaged:
            Self.platformCaption(
                demo != nil ? DemoData.scoped(settings.scope).mobileSummary : newest?.mobile)
        default: nil
        }
    }

    /// Jamf Protect's severities, in the HTML report's order.
    static let protectSeverities = ["high", "medium", "low", "informational"]

    /// "High 2 · Low 1". A key another Mac's summary could hold that is not one of Protect's
    /// severities is left out of the caption; the tile's figure still counts it.
    static func alertCaption(_ counts: [String: Int]?) -> String? {
        guard let counts else { return nil }
        let lowered = Dictionary(
            counts.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: +)
        let parts = protectSeverities.compactMap { key in
            lowered[key].map { "\(ManagementDetail.severityValue(key)) \($0)" }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The `MobileSummary.platforms` keys the app writes (`SummaryDeviceMaps.mobilePlatform`,
    /// `MobileSummary.platformKey`).
    static let mobilePlatforms: Set<String> = ["iOS", "iPadOS", "tvOS", "visionOS", "Other"]

    /// Managed devices per platform, largest first then by name, zero counts left out. A key
    /// not in `mobilePlatforms` is left out of the caption, as the Overview's device types are;
    /// the tile's figure still counts it.
    static func platformCaption(_ summary: MobileSummary?) -> String? {
        guard let platforms = summary?.platforms else { return nil }
        let rows = platforms.compactMap { key, value in
            value.managed > 0 && mobilePlatforms.contains(key) ? (key, value.managed) : nil
        }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
        return rows.isEmpty ? nil : rows.map { "\(LShown($0.0)) \($0.1)" }.joined(separator: " · ")
    }

    // MARK: Other steps and sources

    private func changesFigures(
        kind: PresentKind, composition: EnvironmentComposition
    ) -> (figures: OverviewChanges?, outcome: StepOutcome) {
        guard kind == .jamfPro, composition.allowsMacs else {
            return (nil, .dropped(L("What changed needs Jamf Pro with Macs.")))
        }
        let built = demo != nil
            ? DemoData.overviewChanges
            : store.overviewChanges(format: settings.percentFormat)
        // Present shows Macs only: a card with nothing but mobile rows is no Mac comparison.
        guard let built = built?.withoutMobile() else {
            return (nil, .dropped(
                L("No comparison yet: needs computers collected on two different days.")))
        }
        return (built.withoutLinks(), .shown)
    }

    private func trendMetrics() -> [TrendSeries.Metric] {
        TrendMetricOffer.offered(
            candidates: settings.metricCandidates, demoMode: demo != nil,
            isSchool: settings.products.isSchool, storeOffers: { store.offers($0) },
            hasMSCPBandHistory: store.hasMSCPBandHistory,
            hasPoints: { metric in
                !TrendsHeroModel.points(
                    store: store, metric: metric, range: settings.openingRange,
                    demoProfile: demo, demoScope: settings.scope).isEmpty
            })
    }

    private func adoption() -> AdoptionFigures? {
        if demo != nil {
            let rows = DemoData.osDistribution.map {
                InventorySummaryRow(
                    osVersion: String($0.version.drop(while: { !$0.isNumber })), count: $0.count)
            }
            return figures(rows: rows, sofaRows: [], date: DemoData.referenceDate, demo: true)
        }
        guard let load, let rows = load.inventoryRows else { return nil }
        return figures(
            rows: rows, sofaRows: load.sofaRows,
            date: load.inventoryDate ?? newest?.parsedDate ?? settings.now)
    }

    private func figures(
        rows: [InventorySummaryRow], sofaRows: [SOFAFeedService.OSFamilyRow], date: Date,
        demo: Bool = false
    ) -> AdoptionFigures? {
        guard let (bars, hasFeed) = OSAdoptionChart.figures(rows: rows, sofaRows: sofaRows) else {
            return nil
        }
        return AdoptionFigures(bars: bars, hasFeed: hasFeed, asOf: date, demo: demo)
    }

    private func schoolValues(_ kind: PresentKind) -> SchoolTileValues? {
        guard kind == .school else { return nil }
        let days = settings.staleRule.days
        if demo != nil {
            return .make(
                snapshot: DemoData.schoolSnapshot, staleDays: days, now: DemoData.referenceDate,
                scope: settings.scope)
        }
        // No device file read means no count, never "Devices 0" (SchoolOverviewView does the same).
        guard let school = load?.school, let collected = school.devicesDate else { return nil }
        return .make(
            snapshot: school, staleDays: days,
            now: JudgingDate.file(collected, run: settings.now).day, scope: settings.scope)
    }

    private static var schoolLeftOut: [LeftOut] {
        [L("Platforms"), L("Device health"), L("In Jamf School")].map {
            LeftOut(name: $0, wording: .notWhilePresenting, detail: L("Not part of Present yet."))
        }
    }
}
