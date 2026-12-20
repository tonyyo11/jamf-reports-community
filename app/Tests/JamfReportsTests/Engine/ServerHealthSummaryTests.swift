import XCTest
@testable import JamfReports

/// The server-health fields of the daily summary: credential expiries carried from the newest
/// snapshot, the notification count only when its kind landed, and what a rebuild keeps.
@MainActor
final class ServerHealthSummaryTests: XCTestCase {
    private let ws = "shsum"
    private let proFile = "profiles:\n  jamf_pro: shsum\n"

    private func makeRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SHSummary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(ws), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static var day: String { SummaryJSONParser.dateFormatter.string(from: .testNoon) }
    private func dataDir() throws -> URL { try WorkspacePaths.dataDir(for: ws) }

    private func summary() throws -> DailySummary {
        let file = try WorkspacePaths.summariesDir(for: ws)
            .appendingPathComponent("summary_\(Self.day).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    private func writeMDMSummary() throws {
        let dir = try WorkspacePaths.summariesDir(for: ws)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = DailySummary(
            date: Self.day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        ReportEngine.writeSummaryFile(
            base, to: dir.appendingPathComponent("summary_\(Self.day).json"), onLine: nil)
    }

    /// Stamped off the test clock, never the wall clock, since the run's age check uses the run's.
    private static func stamp(hoursBefore: Double = 0) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date.testNoon.addingTimeInterval(-hoursBefore * 3600))
    }

    private func save(_ text: String, _ kind: String, stamp: String? = nil) throws {
        let folder = try dataDir().appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(kind)_\(stamp ?? Self.stamp()).json"
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    /// A CA expiring `days` after `Date.testNoon`, as the reduction saves it.
    private func ca(days: Double, stamp: String? = nil) throws {
        let seconds = Int(Date.testNoon.timeIntervalSince1970 + days * 86_400)
        try save(#"{"notAfter":\#(seconds)}"#, "certificate-authority", stamp: stamp)
    }

    private func finalize(
        _ yaml: String? = nil, landed: [EnvironmentProducts.Product: Set<String>],
        maxAge: Int = 168
    ) throws {
        let environment = EnvironmentProfiles.resolve(
            config: try ConfigLoader.loadFromString(yaml ?? proFile), workspace: ws)
        ReportEngine.finalizeEnvironmentSummary(
            summariesDir: try WorkspacePaths.summariesDir(for: ws), dataDir: try dataDir(),
            environment: environment, workspace: try WorkspaceID(validating: ws),
            landed: landed, day: .testNoon, maxCacheAgeHours: maxAge, scopeKeys: nil,
            onLine: { _ in })
    }

    func testACAExpiredYesterdayIsStoredAndDecodes() throws {
        try makeRoot()
        try writeMDMSummary()
        try ca(days: -1)
        try finalize(landed: [.jamfPro: ["computers"]])
        let s = try summary()
        let entry = try XCTUnwrap(s.serverCredentialExpiries?["ca"])
        XCTAssertTrue(entry.expires.hasSuffix("Z"), "an ISO instant: \(entry.expires)")
        XCTAssertEqual(entry.asOf.count, 10)
        XCTAssertEqual(s.serverCredentialSoonestDays, -1)
        XCTAssertTrue(s.numbersAreInRange)
        XCTAssertNil(s.jamfProNotificationCount, "the kind did not land")
    }

    /// Volume purchasing rows as the reduction saves them, each token `days` after the test noon.
    private func vpp(_ locations: [(id: String, days: Double)]) throws {
        let rows = locations.map { location -> [String: Any] in
            ["id": location.id, "locationName": "l\(location.id)",
             "tokenExpiration": ISO8601Time.string(
                Date.testNoon.addingTimeInterval(location.days * 86_400)),
             "totalPurchasedLicenses": 10, "totalUsedLicenses": 4]
        }
        let data = try JSONSerialization.data(withJSONObject: rows)
        try save(String(decoding: data, as: UTF8.self), ReportEngine.volumePurchasingKind)
    }

    func testVolumePurchasingTokensAreStoredByLocation() throws {
        try makeRoot()
        try writeMDMSummary()
        try vpp([("1", 30), ("2", 300)])
        try finalize(landed: [.jamfPro: ["computers"]])
        let s = try summary()
        let entry = try XCTUnwrap(s.serverCredentialExpiries?["vpp:1"])
        XCTAssertTrue(entry.expires.hasSuffix("Z"), "an ISO instant: \(entry.expires)")
        XCTAssertNotNil(s.serverCredentialExpiries?["vpp:2"])
        XCTAssertEqual(s.serverCredentialSoonestDays, 30)
    }

    func testAMeasuredVolumePurchasingListDropsAGoneLocationAndAnEmptyOneDropsAll() throws {
        try makeRoot()
        try writeMDMSummary()
        try vpp([("1", 30), ("2", 300)])
        try finalize(landed: [.jamfPro: ["computers"]])
        let folder = try dataDir().appendingPathComponent(ReportEngine.volumePurchasingKind)
        try FileManager.default.removeItem(at: folder)
        try vpp([("2", 300)])
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertEqual(try summary().serverCredentialExpiries.map { Set($0.keys) }, ["vpp:2"])
        try FileManager.default.removeItem(at: folder)
        try save("[]", ReportEngine.volumePurchasingKind)
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertFalse(try summary().serverCredentialExpiries?.keys
            .contains { $0.hasPrefix("vpp:") } ?? false, "an empty list is measured: none left")
    }

    func testAnUnreadableVolumePurchasingListKeepsTheEarlierKeys() throws {
        try makeRoot()
        try writeMDMSummary()
        try vpp([("1", 30)])
        try finalize(landed: [.jamfPro: ["computers"]])
        let folder = try dataDir().appendingPathComponent(ReportEngine.volumePurchasingKind)
        try FileManager.default.removeItem(at: folder)
        try save("not json", ReportEngine.volumePurchasingKind)
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertNotNil(try summary().serverCredentialExpiries?["vpp:1"])
    }

    func testTwentyFiveLocationsWriteTheTwentySoonest() throws {
        try makeRoot()
        try writeMDMSummary()
        try vpp((1...25).map { ("\($0)", Double(26 - $0) * 10) })
        try finalize(landed: [.jamfPro: ["computers"]])
        let keys = Set(try summary().serverCredentialExpiries?.keys.filter {
            $0.hasPrefix("vpp:") } ?? [])
        XCTAssertEqual(keys.count, ReportEngine.maxADEInstances)
        XCTAssertTrue(keys.contains("vpp:25"), "the soonest, 10 days")
        XCTAssertFalse(keys.contains("vpp:1"), "the latest, 250 days, is past the cap")
    }

    func testExpiriesCarryOnADayTheirKindDidNotLandAndStopBeyondTheCacheAge() throws {
        try makeRoot()
        try writeMDMSummary()
        try ca(days: 40)
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertNotNil(try summary().serverCredentialExpiries?["ca"])
        // A snapshot past max_cache_age_hours is not carried; the earlier value stands.
        try FileManager.default.removeItem(
            at: try dataDir().appendingPathComponent("certificate-authority"))
        try ca(days: 10, stamp: "20200101T080000")
        try writeMDMSummary()
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertNil(try summary().serverCredentialExpiries)
    }

    private func sso(days: Double?) throws {
        let body = days.map {
            #"{"expiration":\#(Int(Date.testNoon.timeIntervalSince1970 + $0 * 86_400))}"#
        } ?? "{}"
        try save(body, "sso-certificate")
    }

    func testTheSSOCertificateExpiryIsWrittenBesideTheCA() throws {
        try makeRoot()
        try writeMDMSummary()
        try ca(days: 40)
        try sso(days: 20)
        try finalize(landed: [.jamfPro: ["computers"]])
        let entries = try XCTUnwrap(try summary().serverCredentialExpiries)
        XCTAssertEqual(Set(entries.keys), ["ca", "sso"])
        XCTAssertEqual(entries["sso"]?.asOf, Self.day)
    }

    func testAMeasuredEmptySSOCertificateDropsTheEarlierEntry() throws {
        try makeRoot()
        try writeMDMSummary()
        try sso(days: 20)
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertNotNil(try summary().serverCredentialExpiries?["sso"])
        try FileManager.default.removeItem(at: try dataDir().appendingPathComponent("sso-certificate"))
        try sso(days: nil)
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertNil(try summary().serverCredentialExpiries?["sso"])
    }

    func testAnUnmeasuredSSOCertificateLeavesTheEarlierEntryStanding() throws {
        try makeRoot()
        try writeMDMSummary()
        try sso(days: 20)
        try finalize(landed: [.jamfPro: ["computers"]])
        // Past the cache age, so the kind is not measured this run.
        try FileManager.default.removeItem(at: try dataDir().appendingPathComponent("sso-certificate"))
        try save(#"{"expiration":1}"#, "sso-certificate", stamp: "20200101T080000")
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertNotNil(try summary().serverCredentialExpiries?["sso"])
    }

    func testTheAgeCheckUsesTheRunClockNotTheWallClock() throws {
        try makeRoot()
        try writeMDMSummary()
        // 10 hours old on the run's clock, months old on the wall clock.
        try ca(days: 40, stamp: Self.stamp(hoursBefore: 10))
        try finalize(landed: [.jamfPro: ["computers"]], maxAge: 24)
        XCTAssertNotNil(try summary().serverCredentialExpiries?["ca"])
        // 30 hours old on the run's clock is past a 24-hour limit.
        try FileManager.default.removeItem(
            at: try dataDir().appendingPathComponent("certificate-authority"))
        try ca(days: 40, stamp: Self.stamp(hoursBefore: 30))
        try FileManager.default.removeItem(at: try WorkspacePaths.summariesDir(for: ws))
        try writeMDMSummary()
        try finalize(landed: [.jamfPro: ["computers"]], maxAge: 24)
        XCTAssertNil(try summary().serverCredentialExpiries)
    }

    func testTheSoonestADETokenSurvivesTheCapWhateverTheFileOrder() throws {
        try makeRoot()
        try writeMDMSummary()
        var rows = (1...25).map {
            #"{"id":"t\#($0)","tokenExpirationDate":"2028-01-\#(String(format: "%02d", $0))"}"#
        }
        rows.append(#"{"id":"soon","tokenExpirationDate":"2026-07-01"}"#)
        try save("[" + rows.joined(separator: ",") + "]", "device-enrollment-instances")
        try finalize(landed: [.jamfPro: ["device-enrollment-instances"]])
        let keys = try XCTUnwrap(try summary().serverCredentialExpiries)
        XCTAssertEqual(keys.count, 20)
        XCTAssertNotNil(keys["ade:soon"])
    }

    func testTheCapKeepsLiveTokensSoonestFirstThenTheMostRecentlyExpired() {
        func token(_ id: String, _ offset: Int) -> EnrollmentToken {
            let day = Calendar.current.date(byAdding: .day, value: offset, to: .testNoon)!
            let text = SummaryJSONParser.dateFormatter.string(from: day)
            return EnrollmentToken(
                row: ["id": id, "tokenExpirationDate": text], warningDays: 90, now: .testNoon)
        }
        var tokens = (1...22).map { token("old\($0)", -$0) }
        tokens += [token("live30", 30), token("live1", 1), token("live5", 5),
                   token("ancient", -100)]
        tokens.append(EnrollmentToken(row: ["id": "undated"], warningDays: 90, now: .testNoon))
        let ids = ReportEngine.cappedTokens(tokens).compactMap(\.id)
        XCTAssertEqual(Array(ids.prefix(5)), ["live1", "live5", "live30", "old1", "old2"])
        XCTAssertEqual(ids.count, 20)
        XCTAssertFalse(ids.contains("ancient"), "past the retention window")
        XCTAssertFalse(ids.contains("undated"))
    }

    func testAnInstanceDeletedInJamfProDisappearsWhenADEWasMeasured() {
        let older = DailySummary(
            date: Self.day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli",
            serverCredentialExpiries: [
                "ca": .init(expires: "2027-01-01T00:00:00Z", asOf: Self.day),
                "ade:1": .init(expires: "2027-03-01", asOf: Self.day),
                "ade:2": .init(expires: "2027-04-01", asOf: Self.day)])
        let measured = older.withEnvironment(products: nil, protect: nil, serverHealth: .init(
            expiries: ["ade:1": .init(expires: "2027-03-01", asOf: Self.day)],
            adeMeasured: true, notificationCount: nil))
        XCTAssertEqual(Set(measured.serverCredentialExpiries?.keys ?? [:].keys), ["ca", "ade:1"])
        let empty = older.withEnvironment(products: nil, protect: nil, serverHealth: .init(
            expiries: [:], adeMeasured: true, notificationCount: nil))
        XCTAssertEqual(Set(empty.serverCredentialExpiries?.keys ?? [:].keys), ["ca"])
        let unmeasured = older.withEnvironment(products: nil, protect: nil, serverHealth: .init(
            expiries: ["ca": .init(expires: "2027-02-01T00:00:00Z", asOf: Self.day)],
            notificationCount: nil))
        XCTAssertNotNil(unmeasured.serverCredentialExpiries?["ade:2"])
    }

    func testARebuildThatMeasuresOnlyTheCAKeepsTheEarlierADEEntries() {
        let older = DailySummary(
            date: Self.day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli",
            serverCredentialExpiries: [
                "ca": .init(expires: "2027-01-01T00:00:00Z", asOf: Self.day),
                "ade:1": .init(expires: "2027-03-01", asOf: Self.day)])
        let merged = older.withEnvironment(products: nil, protect: nil, serverHealth: .init(
            expiries: ["ca": .init(expires: "2027-02-01T00:00:00Z", asOf: Self.day)],
            notificationCount: nil))
        XCTAssertEqual(merged.serverCredentialExpiries?["ade:1"]?.expires, "2027-03-01")
        XCTAssertEqual(merged.serverCredentialExpiries?["ca"]?.expires, "2027-02-01T00:00:00Z")
    }

    func testNothingLandedStillWritesExpiriesFromTheNewestSnapshot() throws {
        try makeRoot()
        try writeMDMSummary()
        try ca(days: 40)
        try finalize(landed: [:])
        XCTAssertNotNil(try summary().serverCredentialExpiries?["ca"], "the .keptExisting guard")
    }

    func testADESyncFailingCountIsWrittenOnlyWhenItsKindLanded() throws {
        try makeRoot()
        try writeMDMSummary()
        try save("""
            [{"instanceId":"1","syncState":"FAILED"},{"instanceId":"2","syncState":"SUCCESSFUL"}]
            """, "device-enrollment-syncs")
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertNil(try summary().adeSyncFailingCount)
        try finalize(landed: [.jamfPro: ["device-enrollment-syncs"]])
        XCTAssertEqual(try summary().adeSyncFailingCount, 1)
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertEqual(try summary().adeSyncFailingCount, 1, "an earlier run's count stands")
    }

    func testMoreThanTwentyFailingInstancesAreAllCounted() throws {
        try makeRoot()
        try writeMDMSummary()
        let rows = (1...25).map { #"{"instanceId":"\#($0)","syncState":"FAILED"}"# }
        try save("[\(rows.joined(separator: ","))]", "device-enrollment-syncs")
        try finalize(landed: [.jamfPro: ["device-enrollment-syncs"]])
        XCTAssertEqual(try summary().adeSyncFailingCount, 25,
                       "the 20 token cap is not this count's")
    }

    func testNotificationCountIsWrittenOnlyWhenItsKindLanded() throws {
        try makeRoot()
        try writeMDMSummary()
        try save(#"[{"type":"A"},{"type":"A"},{}]"#, "jamf-pro-notifications")
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertNil(try summary().jamfProNotificationCount)
        try finalize(landed: [.jamfPro: ["jamf-pro-notifications"]])
        XCTAssertEqual(try summary().jamfProNotificationCount, 3)
        // An earlier run's count stands when this run did not measure it.
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertEqual(try summary().jamfProNotificationCount, 3)
        // A landed empty list is a measured zero.
        try save("[]", "jamf-pro-notifications")
        try finalize(landed: [.jamfPro: ["jamf-pro-notifications"]])
        XCTAssertEqual(try summary().jamfProNotificationCount, 0)
    }

    func testAnUnreadableADESnapshotKeepsTheEarlierExpiries() throws {
        try makeRoot()
        try writeMDMSummary()
        try save(#"[{"id":"1","tokenExpirationDate":"2027-03-01"}]"#,
                 "device-enrollment-instances", stamp: Self.stamp(hoursBefore: 2))
        try finalize(landed: [.jamfPro: ["device-enrollment-instances"]])
        XCTAssertNotNil(try summary().serverCredentialExpiries?["ade:1"])
        try save("{not json", "device-enrollment-instances")
        try finalize(landed: [.jamfPro: ["device-enrollment-instances"]])
        XCTAssertNotNil(try summary().serverCredentialExpiries?["ade:1"],
                        "an unreadable list is not measured, so it is not an empty one")
    }

    func testADETokensAreKeyedByIdWithTheDayAndNoName() throws {
        try makeRoot()
        try writeMDMSummary()
        try save(#"[{"id":"1","name":"Acme Corp ADE","tokenExpirationDate":"2027-03-01"},"#
            + #"{"id":"../x","name":"n","tokenExpirationDate":"2027-04-01"},"#
            + #"{"id":"2","name":"n","tokenExpirationDate":"soon"}]"#,
            "device-enrollment-instances")
        try finalize(landed: [.jamfPro: ["device-enrollment-instances"]])
        let s = try summary()
        XCTAssertEqual(s.serverCredentialExpiries?.keys.sorted(), ["ade:1"])
        XCTAssertEqual(s.serverCredentialExpiries?["ade:1"]?.expires, "2027-03-01")
        let file = try WorkspacePaths.summariesDir(for: ws)
            .appendingPathComponent("summary_\(Self.day).json")
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("Acme"))
    }

    func testAJamfSchoolEnvironmentGetsNoServerHealthFields() throws {
        try makeRoot()
        try writeMDMSummary()
        try ca(days: 40)
        try finalize("profiles:\n  jamf_school: shsum\n", landed: [.jamfSchool: ["school-devices"]])
        let s = try summary()
        XCTAssertNil(s.serverCredentialExpiries)
        XCTAssertNil(s.jamfProNotificationCount)
    }

    func testARebuildKeepsWhatTheNewSummaryDidNotMeasure() {
        let older = DailySummary(
            date: Self.day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli",
            serverCredentialExpiries: ["ca": .init(expires: "2027-01-01T00:00:00Z", asOf: Self.day)],
            jamfProNotificationCount: 2)
        let fresh = DailySummary(
            date: Self.day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        let merged = fresh.filling(from: older)
        XCTAssertEqual(merged.serverCredentialExpiries, older.serverCredentialExpiries)
        XCTAssertEqual(merged.jamfProNotificationCount, 2)
        XCTAssertEqual(
            fresh.withEnvironment(products: nil, protect: nil, serverHealth: .init(
                expiries: nil, notificationCount: 7)).jamfProNotificationCount, 7)
    }

    func testTheSoonestDaysAreComputedFromEachSummarysOwnDate() {
        let summary = DailySummary(
            date: "2026-06-15", totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli",
            serverCredentialExpiries: [
                "ca": .init(expires: "2026-06-25T12:00:00Z", asOf: "2026-06-15"),
                "ade:1": .init(expires: "2026-06-20", asOf: "2026-06-15"),
                "ade:2": .init(expires: "garbage", asOf: "2026-06-15"),
            ])
        XCTAssertEqual(summary.serverCredentialSoonestDays, 5)
        XCTAssertEqual(TrendStore.environmentValue(.serverCredentialSoonestDays, in: summary), 5)
        XCTAssertNil(TrendStore.environmentValue(.jamfProNotifications, in: summary))
    }

    func testTheTrendMetricsAreOfferedOnlyOnAJamfProWorkspace() {
        XCTAssertTrue(TrendSeries.Metric.serverCredentialSoonestDays.isServerHealth)
        XCTAssertFalse(TrendSeries.Metric.schoolMetrics.contains(.serverCredentialSoonestDays))
        XCTAssertFalse(TrendSeries.Metric.allCases.contains(.jamfProNotifications))
        XCTAssertEqual(TrendSeries.Metric.serverCredentialSoonestDays.polarity, .higherIsBetter)
        XCTAssertEqual(TrendSeries.Metric.jamfProNotifications.polarity, .lowerIsBetter)
        XCTAssertEqual(
            TrendSeries.Metric(rawValue: "serverCredentialSoonestDays"), .serverCredentialSoonestDays)
        let domain = TrendsView.chartYDomain(
            metric: .serverCredentialSoonestDays, values: [-5, 40])
        XCTAssertEqual(domain.lowerBound, -5)
    }

    // MARK: - LAPS (opt-in)

    func testLAPSCountIsWrittenOnlyWhenItsKindLandedThisRun() throws {
        try makeRoot()
        try writeMDMSummary()
        try save(#"{"totalCount":4}"#, "laps-pending-rotations")
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertNil(try summary().lapsPendingCount)
        try finalize(landed: [.jamfPro: ["laps-pending-rotations"]])
        XCTAssertEqual(try summary().lapsPendingCount, 4)
        try finalize(landed: [.jamfPro: ["computers"]])
        XCTAssertEqual(try summary().lapsPendingCount, 4, "an earlier run's count stands")
        try save(#"{"totalCount":0}"#, "laps-pending-rotations")
        try finalize(landed: [.jamfPro: ["laps-pending-rotations"]])
        XCTAssertEqual(try summary().lapsPendingCount, 0, "a measured zero")
        XCTAssertTrue(try summary().numbersAreInRange)
    }

    func testAJamfSchoolEnvironmentGetsNoLAPSCount() throws {
        try makeRoot()
        try writeMDMSummary()
        try save(#"{"totalCount":4}"#, "laps-pending-rotations")
        try finalize("profiles:\n  jamf_school: shsum\n", landed: [.jamfSchool: ["school-devices"]])
        XCTAssertNil(try summary().lapsPendingCount)
    }

    func testLAPSMergesAndIsATrendAndAnAlertMetric() {
        let older = DailySummary(
            date: Self.day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli", lapsPendingCount: 3)
        let fresh = DailySummary(
            date: Self.day, totalDevices: 5, fileVaultPct: nil, compliancePct: nil,
            staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
            source: "jamf-cli")
        XCTAssertEqual(fresh.filling(from: older).lapsPendingCount, 3)
        XCTAssertEqual(
            fresh.withEnvironment(products: nil, protect: nil, serverHealth: .init(
                expiries: nil, notificationCount: nil, lapsPendingCount: 9)).lapsPendingCount, 9)
        XCTAssertEqual(TrendStore.environmentValue(.lapsPending, in: older), 3)
        XCTAssertNil(TrendStore.environmentValue(.lapsPending, in: fresh))
        XCTAssertTrue(TrendSeries.Metric.lapsPending.isServerHealth)
        XCTAssertEqual(TrendSeries.Metric.lapsPending.polarity, .lowerIsBetter)
        XCTAssertEqual(TrendSeries.Metric(rawValue: "lapsPending"), .lapsPending)
        XCTAssertFalse(TrendSeries.Metric.allCases.contains(.lapsPending))
        XCTAssertEqual(AlertMetric.lapsPendingCount.rawValue, "laps_pending_count")
        XCTAssertEqual(AlertMetric.lapsPendingCount.value(in: older), 3)
        XCTAssertNil(AlertMetric.lapsPendingCount.value(in: fresh))
        XCTAssertFalse(AlertMetric.lapsPendingCount.isPercentage)
        let hits = MetricAlertEvaluator.evaluate(
            rules: [AlertRule(metric: "laps_pending_count", when: "above", threshold: 2)],
            current: older, prior: nil)
        XCTAssertEqual(hits.count, 1)
    }
}
