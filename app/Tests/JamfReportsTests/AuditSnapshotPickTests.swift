import XCTest
@testable import JamfReports

/// The audit is read from the snapshot the shared picker chooses across both layouts (a kind's
/// folder and flat `<kind>_<stamp>.json` files) and every spelling. A refused entry that is not
/// the pick, or a refused folder of a spelling nothing was picked from, does not make a good
/// audit unread; the pick itself, when it cannot be read, still does.
final class AuditSnapshotPickTests: AuditRunTestCase {

    private static let finding = #"[{"name": "No FileVault", "severity": "WARNING"}]"#

    private func flat(_ fixture: Workspace, _ kind: String, stamp: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: fixture.data, withIntermediateDirectories: true)
        try Data(text.utf8).write(
            to: fixture.data.appendingPathComponent("\(kind)_\(stamp).json"))
    }

    /// A directory where a dated snapshot file should be: not a regular file, so the reader
    /// refuses it when it is the pick.
    private func directoryEntry(_ fixture: Workspace, _ kind: String, stamp: String) throws {
        try FileManager.default.createDirectory(
            at: fixture.data.appendingPathComponent("\(kind)/\(kind)_\(stamp).json"),
            withIntermediateDirectories: true)
    }

    private func htmlInputs(_ fixture: Workspace, config: String = proConfig) throws
        -> HtmlReport.Inputs {
        var report = HtmlReport(
            config: try ConfigLoader.loadFromString(config), dataDir: fixture.data)
        report.workspace = try WorkspaceID(validating: Self.profile)
        return report.loadInputs(for: Set(SectionID.allCases))
    }

    private func auditTab(_ fixture: Workspace, platform: Bool = false)
        -> (cells: [String], error: Error?) {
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

    // MARK: - A refused folder of a spelling nothing was picked from

    /// A link or a plain file at the old `audit-findings` name, beside a good `audit` snapshot,
    /// does not mark the audit as not read: the report's snapshot comes from `audit`.
    func testAStrayLinkOrFileAtTheOldAuditSpellingBesideAGoodAuditIsRead() async throws {
        for stray in ["link", "file"] {
            try await withWorkspace { fixture in
                try fixture.save("audit", Self.finding)
                if stray == "link" {
                    try fixture.saveLinked("audit-findings")
                } else {
                    try Data("x".utf8).write(
                        to: fixture.data.appendingPathComponent("audit-findings"))
                }
                let inputs = try htmlInputs(fixture)
                XCTAssertFalse(inputs.auditNotRead, "a \(stray) at the old spelling")
                XCTAssertEqual(inputs.auditFindings.count, 1, "a \(stray) at the old spelling")
                let lines = Lines()
                let exit = try await CLIBridge().generateHTML(
                    profile: Self.profile, outFile: fixture.html.path,
                    template: FullInstanceTemplate(), onLine: lines.add)
                XCTAssertEqual(exit, 0, "a \(stray): \(lines.all)")
            }
        }
    }

    // MARK: - The pick across both layouts

    /// `audit/audit_<older>.json` is a directory and the flat `audit_<newer>.json` holds good
    /// findings: the newer file is the snapshot, in the report and in the workbook.
    func testANewerFlatAuditBesideAnOlderRefusedEntryIsTheSnapshot() async throws {
        try await withWorkspace { fixture in
            try directoryEntry(fixture, "audit", stamp: "20261201T080000")
            try flat(fixture, "audit", stamp: "20261202T080000", Self.finding)
            let inputs = try htmlInputs(fixture)
            XCTAssertFalse(inputs.auditNotRead, "the report")
            XCTAssertEqual(inputs.auditFindings.count, 1, "the report")
            let tab = auditTab(fixture)
            XCTAssertNil(tab.error, "the workbook: \(String(describing: tab.error))")
            XCTAssertTrue(tab.cells.contains { $0.contains("No FileVault") }, "\(tab.cells)")
        }
    }

    /// The same for the Platform checks. The report half passes on the plain question too (a
    /// picked file is never asked about); the workbook half is what pins the pick, with a main
    /// audit beside it so the tab is written and carries the Platform finding.
    func testANewerFlatPlatformAuditBesideAnOlderRefusedEntryIsTheSnapshot() async throws {
        try await withWorkspace(config: Self.platformConfig) { fixture in
            let kind = ReportEngine.platformAuditKind
            try fixture.save("audit", #"[{"name": "Main check", "severity": "WARNING"}]"#)
            try directoryEntry(fixture, kind, stamp: "20261201T080000")
            try flat(fixture, kind, stamp: "20261202T080000", Self.finding)
            let inputs = try htmlInputs(fixture, config: Self.platformConfig)
            XCTAssertFalse(inputs.platformAuditNotRead, "the report")
            let tab = auditTab(fixture, platform: true)
            XCTAssertNil(tab.error, "the workbook: \(String(describing: tab.error))")
            XCTAssertTrue(tab.cells.contains { $0.contains("No FileVault") }, "\(tab.cells)")
        }
    }

    /// The other way round, the dated newest entry is the one that cannot be read: it wins over
    /// an older good flat file and is said, in the report and in the workbook.
    func testARefusedNewestEntryStillWinsOverAnOlderFlatFile() async throws {
        try await withWorkspace { fixture in
            try flat(fixture, "audit", stamp: "20261201T080000", Self.finding)
            try directoryEntry(fixture, "audit", stamp: "20261202T080000")
            XCTAssertTrue(try htmlInputs(fixture).auditNotRead, "the report")
            XCTAssertEqual(
                (auditTab(fixture).error as? UnreadableScanError)?.names, ["audit"], "the workbook")
        }
    }

    // MARK: - The folder the app collects into

    /// A link or a plain file where `audit` should be is a collect that cannot land there, so an
    /// older legacy-spelling or flat audit is not today's: the audit stays unread, in the report
    /// and in the workbook, because the picker reads nothing while `audit` is one of the
    /// spellings it is given and cannot be used.
    func testALinkOrFileWhereTheAuditFolderShouldBeIsUnreadBesideAnOlderAudit() async throws {
        for stray in ["link", "file"] {
            for older in ["a legacy folder", "a flat file"] {
                try await withWorkspace { fixture in
                    if older == "a legacy folder" {
                        try fixture.save("audit-findings", Self.finding)
                    } else {
                        try flat(fixture, "audit", stamp: "20261201T080000", Self.finding)
                    }
                    if stray == "link" {
                        try fixture.saveLinked("audit")
                    } else {
                        try Data("x".utf8).write(to: fixture.data.appendingPathComponent("audit"))
                    }
                    let why = "a \(stray) at audit beside \(older)"
                    XCTAssertTrue(try htmlInputs(fixture).auditNotRead, "the report: \(why)")
                    XCTAssertEqual(
                        (auditTab(fixture).error as? UnreadableScanError)?.names, ["audit"],
                        "the workbook: \(why)")
                }
            }
        }
    }

    /// A link at `audit-findings` and nothing in `audit` is an audit that could not be read.
    func testALinkedLegacyAuditFolderWithNothingElseToPickIsStillUnread() async throws {
        try await withWorkspace { fixture in
            try fixture.saveLinked("audit-findings")
            XCTAssertTrue(try htmlInputs(fixture).auditNotRead, "the report")
        }
    }

    /// The same for the Platform checks.
    func testALinkWhereThePlatformFolderShouldBeIsUnreadBesideAnOlderFlatFile() async throws {
        try await withWorkspace(config: Self.platformConfig) { fixture in
            let kind = ReportEngine.platformAuditKind
            try flat(fixture, kind, stamp: "20261201T080000", Self.finding)
            try fixture.saveLinked(kind)
            let inputs = try htmlInputs(fixture, config: Self.platformConfig)
            XCTAssertTrue(inputs.platformAuditNotRead, "the report")
            XCTAssertTrue(inputs.platformAuditUnreadable, "the report counts it as not read")
            XCTAssertEqual(
                (auditTab(fixture, platform: true).error as? UnreadableScanError)?.names, [kind],
                "the workbook")
        }
    }

    /// A link where the kind's folder should be, with nothing else to pick, is still a read that
    /// failed.
    func testALinkedAuditFolderWithNothingElseToPickIsStillUnread() async throws {
        try await withWorkspace { fixture in
            try fixture.saveLinked("audit")
            XCTAssertTrue(try htmlInputs(fixture).auditNotRead, "the report")
            XCTAssertEqual(
                (auditTab(fixture).error as? UnreadableScanError)?.names, ["audit"], "the workbook")
        }
    }
}
