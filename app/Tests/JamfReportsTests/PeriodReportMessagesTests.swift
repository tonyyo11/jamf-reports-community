import XCTest
@testable import JamfReports

final class PeriodReportMessagesTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let profile = "acme-note"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-note-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    /// Nothing else says the attributes were left out, so the note outlives a Generate.
    func testTheAttributeNoteStaysThroughAGenerate() {
        var messages = PeriodReportMessages(catalogNote: "unread", error: "last run failed")
        messages.startGenerate()
        XCTAssertEqual(messages, PeriodReportMessages(catalogNote: "unread"))
    }

    /// The note goes with its reason: a newer file that reads offers the attributes again.
    func testTheAttributeNoteGoesWhenAttributesAreOfferedAgain() throws {
        let folder = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("ea-results", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"[{"device":"mac-0","ea_name":"Agent","value":"On"},{"dev"#.utf8)
            .write(to: folder.appendingPathComponent("ea-results_20260630T080000.json"))
        var messages = PeriodReportMessages()
        messages.load(profile: profile)
        XCTAssertEqual(messages.catalogNote, PeriodReportMessages.unreadAttributesNote)
        try Data(#"[{"device":"mac-0","ea_name":"Agent","value":"On"}]"#.utf8)
            .write(to: folder.appendingPathComponent("ea-results_20260701T080000.json"))
        messages.load(profile: profile)
        XCTAssertNil(messages.catalogNote)
    }
}
