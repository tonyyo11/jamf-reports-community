import XCTest
@testable import JamfReports

/// The issues block sits in each Overview's fixed area: nothing it adds reaches a saved layout,
/// the sidebar choices, the score-card selection or Present, and it links only where it can land.
/// What a View body decides (where the block is drawn) is checked in `LocalizationLayoutTests`'
/// renders; here are the values the placement must leave alone and the link rule's seam.
@MainActor
final class OverviewIssuesPlacementTests: XCTestCase {

    private let pro = EnvironmentProducts(products: [.jamfPro], composition: .unknown)

    // MARK: Saved values read and write back unchanged

    private func object(_ json: String) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)
    }

    func testASaved212LayoutReadsAndWritesBackUnchanged() throws {
        let saved = """
        {"order":["scoreCards","managedDevices","aiInsight","changes","osDistribution",\
        "mobileDevices","topFailingRules","securityAgents","recentActivity","workspaceStatus"],\
        "hidden":["recentActivity","securityAgents"]}
        """
        let layout = OverviewLayout.parse(saved)
        XCTAssertEqual(layout.order.first, .scoreCards)
        XCTAssertEqual(layout.hidden, [.recentActivity, .securityAgents])
        XCTAssertEqual(try object(layout.serialized), try object(saved))
    }

    func testASavedHiddenTabsValueReadsAndWritesBackUnchanged() {
        let saved = "outreach,patch,protectDashboard"
        XCTAssertEqual(TabVisibility.parse(saved).serialize(), saved)
    }

    func testASavedScoreCardSelectionReadsAndWritesBackUnchanged() throws {
        let suite = "OverviewIssuesPlacementTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = "stability,fileVault,osCurrent"
        defaults.set(saved, forKey: WorkspaceStore.scoreCardsKey)
        let cards = try XCTUnwrap(WorkspaceStore.loadPersistedScoreCards(defaults: defaults))
        XCTAssertEqual(cards, [.stability, .fileVault, .osCurrent])
        WorkspaceStore.persistScoreCards(cards, defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: WorkspaceStore.scoreCardsKey), saved)
    }

    // MARK: The block is not a layout section and Present does not carry it

    func testTheBlockIsNotAnOverviewSection() {
        XCTAssertEqual(
            OverviewSection.allCases.map(\.rawValue),
            ["aiInsight", "changes", "managedDevices", "scoreCards", "osDistribution",
             "mobileDevices", "topFailingRules", "securityAgents", "recentActivity",
             "workspaceStatus"])
    }

    private func holdsIssues(_ value: Any) -> Bool {
        if value is OverviewHealth || value is IssueRow { return true }
        if let dictionary = value as? [AnyHashable: Any] {
            return dictionary.values.contains { holdsIssues($0) }
        }
        return Mirror(reflecting: value).children.contains { holdsIssues($0.value) }
    }

    func testPresentSnapshotCarriesNoIssueRows() {
        let settings = PresentSettings(
            layout: .standard, products: DemoData.environmentProducts(for: "meridian-prod"),
            selectedScoreCards: WorkspaceStore.defaultScoreCards,
            scoreCardOffered: { metric, composition in
                metric.isOffered(under: .default, in: composition)
            },
            labels: MetricLabelInputs(
                benchmarkLabel: nil, edrAgentName: nil, complianceIsProxy: false, staleDays: 30),
            story: .standard, staleRule: StaleRule(days: 30), percentFormat: .standard,
            aiSupported: true, alertLevels: [], openingRange: .w4,
            metricCandidates: TrendSeries.Metric.allCases, demoProfile: "meridian-prod",
            now: Date(timeIntervalSince1970: 1_800_000_000))
        let snapshot = PresentSnapshot.make(load: nil, store: TrendStore(), settings: settings)
        XCTAssertFalse(holdsIssues(snapshot))
        XCTAssertTrue(holdsIssues(OverviewHealth.build(
            summaries: [DailySummary(
                date: "2026-12-01", totalDevices: 10, fileVaultPct: 10, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli")],
            rules: [], products: pro)), "the walker finds an issue row when one is there")
    }

    func testTheProtectPageDrawsNoBlockUnlessItIsTheOverview() {
        XCTAssertFalse(ProtectView().asOverview)
        XCTAssertTrue(ProtectView(asOverview: true).asOverview)
    }

    // MARK: Links

    private func crossedRow(_ figure: IssueFigure, products: EnvironmentProducts) throws -> IssueRow {
        let protectSummary = DailySummary(
            date: "2026-12-01", totalDevices: 10, fileVaultPct: 10, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", protectOpenAlerts: 4, protectAlertCounts: ["high": 4])
        let health = OverviewHealth.build(
            summaries: [protectSummary], rules: [], products: products)
        return try XCTUnwrap(
            health.crossed.first { $0.figure == figure }, "\(health.crossed.map(\.figure))")
    }

    func testNoLinkForAScreenTheSidebarHides() throws {
        // A device row opens Devices, a core tab no one can hide; alerts open Jamf Protect.
        let products = EnvironmentProducts(products: [.jamfPro, .protect], composition: .macsOnly)
        let row = try crossedRow(.protectHighAlerts, products: products)
        let target = try XCTUnwrap(row.link)
        let shown = TabVisibility()
        let hidden = TabVisibility(hidden: [target])
        XCTAssertEqual(
            IssuesBlockText.link(row) { IssuesBlockText.reachable($0, visibility: shown, omit: []) },
            target)
        XCTAssertNil(
            IssuesBlockText.link(row) { IssuesBlockText.reachable($0, visibility: hidden, omit: []) })
    }

    func testNoSelfLinkOnTheProtectOnlyOverview() throws {
        let protect = EnvironmentProducts(products: [.protect], composition: .unknown)
        let row = try crossedRow(.protectHighAlerts, products: protect)
        XCTAssertEqual(row.link, .protectDashboard)
        let visibility = TabVisibility()
        XCTAssertEqual(
            IssuesBlockText.link(row) {
                IssuesBlockText.reachable($0, visibility: visibility, omit: [])
            }, .protectDashboard, "another host keeps the link")
        XCTAssertNil(IssuesBlockText.link(row) {
            IssuesBlockText.reachable($0, visibility: visibility, omit: [.protectDashboard])
        })
    }
}
