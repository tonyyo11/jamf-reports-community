import XCTest
@testable import JamfReports

/// The HTML report's management sentences and intervention rows. Every Mac is invented.
final class ManagementHealthHtmlTests: XCTestCase {

    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    private func iso(days: Double) -> String {
        let noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(43_200)
        return ISO8601DateFormatter().string(from: noon.addingTimeInterval(days * 86_400))
    }

    private func day(_ offset: Int) -> String {
        CoreDashboard.dayText(Calendar.current.date(byAdding: .day, value: offset, to: Date()))
    }

    private func mac(
        _ id: Int, name: String? = nil, profile: Int? = nil, approved: Bool? = nil,
        checkIn: Double = -1
    ) -> [String: Any] {
        var general: [String: Any] = [
            "name": name ?? "Mac-\(id)", "managed": true, "lastCheckIn": iso(days: checkIn),
            "reportDate": iso(days: checkIn), "remoteManagement": ["managed": true],
        ]
        if let profile { general["mdmProfileExpiration"] = iso(days: Double(profile)) }
        if let approved { general["userApprovedMdm"] = approved }
        return ["id": String(id), "general": general, "hardware": ["serialNumber": "SER\(id)"],
                "operatingSystem": ["version": "26.0"], "security": ["x": 1]]
    }

    private func report(
        _ computers: [[String: Any]], instances: [[String: Any]]? = nil
    ) throws -> (HtmlReport, HtmlReport.Inputs) {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let anchor = GoldenFleetClock.anchorNoon()
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: anchor, rows: computers)
        if let instances {
            try GoldenFleetWorkspace.writeSnapshot(
                kind: "device-enrollment-instances", dataDir: dataDir, at: anchor,
                rows: instances)
        }
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        return (report, report.loadInputs(for: Set(SectionID.allCases)))
    }

    private func lines(_ pair: (HtmlReport, HtmlReport.Inputs)) -> [String] {
        pair.0.attentionItems(pair.1, shown: []).map(\.text)
    }

    // MARK: - Needs attention

    func testSentencesAppearOnlyWhileTheirCountIsAboveZero() throws {
        let quiet = try report([mac(1), mac(2, profile: 400), mac(3, approved: true)])
        XCTAssertFalse(lines(quiet).contains { $0.contains("MDM profile") })
        XCTAssertFalse(lines(quiet).contains { $0.contains("Enrollment") })

        let busy = try report([mac(1, profile: -5), mac(2, profile: -9), mac(3, profile: 10)])
        let text = lines(busy)
        XCTAssertTrue(text.contains(
            "2 Macs have expired MDM profiles and are leaving management."), "\(text)")
        XCTAssertTrue(text.contains(
            "1 Mac still checks in, but its MDM profile expires soon."), "\(text)")
    }

    func testAStaleMacWithAnExpiringProfileIsNotCountedAsStillCheckingIn() throws {
        let pair = try report([mac(1, profile: 10, checkIn: -80)])
        XCTAssertFalse(lines(pair).contains { $0.contains("still check") })
    }

    func testTheTokenSentenceCarriesCountsAndDaysNeverTheInstanceName() throws {
        let pair = try report(
            [mac(1)],
            instances: [["name": "Placeholder Instance", "tokenExpirationDate": day(12)],
                        ["name": "Other Instance", "tokenExpirationDate": day(-2)],
                        ["name": "Far Instance", "tokenExpirationDate": day(500)]])
        let sentence = try XCTUnwrap(lines(pair).first { $0.contains("Enrollment") })
        XCTAssertEqual(sentence, "1 Automated Device Enrollment token has expired; "
                       + "1 more expires, the soonest in 12 days.")
        XCTAssertFalse(lines(pair).joined().contains("Instance"))
    }

    func testNoTokenSentenceWithoutASnapshotOrWithTokensInDate() throws {
        XCTAssertFalse(lines(try report([mac(1)])).contains { $0.contains("Enrollment") })
        let fine = try report([mac(1)], instances: [
            ["name": "A", "tokenExpirationDate": day(300)]])
        XCTAssertFalse(lines(fine).contains { $0.contains("Enrollment") })
    }

    func testTheADETokenIsStatedOnceAndTheCAGetsItsOwnSentence() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let anchor = GoldenFleetClock.anchorNoon()
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: anchor, rows: [mac(1)])
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "device-enrollment-instances", dataDir: dataDir, at: anchor,
            rows: [["id": "1", "name": "A", "tokenExpirationDate": day(12)]])
        let caDir = dataDir.appendingPathComponent("certificate-authority", isDirectory: true)
        try FileManager.default.createDirectory(at: caDir, withIntermediateDirectories: true)
        let expiry = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 40, to: Date()))
        try #"{"notAfter":\#(Int(expiry.timeIntervalSince1970))}"#.write(
            to: caDir.appendingPathComponent("certificate-authority_\(Self.freshStamp).json"),
            atomically: true, encoding: .utf8)
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        let text = lines((report, report.loadInputs(for: Set(SectionID.allCases))))
        XCTAssertEqual(text.filter { $0.contains("Automated Device Enrollment") }.count, 1,
                       "\(text)")
        XCTAssertTrue(text.contains("The Jamf Pro built-in CA expires in 40 days."), "\(text)")
    }

    /// A snapshot stamped now, so it is inside `max_cache_age_hours` whatever day this runs.
    private static var freshStamp: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date())
    }

    func testNotificationsGetOneSentenceWhileAboveZero() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let dir = dataDir.appendingPathComponent("jamf-pro-notifications", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("jamf-pro-notifications_\(Self.freshStamp).json")
        try #"[{"type":"B"},{"type":"A"},{"type":"A"}]"#.write(
            to: file, atomically: true, encoding: .utf8)
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        let text = lines((report, report.loadInputs(for: Set(SectionID.allCases))))
        XCTAssertTrue(text.contains("Jamf Pro has 3 notifications for this login: A (2), B (1)."),
                      "\(text)")
        try "[]".write(to: file, atomically: true, encoding: .utf8)
        let none = lines((report, report.loadInputs(for: Set(SectionID.allCases))))
        XCTAssertFalse(none.contains { $0.contains("notification") }, "\(none)")
    }

    // MARK: - Intervention list

    func testTheInterventionListCarriesTheFindingTitleAsTheReason() throws {
        let pair = try report([
            mac(1, profile: -5), mac(2, profile: 10), mac(3, approved: false), mac(4),
            mac(5, profile: -2, approved: false),
        ])
        let macs = pair.0.interventionMacs(
            pair.1.computers, now: Date(), interventions: pair.1.interventions)
        let byName = Dictionary(uniqueKeysWithValues: macs.map {
            (pair.0.inventoryName($0.item), $0.reason)
        })
        XCTAssertEqual(byName["Mac-1"], "MDM profile expired")
        XCTAssertEqual(byName["Mac-2"], "MDM profile expiring, still checking in")
        XCTAssertEqual(byName["Mac-3"], "MDM not user-approved")
        XCTAssertEqual(byName["Mac-5"], "MDM profile expired; MDM not user-approved")
        XCTAssertNil(byName["Mac-4"])
        XCTAssertEqual(macs.count, 4, "each Mac once")
    }

    func testTheListHasItsTitleNoteAndEscapesText() throws {
        let pair = try report([mac(1, name: "<b>Mac</b> & co", profile: -5)])
        let html = pair.0.buildInterventionList(
            computersInventory: pair.1.computers, now: Date(),
            interventions: pair.1.interventions).html
        XCTAssertTrue(html.contains("Macs to follow up (1)"), html)
        XCTAssertTrue(html.contains("1 with a management finding"), html)
        XCTAssertTrue(html.contains("MDM profile expired"), html)
        XCTAssertTrue(html.contains("&lt;b&gt;Mac&lt;/b&gt; &amp; co"), html)
        XCTAssertFalse(html.contains("&amp;lt;"), "escaped once")
        XCTAssertFalse(html.contains("<b>Mac</b>"))
    }

    /// The rendered report hands the management findings to the follow-up list, not only the
    /// builder when a test calls it with them.
    func testTheRenderedReportCarriesTheFindingsOnTheList() async throws {
        let pair = try report([mac(1, profile: -5)])
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = folder.appendingPathComponent("report.html")
        try await pair.0.generate(outputURL: out, sections: [.interventionList])
        let html = try String(contentsOf: out, encoding: .utf8)
        XCTAssertTrue(html.contains("1 with a management finding"), html)
    }

    func testWithoutManagementTheListIsUnchanged() throws {
        let pair = try report([mac(1, profile: -5)])
        XCTAssertEqual(
            pair.0.buildInterventionList(computersInventory: pair.1.computers, now: Date()).omission,
            "no Mac has gone more than 30 days without a check-in")
    }

    func testNoComputersSnapshotLeavesTheManagementInputNil() {
        let report = HtmlReport(
            config: ReportConfig(), dataDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("none-\(UUID().uuidString)"))
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertNil(inputs.management)
        XCTAssertEqual(report.buildInterventionList(computersInventory: [], now: Date()).omission,
                       "no computers snapshot")
    }

    // MARK: - Enrollment safety net

    func testFindingAGetsOneSentenceAndTheFactsNone() throws {
        let root = GoldenFleetWorkspace.freshRoot()
        roots.append(root)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let anchor = GoldenFleetClock.anchorNoon()
        try GoldenFleetWorkspace.writeSnapshot(
            kind: "computers", dataDir: dataDir, at: anchor, rows: [mac(1), mac(2), mac(3)])
        let stamp = GoldenFleetClock.stamp(anchor)
        func save(_ kind: String, _ object: [String: Any]) throws {
            let dir = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object)
                .write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        let serials = try [mac(1), mac(2), mac(3)].map {
            try XCTUnwrap(($0["hardware"] as? [String: Any])?["serialNumber"] as? String)
        }
        let pushed = ISO8601Time.string(anchor.addingTimeInterval(-2 * 86_400))
        try save(ReportEngine.adeDevicesKind, ["instances": 1, "rows": (serials + ["NEW9"]).map {
            ["serialNumber": $0, "model": "MacBook Air (M2, 2022)", "profileStatus": "ASSIGNED"]
        } + [["serialNumber": "NEW8", "model": "MacBook Air (M2, 2022)",
              "profileStatus": "PUSHED", "profilePushTime": pushed]]])
        try save(ReportEngine.prestageScopeKind, ["serialsByPrestageId": [serials[0]: "1"]])
        try SiteScopeRecord(scope: .notApplicable, collectedAt: Date(), profile: "p")
            .save(stateDir: dataDir.appendingPathComponent("state", isDirectory: true))
        let report = HtmlReport(config: try ConfigLoader.loadFromString(""), dataDir: dataDir)
        let text = lines((report, report.loadInputs(for: Set(SectionID.allCases))))
        XCTAssertTrue(text.contains("2 enrolled Macs are in no prestage, so a wipe will not "
            + "bring them back under management."), "\(text)")
        XCTAssertTrue(text.contains("1 Mac started setup in the last 30 days and Jamf Pro has no "
            + "record of it (enrollment did not finish, or the record was deleted)."), "\(text)")
        XCTAssertFalse(text.contains { $0.contains("never enrolled") || $0.contains("ADE list") })
        let without = report.loadInputs(for: [.atAGlance])
        XCTAssertNil(without.safetyNet, "read only for Needs attention")
    }
}
