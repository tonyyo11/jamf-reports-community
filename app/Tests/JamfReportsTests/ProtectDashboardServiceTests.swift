import XCTest
@testable import JamfReports

@MainActor
final class ProtectDashboardServiceTests: XCTestCase {

    /// Writes `json` to a uniquely named temp file; the caller removes it.
    private func writeTemp(_ json: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("protect-\(UUID().uuidString).json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testViewInstantiationInDemoMode() throws {
        let workspace = WorkspaceStore()
        workspace.demoMode = true
        _ = ProtectView().environment(workspace)
        // No crash = success
    }

    func testViewInstantiationInProductionMode() throws {
        let workspace = WorkspaceStore()
        workspace.demoMode = false
        workspace.profile = "test"
        _ = ProtectView().environment(workspace)
        // No crash = success
    }

    func testLoadWithAllNilURLsReturnsEmpty() throws {
        let snapshot = ProtectDashboardService.load(
            overviewURL: nil,
            alertsURL: nil,
            computersURL: nil
        )

        XCTAssertFalse(snapshot.isDetected)
        XCTAssertTrue(snapshot.overviewItems.isEmpty)
        XCTAssertTrue(snapshot.alerts.isEmpty)
        XCTAssertTrue(snapshot.computers.isEmpty)
        XCTAssertEqual(snapshot.totalComputers, 0)
        XCTAssertEqual(snapshot.webProtectionActiveCount, 0)
        XCTAssertEqual(snapshot.fullDiskAccessCount, 0)
        XCTAssertEqual(snapshot.connectedCount, 0)
        XCTAssertEqual(snapshot.highAlerts, 0)
        XCTAssertEqual(snapshot.mediumAlerts, 0)
        XCTAssertEqual(snapshot.lowAlerts, 0)
        XCTAssertEqual(snapshot.informationalAlerts, 0)
        XCTAssertNil(snapshot.sourceFile)
        XCTAssertNil(snapshot.snapshotDate)
    }

    func testLoadPlansDecodesArrayShapeAndMarksDetected() throws {
        let url = try writeTemp("""
        [{"actionConfig":"Default Actions","autoUpdate":true,"logLevel":"INFO",
          "name":"Standard","telemetry":"Standard Telemetry","unifiedLoggingFilterSets":""}]
        """)
        defer { try? FileManager.default.removeItem(at: url) }

        let snapshot = ProtectDashboardService.load(
            overviewURL: nil, alertsURL: nil, computersURL: nil, plansURL: url)

        XCTAssertTrue(snapshot.isDetected, "a decoded plans file should mark Protect detected")
        XCTAssertEqual(snapshot.plans.count, 1)
        XCTAssertEqual(snapshot.plans.first?.name, "Standard")
        XCTAssertEqual(snapshot.plans.first?.telemetry, "Standard Telemetry")
        XCTAssertEqual(snapshot.plans.first?.autoUpdate, true)
    }

    func testLoadsJamfCLIFixturesIntoAggregates() throws {
        // The fixtures are jamf-cli flatten rows: enum fullDiskAccess, Connected or Disconnected,
        // one alert with no computer and one plan with no telemetry.
        let fixtures = TestFixtures.dir("jamf-cli-data")
        let snapshot = ProtectDashboardService.load(
            overviewURL: nil,
            alertsURL: fixtures.appendingPathComponent("protect-alerts/alerts_happy.json"),
            computersURL: fixtures.appendingPathComponent("protect-computers/computers_happy.json"),
            plansURL: fixtures.appendingPathComponent("protect-plans/plans_happy.json")
        )

        XCTAssertTrue(snapshot.isDetected)
        XCTAssertEqual(snapshot.alerts.count, 4)
        XCTAssertEqual(snapshot.computers.count, 3)
        XCTAssertEqual(snapshot.plans.count, 3)
        XCTAssertEqual(snapshot.webProtectionActiveCount, 1)
        XCTAssertEqual(snapshot.fullDiskAccessCount, 1, "only Authorized counts as granted")
        XCTAssertEqual(snapshot.connectedCount, 2, "Disconnected must not count as connected")
        XCTAssertEqual(snapshot.highAlerts, 1, "New")
        XCTAssertEqual(snapshot.mediumAlerts, 1, "InProgress")
        XCTAssertEqual(snapshot.lowAlerts, 0, "the Low alert is Resolved")
        XCTAssertEqual(snapshot.informationalAlerts, 0, "the Informational alert is AutoResolved")
        XCTAssertEqual(snapshot.openAlertCount, 2)
        XCTAssertNotNil(snapshot.sourceFile)
        XCTAssertNotNil(snapshot.snapshotDate)
    }

    /// Protect's real SEVERITY values, mixed-case, proving informational is
    /// counted (case-insensitive "info" prefix) alongside the other three tiers.
    func testAlertSeverityCountsIncludesInformationalCaseInsensitive() throws {
        let url = try writeTemp("""
        [{"severity":"High","uuid":"a1"},
         {"severity":"medium","uuid":"a2"},
         {"severity":"LOW","uuid":"a3"},
         {"severity":"Informational","uuid":"a4"},
         {"severity":"informational","uuid":"a5"}]
        """)
        defer { try? FileManager.default.removeItem(at: url) }

        let snapshot = ProtectDashboardService.load(
            overviewURL: nil, alertsURL: url, computersURL: nil)

        XCTAssertEqual(snapshot.highAlerts, 1)
        XCTAssertEqual(snapshot.mediumAlerts, 1)
        XCTAssertEqual(snapshot.lowAlerts, 1)
        XCTAssertEqual(snapshot.informationalAlerts, 2)
    }

    /// NFR, 2026-11-11: an InProgress High and an AutoResolved Low alert read as High 1, Low 0.
    func testResolvedAndAutoResolvedAlertsAreNotCounted() throws {
        let url = try writeTemp("""
        [{"uuid":"a1","severity":"High","status":"InProgress","computer":"mac-a",
          "created":"2026-11-10T09:00:00Z","received":"2026-11-10T09:00:01Z",
          "eventType":"GPProcessEvent","analytics":"Example Analytic"},
         {"uuid":"a2","severity":"Low","status":"AutoResolved","computer":"mac-b",
          "created":"2026-11-09T09:00:00Z","received":"2026-11-09T09:00:01Z",
          "eventType":"GPFSEvent","analytics":"Other Analytic"},
         {"uuid":"a3","severity":"High","status":"Resolved"}]
        """)
        defer { try? FileManager.default.removeItem(at: url) }

        let snapshot = ProtectDashboardService.load(
            overviewURL: nil, alertsURL: url, computersURL: nil)

        XCTAssertEqual(snapshot.alerts.count, 3, "closed alerts are still listed")
        XCTAssertEqual(snapshot.highAlerts, 1)
        XCTAssertEqual(snapshot.lowAlerts, 0)
        XCTAssertEqual(snapshot.openAlertCount, 1)
    }

    /// AutoResolved is not final: the next collect's snapshot can reopen the alert.
    func testAutoResolvedAlertThatReopensIsCountedFromTheNewSnapshot() throws {
        let closed = try writeTemp(#"[{"uuid":"a2","severity":"Low","status":"AutoResolved"}]"#)
        let reopened = try writeTemp(#"[{"uuid":"a2","severity":"Low","status":"InProgress"}]"#)
        defer {
            try? FileManager.default.removeItem(at: closed)
            try? FileManager.default.removeItem(at: reopened)
        }

        func lowAlerts(_ url: URL) -> Int {
            ProtectDashboardService.load(
                overviewURL: nil, alertsURL: url, computersURL: nil).lowAlerts
        }
        XCTAssertEqual(lowAlerts(closed), 0)
        XCTAssertEqual(lowAlerts(reopened), 1)
    }

    func testAlertOpenStatusRule() {
        for status in ["New", "InProgress", "newstatus", nil] as [String?] {
            XCTAssertTrue(ProtectAlertRow.isOpen(status: status), "\(status ?? "nil") is open")
        }
        for status in ["Resolved", "AutoResolved", " autoresolved ", "RESOLVED"] {
            XCTAssertFalse(ProtectAlertRow.isOpen(status: status), "\(status) is closed")
        }
    }

    func testOddFieldTypeCostsTheFieldNotTheList() throws {
        // Each odd value is the shape the old decoders expected; the other rows must still load.
        let alerts = try writeTemp("""
        [{"computer":{"hostName":"old-shape.example"},"severity":"High","uuid":"a1"},
         {"computer":"lab-mac-01.example","severity":"Low","uuid":"a2"}]
        """)
        let computers = try writeTemp("""
        [{"fullDiskAccess":true,"hostname":"old-shape.example","uuid":"c1"},
         {"fullDiskAccess":"Authorized","hostname":"lab-mac-01.example","uuid":"c2"}]
        """)
        let plans = try writeTemp("""
        [{"autoUpdate":true,"logLevel":"INFO","name":"Alpha","telemetry":true,
          "unifiedLoggingFilterSets":""},
         {"autoUpdate":false,"logLevel":"INFO","name":"Beta","telemetry":"Standard Telemetry",
          "unifiedLoggingFilterSets":""}]
        """)
        defer {
            for url in [alerts, computers, plans] { try? FileManager.default.removeItem(at: url) }
        }

        let snapshot = ProtectDashboardService.load(
            overviewURL: nil, alertsURL: alerts, computersURL: computers,
            plansURL: plans)

        XCTAssertEqual(snapshot.alerts.map(\.hostName), [nil, "lab-mac-01.example"])
        XCTAssertEqual(snapshot.alerts.map(\.severity), ["High", "Low"])
        XCTAssertEqual(snapshot.computers.map(\.hostName),
                       ["old-shape.example", "lab-mac-01.example"])
        XCTAssertEqual(snapshot.computers.map(\.fullDiskAccess), [nil, true])
        XCTAssertEqual(snapshot.plans.map(\.name), ["Alpha", "Beta"])
        XCTAssertEqual(snapshot.plans.map(\.telemetry), [nil, "Standard Telemetry"])
    }

    func testConnectionPredicateCaseInsensitivity() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let computersFile = tempDir.appendingPathComponent("computers-connection-test.json")

        // jamf-cli prints Protect's Connected or Disconnected status
        let computersJSON = """
        [
            {
                "uuid": "1",
                "hostname": "mac-1.example",
                "connectionStatus": "Connected"
            },
            {
                "uuid": "2",
                "hostname": "mac-2.example",
                "connectionStatus": "connected"
            },
            {
                "uuid": "3",
                "hostname": "mac-3.example",
                "connectionStatus": "CONNECTED"
            },
            {
                "uuid": "4",
                "hostname": "mac-4.example",
                "connectionStatus": "Disconnected"
            },
            {
                "uuid": "5",
                "hostname": "mac-5.example"
            }
        ]
        """

        try computersJSON.write(to: computersFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: computersFile)
        }

        let snapshot = ProtectDashboardService.load(
            overviewURL: nil,
            alertsURL: nil,
            computersURL: computersFile
        )

        // Connected counts in any case; Disconnected and a missing status do not.
        XCTAssertEqual(snapshot.connectedCount, 3, "Should recognize 'Connected' in any case")
        XCTAssertEqual(snapshot.totalComputers, 5)
    }

    func testIsConnectedMatchesProtectConnectionStatus() {
        XCTAssertTrue(ProtectDashboardService.isConnected("Connected"))
        XCTAssertFalse(ProtectDashboardService.isConnected("Disconnected"))
        XCTAssertFalse(ProtectDashboardService.isConnected(nil))
    }

    func testEmptyInputArraysWithDetectedTrue() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let emptyFile = tempDir.appendingPathComponent("empty-test.json")

        // Empty but valid JSON array
        let emptyJSON = "[]"
        try emptyJSON.write(to: emptyFile, atomically: true, encoding: .utf8)

        defer {
            try? FileManager.default.removeItem(at: emptyFile)
        }

        let snapshot = ProtectDashboardService.load(
            overviewURL: emptyFile,
            alertsURL: nil,
            computersURL: nil
        )

        // File was readable, so isDetected should be true, but counts are 0
        XCTAssertTrue(snapshot.isDetected, "Should be detected when file exists even if empty")
        XCTAssertTrue(snapshot.overviewItems.isEmpty)
        XCTAssertEqual(snapshot.totalComputers, 0)
        XCTAssertEqual(snapshot.webProtectionActiveCount, 0)
        XCTAssertEqual(snapshot.fullDiskAccessCount, 0)
        XCTAssertEqual(snapshot.connectedCount, 0)
        XCTAssertEqual(snapshot.informationalAlerts, 0)
        XCTAssertNotNil(snapshot.sourceFile)
        XCTAssertNotNil(snapshot.snapshotDate)
    }

    // MARK: - CacheSource derivation

    func testCacheSourceWithNilSnapshotDate() {
        let snapshot = ProtectDashboardService.Snapshot(
            isDetected: false,
            overviewItems: [],
            alerts: [],
            computers: [],
            plans: [],
            totalComputers: 0,
            webProtectionActiveCount: 0,
            fullDiskAccessCount: 0,
            connectedCount: 0,
            highAlerts: 0,
            mediumAlerts: 0,
            lowAlerts: 0,
            informationalAlerts: 0,
            sourceFile: nil,
            snapshotDate: nil
        )
        XCTAssertEqual(snapshot.cacheSource, .neverFetchedLive)
    }

    func testCacheSourceWithFreshSnapshotDate() {
        let recent = Date(timeIntervalSinceNow: -1800) // 30 minutes ago
        let snapshot = ProtectDashboardService.Snapshot(
            isDetected: true,
            overviewItems: [],
            alerts: [],
            computers: [],
            plans: [],
            totalComputers: 0,
            webProtectionActiveCount: 0,
            fullDiskAccessCount: 0,
            connectedCount: 0,
            highAlerts: 0,
            mediumAlerts: 0,
            lowAlerts: 0,
            informationalAlerts: 0,
            sourceFile: nil,
            snapshotDate: recent
        )
        XCTAssertEqual(snapshot.cacheSource, .fresh)
    }

    func testCacheSourceWithStaleSnapshotDate() {
        let stale = Date(timeIntervalSinceNow: -48 * 3600) // 48 hours ago
        let snapshot = ProtectDashboardService.Snapshot(
            isDetected: true,
            overviewItems: [],
            alerts: [],
            computers: [],
            plans: [],
            totalComputers: 0,
            webProtectionActiveCount: 0,
            fullDiskAccessCount: 0,
            connectedCount: 0,
            highAlerts: 0,
            mediumAlerts: 0,
            lowAlerts: 0,
            informationalAlerts: 0,
            sourceFile: nil,
            snapshotDate: stale
        )
        XCTAssertEqual(snapshot.cacheSource, .stale(at: stale))
    }

    // MARK: - Agent version distribution

    func testAgentVersionDistributionCountsAndSortsByCount() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let computersFile = tempDir.appendingPathComponent("computers-ver-test.json")
        let computersJSON = """
        [
          {"hostname": "h1.example", "uuid": "c1", "version": "6.1.0.2"},
          {"hostname": "h2.example", "uuid": "c2", "version": "6.1.0.2"},
          {"hostname": "h3.example", "uuid": "c3", "version": "6.0.4.1"},
          {"hostname": "h4.example", "uuid": "c4"}
        ]
        """
        try computersJSON.write(to: computersFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: computersFile) }

        let snapshot = ProtectDashboardService.load(
            overviewURL: nil, alertsURL: nil, computersURL: computersFile
        )
        let versions = ProtectDashboardService.agentVersionDistribution(snapshot.computers)
        XCTAssertEqual(versions.count, 3)
        XCTAssertEqual(versions[0].version, "6.1.0.2")
        XCTAssertEqual(versions[0].count, 2)
        let unknown = versions.first { $0.version == "Unknown" }
        XCTAssertEqual(unknown?.count, 1)
    }

    func testAgentVersionDistributionEmpty() {
        XCTAssertTrue(ProtectDashboardService.agentVersionDistribution([]).isEmpty)
    }

    // MARK: - sourceDates (freshness chip row)

    func testSourceDatesPopulatedForPresentKinds() throws {
        let tempDir = FileManager.default.temporaryDirectory
        let alertsFile = tempDir.appendingPathComponent("sourcedates-alerts-\(UUID().uuidString).json")
        let computersFile = tempDir.appendingPathComponent("sourcedates-computers-\(UUID().uuidString).json")
        try "[]".write(to: alertsFile, atomically: true, encoding: .utf8)
        try "[]".write(to: computersFile, atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: alertsFile)
            try? FileManager.default.removeItem(at: computersFile)
        }

        let snapshot = ProtectDashboardService.load(
            overviewURL: nil, alertsURL: alertsFile, computersURL: computersFile
        )

        XCTAssertNotNil(snapshot.sourceDates["protect-alerts"])
        XCTAssertNotNil(snapshot.sourceDates["protect-computers"])
        XCTAssertNil(snapshot.sourceDates["protect-overview"])
        XCTAssertNil(snapshot.sourceDates["protect-plans"])
    }

    func testSourceDatesEmptyWhenAllURLsNil() {
        let snapshot = ProtectDashboardService.load(
            overviewURL: nil, alertsURL: nil, computersURL: nil
        )
        XCTAssertTrue(snapshot.sourceDates.isEmpty)
    }

    // MARK: - Open alerts by age

    private let asOf = Date(timeIntervalSince1970: 1_780_000_000)
    private let day: TimeInterval = 86_400

    private func alert(
        _ uuid: String, created: String?, severity: String? = "High", status: String? = "New"
    ) throws -> ProtectAlertRow {
        var object: [String: Any] = ["uuid": uuid]
        if let created { object["created"] = created }
        if let severity { object["severity"] = severity }
        if let status { object["status"] = status }
        return try JSONDecoder().decode(
            ProtectAlertRow.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func aged(
        _ seconds: TimeInterval, uuid: String = "a", status: String? = "New"
    ) throws -> ProtectAlertRow {
        try alert(uuid, created: ISO8601Time.string(asOf.addingTimeInterval(-seconds)),
                  status: status)
    }

    private func ageCounts(_ alerts: [ProtectAlertRow], asOf date: Date? = nil)
        -> [Int]? {
        ProtectDashboardService.openAlertAges(alerts, asOf: date ?? asOf)?.map(\.count)
    }

    func testOpenAlertAgeBandsAcrossEachEdge() throws {
        // Bands are [lower, upper): the edge itself belongs to the older band.
        let alerts = try [
            aged(day - 1, uuid: "1"), aged(day, uuid: "2"), aged(7 * day - 1, uuid: "3"),
            aged(7 * day, uuid: "4"), aged(30 * day - 1, uuid: "5"), aged(30 * day, uuid: "6"),
        ]
        XCTAssertEqual(ageCounts(alerts), [1, 2, 2, 1, 0])
        XCTAssertEqual(
            ProtectDashboardService.openAlertAges(alerts, asOf: asOf)?.map(\.band),
            [.underDay, .oneToSevenDays, .sevenToThirtyDays, .thirtyDaysOrMore, .noDate])
    }

    func testFutureCreatedCountsInUnderTwentyFourHours() throws {
        XCTAssertEqual(ageCounts([try aged(-3_600)]), [1, 0, 0, 0, 0])
    }

    func testUnparseableCreatedIsNoDate() throws {
        let alerts = try [
            alert("a", created: "yesterday"), alert("b", created: nil), alert("c", created: ""),
            aged(2 * day, uuid: "d"),
        ]
        XCTAssertEqual(ageCounts(alerts), [0, 1, 0, 0, 3])
    }

    func testCreatedWithAFractionOfASecondIsParsed() throws {
        let plain = ISO8601Time.string(asOf.addingTimeInterval(-2 * day))
        let fractional = plain.replacingOccurrences(of: "Z", with: ".250Z")
        XCTAssertNotEqual(plain, fractional)
        XCTAssertEqual(ageCounts([try alert("a", created: fractional)]), [0, 1, 0, 0, 0])
    }

    func testResolvedAndAutoResolvedAreNotCounted() throws {
        let alerts = try [
            aged(2 * day, uuid: "a", status: "Resolved"),
            aged(2 * day, uuid: "b", status: "AutoResolved"),
            aged(2 * day, uuid: "c", status: nil), aged(2 * day, uuid: "d", status: "InProgress"),
        ]
        XCTAssertEqual(ageCounts(alerts), [0, 2, 0, 0, 0], "a missing status counts as open")
    }

    func testNoSnapshotDateIsNotCollected() throws {
        XCTAssertNil(ProtectDashboardService.openAlertAges([try aged(day)], asOf: nil),
                     "ages measured from today would grow for as long as the file sits there")
    }

    func testNoOpenAlertsIsAllZeroNotNil() throws {
        XCTAssertEqual(ageCounts([try aged(day, status: "Resolved")]), [0, 0, 0, 0, 0])
        XCTAssertEqual(ageCounts([]), [0, 0, 0, 0, 0])
    }

    func testAgeBandLabels() {
        XCTAssertEqual(ProtectDashboardService.AlertAgeBand.allCases.map(\.label),
                       ["Under 24 hours", "1 to 7 days", "7 to 30 days", "30 days or more",
                        "No date"])
    }

    // MARK: - Recent alerts

    private func order(_ alerts: [ProtectAlertRow], limit: Int = 50) -> [String] {
        ProtectDashboardService.recentAlerts(alerts, limit: limit).compactMap(\.uuid)
    }

    func testRecentAlertsOrderOpenThenSeverityThenNewestBeforeTheCap() throws {
        let alerts = try [
            alert("resolved-high-newest", created: "2026-05-09T10:00:00Z", status: "Resolved"),
            alert("low-newer", created: "2026-05-08T10:00:00Z", severity: "Low"),
            alert("high-older", created: "2026-05-01T10:00:00Z"),
            alert("high-newer", created: "2026-05-02T10:00:00.500Z"),
            alert("medium", created: "2026-05-09T09:00:00Z", severity: "Medium"),
        ]
        XCTAssertEqual(
            order(alerts),
            ["high-newer", "high-older", "medium", "low-newer", "resolved-high-newest"])
        // The cap comes after the order: a closed alert never displaces an open one.
        let crowd = try (0..<55).map { try alert("low-\($0)", created: "2026-05-01T10:00:00Z",
                                                 severity: "Low") } + [alerts[0]]
        let kept = order(crowd)
        XCTAssertEqual(kept.count, 50)
        XCTAssertFalse(kept.contains("resolved-high-newest"))
    }

    func testSeverityOrderWithUnknownAndNoSeverity() throws {
        let alerts = try [
            alert("none", created: nil, severity: nil),
            alert("zeta", created: nil, severity: "Zeta"),
            alert("low", created: nil, severity: "low"),
            alert("alpha", created: nil, severity: "alpha"),
            alert("high", created: nil, severity: "HIGH"),
            alert("medium", created: nil, severity: " Medium "),
            alert("info", created: nil, severity: "Informational"),
        ]
        XCTAssertEqual(order(alerts), ["high", "medium", "low", "info", "alpha", "zeta", "none"])
    }

    func testAnAlertWithNoDateSortsAfterDatedOnesOfTheSameSeverity() throws {
        let alerts = try [
            alert("undated", created: nil), alert("old", created: "2026-01-01T00:00:00Z"),
            alert("new", created: "2026-02-01T00:00:00Z"),
        ]
        XCTAssertEqual(order(alerts), ["new", "old", "undated"])
    }

    // MARK: - Snapshot dates are the file-name stamp

    private func stamp(_ month: Int, _ day: Int, _ hour: Int) throws -> Date {
        try XCTUnwrap(Calendar(identifier: .iso8601).date(from: DateComponents(
            year: 2026, month: month, day: day, hour: hour)))
    }

    /// Writes `[]` to `folder/<name>`, with a modified time that is not the name's stamp.
    private func write(_ name: String, in folder: URL, modified: Date) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try "[]".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("protect-dates-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testSnapshotDateIsTheFileNameStamp() throws {
        let dir = try scratch()
        // The alerts file carries the newer stamp and the older modified time.
        let alerts = try write("alerts_20260305T120000.json", in: dir, modified: stamp(1, 1, 0))
        let computers = try write(
            "computers_20260301T120000.json", in: dir, modified: stamp(6, 1, 0))
        let snapshot = ProtectDashboardService.load(
            overviewURL: nil, alertsURL: alerts, computersURL: computers)
        XCTAssertEqual(snapshot.snapshotDate, try stamp(3, 5, 12))
        XCTAssertEqual(snapshot.sourceFile, alerts, "the newest stamp, not the newest write")
    }

    func testEverySourceDateIsTheFileNameStamp() throws {
        let dir = try scratch()
        let modified = try stamp(6, 1, 0)
        for (kind, name) in [
            ("protect-alerts", "protect-alerts_20260301T120000.json"),
            ("protect-computers", "protect-computers_20260302T120000.json"),
            (ReportEngine.protectSignatureVersionsKind,
             "\(ReportEngine.protectSignatureVersionsKind)_20260303T120000.json"),
            (ReportEngine.protectInstallerKind,
             "\(ReportEngine.protectInstallerKind)_20260304T120000.json"),
        ] {
            _ = try write(name, in: dir.appendingPathComponent(kind), modified: modified)
        }
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertEqual(snapshot.sourceDates["protect-alerts"], try stamp(3, 1, 12))
        XCTAssertEqual(snapshot.sourceDates["protect-computers"], try stamp(3, 2, 12))
        XCTAssertEqual(snapshot.sourceDates[ReportEngine.protectSignatureVersionsKind],
                       try stamp(3, 3, 12))
        XCTAssertEqual(snapshot.sourceDates[ReportEngine.protectInstallerKind],
                       try stamp(3, 4, 12))
        XCTAssertEqual(snapshot.snapshotDate, try stamp(3, 2, 12),
                       "the newest of the four page kinds, by stamp")
    }
}
