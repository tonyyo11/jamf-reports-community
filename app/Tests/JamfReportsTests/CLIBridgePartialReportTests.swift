import XCTest
@testable import JamfReports

/// A report written without some of its sheets reaches the app callers as exit 7 and a
/// `[partial]` line, from both the Jamf Pro and the Jamf School generate, with the workbook on
/// disk. Before, both returned 0, so Generate All listed the workbook as clean and onboarding
/// finished setup on it.
final class CLIBridgePartialReportTests: XCTestCase {

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.lock(); stored.append(line.text); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    private struct Workspace {
        let root: URL
        let profile: String
        var workspace: URL { root.appendingPathComponent(profile, isDirectory: true) }
        var reports: URL {
            workspace.appendingPathComponent("Generated Reports", isDirectory: true)
        }

        func save(_ kind: String, _ text: String) throws {
            let folder = workspace
                .appendingPathComponent("jamf-cli-data/\(kind)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(kind)_20261201T080000.json")
            try Data(text.utf8).write(to: file)
        }

        /// A file over the read limit that takes no disk.
        func saveOversized(_ kind: String) throws {
            try save(kind, "")
            let file = workspace.appendingPathComponent(
                "jamf-cli-data/\(kind)/\(kind)_20261201T080000.json")
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(BoundedFile.limit(forKind: kind) + 1))
            try handle.close()
        }

        var workbooks: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: reports.path)) ?? [])
                .filter { $0.hasSuffix(".xlsx") }
        }
    }

    private static let schoolConfig =
        "output:\n  timestamp_outputs: false\nprofiles:\n  jamf_school: partialrun\n"
    private static let proConfig = "output:\n  timestamp_outputs: false\n"
    private static let failureTabsOnly = proConfig
        + "sheets:\n  only:\n    - Patch Failures\n    - Update Failures\n"

    private func withWorkspace(
        config: String = schoolConfig, isolation: isolated (any Actor)? = #isolation,
        _ body: (Workspace) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-partial-report-\(UUID().uuidString)", isDirectory: true)
        let fixture = Workspace(root: root, profile: "partialrun")
        try FileManager.default.createDirectory(
            at: fixture.workspace, withIntermediateDirectories: true)
        // The School default skips the Jamf Pro login probe, which no test can answer.
        try config.write(
            to: fixture.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1)
            } else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: root)
        }
        try await body(fixture)
    }

    func testASchoolWorkbookWithAFailedSheetExitsSevenAndIsWritten() async throws {
        try await withWorkspace { fixture in
            // An object that is no list of records: the User Groups tab fails, the other builds.
            try fixture.save(SchoolFleetService.userGroupsKind, "{}")
            try fixture.save("school-ibeacons", "[]")
            let lines = Lines()
            let exit = try await CLIBridge().schoolGenerate(
                profile: fixture.profile, onLine: lines.add)
            XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(lines.all)")
            XCTAssertEqual(fixture.workbooks.count, 1, "written: \(lines.all)")
            XCTAssertTrue(
                lines.all.contains { $0.hasPrefix("[partial] School report written with 1 sheet") },
                "\(lines.all)")
        }
    }

    /// The Jamf Pro entry, which the School test above does not exercise: a saved file that is not
    /// JSON fails its sheet with the parser's error (a missing file skips it), so the Overview and
    /// onboarding see the same 7.
    func testAProWorkbookWithAFailedSheetExitsSevenAndIsWritten() async throws {
        try await withWorkspace(config: Self.proConfig) { fixture in
            try fixture.save("packages", "not json")
            let lines = Lines()
            let exit = try await CLIBridge().generate(
                profile: fixture.profile, onLine: lines.add)
            XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(lines.all)")
            XCTAssertEqual(fixture.workbooks.count, 1, "written: \(lines.all)")
            XCTAssertTrue(
                lines.all.contains { $0.hasPrefix("[partial] Report written with 1 sheet") },
                "\(lines.all)")
        }
    }

    /// A failure scan that cannot be read keeps its tab, which says so, and the run is partial: a
    /// scheduled run with nobody reading the workbook must not report `[ok]`. A scan of `[]` is
    /// a clean scan and the run stays clean. The same for every shape the tab names: `null`,
    /// text that is not JSON, and JSON that is no list.
    func testAnUnreadableFailureScanMakesTheRunPartialAndAnEmptyOneDoesNot() async throws {
        for (text, partial) in [("null", true), ("not json", true), ("{}", true), ("[]", false)] {
            try await withWorkspace(config: Self.proConfig) { fixture in
                try fixture.save("patch-device-failures", text)
                let lines = Lines()
                let exit = try await CLIBridge().generate(
                    profile: fixture.profile, onLine: lines.add)
                XCTAssertEqual(
                    exit, partial ? CLIBridge.exitCodePartialFailure : 0, "\(text): \(lines.all)")
                XCTAssertEqual(fixture.workbooks.count, 1, "\(text): \(lines.all)")
                XCTAssertEqual(
                    lines.all.contains { $0.hasPrefix("[partial] Report written with 1 sheet") },
                    partial, "\(text): \(lines.all)")
                XCTAssertEqual(
                    lines.all.contains { $0.contains("[fail] Patch Failures") }, partial,
                    "\(text): \(lines.all)")
            }
        }
    }

    /// The same for the Update Failures tab, whose clean scan is an envelope with both lists: `[]`
    /// is no scan, and a summary with neither list is no scan either.
    func testAnUnreadableUpdateScanMakesTheRunPartialAndAnEnvelopeDoesNot() async throws {
        let envelope = #"[{"total": 0, "status_summary": [], "error_devices": [], "#
            + #""failed_plans": [], "plan_total": 0, "plan_state_summary": []}]"#
        for (text, partial) in [
            ("null", true), ("not json", true), ("{}", true), ("[]", true),
            (#"[{"total": 3, "status_summary": []}]"#, true), (envelope, false),
        ] {
            try await withWorkspace(config: Self.proConfig) { fixture in
                try fixture.save("update-device-failures", text)
                let lines = Lines()
                let exit = try await CLIBridge().generate(
                    profile: fixture.profile, onLine: lines.add)
                XCTAssertEqual(
                    exit, partial ? CLIBridge.exitCodePartialFailure : 0, "\(text): \(lines.all)")
                XCTAssertEqual(
                    lines.all.contains { $0.contains("[fail] Update Failures") }, partial,
                    "\(text): \(lines.all)")
            }
        }
    }

    /// A selection of only the two failure tabs: a scan that cannot be read still leaves its tab,
    /// with the sentence, as the workbook and the run partial. Nothing else counts as written
    /// there, and the run said "no cached data" and kept no file.
    func testAWorkbookOfOnlyFailureTabsKeepsTheTabOfAScanThatCannotBeRead() async throws {
        for (kind, tab) in [("patch-device-failures", "Patch Failures"),
                            ("update-device-failures", "Update Failures")] {
            try await withWorkspace(config: Self.failureTabsOnly) { fixture in
                try fixture.save(kind, "null")
                let lines = Lines()
                let exit = try await CLIBridge().generate(
                    profile: fixture.profile, onLine: lines.add)
                XCTAssertEqual(exit, CLIBridge.exitCodePartialFailure, "\(kind): \(lines.all)")
                XCTAssertEqual(fixture.workbooks.count, 1, "\(kind): \(lines.all)")
                XCTAssertTrue(
                    lines.all.contains { $0.contains("[fail] \(tab)") }, "\(kind): \(lines.all)")
            }
        }
    }

    /// The same selection with no scan collected has nothing to write, as before.
    func testAWorkbookOfOnlyFailureTabsWithNoScanStillWritesNothing() async throws {
        try await withWorkspace(config: Self.failureTabsOnly) { fixture in
            let lines = Lines()
            let exit = try await CLIBridge().generate(
                profile: fixture.profile, onLine: lines.add)
            XCTAssertNotEqual(exit, 0, "\(lines.all)")
            XCTAssertEqual(fixture.workbooks.count, 0, "\(lines.all)")
        }
    }

    /// A sheet that fails before it adds its tab leaves nothing to keep: the run still writes no
    /// file and is not the partial run of a kept failure tab (exit 1, not 7).
    func testAFailedSheetThatLeavesNoTabIsNotAKeptFailureTab() async throws {
        let config = Self.proConfig + "sheets:\n  only:\n    - Inventory Summary\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.save("inventory-summary", "not json")
            let lines = Lines()
            let exit = try await CLIBridge().generate(
                profile: fixture.profile, onLine: lines.add)
            XCTAssertNotEqual(exit, 0, "\(lines.all)")
            XCTAssertNotEqual(exit, CLIBridge.exitCodePartialFailure, "\(lines.all)")
            XCTAssertEqual(fixture.workbooks.count, 0, "\(lines.all)")
        }
    }

    /// The Charts tab reads `ea-results` after the other tabs: what it refuses is said too.
    func testARefusalFoundWhileTheChartsAreDrawnIsSaid() async throws {
        let config = Self.proConfig
            + "sheets:\n  only:\n    - Charts\n"
            + "charts:\n  enabled: true\n  save_png: false\n"
            + "compliance:\n  baselines:\n    - name: STIG\n"
            + "      failures_count_column: stig\n"
        try await withWorkspace(config: config) { fixture in
            try fixture.saveOversized("ea-results")
            let lines = Lines()
            _ = try? await CLIBridge().generate(profile: fixture.profile, onLine: lines.add)
            XCTAssertTrue(
                lines.all.contains {
                    $0.contains("ea-results") && $0.hasSuffix("left out of the tabs")
                },
                "\(lines.all)")
        }
    }

    func testASchoolWorkbookWithNoFailedSheetStillExitsZero() async throws {
        try await withWorkspace { fixture in
            try fixture.save(SchoolFleetService.userGroupsKind, "[]")
            let lines = Lines()
            let exit = try await CLIBridge().schoolGenerate(
                profile: fixture.profile, onLine: lines.add)
            XCTAssertEqual(exit, 0, "\(lines.all)")
            XCTAssertFalse(lines.all.contains { $0.contains("[partial]") }, "\(lines.all)")
        }
    }
}
