import XCTest
@testable import JamfReports

/// What screens read and derive, timed on synthetic fleets of thousands of Macs.
final class LargeFleetScreenTimingTests: XCTestCase {
    private let clock = ContinuousClock()

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    // MARK: - Blueprints: the per-device DDM scan

    /// One blueprint's declarations on every Mac, plus one identifier only that Mac has.
    private func scan(macs: Int) -> DDMDeviceStatusService.Snapshot {
        let blueprint = (0..<42).map {
            "Blueprint_00000000-0000-0000-0000-000000000000_s1_c\($0)_sys_act1"
        }
        let records = (0..<macs).map { mac in
            DDMDeviceStatusRecord(
                deviceId: "\(mac)", name: "Mac-\(mac)", managementId: "m\(mac)", osVersion: "26.6",
                reportDate: nil, ddmReported: true,
                declarations: (blueprint + ["only-\(mac)"]).map {
                    .init(identifier: $0, active: true, valid: true)
                },
                softwareUpdate: .empty)
        }
        return .init(
            records: records, isDetected: true, readFailed: false, snapshotDate: nil,
            sourceDates: [:])
    }

    /// A debug build took 27 s here while the grouping grew with the square of the fleet and 2 s
    /// once linear, so the bound leaves a loaded machine room and still fails the square.
    func testBlueprintsDerivationStaysLinearInTheFleet() {
        let snapshot = scan(macs: 10_000)
        let took = seconds(clock.measure {
            let overview = snapshot.identifierOverview
            _ = DDMDeviceStatusService.grouped(overview.notable).map(\.deviceCount)
            _ = snapshot.failingDeclarationCount
        })
        print("[perf] blueprints: 10,000 Macs x 43 declarations, \(took) s")
        XCTAssertLessThan(took, 12, "deriving the identifier list took \(took) s")
    }

    // MARK: - Period report sheet

    private func day(_ text: String) throws -> Date {
        try XCTUnwrap(SummaryJSONParser.dateFormatter.date(from: text))
    }

    /// Ten daily summaries and an `ea-results` file at each end of the period.
    private func writeFleet(profile: String, macs: Int, attributes: Int) throws {
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        let first = try day("2026-10-01")
        for offset in 0..<10 {
            let date = SummaryJSONParser.dateFormatter.string(
                from: first.addingTimeInterval(Double(offset) * 86_400))
            try Data(#"{"date":"\#(date)","totalDevices":\#(macs),"source":"jamf-cli"}"#.utf8)
                .write(to: summaries.appendingPathComponent("summary_\(date).json"))
        }
        let folder = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("ea-results", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var rows: [String] = []
        for mac in 0..<macs {
            for attribute in 0..<attributes {
                rows.append(#"{"computer_id":"\#(mac)","computer_name":"Mac-\#(mac)","#
                    + #""ea_name":"Attribute \#(attribute)","value":"v\#(mac % 7)"}"#)
            }
        }
        let file = Data("[\(rows.joined(separator: ","))]".utf8)
        for stamp in ["2026-10-01T010000", "2026-10-10T010000"] {
            try file.write(to: folder.appendingPathComponent("ea-results_\(stamp).json"))
        }
    }

    /// Opt-in (`JRC_PERF=1`; measure with `-c release -Xswiftc -enable-testing
    /// -Xswiftc -DDEBUG`). Prints one line per fleet and asserts nothing about time.
    func testPeriodSheetReads() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["JRC_PERF"] == "1", "Set JRC_PERF=1 to measure")
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-period-perf-\(UUID().uuidString)", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let kind = ReportPeriod.Kind.explicit(
            start: try day("2026-10-01"), end: try day("2026-10-10"))
        let now = try day("2026-10-11")
        let names = (0..<20).map { "Attribute \($0)" }
        for macs in [4_000, 10_000] {
            let profile = "period-\(macs)"
            try writeFleet(profile: profile, macs: macs, attributes: names.count)
            var summaries: [DailySummary] = []
            let read = clock.measure { summaries = TrendStore.readSummaries(profile: profile) }
            var reading: PeriodReportService.Reading?
            let open = await clock.measure {
                reading = await PeriodReportService.reading(
                    profile: profile, kind: kind, summaries: summaries,
                    cache: PeriodEACache(), now: now)
            }
            let opened = try XCTUnwrap(reading)
            XCTAssertEqual(opened.cardinality.count, names.count)
            let change = await clock.measure {
                _ = await PeriodReportService.reading(
                    profile: profile, kind: kind, summaries: summaries,
                    cache: opened.cache, now: now)
            }
            let generate = try clock.measure {
                _ = try PeriodReportService.generate(
                    profile: profile, kind: kind, metricIDs: opened.catalog.map(\.id),
                    now: now, summaries: summaries, cache: opened.cache)
            }
            print("[perf] period sheet \(macs) Macs, 20 attributes: summaries on main "
                + "\(seconds(read)) s, open \(seconds(open)) s, range change \(seconds(change)) s, "
                + "generate \(seconds(generate)) s")
        }
    }
}
