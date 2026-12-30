import XCTest
@testable import JamfReports

/// `DailySummary.forPresenting()` and the review of every stored field, nested types included,
/// that goes with it. A field added to `DailySummary` or to a type it carries fails
/// `testEveryStoredFieldIsClassified` until someone says whether Present may carry it.
final class DailySummaryPresentingTests: XCTestCase {
    /// Fields Present may carry: counts, shares, dates, file stamps and names from product
    /// vocabulary or the organization's own configuration (baseline, agent and severity names,
    /// EA column names). Paths are `Type.field`; a dictionary's keys and values are its field.
    static let kept: Set<String> = [
        "DailySummary.date", "DailySummary.parsedDate", "DailySummary.totalDevices",
        "DailySummary.fileVaultPct", "DailySummary.compliancePct", "DailySummary.staleCount",
        "DailySummary.staleRule", "DailySummary.staleAges", "DailySummary.osCurrentPct",
        "DailySummary.crowdstrikePct", "DailySummary.patchPct", "DailySummary.source",
        "DailySummary.sipPct", "DailySummary.firewallPct", "DailySummary.gatekeeperPct",
        "DailySummary.secureBootPct", "DailySummary.bootstrapPct", "DailySummary.xprotectPct",
        "DailySummary.cvePct", "DailySummary.mscpScorePct", "DailySummary.securityScore",
        "DailySummary.actionItemsP0", "DailySummary.actionItemsP1", "DailySummary.actionItemsP2",
        "DailySummary.noBaselineActive", "DailySummary.complianceIsProxy",
        "DailySummary.mscpBands", "DailySummary.mscpBandColumns",
        "DailySummary.collectionSources", "DailySummary.mobileDeviceCount",
        "DailySummary.patchPctBasis", "DailySummary.securityScoreBasis",
        "DailySummary.securityAgentCoverage", "DailySummary.mobile", "DailySummary.products",
        "DailySummary.protectComputerCount", "DailySummary.protectMatched",
        "DailySummary.protectOpenAlerts", "DailySummary.protectAlertCounts",
        "DailySummary.protectSignaturesBehind", "DailySummary.protectAgentBehind",
        "DailySummary.protectDisconnected", "DailySummary.securityCloudDeviceCount",
        "DailySummary.securityCloudMatched", "DailySummary.securityCloudRiskCounts",
        "DailySummary.osMajorCounts", "DailySummary.osVersionCounts",
        "DailySummary.modelFamilyCounts", "DailySummary.mobileFormFactorCounts",
        "DailySummary.lastSeenBuckets", "DailySummary.jamfProNotificationCount",
        "DailySummary.lapsPendingCount", "DailySummary.adeSyncFailingCount",
        "DailySummary.macsIdentityCertExpiringCount", "DailySummary.macsMultipleAdminsCount",
        "DailySummary.macsLowDiskCount", "DailySummary.management",
        "ManagementSummary.basis", "ManagementSummary.mdmProfileNotExpired",
        "ManagementSummary.userApprovedMdm", "ManagementSummary.automatedEnrollment",
        "ManagementSummary.attested",
        "DailySummary.appInstallersHealth", "DailySummary.patchPolicyHealth",
        "DailySummary.changes", "DailySummary.fleetScope", "DailySummary.matchesCarried",
        "CarriedMatches.protect", "CarriedMatches.securityCloud",
        "CarriedMatches.securityScore",
        "RecordedFleetScope.key", "RecordedFleetScope.macsKey", "RecordedFleetScope.mobileKey",
        "RecordedFleetScope.macsBase", "RecordedFleetScope.securityWholeFleet",
        "RecordedFleetScope.macsLeftOut", "RecordedFleetScope.mobileLeftOut",
        "RecordedFleetScope.macsUnknown", "RecordedFleetScope.mobileUnknown",
        "RecordedFleetScope.macsLeftOutNoBinary", "RecordedFleetScope.unreadableSources",
        "RecordedFleetScope.macsWholeFleet",
        "MSCPBandCounts.pass", "MSCPBandCounts.low", "MSCPBandCounts.medLow",
        "MSCPBandCounts.medium", "MSCPBandCounts.high", "MSCPBandCounts.noData",
        "Share.met", "Share.of",
        "MobileSummary.managed", "MobileSummary.unmanaged", "MobileSummary.supervised",
        "MobileSummary.passcode", "MobileSummary.dataProtection", "MobileSummary.activationLock",
        "MobileSummary.osCurrent", "MobileSummary.osCurrentBasis", "MobileSummary.stale",
        "MobileSummary.staleDays", "MobileSummary.staleAges", "MobileSummary.jailbroken",
        "MobileSummary.updateErrors", "MobileSummary.devices", "MobileSummary.platforms",
        "StaleAgeCounts.days", "StaleAgeCounts.flagged", "StaleAgeCounts.older",
        "StaleAgeCounts.future", "StaleAgeCounts.binaryMissing", "StaleAgeCounts.undated",
        "RecordedStaleRule.days", "RecordedStaleRule.basis",
        "LastSeenBuckets.computers", "LastSeenBuckets.mobile", "LastSeenBuckets.mobilePlatforms",
        "Counts.underOneDay", "Counts.underSevenDays", "Counts.sevenDaysOrMore", "Counts.never",
        "DeploymentSummaryGroup.judged", "DeploymentSummaryGroup.atWarning",
        "DeploymentSummaryGroup.atCritical", "DeploymentSummaryGroup.warningPercent",
        "DeploymentSummaryGroup.criticalPercent", "DeploymentSummaryGroup.minimumInScope",
        "FleetChangeSummary.computers", "FleetChangeSummary.benchmarks",
        "FleetChangeSummary.patch",
        "ComputerChanges.currentStamp", "ComputerChanges.baselineStamp",
        "ComputerChanges.currentCount", "ComputerChanges.priorCount", "ComputerChanges.staleDays",
        "ComputerChanges.staleBasis", "ComputerChanges.fileVaultRule",
        "ComputerChanges.baselineUnreadable", "ComputerChanges.baselineUnreadableReason",
        "ComputerChanges.largeChangePercent", "ComputerChanges.joined", "ComputerChanges.left",
        "ComputerChanges.leftScope", "ComputerChanges.enteredScope",
        "ComputerChanges.osChanged", "ComputerChanges.becameStale",
        "ComputerChanges.noLongerStale", "ComputerChanges.fileVaultOff",
        "ComputerChanges.fileVaultStoppedReporting", "ComputerChanges.unidentified",
        "ComputerChanges.ambiguous", "ComputerChanges.scope", "ComputerChanges.unkeyedDays",
        "BenchmarkChanges.currentStamp", "BenchmarkChanges.baselineStamp",
        "BenchmarkChanges.newlyFailing", "BenchmarkChanges.notCompared",
        "BenchmarkChanges.baselineUnreadable", "BenchmarkChanges.baselineUnreadableReason",
        "PatchChanges.currentStamp", "PatchChanges.baselineStamp", "PatchChanges.startedFailing",
        "PatchChanges.stoppedFailing", "PatchChanges.leftOut", "PatchChanges.notInComputers",
        "PatchChanges.computersStamp", "PatchChanges.baselineUnreadable",
        "PatchChanges.baselineUnreadableReason",
        // The renamed credential map keeps each entry's dates.
        "CredentialExpiryEntry.expires", "CredentialExpiryEntry.asOf",
    ]
    /// Cleared (`collectedByHost`, `provenance`, `staleSource`, which names a snapshot file and
    /// that nothing in Present reads) or renamed (`serverCredentialExpiries` keys).
    static let cleared: Set<String> = [
        "DailySummary.collectedByHost", "DailySummary.provenance", "DailySummary.staleSource",
        "DailySummary.serverCredentialExpiries",
        "Provenance.runID", "Provenance.generatedAt", "Provenance.profile",
        "Provenance.jamfCLIVersion", "Provenance.jamfTenantURL", "Provenance.operatorUserHost",
        "StaleSource.snapshot", "StaleSource.measuredAt", "StaleSource.computers",
    ]
    /// The text fields that reach Present: product and configuration vocabulary, stamps and
    /// dates. Every other planted text must be gone after `forPresenting()`.
    static let keptText: Set<String> = [
        "DailySummary.source", "DailySummary.mscpBands", "DailySummary.mscpBandColumns",
        "DailySummary.collectionSources", "DailySummary.patchPctBasis",
        "DailySummary.securityScoreBasis", "DailySummary.securityAgentCoverage",
        "DailySummary.products", "DailySummary.protectAlertCounts",
        "DailySummary.securityCloudRiskCounts", "DailySummary.osMajorCounts",
        "DailySummary.osVersionCounts", "DailySummary.modelFamilyCounts",
        "DailySummary.mobileFormFactorCounts", "MobileSummary.osCurrentBasis",
        // Compared bases and a base name from the app's own vocabulary, never a device.
        "RecordedFleetScope.key", "RecordedFleetScope.macsKey", "RecordedFleetScope.mobileKey",
        "RecordedFleetScope.macsBase", "RecordedFleetScope.unreadableSources",
        "MobileSummary.platforms", "LastSeenBuckets.mobilePlatforms", "RecordedStaleRule.basis",
        // A compared definition marker (`ManagementSummary.definition`), never a device.
        "ManagementSummary.basis",
        "ComputerChanges.currentStamp", "ComputerChanges.baselineStamp",
        "ComputerChanges.staleBasis", "ComputerChanges.fileVaultRule", "ComputerChanges.scope",
        "BenchmarkChanges.currentStamp", "BenchmarkChanges.baselineStamp",
        "PatchChanges.currentStamp", "PatchChanges.baselineStamp", "PatchChanges.computersStamp",
        "CredentialExpiryEntry.expires", "CredentialExpiryEntry.asOf",
    ]
    /// Text the fixture cannot plant: the summary's own date is parsed, stale-age keys are
    /// made from day counts, and the unkeyed scope days are calendar days the parser checks.
    static let unplanted: Set<String> = [
        "DailySummary.date", "StaleAgeCounts.days", "StaleAgeCounts.binaryMissing",
        "ComputerChanges.unkeyedDays",
    ]

    private static let mark = "PLANTED"
    private static let fixed = Date(timeIntervalSince1970: 1_796_000_000)

    private func plant(_ name: String) -> String { "\(Self.mark)-\(name)" }

    private func mobile() -> MobileSummary {
        let share = MobileSummary.Share(met: 3, of: 4)
        var inner = MobileSummary(managed: 1, unmanaged: 0)
        inner.supervised = share
        var mobile = MobileSummary(managed: 2, unmanaged: 1)
        mobile.supervised = share
        mobile.passcode = share
        mobile.dataProtection = share
        mobile.activationLock = share
        mobile.osCurrent = share
        mobile.osCurrentBasis = plant("basis")
        mobile.stale = 1
        mobile.staleDays = 30
        mobile.staleAges = StaleAgeCounts([(age: .days(40), flag: false)])
        mobile.jailbroken = 0
        mobile.updateErrors = 0
        mobile.devices = 3
        mobile.platforms = [plant("platform"): inner]
        return mobile
    }

    private func changes() -> FleetChangeSummary {
        var computers = ComputerChanges()
        computers.currentStamp = plant("stamp")
        computers.baselineStamp = plant("stamp")
        computers.currentCount = 10
        computers.priorCount = 9
        computers.staleDays = 30
        computers.staleBasis = [plant("basis")]
        computers.fileVaultRule = plant("rule")
        computers.scope = plant("key")
        computers.unkeyedDays = ["2026-11-02"]
        computers.baselineUnreadable = false
        computers.baselineUnreadableReason = .readError
        computers.largeChangePercent = 20
        computers.joined = 1
        computers.left = 0
        computers.leftScope = 1
        computers.enteredScope = 0
        computers.osChanged = 1
        computers.becameStale = 1
        computers.noLongerStale = 0
        computers.fileVaultOff = 0
        computers.fileVaultStoppedReporting = 0
        computers.unidentified = 0
        computers.ambiguous = 0
        let benchmarks = BenchmarkChanges(
            currentStamp: plant("stamp"), baselineStamp: plant("stamp"), newlyFailing: 1,
            notCompared: 0, baselineUnreadable: false, baselineUnreadableReason: .tooLarge)
        let patch = PatchChanges(
            currentStamp: plant("stamp"), baselineStamp: plant("stamp"), startedFailing: 1,
            stoppedFailing: 0, leftOut: 0, notInComputers: 0, computersStamp: plant("stamp"),
            baselineUnreadable: false, baselineUnreadableReason: .undecodable)
        return FleetChangeSummary(computers: computers, benchmarks: benchmarks, patch: patch)
    }

    private func populated() -> DailySummary {
        let share = MobileSummary.Share(met: 3, of: 4)
        let provenance = Provenance(
            runID: plant("run"), generatedAt: Self.fixed, profile: plant("profile"),
            jamfCLIVersion: plant("version"), jamfTenantURL: plant("tenant"),
            operatorUserHost: plant("operator"))
        let counts = LastSeenBuckets.Counts(
            underOneDay: 1, underSevenDays: 1, sevenDaysOrMore: 1, never: 1)
        let group = DeploymentSummaryGroup(
            figures: .init(judged: 1, atWarning: 0, atCritical: 0),
            levels: .init(warning: 50, critical: 80))
        return DailySummary(
            date: "2026-12-01", totalDevices: 10, fileVaultPct: 90, compliancePct: 80,
            staleCount: 1, osCurrentPct: 70, crowdstrikePct: 60, patchPct: 50,
            source: plant("source"), provenance: provenance, sipPct: 1, firewallPct: 2,
            gatekeeperPct: 3, secureBootPct: 4, bootstrapPct: 5, xprotectPct: 6, cvePct: 7,
            mscpScorePct: 8, securityScore: 9, actionItemsP0: 1, actionItemsP1: 2,
            actionItemsP2: 3, noBaselineActive: 1, complianceIsProxy: false,
            mscpBands: [plant("baseline"): MSCPBandCounts(
                pass: 1, low: 1, medLow: 1, medium: 1, high: 1, noData: 1)],
            mscpBandColumns: [plant("baseline"): plant("column")],
            collectionSources: [plant("kind"): plant("live")],
            mobileDeviceCount: 2, collectedByHost: plant("host"), patchPctBasis: plant("basis"),
            securityScoreBasis: plant("basis"), securityAgentCoverage: [plant("agent"): 50],
            mobile: mobile(), products: [plant("product")],
            protectComputerCount: 5, protectMatched: share, protectOpenAlerts: 1,
            protectAlertCounts: [plant("severity"): 1], protectSignaturesBehind: share,
            protectAgentBehind: share, protectDisconnected: share,
            securityCloudDeviceCount: 4, securityCloudMatched: share,
            securityCloudRiskCounts: [plant("risk"): 1],
            osMajorCounts: [plant("major"): 9], modelFamilyCounts: [plant("family"): 9],
            mobileFormFactorCounts: [plant("form"): 2],
            lastSeenBuckets: LastSeenBuckets(
                computers: counts, mobile: counts, mobilePlatforms: [plant("platform"): counts]),
            serverCredentialExpiries: Dictionary(uniqueKeysWithValues: [
                ("vpp:\(plant("token-b"))", "b"), ("ade:\(plant("token-a"))", "a"),
                (plant("ca"), "c"),
            ].map { ($0.0, CredentialExpiryEntry(
                expires: plant("expires-\($0.1)"), asOf: plant("asof"))) }),
            jamfProNotificationCount: 1, lapsPendingCount: 1, adeSyncFailingCount: 1,
            macsIdentityCertExpiringCount: 1, macsMultipleAdminsCount: 1, macsLowDiskCount: 1,
            management: ManagementSummary(
                basis: plant("basis"), mdmProfileNotExpired: share, userApprovedMdm: share,
                automatedEnrollment: share, attested: share),
            appInstallersHealth: group, patchPolicyHealth: group,
            changes: changes(),
            staleRule: RecordedStaleRule(key: "30d:\(plant("basis"))"),
            staleAges: StaleAgeCounts(measured: [
                (age: .days(40), flag: false, binaryMissing: false),
                (age: .days(3), flag: false, binaryMissing: true),
                (age: .days(-1), flag: false, binaryMissing: false),
                (age: nil, flag: false, binaryMissing: false),
            ]),
            staleSource: StaleSource(
                snapshot: plant("snapshot"), measuredAt: Self.fixed, computers: plant("computers")),
            osVersionCounts: [plant("version"): 9],
            matchesCarried: CarriedMatches(protect: true, securityCloud: true, securityScore: true),
            fleetScope: RecordedFleetScope(
                key: plant("key"), macsKey: plant("key"), mobileKey: plant("key"),
                macsBase: plant("base"), securityWholeFleet: true, macsLeftOut: 2,
                mobileLeftOut: 1, macsUnknown: 3, mobileUnknown: 2,
                unreadableSources: [plant("source")], macsLeftOutNoBinary: 1, macsWholeFleet: 40))
    }

    // MARK: Walk

    private struct Walk {
        /// Every `Type.field` reached, with the text it holds.
        var paths: [String: [String]] = [:]
        /// `Type.field` paths found nil somewhere, and found holding a value somewhere.
        var nils: Set<String> = []
        var filled: Set<String> = []
    }

    private func walk(_ value: Any, _ path: String, _ out: inout Walk) {
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            if let some = mirror.children.first {
                out.filled.insert(path)
                walk(some.value, path, &out)
            } else {
                out.nils.insert(path)
            }
            return
        }
        if let text = value as? String {
            out.paths[path, default: []].append(text)
            return
        }
        if value is Date || value is Bool || value is Int || value is Double { return }
        switch mirror.displayStyle {
        case .struct, .class:
            let type = String(describing: type(of: value))
            for child in mirror.children {
                guard let label = child.label else { continue }
                let field = "\(type).\(label)"
                out.paths[field, default: []] += []
                walk(child.value, field, &out)
            }
        case .dictionary:
            for child in mirror.children {
                for part in Mirror(reflecting: child.value).children {
                    walk(part.value, path, &out)
                }
            }
        case .collection, .set:
            for child in mirror.children { walk(child.value, path, &out) }
        default:
            return
        }
    }

    private func walked(_ summary: DailySummary) -> Walk {
        var out = Walk()
        walk(summary, "DailySummary", &out)
        return out
    }

    // MARK: Tests

    func testEveryStoredFieldIsClassified() {
        let stored = Set(walked(populated()).paths.keys)
        let reviewed = Self.kept.union(Self.cleared)
        XCTAssertEqual(
            stored.subtracting(reviewed), [],
            "A new stored field needs a kept-or-cleared decision for Present")
        XCTAssertEqual(reviewed.subtracting(stored), [], "A reviewed field is gone")
        XCTAssertTrue(Self.kept.isDisjoint(with: Self.cleared))
    }

    func testFixtureFillsEveryField() {
        // A field nil everywhere would pass the comparisons below without being tried; an inner
        // platform entry may leave one nil that the outer value fills.
        let walk = walked(populated())
        XCTAssertEqual(walk.nils.subtracting(walk.filled), [])
    }

    func testEveryTextFieldIsPlanted() {
        for (path, texts) in walked(populated()).paths where !texts.isEmpty {
            guard !Self.unplanted.contains(path) else { continue }
            XCTAssertTrue(texts.allSatisfy { $0.contains(Self.mark) }, path)
        }
    }

    func testOnlyTheReviewedTextSurvives() {
        let survivors = Set(walked(populated().forPresenting()).paths.compactMap { path, texts in
            texts.contains { $0.contains(Self.mark) } ? path : nil
        })
        XCTAssertEqual(survivors, Self.keptText)
        XCTAssertTrue(Self.keptText.isSubset(of: Self.kept))
    }

    func testOnlyTheClearedTopLevelFieldsDiffer() throws {
        let before = try json(populated())
        let after = try json(populated().forPresenting())
        let changed = Set(before.keys).union(after.keys).filter {
            (before[$0] as? NSObject) != (after[$0] as? NSObject)
        }
        XCTAssertEqual(
            changed, ["collectedByHost", "provenance", "staleSource", "serverCredentialExpiries"])
        XCTAssertNil(after["collectedByHost"])
        XCTAssertNil(after["provenance"])
        XCTAssertNil(after["staleSource"])
    }

    func testCredentialKeysAreRenamedInKeyOrderAndEntriesKept() throws {
        let presented = populated().forPresenting()
        let map = try XCTUnwrap(presented.serverCredentialExpiries)
        XCTAssertEqual(Set(map.keys), ["credential-1", "credential-2", "credential-3"])
        // Key order: "PLANTED-ca" sorts before "ade:…", which sorts before "vpp:…".
        XCTAssertEqual(map["credential-1"]?.expires, plant("expires-c"))
        XCTAssertEqual(map["credential-2"]?.expires, plant("expires-a"))
        XCTAssertEqual(map["credential-3"]?.expires, plant("expires-b"))
    }

    func testNoClearedTextSurvivesEncoding() throws {
        let data = try JSONEncoder().encode(populated().forPresenting())
        let text = String(decoding: data, as: UTF8.self)
        for needle in ["host", "operator", "tenant", "profile", "run", "token-a", "token-b",
                       "snapshot"].map(plant) {
            XCTAssertFalse(text.contains(needle), needle)
        }
    }

    func testNilFieldsStayNil() {
        let bare = DailySummary(
            date: "2026-12-01", totalDevices: 1, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil)
        XCTAssertNil(bare.forPresenting().serverCredentialExpiries)
        XCTAssertNil(bare.forPresenting().staleSource)
    }

    private func json(_ summary: DailySummary) throws -> [String: Any] {
        let data = try JSONEncoder().encode(summary)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
