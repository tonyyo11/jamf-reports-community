import Foundation
import XCTest
@testable import JamfReports

/// A workspace of the fleet-scope fixture (30 Macs: 4 unmanaged; 10 mobile devices, 2
/// unmanaged) that a test bends: every Mac or mobile device unmanaged, or the `security` rows
/// that recount the shares taken away. It is the one place the review-fix tests for the
/// unmanaged exclusion build their data, with the switch on in its `config.yaml`.
final class FleetScopeWorkspace: @unchecked Sendable {
    static let on = FleetScope(excludesUnmanaged: true)
    static let configText = "devices:\n  exclude_unmanaged: true\n"
    static let day: Date = {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 17; parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date()
    }()

    let profile: String
    let root: URL
    let workspace: URL
    let dataDir: URL

    /// Points `JRC_TEST_WORKSPACES_ROOT` at a temporary folder and writes the switch-on
    /// `config.yaml`; the test's teardown removes both.
    init(profile: String, test: XCTestCase) throws {
        self.profile = profile
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-ScopeFixture-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        workspace = workspaces.appendingPathComponent(profile, isDirectory: true)
        dataDir = workspace.appendingPathComponent("jamf-cli-data", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        let root = root
        test.addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Self.configText.write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    func fixtureRows(_ kind: String) throws -> [[String: Any]] {
        let url = TestFixtures.dir("fleet-scope/\(kind)/\(kind).json")
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
    }

    func write(_ kind: String, rows: [[String: Any]], day: Date? = nil) throws {
        let target = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let stamp = GoldenFleetClock.stamp((day ?? Self.day).addingTimeInterval(-3600))
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: target.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    /// The fixture's snapshots. `allMacsOut` and `allMobileOut` make every device of that kind
    /// unmanaged. For the Macs, Mac 9's `security` row gets the serial its `computers` row has
    /// and Mac 8 its own serial (it shares one with Mac 7 in the fixture), so the rows can place
    /// every Mac the scope leaves out: a row with no serial or a shared one stays kept.
    /// `securityDevices: false` drops the per-Mac `security` rows, so the shares cannot be
    /// recounted and stay whole fleet.
    func install(
        allMacsOut: Bool = false, allMobileOut: Bool = false, securityDevices: Bool = true,
        day: Date? = nil
    ) throws {
        var computers = try fixtureRows("computers")
        var compliance = try fixtureRows("device-compliance")
        var security = try fixtureRows("security")
        var mobile = try fixtureRows("mobile-devices-list")
        if allMacsOut {
            for index in computers.indices {
                var general = computers[index]["general"] as? [String: Any] ?? [:]
                var remote = general["remoteManagement"] as? [String: Any] ?? [:]
                remote["managed"] = false
                general["remoteManagement"] = remote
                computers[index]["general"] = general
            }
            for index in compliance.indices { compliance[index]["managed"] = false }
            for index in security.indices where security[index]["section"] as? String == "device" {
                switch security[index]["name"] as? String {
                case "Fleet-Mac-09": security[index]["serial"] = "FXTR0209FS"
                case "Fleet-Mac-08": security[index]["serial"] = "FXTR0208FS"
                default: break
                }
            }
            for index in computers.indices where
                (computers[index]["general"] as? [String: Any])?["name"] as? String == "Fleet-Mac-08" {
                var hardware = computers[index]["hardware"] as? [String: Any] ?? [:]
                hardware["serialNumber"] = "FXTR0208FS"
                computers[index]["hardware"] = hardware
            }
            for index in compliance.indices where compliance[index]["name"] as? String == "Fleet-Mac-08" {
                compliance[index]["serial"] = "FXTR0208FS"
            }
        }
        if allMobileOut {
            for index in mobile.indices {
                var general = mobile[index]["general"] as? [String: Any] ?? [:]
                general["managed"] = false
                mobile[index]["general"] = general
            }
        }
        if !securityDevices {
            security = security.filter { $0["section"] as? String != "device" }
        }
        try write("computers", rows: computers, day: day)
        try write("device-compliance", rows: compliance, day: day)
        try write("security", rows: security, day: day)
        try write("mobile-devices-list", rows: mobile, day: day)
        for kind in ["ea-results", "overview"] {
            try write(kind, rows: try fixtureRows(kind), day: day)
        }
    }

    /// The summary the engine writes over today's snapshots under `yaml`, into
    /// `snapshots/summaries` of the workspace, where the HTML report reads it.
    @discardableResult
    func writeSummary(
        config yaml: String, day: Date? = nil,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) throws -> DailySummary {
        let when = day ?? Self.day
        let summaries = workspace.appendingPathComponent("snapshots/summaries", isDirectory: true)
        let engine = ReportEngine(config: try ConfigLoader.loadFromString(yaml), dataDir: dataDir)
        XCTAssertEqual(
            engine.emitSummaryJSON(
                summariesDir: summaries,
                liveKinds: ["computers", "security", "mobile-devices-list"], day: when,
                onLine: onLine),
            .wrote)
        let file = summaries.appendingPathComponent(
            "summary_\(SummaryJSONParser.dateFormatter.string(from: when)).json")
        return try SummaryJSONParser.decode(Data(contentsOf: file))
    }

    /// The HTML report over this workspace under `yaml` (the switch on when nil).
    func report(_ yaml: String? = nil) throws -> HtmlReport {
        HtmlReport(
            config: try ConfigLoader.loadFromString(yaml ?? Self.configText), dataDir: dataDir,
            now: Self.day)
    }

    func inputs(_ yaml: String? = nil) throws -> (HtmlReport, HtmlReport.Inputs) {
        let report = try report(yaml)
        return (report, report.loadInputs(for: Set(SectionID.allCases)))
    }

    /// The workbook builder over this workspace under `yaml` (the switch on when nil).
    func dashboard(_ yaml: String? = nil) throws -> CoreDashboard {
        CoreDashboard(
            config: try ConfigLoader.loadFromString(yaml ?? Self.configText), dataDir: dataDir,
            workbook: Workbook(), now: Self.day)
    }
}
