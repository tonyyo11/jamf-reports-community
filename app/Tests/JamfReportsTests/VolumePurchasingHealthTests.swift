import XCTest
@testable import JamfReports

/// Volume purchasing in the server-health model: what the reduction keeps, the rows the card
/// and reports read, and the demo figures.
final class VolumePurchasingHealthTests: XCTestCase {

    private var dir: URL!
    private let kind = ReportEngine.volumePurchasingKind
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vpp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent(kind), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
        try super.tearDownWithError()
    }

    private func reduced(_ data: Data) throws -> [[String: Any]]? {
        guard let out = ServerHealthReduction.reduce(kind: kind, payload: data) else { return nil }
        return try JSONSerialization.jsonObject(with: out) as? [[String: Any]]
    }

    private func snapshot(_ json: String) throws {
        try json.write(
            to: dir.appendingPathComponent("\(kind)/\(kind)_20260921T120000.json"),
            atomically: true, encoding: .utf8)
    }

    private func load() -> ServerHealth {
        ServerHealth.load(dataDir: dir, warningDays: 90, now: now)
    }

    func testTheReductionKeepsFiveKeysAndLeavesAbsentFieldsOut() throws {
        let rows = try XCTUnwrap(try reduced(
            try Data(contentsOf: TestFixtures.dir(
                "server-health/volume-purchasing-locations-list.json"))))
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(Set(rows[0].keys), ["id", "locationName", "tokenExpiration",
                                          "totalPurchasedLicenses", "totalUsedLicenses"])
        XCTAssertEqual(rows[1]["id"] as? String, "2", "a number id is saved as text")
        XCTAssertEqual(Set(rows[1].keys), ["id", "locationName"], "missing, never 0")
        XCTAssertEqual(Set(rows[2].keys), ["id", "locationName"], "null reads as missing")
        let text = String(decoding: try XCTUnwrap(ServerHealthReduction.reduce(
            kind: kind, payload: try Data(contentsOf: TestFixtures.dir(
                "server-health/volume-purchasing-locations-list.json")))), as: UTF8.self)
        for gone in ["appleId", "email", "organizationName", "example-email", "countryCode"] {
            XCTAssertFalse(text.contains(gone), gone)
        }
    }

    func testANonListIsNotSaved() {
        XCTAssertNil(ServerHealthReduction.reduce(kind: kind, payload: Data(#"{"id":"1"}"#.utf8)))
    }

    func testEachLocationIsACredentialRowBesideItsLicences() throws {
        let expiry = ISO8601Time.string(now.addingTimeInterval(30 * 86_400))
        try snapshot("""
            [{"id":"1","locationName":"Main","tokenExpiration":"\(expiry)",\
            "totalPurchasedLicenses":100,"totalUsedLicenses":80},{"id":"a b"}]
            """)
        let health = load()
        let tokens = health.credentials.filter { ServerHealth.isVolumePurchasingKey($0.key) }
        XCTAssertEqual(tokens.map(\.key), ["vpp:1", "vpp#1"], "an unsafe id gets no summary key")
        guard case .value(.credential(let credential), nil) = tokens[0].fact else {
            return XCTFail("\(tokens[0].fact)")
        }
        XCTAssertEqual(credential.state, .expiring)
        XCTAssertEqual(credential.name, "Main")
        XCTAssertEqual(tokens[0].reportTitle, "Volume purchasing token: Main")
        XCTAssertEqual(tokens[1].reportTitle, "Volume purchasing token: Unknown location")
        guard case .value(.licences(let figures), nil) = health.volumePurchasing else {
            return XCTFail("\(health.volumePurchasing)")
        }
        XCTAssertEqual(figures, [.init(name: "Main", used: 80, purchased: 100),
                                 .init(name: nil, used: nil, purchased: nil)])
        XCTAssertEqual(health.expiringCredentials.map(\.key), ["vpp:1"])
        XCTAssertEqual(
            HtmlReport.credentialSentence(credential),
            "A volume purchasing token (Main) expires in 30 days.")
    }

    func testAnEmptyListSaysSoAndARefusalAloneShowsTheCard() throws {
        try snapshot("[]")
        XCTAssertEqual(ServerHealth.text(for: load().volumePurchasing),
                       "No volume purchasing locations")
        try FileManager.default.removeItem(at: dir.appendingPathComponent(kind))
        StateFileStore(directory: dir.appendingPathComponent("state")).record(
            .failed(exitCode: 5), report: kind, at: now,
            cause: FailureCause(kind: .missingPermission, names: [], hint: nil, exitCode: 5))
        let refused = load()
        XCTAssertEqual(refused.volumePurchasing, .notPermitted([]))
        XCTAssertTrue(refused.hasAttempt, "a refusal of this source alone still shows the card")
    }

    func testMoreThanFiveLocationsSayHowManyThereAre() {
        let figures = (1...7).map {
            ServerHealth.Licences(name: "L\($0)", used: 5, purchased: 10)
        }
        let text = ServerHealth.licencesText(figures)
        XCTAssertTrue(text.hasSuffix(" · 5 of 7 locations"), text)
        XCTAssertFalse(text.contains("L6"), text)
    }

    func testTheCapKeepsTheLocationsThatNeedAction() {
        var figures = (1...6).map {
            ServerHealth.Licences(name: "L\($0)", used: 1, purchased: 10)
        }
        figures.append(ServerHealth.Licences(name: "Exhausted", used: 50, purchased: 50))
        figures.append(ServerHealth.Licences(name: "Silent", used: nil, purchased: nil))
        let text = ServerHealth.licencesText(figures)
        XCTAssertTrue(text.hasPrefix("Exhausted: 50 of 50 used, Silent: licences not reported"), text)
        XCTAssertTrue(text.hasSuffix(" · 5 of 8 locations"), text)
    }

    func testARepeatedLocationIdKeepsBothRowsInOrder() throws {
        let expiry = ISO8601Time.string(now.addingTimeInterval(30 * 86_400))
        try snapshot("""
            [{"id":"1","locationName":"First","tokenExpiration":"\(expiry)",\
            "totalPurchasedLicenses":10,"totalUsedLicenses":1},\
            {"id":"1","locationName":"Second","totalPurchasedLicenses":20,"totalUsedLicenses":2}]
            """)
        let health = load()
        let tokens = health.credentials.filter { ServerHealth.isVolumePurchasingKey($0.key) }
        guard case .value(.licences(let figures), nil) = health.volumePurchasing else {
            return XCTFail("\(health.volumePurchasing)")
        }
        // The card and the workbook pair the two lists by position.
        XCTAssertEqual(tokens.count, 2)
        XCTAssertEqual(figures.map(\.name), ["First", "Second"])
        XCTAssertEqual(tokens.map(\.name), ["First", "Second"])
    }

    func testTheSummaryCapLeavesOutATokenWithNoDaysLeft() {
        let items: [(String, Int?)] = [("a", 10), ("b", nil), ("c", 3)]
        XCTAssertEqual(ReportEngine.capped(items, daysLeft: \.1).map(\.0), ["c", "a"])
    }

    func testDemoDataIsDerivedFromTheReferenceDate() {
        let tokens = DemoData.serverHealth.credentials.filter {
            ServerHealth.isVolumePurchasingKey($0.key)
        }
        guard case .value(.credential(let credential), _) = tokens.first?.fact else {
            return XCTFail("no demo token")
        }
        XCTAssertEqual(credential.daysLeft, 200)
        XCTAssertEqual(DemoData.serverHealth.volumePurchasing,
                       .value(.licences([.init(name: "Main", used: 80, purchased: 100)]),
                              stale: nil))
    }
}
