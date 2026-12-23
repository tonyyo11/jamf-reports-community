import XCTest
@testable import JamfReports

/// The shared picker takes a snapshot file whatever case its extension is in, as the reader it
/// replaced did: a folder holding only `computers_<stamp>.JSON` is the computers snapshot, not
/// nothing. Every loader that picks through it (the hardware index, the mobile update scan, the
/// release dates) inherits the rule from the one filter.
final class SnapshotExtensionCaseTests: XCTestCase {

    private var root: URL!
    private var data: URL { root.appendingPathComponent("data", isDirectory: true) }

    override func setUp() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-extension-case-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        BoundedFile.resetSizeRefusals()
    }

    override func tearDown() {
        BoundedFile.resetSizeRefusals()
        try? FileManager.default.removeItem(at: root)
    }

    private func put(_ relative: String, _ json: String = "[]") throws {
        let url = data.appendingPathComponent(relative)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
    }

    private func picked(_ names: [String]) -> String? {
        CoreDashboard.newestSnapshot(names: names, dataDir: data)?.lastPathComponent
    }

    /// Both layouts, and a mixed-case extension as well as an upper-case one.
    func testAFileWhoseExtensionIsNotLowerCaseIsPicked() throws {
        try put("computers_20261201T060000.JSON")
        XCTAssertEqual(picked(["computers"]), "computers_20261201T060000.JSON", "flat")
        try put("device-compliance/device-compliance_20261201T060000.Json")
        XCTAssertEqual(
            picked(["device-compliance"]), "device-compliance_20261201T060000.Json", "folder")
    }

    /// Case does not rank a file: the newer stamp wins whichever way each is spelled.
    func testTheNewerStampWinsWhateverTheCaseOfEitherExtension() throws {
        try put("computers/computers_20261201T060000.json")
        try put("computers/computers_20261202T060000.JSON")
        XCTAssertEqual(picked(["computers"]), "computers_20261202T060000.JSON")
        try put("mobile-devices-list/mobile-devices-list_20261203T060000.json")
        try put("mobile-devices-list/mobile-devices-list_20261202T060000.JSON")
        XCTAssertEqual(picked(["mobile-devices-list"]), "mobile-devices-list_20261203T060000.json")
    }

    /// The release dates read through the picker, so an upper-case file is their newest file.
    func testReleaseDatesAreReadFromAnUpperCaseFile() throws {
        try put(
            "patch-release-dates/patch-release-dates_20261201T060000.JSON",
            #"[{"title_id": "1", "title": "T", "latest_version": "1", "release_date": "2026-11-01"}]"#)
        XCTAssertEqual(PatchReleaseDateService.load(dataDir: data).map(\.titleId), ["1"])
    }

    /// The pickers' own candidate rule reaches every chooser of snapshot files: none filters on
    /// an exact `json` but the two that list files that are not snapshots of a kind.
    func testNoSnapshotChooserFiltersOnAnExactJSONExtension() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let enumerator = try XCTUnwrap(
            FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var hits: [String: Int] = [:]
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let count = text.components(separatedBy: #"pathExtension == "json""#).count - 1
            if count > 0 { hits[String(url.path.dropFirst(sources.path.count + 1))] = count }
        }
        XCTAssertEqual(hits, [
            "Services/ConfigDoctorService+Products.swift": 1,  // host state files
            "Services/FleetDeviceStore.swift": 1,  // the SOFA feed's stamps
        ])
    }
}
