import XCTest
@testable import JamfReports

/// One non-text item in a list key keeps the valid items and never fails the whole config.yaml decode.
final class ConfigListKeyDecodeTests: XCTestCase {

    private func load(_ yaml: String) throws -> ReportConfig {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("list-keys-\(UUID().uuidString).yaml")
        try yaml.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return try ConfigLoader.load(from: url)
    }

    func testANonTextItemInSheetsListsIsDroppedAndTheRestKept() throws {
        let config = try load("""
        sheets:
          only: [Overview, {a: 1}, Patch]
          skip: [Charts, [1]]
          order: [Patch, {b: 2}]
        """)
        XCTAssertEqual(config.sheets?.only, ["Overview", "Patch"])
        XCTAssertEqual(config.sheets?.skip, ["Charts"])
        XCTAssertEqual(config.sheets?.order, ["Patch"])
    }

    func testANonTextItemInCurrentVersionsAndBenchmarksIsDropped() throws {
        let config = try load("""
        custom_eas:
          - name: "OS"
            column: "OS"
            type: version
            current_versions: ["15.7", {x: 1}, "26.1"]
        platform:
          compliance_benchmarks: ["CIS", {x: 1}]
        """)
        XCTAssertEqual(config.customEas?.first?.currentVersions, ["15.7", "26.1"])
        XCTAssertEqual(config.platform?.complianceBenchmarks, ["CIS"])
    }

    /// The text retry read an unquoted number as its digits; the lenient lists keep that.
    func testAnUnquotedNumberInAListKeyReadsAsItsText() throws {
        let config = try load("""
        custom_eas:
          - name: "OS"
            column: "OS"
            type: version
            current_versions: [26, 26.10, "15.7"]
        platform:
          compliance_benchmarks: [5]
        sheets:
          only: [Overview, 7]
        """)
        XCTAssertEqual(config.customEas?.first?.currentVersions, ["26", "26.10", "15.7"])
        XCTAssertEqual(config.platform?.complianceBenchmarks, ["5"])
        XCTAssertEqual(config.sheets?.only, ["Overview", "7"])
    }
}
