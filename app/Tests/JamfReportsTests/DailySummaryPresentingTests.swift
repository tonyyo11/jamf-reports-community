import XCTest
@testable import JamfReports

/// `DailySummary.forPresenting()` and the review of every stored field that goes with it.
/// A field added to `DailySummary` fails `testEveryStoredFieldIsClassified` until someone says
/// whether Present may carry it.
final class DailySummaryPresentingTests: XCTestCase {
    /// Counts, shares, dates, file stamps and names from product vocabulary or the organization's
    /// own configuration (baseline, agent and severity names, EA column names): safe to show.
    static let kept: Set<String> = [
        "date", "totalDevices", "fileVaultPct", "compliancePct", "staleCount", "staleRule",
        "staleAges", "staleSource", "osCurrentPct", "crowdstrikePct", "patchPct", "source",
        "sipPct", "firewallPct", "gatekeeperPct", "secureBootPct", "bootstrapPct", "xprotectPct",
        "cvePct", "mscpScorePct", "securityScore", "actionItemsP0", "actionItemsP1",
        "actionItemsP2", "noBaselineActive", "complianceIsProxy", "mscpBands", "mscpBandColumns",
        "collectionSources", "mobileDeviceCount", "patchPctBasis", "securityScoreBasis",
        "securityAgentCoverage", "mobile", "products", "protectComputerCount", "protectMatched",
        "protectOpenAlerts", "protectAlertCounts", "protectSignaturesBehind",
        "protectAgentBehind", "protectDisconnected", "securityCloudDeviceCount",
        "securityCloudMatched", "securityCloudRiskCounts", "osMajorCounts", "osVersionCounts",
        "modelFamilyCounts", "mobileFormFactorCounts", "lastSeenBuckets",
        "jamfProNotificationCount", "lapsPendingCount", "adeSyncFailingCount",
        "appInstallersHealth", "patchPolicyHealth", "changes",
        // Derived from `date` at construction; not encoded.
        "parsedDate"
    ]
    /// Cleared (`collectedByHost`, `provenance`) or renamed (`serverCredentialExpiries`).
    static let cleared: Set<String> = ["collectedByHost", "provenance", "serverCredentialExpiries"]

    private static let hostText = "ops-mac-07.example.invalid"
    private static let operatorText = "someone@ops-mac-07.example.invalid"
    private static let tenantText = "https://tenant.example.invalid"
    private static let profileText = "profile-name-example"

    private func populated() -> DailySummary {
        let share = MobileSummary.Share(met: 3, of: 4)
        let provenance = Provenance(
            runID: "run-1", generatedAt: Date(timeIntervalSince1970: 0),
            profile: Self.profileText, jamfCLIVersion: "1.0.0",
            jamfTenantURL: Self.tenantText, operatorUserHost: Self.operatorText)
        let ages = StaleAgeCounts([(age: .days(40), flag: false)])
        return DailySummary(
            date: "2026-12-01", totalDevices: 10, fileVaultPct: 90, compliancePct: 80,
            staleCount: 1, osCurrentPct: 70, crowdstrikePct: 60, patchPct: 50,
            source: "jamf-cli", provenance: provenance, sipPct: 1, firewallPct: 2,
            gatekeeperPct: 3, secureBootPct: 4, bootstrapPct: 5, xprotectPct: 6, cvePct: 7,
            mscpScorePct: 8, securityScore: 9, actionItemsP0: 1, actionItemsP1: 2,
            actionItemsP2: 3, noBaselineActive: 1, complianceIsProxy: false,
            mscpBands: ["NIST": MSCPBandCounts(
                pass: 1, low: 1, medLow: 1, medium: 1, high: 1, noData: 1)],
            mscpBandColumns: ["NIST": "ea_column"], collectionSources: ["computers": "live"],
            mobileDeviceCount: 2, collectedByHost: Self.hostText, patchPctBasis: "device",
            securityScoreBasis: "fileVault", securityAgentCoverage: ["Agent": 50],
            mobile: MobileSummary(managed: 2, unmanaged: 0), products: ["jamf_pro"],
            protectComputerCount: 5, protectMatched: share, protectOpenAlerts: 1,
            protectAlertCounts: ["high": 1], protectSignaturesBehind: share,
            protectAgentBehind: share, protectDisconnected: share,
            securityCloudDeviceCount: 4, securityCloudMatched: share,
            securityCloudRiskCounts: ["low": 1], osMajorCounts: ["macOS 26": 9],
            modelFamilyCounts: ["MacBook": 9], mobileFormFactorCounts: ["iPad": 2],
            lastSeenBuckets: LastSeenBuckets(computers: .init(underOneDay: 1)),
            serverCredentialExpiries: [
                "vpp:token-b": CredentialExpiryEntry(expires: "2027-02-01", asOf: "2026-12-01"),
                "ade:token-a": CredentialExpiryEntry(expires: "2027-01-01", asOf: "2026-12-01"),
                "ca": CredentialExpiryEntry(expires: "2027-03-01", asOf: "2026-12-01")],
            jamfProNotificationCount: 1, lapsPendingCount: 1, adeSyncFailingCount: 1,
            appInstallersHealth: DeploymentSummaryGroup(
                figures: .init(judged: 1, atWarning: 0, atCritical: 0), levels: .init(
                    warning: 50, critical: 80)),
            patchPolicyHealth: nil,
            changes: FleetChangeSummary(computers: ComputerChanges(currentCount: 10)),
            staleRule: RecordedStaleRule(StaleRule(days: 30, basis: StaleBasis.allCases)),
            staleAges: ages,
            staleSource: StaleSource(snapshot: "device-compliance.json", measuredAt: Date()),
            osVersionCounts: ["macOS 26.1": 9])
    }

    private func json(_ summary: DailySummary) throws -> [String: Any] {
        let data = try JSONEncoder().encode(summary)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testEveryStoredFieldIsClassified() {
        let stored = Set(Mirror(reflecting: populated()).children.compactMap(\.label))
        let reviewed = Self.kept.union(Self.cleared)
        XCTAssertEqual(
            stored.subtracting(reviewed), [],
            "A new DailySummary field needs a kept-or-cleared decision for Present")
        XCTAssertEqual(reviewed.subtracting(stored), [], "A reviewed field is gone")
        XCTAssertTrue(Self.kept.isDisjoint(with: Self.cleared))
    }

    func testFixtureFillsEveryField() {
        // A field left nil in the fixture would pass the comparison below without being tried.
        // `patchPolicyHealth` is the one deliberately left to a second group's absence.
        let empty = Mirror(reflecting: populated()).children.filter {
            Mirror(reflecting: $0.value).displayStyle == .optional
                && Mirror(reflecting: $0.value).children.isEmpty
        }.compactMap(\.label)
        XCTAssertEqual(empty, ["patchPolicyHealth"])
    }

    func testOnlyTheClearedFieldsDiffer() throws {
        let before = try json(populated())
        let after = try json(populated().forPresenting())
        let changed = Set(before.keys).union(after.keys).filter {
            (before[$0] as? NSObject) != (after[$0] as? NSObject)
        }
        XCTAssertEqual(changed, Self.cleared)
        XCTAssertNil(after["collectedByHost"])
        XCTAssertNil(after["provenance"])
    }

    func testCredentialKeysAreRenamedInKeyOrderAndEntriesKept() throws {
        let presented = populated().forPresenting()
        let map = try XCTUnwrap(presented.serverCredentialExpiries)
        XCTAssertEqual(Set(map.keys), ["credential-1", "credential-2", "credential-3"])
        XCTAssertEqual(map["credential-1"]?.expires, "2027-01-01")  // ade:token-a
        XCTAssertEqual(map["credential-2"]?.expires, "2027-03-01")  // ca
        XCTAssertEqual(map["credential-3"]?.expires, "2027-02-01")  // vpp:token-b
        XCTAssertEqual(
            presented.serverCredentialSoonestDays, populated().serverCredentialSoonestDays)
    }

    func testNoIdentifyingTextSurvivesEncoding() throws {
        let data = try JSONEncoder().encode(populated().forPresenting())
        let text = String(decoding: data, as: UTF8.self)
        for needle in [Self.hostText, Self.operatorText, Self.tenantText, Self.profileText,
                       "token-a", "token-b"] {
            XCTAssertFalse(text.contains(needle), needle)
        }
    }

    func testNilFieldsStayNil() {
        let bare = DailySummary(
            date: "2026-12-01", totalDevices: 1, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
        XCTAssertNil(bare.forPresenting().serverCredentialExpiries)
    }
}
