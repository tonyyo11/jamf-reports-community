import XCTest
@testable import JamfReports

/// `sheets.only` leaves one tab, and that tab fails after it is written: the workbook is still
/// saved and the run ends partial.
final class UnreadableAuditOneTabTests: AuditRunTestCase {

    /// `sheets.only` leaves one tab, and that tab fails after it is written: the run ends partial
    /// with the tab in a saved workbook. It used to end with no workbook at all, as a run with
    /// nothing to write, because only a tab that returned cleanly counted as written.
    func testAOneTabWorkbookWhoseTabFailsAfterItIsWrittenIsStillSaved() async throws {
        let cases: [(tab: String, config: String, saves: [(String, String)])] = [
            ("Audit Summary", Self.platformConfig,
             [("audit", #"[{"name": "No FileVault", "severity": "WARNING"}]"#),
              (ReportEngine.platformAuditKind, "{}")]),
            ("Patch Failures", Self.proConfig, [("patch-device-failures", "null")]),
        ]
        for (tab, config, saves) in cases {
            try await withWorkspace(config: config + "sheets:\n  only: [\"\(tab)\"]\n") { fixture in
                for (kind, text) in saves { try fixture.save(kind, text) }
                let lines = Lines()
                let exit = try await CLIBridge().generate(
                    profile: Self.profile, onLine: lines.add)
                XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(tab): \(lines.all)")
                XCTAssertEqual(fixture.workbooks.count, 1, "\(tab): \(lines.all)")
            }
        }
    }

    /// Only a tab that was never written, because its data is not collected, is nothing to write.
    func testAOneTabWorkbookWhoseDataIsNotCollectedStillWritesNothing() async throws {
        try await withWorkspace(config: Self.proConfig + "sheets:\n  only: [\"Audit Summary\"]\n") {
            fixture in
            let lines = Lines()
            do {
                let exit = try await CLIBridge().generate(profile: Self.profile, onLine: lines.add)
                XCTAssertNotEqual(exit, 0, "\(lines.all)")
            } catch {}
            XCTAssertEqual(fixture.workbooks.count, 0, "\(lines.all)")
        }
    }
}
