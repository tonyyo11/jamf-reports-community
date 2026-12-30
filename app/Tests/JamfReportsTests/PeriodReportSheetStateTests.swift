import XCTest
import os
@testable import JamfReports

/// What the Period report sheet reads, keeps and refuses.
@MainActor
final class PeriodReportSheetStateTests: XCTestCase {
    private var root: URL!
    private let profile = "acme-sheet"
    private let startFile = "ea-results_2026-10-01T010000.json"
    private let endFile = "ea-results_2026-10-10T010000.json"

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-sheet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDown() async throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func day(_ text: String) throws -> Date {
        try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: text))
    }

    private func range(from start: String) throws -> ReportPeriod.Kind {
        .explicit(start: try day(start), end: try day("2026-10-10"))
    }

    private func resultsFolder() throws -> URL {
        try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("ea-results", isDirectory: true)
    }

    private func writeResults(_ name: String, _ text: String? = nil) throws {
        let rows = (0..<10).flatMap { mac in
            [#"{"computer_id":"\#(mac)","ea_name":"Agent","value":"On"}"#,
             #"{"computer_id":"\#(mac)","ea_name":"Serial","value":"S\#(mac)"}"#]
        }
        try FileManager.default.createDirectory(
            at: resultsFolder(), withIntermediateDirectories: true)
        try Data((text ?? "[\(rows.joined(separator: ","))]").utf8)
            .write(to: resultsFolder().appendingPathComponent(name))
    }

    private func writeFleet() throws {
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        for number in 1...10 {
            let date = String(format: "2026-10-%02d", number)
            try Data(#"{"date":"\#(date)","totalDevices":10,"source":"jamf-cli"}"#.utf8)
                .write(to: summaries.appendingPathComponent("summary_\(date).json"))
        }
        try writeResults(startFile)
        try writeResults(endFile)
    }

    private func workspace() -> WorkspaceStore {
        _ = useTemporaryTickLock()
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            discoverProfiles: { [] }, jamfCLIInstallation: { nil })
        store.profile = profile
        return store
    }

    private struct Decode: Sendable {
        let file: String
        let onMain: Bool
    }

    /// The results files decoded while `work` ran.
    private func decodes(during work: () async throws -> Void) async rethrows -> [Decode] {
        let log = OSAllocatedUnfairLock(initialState: [Decode]())
        let note: @Sendable (URL) -> Void = { url in
            let onMain = Thread.isMainThread
            log.withLock { $0.append(Decode(file: url.lastPathComponent, onMain: onMain)) }
        }
        try await PeriodEAReader.$onDecode.withValue(note) { try await work() }
        return log.withLock { $0 }
    }

    func testEachResultsFileIsDecodedOnceAcrossAnOpenAndARangeChange() async throws {
        try writeFleet()
        let state = PeriodReportSheetState()
        let seen = try await decodes {
            await state.load(profile: profile, kind: try range(from: "2026-10-01"))
            await state.load(profile: profile, kind: try range(from: "2026-10-02"))
        }
        XCTAssertEqual(seen.map(\.file).sorted(), [startFile, endFile])
        XCTAssertTrue(state.catalog.map(\.id).contains("ea:Serial"))
        XCTAssertNotNil(state.advisories["ea:Serial"], "one value per Mac reads as an identifier")
        XCTAssertNil(state.advisories["ea:Agent"])
    }

    func testResultsFilesAreNotDecodedOnTheMainThread() async throws {
        try writeFleet()
        let store = workspace()
        let state = PeriodReportSheetState()
        let seen = try await decodes {
            await state.load(profile: profile, kind: try range(from: "2026-10-01"))
            state.selected.insert("ea:Agent")
            await state.generate(kind: try range(from: "2026-10-01"), in: store)?.value
        }
        XCTAssertNotNil(state.resultPath)
        XCTAssertFalse(seen.isEmpty)
        XCTAssertEqual(seen.filter(\.onMain).map(\.file), [])
    }

    /// Nothing is loaded first, so Generate has every file to decode, and shows where it runs.
    func testGenerateDoesNotRunOnTheMainThread() async throws {
        try writeFleet()
        let store = workspace()
        let state = PeriodReportSheetState()
        let kind = try range(from: "2026-10-01")
        state.selected = ["totalDevices", "ea:Agent"]
        let seen = await decodes { await state.generate(kind: kind, in: store)?.value }
        XCTAssertNotNil(state.resultPath)
        XCTAssertFalse(seen.isEmpty)
        XCTAssertEqual(seen.filter(\.onMain).map(\.file), [])
    }

    func testACancelledReadingDecodesNothing() async throws {
        try writeFleet()
        let state = PeriodReportSheetState()
        let kind = try range(from: "2026-10-01")
        let seen = await decodes {
            let reading = Task { await state.load(profile: profile, kind: kind) }
            reading.cancel()
            await reading.value
        }
        XCTAssertEqual(seen.map(\.file), [])
        XCTAssertEqual(state.catalog.map(\.id), [], "a cancelled reading puts nothing on screen")
    }

    func testAReadingCancelledPartWayDecodesNoFurtherFile() async throws {
        try writeFleet()
        let state = PeriodReportSheetState()
        let kind = try range(from: "2026-10-01")
        let count = OSAllocatedUnfairLock(initialState: 0)
        let cancelAtTheFirst: @Sendable (URL) -> Void = { _ in
            count.withLock { $0 += 1 }
            withUnsafeCurrentTask { $0?.cancel() }
        }
        await PeriodEAReader.$onDecode.withValue(cancelAtTheFirst) {
            await Task { await state.load(profile: profile, kind: kind) }.value
        }
        XCTAssertEqual(count.withLock { $0 }, 1)
        XCTAssertEqual(state.catalog.map(\.id), [], "a cancelled reading puts nothing on screen")
    }

    func testALockHeldElsewhereIsSaidInTheSheet() async throws {
        try writeFleet()
        let store = workspace()
        guard case .acquired(let other) = CLIBridge.tickLock().claim() else {
            return XCTFail("the temporary lock was not free")
        }
        defer { other.release() }
        let state = PeriodReportSheetState()
        await state.load(profile: profile, kind: try range(from: "2026-10-01"))
        await state.generate(kind: try range(from: "2026-10-01"), in: store)?.value

        XCTAssertNotNil(state.messages.notice)
        XCTAssertNil(state.messages.error, "a refusal is not a failure")
        XCTAssertNil(state.resultPath)
        XCTAssertFalse(store.isRunInProgress(for: profile))
    }

    func testASecondGenerateDoesNotStartWhileOneRuns() async throws {
        try writeFleet()
        let store = workspace()
        let state = PeriodReportSheetState()
        let kind = try range(from: "2026-10-01")
        await state.load(profile: profile, kind: kind)

        let first = state.generate(kind: kind, in: store)
        let second = state.generate(kind: kind, in: store)

        XCTAssertNotNil(first)
        XCTAssertNil(second)
        await first?.value
        await second?.value
        XCTAssertNotNil(state.resultPath)
        XCTAssertFalse(store.isRunInProgress(for: profile))
    }

    func testAGenerateThatEndsAfterTheSheetClosedSaysSoInAToast() async throws {
        try writeFleet()
        let store = workspace()
        let state = PeriodReportSheetState()
        let kind = try range(from: "2026-10-01")
        await state.load(profile: profile, kind: kind)
        let generating = state.generate(kind: kind, in: store)
        state.isClosed = true
        await generating?.value
        XCTAssertEqual(store.toast?.style, .success)
    }

    func testAnEmptySelectionStaysEmptyAcrossARangeChange() async throws {
        try writeFleet()
        let state = PeriodReportSheetState()
        await state.load(profile: profile, kind: try range(from: "2026-10-01"))
        XCTAssertFalse(state.selected.isEmpty, "fleet metrics start selected")
        state.selected = []
        await state.load(profile: profile, kind: try range(from: "2026-10-02"))
        XCTAssertEqual(state.selected, [])
    }

    func testAFileUnreadAtOpenIsReadAgainAtGenerate() async throws {
        try writeFleet()
        try writeResults(startFile, #"[{"computer_id":"0","ea_name":"Agent","value":"On"},{"c"#)
        let store = workspace()
        let state = PeriodReportSheetState()
        let kind = try range(from: "2026-10-01")
        await state.load(profile: profile, kind: kind)
        state.selected.insert("ea:Agent")
        try writeResults(startFile)

        let seen = await decodes { await state.generate(kind: kind, in: store)?.value }

        XCTAssertNotNil(state.resultPath)
        XCTAssertTrue(seen.map(\.file).contains(startFile))
    }
}
