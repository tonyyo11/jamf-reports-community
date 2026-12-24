import XCTest
@testable import JamfReports

/// The guard for `FailedTabLeftOutTests` through a real run: a tab that says it could not read
/// its source is in the saved workbook, whichever way the source was unreadable, and the run is
/// partial. A sheet failing without such a note is left out (`LeavesNoteTab`), so the
/// ways the audit and the failure scans fail are listed here with the error each ends with.
final class UnreadableTabKeptTests: AuditRunTestCase {

    private func savedTabs(_ fixture: Workspace) throws -> [String] {
        let reports = fixture.workspace.appendingPathComponent("Generated Reports")
        let name = try XCTUnwrap(fixture.workbooks.first, "no workbook was saved")
        return try SheetsSettingsTests.tabs(of: reports.appendingPathComponent(name))
    }

    func testEveryUnreadableSourceKeepsItsTabInThePartialRun() async throws {
        let truncated = #"[{"name": "No FileVault", "seve"#
        let cases: [(tab: String, config: String, saves: [(String, String)], why: String,
                     error: String)] = [
            ("Audit Summary", Self.proConfig, [("audit", "null")], "a null audit",
             "SnapshotHoldsNullError"),
            ("Audit Summary", Self.proConfig, [("audit", truncated)], "a truncated audit",
             "UnreadableScanError"),
            ("Audit Summary", Self.platformConfig,
             [("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#),
              (ReportEngine.platformAuditKind, "null")], "a null Platform audit",
             "SnapshotHoldsNullError"),
            ("Audit Summary", Self.platformConfig,
             [("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#),
              (ReportEngine.platformAuditKind, truncated)], "a truncated Platform audit",
             "UnreadableScanError"),
            ("Patch Failures", Self.proConfig, [("patch-device-failures", "null")],
             "a null patch scan",
             "UnreadableScanError"),
            ("Patch Failures", Self.proConfig, [("patch-device-failures", truncated)],
             "a truncated patch scan",
             "UnreadableScanError"),
            ("Update Failures", Self.proConfig, [("update-device-failures", "null")],
             "a null update scan",
             "UnreadableScanError"),
        ]
        for (tab, config, saves, why, error) in cases {
            try await withWorkspace(config: config + "sheets:\n  only: [\"\(tab)\"]\n") { fixture in
                for (kind, text) in saves { try fixture.save(kind, text) }
                let lines = Lines()
                let exit = try await CLIBridge().generate(
                    profile: Self.profile, onLine: lines.add)
                XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(why): \(lines.all)")
                XCTAssertTrue(try savedTabs(fixture).contains(tab), "\(why): \(lines.all)")
                XCTAssertTrue(
                    lines.all.contains { $0.contains("[partial]") }, "\(why): \(lines.all)")
                XCTAssertTrue(
                    lines.all.contains { $0.contains("failed sheet: \(tab): \(error)") },
                    "\(why) is named as a failed sheet: \(lines.all)")
            }
        }
    }

    func testARefusedAndALinkedAuditKeepTheirTab() async throws {
        for (why, setUp) in [
            ("a refused audit", { (fixture: Workspace) in try fixture.saveOversized("audit") }),
            ("a linked audit folder", { (fixture: Workspace) in try fixture.saveLinked("audit") }),
        ] {
            try await withWorkspace(
                config: Self.proConfig + "sheets:\n  only: [\"Audit Summary\"]\n"
            ) { fixture in
                try setUp(fixture)
                let lines = Lines()
                let exit = try await CLIBridge().generate(
                    profile: Self.profile, onLine: lines.add)
                XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(why): \(lines.all)")
                XCTAssertTrue(
                    try savedTabs(fixture).contains("Audit Summary"), "\(why): \(lines.all)")
            }
        }
    }
}
