import XCTest
@testable import JamfReports

/// v2.4.0: consolidated fleet workbook emitter. Synthetic fixtures only.
final class FleetWorkbookEmitterTests: XCTestCase {

    private func s(
        _ date: String, devices: Int, fileVault: Double? = nil,
        sip: Double? = nil, firewall: Double? = nil, gatekeeper: Double? = nil,
        compliance: Double? = nil, security: Double? = nil,
        bands: [String: MSCPBandCounts]? = nil
    ) -> DailySummary {
        DailySummary(
            date: date, totalDevices: devices, fileVaultPct: fileVault,
            compliancePct: compliance, staleCount: 0, osCurrentPct: nil, crowdstrikePct: nil,
            patchPct: nil, sipPct: sip, firewallPct: firewall, gatekeeperPct: gatekeeper,
            securityScore: security, mscpBands: bands
        )
    }

    private func band(
        pass: Int = 0, low: Int = 0, medLow: Int = 0,
        medium: Int = 0, high: Int = 0, noData: Int = 0
    ) -> MSCPBandCounts {
        MSCPBandCounts(pass: pass, low: low, medLow: medLow, medium: medium, high: high, noData: noData)
    }

    private func sampleModel() -> FleetWorkbookModel {
        FleetWorkbookModel.build(
            groupName: "Production Fleet",
            summariesByProfile: [
                ("a", [
                    s("2026-06-01", devices: 100, fileVault: 98, sip: 100, firewall: 95,
                      gatekeeper: 100, compliance: 80, security: 97,
                      bands: ["NIST": band(pass: 80, low: 15, high: 5)]),
                    s("2026-06-02", devices: 100, fileVault: 99, sip: 100, firewall: 96,
                      gatekeeper: 100, compliance: 82, security: 98,
                      bands: ["NIST": band(pass: 85, low: 12, high: 3)]),
                ]),
                ("b", [
                    s("2026-06-02", devices: 50, fileVault: 90, sip: 100, firewall: 88,
                      gatekeeper: 100, compliance: 70, security: 92,
                      bands: ["NIST": band(pass: 40, low: 8, high: 2)]),
                ]),
            ],
            lookbackDays: 7, timestamp: "2026-06-18_101010"
        )!
    }

    func testWorkbookHasAllFiveSheets() {
        let wb = FleetWorkbookEmitter.workbook(for: sampleModel())
        for name in ["Fleet Summary", "Per-Profile Breakdown",
                     "Security Posture", "Compliance", "Fleet Trend"] {
            XCTAssertNotNil(wb.sheet(named: name), "missing sheet \(name)")
        }
    }

    func testEmitReturnsNilWhenNoData() throws {
        let url = try FleetWorkbookEmitter.emit(
            group: ReportGroup(name: "g", workspaces: ["x"]),
            lookbackDays: 7, timestamp: "t",
            outputDir: FileManager.default.temporaryDirectory,
            summariesFor: { _ in [] })
        XCTAssertNil(url)
    }

    /// Two baselines whose names differ only past the length a title is cut at.
    func testLookAlikeBaselinesGetNumberedChartTitles() throws {
        let stem = String(repeating: "Baseline ", count: 12)
        let names = [stem + "one", stem + "two"]
        XCTAssertEqual(
            ConfigSchema.displayText(names[0]), ConfigSchema.displayText(names[1]))
        // Two days, so each baseline gets the trend chart too.
        let days = ["2026-06-01", "2026-06-02"].map {
            s($0, devices: 10,
              bands: [names[0]: band(pass: 8, low: 2), names[1]: band(pass: 8, low: 2)])
        }
        let model = try XCTUnwrap(FleetWorkbookModel.build(
            groupName: "g", summariesByProfile: [("a", days)], lookbackDays: 7, timestamp: "t"))
        let sheet = try XCTUnwrap(
            FleetWorkbookEmitter.workbook(for: model).sheet(named: "Compliance"))
        let charts = sheet.imageEmbeds.map(\.data)
        XCTAssertEqual(charts.count, 4)
        XCTAssertEqual(Set(charts).count, 4, "same counts, so only the titles can differ")
    }

    func testEmitWritesXlsxFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let summaries = [
            s("2026-06-18", devices: 100, fileVault: 98, sip: 100, compliance: 80,
              security: 97, bands: ["NIST": band(pass: 90, low: 10)]),
        ]
        let url = try FleetWorkbookEmitter.emit(
            group: ReportGroup(name: "Prod Fleet", workspaces: ["a"]),
            lookbackDays: 7, timestamp: "2026-06-18_101010",
            outputDir: dir, summariesFor: { _ in summaries })
        let written = try XCTUnwrap(url)
        XCTAssertEqual(written.pathExtension, "xlsx")
        XCTAssertTrue(FileManager.default.fileExists(atPath: written.path))
    }
}
