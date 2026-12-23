import Foundation
import XCTest
@testable import JamfReports

// MARK: - SheetFailureTests
//
// Verifies the partial-success contract introduced in the Swift engine to mirror
// Python's `(written, failures)` tuple returned by CoreDashboard/SchoolDashboard.
//
// Contract:
//   - SheetSkippable errors (e.g. noCachedData) → silent skip, not a failure.
//   - All other errors → SheetFailure entry with "<ErrorType>: <message>" string.
//   - SheetRegistry.writeSelected returns (written, failures, unimplemented).
//   - All-succeed → failures is empty.
//   - One unexpected failure → failures has one entry, written excludes that sheet.
//   - error string format matches Python's "<ErrorType>: <message>" convention.

// MARK: - Test error types

/// Simulates a "data absent" condition that should be silently skipped.
private struct TestSkippableError: Error, SheetSkippable { let skipReason = "test skip" }

/// Simulates an unexpected runtime error that should be reported as a failure.
private struct TestRealError: Error {
    let message: String
}

// MARK: - Minimal ReportTemplate stub

private struct SingleSheetTemplate: ReportTemplate {
    let identifier = "test-single"
    let displayName = "Test Single"
    let description = ""
    let audience = "tests"
    let includedSheets: [SheetID]
    let htmlSections: [SectionID] = []
    let pdfPagination: PaginationStrategy = .standard
    let recommendedSchedule: TemplateDataTier = .core

    init(sheetIDs: [SheetID]) {
        self.includedSheets = sheetIDs
    }
}

// MARK: - SheetRegistryFailureTests

final class SheetRegistryFailureTests: XCTestCase {

    // MARK: - All succeed → no failures

    func testAllSucceedProducesNoFailures() {
        let template = SingleSheetTemplate(sheetIDs: [.fleetOverview, .securityPosture])
        let plan: [(name: String, write: () throws -> Void)] = [
            (SheetID.fleetOverview.rawValue, {}),
            (SheetID.securityPosture.rawValue, {}),
        ]
        let registry = SheetRegistry(plan: plan)
        let (written, failures, unimplemented) = registry.writeSelected(template: template)

        XCTAssertEqual(written.count, 2, "Both sheets should be written")
        XCTAssertTrue(failures.isEmpty, "No failures when all writers succeed")
        XCTAssertTrue(unimplemented.isEmpty, "No unimplemented when all IDs are registered")
    }

    // MARK: - Skippable error → skip, no failure

    func testSkippableErrorProducesSkipNotFailure() {
        let template = SingleSheetTemplate(sheetIDs: [.fleetOverview])
        let plan: [(name: String, write: () throws -> Void)] = [
            (SheetID.fleetOverview.rawValue, { throw TestSkippableError() }),
        ]
        let registry = SheetRegistry(plan: plan)
        let (written, failures, unimplemented) = registry.writeSelected(template: template)

        XCTAssertTrue(written.isEmpty, "Skipped sheet must not appear in written")
        XCTAssertTrue(failures.isEmpty, "SheetSkippable must not produce a failure entry")
        XCTAssertTrue(unimplemented.isEmpty)
    }

    /// A left-out sheet is named in the app's run log, not only on stdout (#275).
    func testSkippedSheetIsNamedInRunLog() {
        let template = SingleSheetTemplate(sheetIDs: [.mobileInventory])
        let plan: [(name: String, write: () throws -> Void)] = [
            (SheetID.mobileInventory.rawValue,
             { throw CoreDashboardError.noCachedData(names: ["mobile-devices-list"]) }),
        ]
        let sink = SkipLineSink()
        _ = SheetRegistry(plan: plan).writeSelected(template: template, onLine: sink.append)

        XCTAssertEqual(sink.lines.map(\.text), [
            "[skip] \(SheetID.mobileInventory.rawValue): "
                + "No cached jamf-cli snapshot found for: mobile-devices-list",
        ])
        XCTAssertEqual(sink.lines.first?.level, .info)
    }

    /// An unexpected failure reaches the run log, which the "see lines above" marker points at.
    func testUnexpectedFailureIsNamedInRunLog() {
        let template = SingleSheetTemplate(sheetIDs: [.fleetOverview])
        let plan: [(name: String, write: () throws -> Void)] = [
            (SheetID.fleetOverview.rawValue, { throw TestRealError(message: "disk full") }),
        ]
        let sink = SkipLineSink()
        _ = SheetRegistry(plan: plan).writeSelected(template: template, onLine: sink.append)

        XCTAssertEqual(sink.lines.count, 1)
        XCTAssertTrue(sink.lines.first?.text.contains("[fail] \(SheetID.fleetOverview.rawValue): unexpected error") == true)
        XCTAssertEqual(sink.lines.first?.level, .fail)
    }

    /// A failure the run reports itself carries its own sentence and is not called unexpected;
    /// a sheet that threw keeps the type-and-message form.
    func testARunReportedFailureIsInPlainWords() {
        let sink = SkipLineSink()
        SheetRegistry.emit(
            SheetFailure(
                sheet: "Computers snapshot", error: "SomeError: the sentence",
                plain: "the sentence"),
            onLine: sink.append)
        SheetRegistry.emit(
            SheetFailure(sheet: "Fleet Overview", error: "SomeError: the sentence"),
            onLine: sink.append)
        XCTAssertEqual(sink.lines.map(\.text), [
            "  [fail] Computers snapshot: the sentence",
            "  [fail] Fleet Overview: unexpected error — SomeError: the sentence",
        ])
    }

    // MARK: - Unexpected error → failure entry

    func testUnexpectedErrorProducesFailureEntry() {
        let template = SingleSheetTemplate(sheetIDs: [.fleetOverview])
        let plan: [(name: String, write: () throws -> Void)] = [
            (SheetID.fleetOverview.rawValue, { throw TestRealError(message: "disk full") }),
        ]
        let registry = SheetRegistry(plan: plan)
        let (written, failures, _) = registry.writeSelected(template: template)

        XCTAssertTrue(written.isEmpty, "Failed sheet must not appear in written")
        XCTAssertEqual(failures.count, 1, "One failure expected")
        XCTAssertEqual(failures[0].sheet, SheetID.fleetOverview.rawValue)
        // Verify Python-compatible error format: "<ErrorType>: <description>"
        XCTAssertTrue(failures[0].error.hasPrefix("TestRealError:"),
                      "Error string must start with the type name: \(failures[0].error)")
    }

    // MARK: - Mixed: one success, one skip, one failure

    func testMixedResultsAreCorrectlyBucketed() {
        let template = SingleSheetTemplate(sheetIDs: [
            .fleetOverview, .securityPosture, .patchCompliance,
        ])
        let plan: [(name: String, write: () throws -> Void)] = [
            (SheetID.fleetOverview.rawValue, {}),                                    // success
            (SheetID.securityPosture.rawValue, { throw TestSkippableError() }),      // skip
            (SheetID.patchCompliance.rawValue, { throw TestRealError(message: "x") }), // fail
        ]
        let registry = SheetRegistry(plan: plan)
        let (written, failures, unimplemented) = registry.writeSelected(template: template)

        XCTAssertEqual(written, [SheetID.fleetOverview.rawValue])
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(failures[0].sheet, SheetID.patchCompliance.rawValue)
        XCTAssertTrue(unimplemented.isEmpty)
    }

    // MARK: - CoreDashboardError conforms to SheetSkippable

    func testCoreDashboardNoCachedDataIsSkippable() {
        // Cast via Error existential so the `as?` check is not trivially true at compile time.
        let err: Error = CoreDashboardError.noCachedData(names: ["security"])
        XCTAssertNotNil(err as? SheetSkippable,
                        "CoreDashboardError.noCachedData must conform to SheetSkippable " +
                        "so absent jamf-cli snapshots are skipped, not flagged as failures")
    }

    // MARK: - Unreadable-data errors are not SheetSkippable

    /// A skippable error is an info line and a clean run; these name a file that is there and
    /// cannot be used, so the sheet fails and the run is partial.
    func testUnreadableDataErrorsAreNotSkippable() {
        let errors: [Error] = [
            UnreadableScanError(names: ["patch-device-failures"]),
            SnapshotHoldsNullError(names: ["patch-device-failures"]),
            SchoolListUnreadable(names: ["school-devices"]),
        ]
        for err in errors {
            XCTAssertNil(err as? SheetSkippable, "\(err) would leave the run clean")
        }
    }

    // MARK: - SchoolDashboardError conforms to SheetSkippable

    func testSchoolDashboardNoCachedDataIsSkippable() {
        // Cast via Error existential so the `as?` check is not trivially true at compile time.
        let err: Error = SchoolDashboardError.noCachedData(names: ["school-devices"])
        XCTAssertNotNil(err as? SheetSkippable,
                        "SchoolDashboardError.noCachedData must conform to SheetSkippable " +
                        "so absent school snapshots are skipped, not flagged as failures")
    }
}

// MARK: - SchoolDashboardWriteAllFailureTests

final class SchoolDashboardWriteAllFailureTests: XCTestCase {

    // An empty dataDir means all school write* methods throw SchoolDashboardError.noCachedData.
    // These are SheetSkippable → written = [], failures = [].
    func testEmptyDataDirProducesNoFailures() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-school-fail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let workbook = Workbook()
        let dash = SchoolDashboard(
            config: ReportConfig(), dataDir: tmp, workbook: workbook, now: .testNoon)
        let (written, failures) = dash.writeAll()

        XCTAssertTrue(written.isEmpty)
        XCTAssertTrue(failures.isEmpty,
                      "noCachedData for school sheets must be treated as skips, not failures")
    }

    /// The School loop words a skip as the Jamf Pro loop does and logs it, never `noCachedData(...)`.
    func testSchoolBlueprintsSkipLineIsPlainWords() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-school-skip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let sink = SkipLineSink()
        _ = SchoolDashboard(config: ReportConfig(), dataDir: tmp, workbook: Workbook(), now: Date())
            .writeAll(onLine: sink.append)

        let texts = sink.lines.map(\.text)
        XCTAssertTrue(texts.contains(
            "[skip] Blueprints: No cached school snapshot found for: school-blueprints"), "\(texts)")
        XCTAssertFalse(texts.contains { $0.contains("noCachedData") || $0.contains("names:") })
    }
}

private final class SkipLineSink: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CLIBridge.LogLine] = []
    var append: @Sendable (CLIBridge.LogLine) -> Void {
        { line in self.lock.lock(); defer { self.lock.unlock() }; self.stored.append(line) }
    }
    var lines: [CLIBridge.LogLine] { lock.lock(); defer { lock.unlock() }; return stored }
}
