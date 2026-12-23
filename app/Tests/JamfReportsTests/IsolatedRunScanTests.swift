import Foundation
import XCTest

/// The guard behind the isolated-run decision (`WorkspaceRootStore.isIsolatedTestRun`). A unit
/// test runs under XCTest, where the decision is already true, so no test of the decision itself
/// notices a call site that stopped asking it. Each site that must is named here, and the one
/// function that starts the background item is called from one place only.
final class IsolatedRunScanTests: XCTestCase {

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The head of the function or constant that starts at `marker`, where its guard sits.
    private func head(of marker: String, in path: String) throws -> String {
        let text = try source(path)
        let start = try XCTUnwrap(text.range(of: marker), "\(marker) is not in \(path)")
        return String(text[start.upperBound...].prefix(500))
    }

    func testBothCLIStartUpsGoThroughBootstrapTicker() throws {
        for path in ["App/HeadlessRun.swift", "CLI/ScheduleCommands.swift"] {
            let text = try source(path)
            XCTAssertTrue(text.contains("JamfReportsCLI.bootstrapTicker()"), path)
            XCTAssertFalse(text.contains("bootstrapTickerHeadless("), path)
        }
        let cli = try source("CLI/JamfReportsCLI.swift")
        XCTAssertEqual(cli.components(separatedBy: "bootstrapTickerHeadless(").count - 1, 1)
    }

    func testTheInstalledJamfCLILookupsAskTheIsolatedRunDecision() throws {
        let locate = try head(of: "static func locate(", in: "Services/CLIBridge.swift")
        XCTAssertTrue(locate.contains("withholdsInstalledJamfCLI()"))
        let brew = try head(
            of: "static func homebrewLinkedJamfCLI(", in: "Services/JamfCLIInstaller.swift")
        XCTAssertTrue(brew.contains("withholdsInstalledJamfCLI()"))
    }

    func testTheOtherReachesOutsideTheHomeAskTheIsolatedRunDecision() throws {
        let launchctl = try head(
            of: "static func launchctl(", in: "Services/LaunchAgentService.swift")
        XCTAssertTrue(launchctl.contains("isIsolatedTestRun()"))
        let sofa = try head(
            of: "static let defaultSOFARefresh", in: "Engine/ReportEngine+CollectPlan.swift")
        XCTAssertTrue(sofa.contains("isIsolatedTestRun()"))
    }
}
