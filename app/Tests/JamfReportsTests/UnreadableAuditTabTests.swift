import XCTest
@testable import JamfReports

/// The Audit Summary tab for an audit the app could not read is written and then failed. A kind
/// folder that is a link, and a damaged Platform audit with no main audit, are reads that
/// failed, not audits never collected.
final class UnreadableAuditTabTests: AuditRunTestCase {

    // MARK: - The Audit Summary tab

    /// The kinds a non-skippable scan error names: a `null` file and one that cannot be read
    /// are different errors with the same effect on the tab.
    private static func names(of error: Error?) -> [String]? {
        (error as? UnreadableScanError)?.names ?? (error as? SnapshotHoldsNullError)?.names
    }

    private func writeAuditSummary(
        _ fixture: Workspace, platform: Bool
    ) -> (cells: [String], error: Error?) {
        let workbook = Workbook()
        var thrown: Error?
        do {
            try CoreDashboard(
                config: (try? ConfigLoader.loadFromString(Self.proConfig)) ?? ReportConfig(),
                dataDir: fixture.data, workbook: workbook, includesPlatformAudit: platform
            ).writeAuditSummary()
        } catch { thrown = error }
        let cells = (workbook.sheet(named: "Audit Summary")?.dedupedCells ?? []).compactMap {
            if case let .string(text) = $0.value { return text } else { return nil }
        }
        return (cells, thrown)
    }

    /// No main audit does not hide a damaged Platform file: the tab fails for it, as it does
    /// when the main audit is there. With nothing collected at all the tab is left out quietly.
    func testNoMainAuditAndADamagedPlatformAuditFailsTheTab() async throws {
        for text in Self.unreadableAudits {
            try await withWorkspace(config: Self.platformConfig) { fixture in
                try fixture.save(ReportEngine.platformAuditKind, text)
                let result = writeAuditSummary(fixture, platform: true)
                XCTAssertEqual(
                    Self.names(of: result.error), [ReportEngine.platformAuditKind],
                    "\(text): \(String(describing: result.error))")
                XCTAssertFalse(result.cells.isEmpty, "\(text): the tab is written, then fails")
            }
        }
        try await withWorkspace(config: Self.platformConfig) { fixture in
            let result = writeAuditSummary(fixture, platform: true)
            XCTAssertTrue(result.error is SheetSkippable, "\(String(describing: result.error))")
        }
    }

    /// A main audit the reader refused for its size is not left out of the workbook: the tab is
    /// written with the note that the audit was not read and the Platform rows, then fails.
    func testARefusedMainAuditStillWritesTheTabBeforeItFails() async throws {
        try await withWorkspace(config: Self.platformConfig) { fixture in
            try fixture.saveOversized("audit")
            try fixture.save(
                ReportEngine.platformAuditKind,
                #"[{"name": "Platform scope is empty", "category": "platform","#
                    + #" "severity": "WARNING", "recommendation": "Add a device group"}]"#)
            let result = writeAuditSummary(fixture, platform: true)
            XCTAssertEqual(
                (result.error as? UnreadableScanError)?.names, ["audit"],
                "\(String(describing: result.error))")
            XCTAssertTrue(result.cells.contains(AuditRows.auditNotReadNote), "\(result.cells)")
            XCTAssertTrue(
                result.cells.contains { $0.contains("Platform scope is empty") },
                "\(result.cells)")
        }
    }

    /// A kind folder that is a link is a read that failed, for the main audit and for the
    /// Platform checks, whatever readable list it points at.
    func testALinkedAuditFolderFailsTheTabAndIsNotAnAuditNeverCollected() async throws {
        try await withWorkspace { fixture in
            try fixture.saveLinked("audit")
            let result = writeAuditSummary(fixture, platform: false)
            XCTAssertEqual(
                (result.error as? UnreadableScanError)?.names, ["audit"],
                "\(String(describing: result.error))")
            // The freshness sweep reads `newestSnapshotIsNotAList` as "collect a new one"; a fresh
            // collect does not repair a link where the folder should be, so it stays false.
            XCTAssertFalse(FileManager.newestSnapshotIsNotAList(kinds: ["audit"], in: fixture.data))
        }
        try await withWorkspace(config: Self.platformConfig) { fixture in
            try fixture.saveLinked(ReportEngine.platformAuditKind)
            let result = writeAuditSummary(fixture, platform: true)
            XCTAssertEqual(
                (result.error as? UnreadableScanError)?.names, [ReportEngine.platformAuditKind],
                "\(String(describing: result.error))")
        }
    }

    /// A folder with no audit in it, and no folder at all, are audits never collected.
    func testAnAuditFolderThatIsNotThereOrIsEmptyIsNeverCollected() async throws {
        try await withWorkspace { fixture in
            XCTAssertFalse(FileManager.newestSnapshotIsNotAList(kinds: ["audit"], in: fixture.data))
            try FileManager.default.createDirectory(
                at: fixture.data.appendingPathComponent("audit"), withIntermediateDirectories: true)
            XCTAssertFalse(FileManager.newestSnapshotIsNotAList(kinds: ["audit"], in: fixture.data))
        }
    }
}
