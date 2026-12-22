import XCTest
@testable import JamfReports

/// A kind folder that is a plain file, a link, or a folder that cannot be listed is a read that
/// did not happen, not a kind nobody collected: the screens say "could not be read" for the first
/// and "not collected yet" for the second. `FileManager.isUnreadableSnapshotFolder` is the one
/// check; readers that went to `newestJSONFile(in:)` or `plantedNewestSnapshot` alone read a
/// plain file there as "none collected" (review checklist class 16).
final class UnreadableKindFolderClassTests: XCTestCase {

    private func dataDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kind-folder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func plantPlainFile(_ dir: URL, kind: String) throws {
        try Data("not a folder".utf8).write(to: dir.appendingPathComponent(kind))
    }

    private func plantLink(_ dir: URL, kind: String) throws {
        let elsewhere = dir.deletingLastPathComponent()
            .appendingPathComponent("elsewhere-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent(kind), withDestinationURL: elsewhere)
    }

    func testDuplicateSerialsSaysAPlainFileOrALinkIsUnreadable() throws {
        let kind = "duplicate-serials"
        let plain = try dataDir()
        try plantPlainFile(plain, kind: kind)
        let linked = try dataDir()
        try plantLink(linked, kind: kind)
        for dir in [plain, linked] {
            let snapshot = DuplicateSerialService.load(dataDir: dir)
            XCTAssertTrue(snapshot.readFailed, dir.path)
            XCTAssertFalse(snapshot.isDetected)
        }
        XCTAssertFalse(DuplicateSerialService.load(dataDir: try dataDir()).readFailed,
                       "a folder never collected into is not a failed read")
    }

    func testCommandHealthSaysAPlainFileOrALinkIsUnreadable() throws {
        let kind = MDMCommandHealthService.kind
        let plain = try dataDir()
        try plantPlainFile(plain, kind: kind)
        let linked = try dataDir()
        try plantLink(linked, kind: kind)
        for dir in [plain, linked] {
            let snapshot = MDMCommandHealthService.load(dataDir: dir)
            XCTAssertTrue(snapshot.readFailed, dir.path)
            XCTAssertFalse(snapshot.isDetected)
        }
        XCTAssertFalse(MDMCommandHealthService.load(dataDir: try dataDir()).readFailed)
    }

    /// The picker `newestIsPlanted` is the check eleven readers share; it must say yes for a plain
    /// file and for a link, and no for a kind nobody collected.
    func testNewestIsPlantedCoversAPlainFileAndALink() throws {
        let plain = try dataDir()
        try plantPlainFile(plain, kind: "protect-computers")
        XCTAssertTrue(ServerHealth.newestIsPlanted(dataDir: plain, kind: "protect-computers"))
        let linked = try dataDir()
        try plantLink(linked, kind: "protect-computers")
        XCTAssertTrue(ServerHealth.newestIsPlanted(dataDir: linked, kind: "protect-computers"))
        XCTAssertFalse(ServerHealth.newestIsPlanted(
            dataDir: try dataDir(), kind: "protect-computers"))
    }

    func testProtectSaysAPlainFileKindFolderIsUnreadable() throws {
        let dir = try dataDir()
        try plantPlainFile(dir, kind: "protect-computers")
        let snapshot = ProtectDashboardService.load(dataDir: dir)
        XCTAssertTrue(snapshot.unreadableKinds.contains("protect-computers"),
                      "\(snapshot.unreadableKinds)")
        XCTAssertFalse(snapshot.isDetected)
    }

    func testDeploymentHealthSaysAPlainFileKindFolderIsUnreadable() throws {
        let source = try XCTUnwrap(DeploymentHealth.Source.allCases.first)
        let dir = try dataDir()
        try plantPlainFile(dir, kind: source.kind)
        XCTAssertEqual(DeploymentHealth.load(dataDir: dir)[source], .unreadable)
        XCTAssertEqual(
            DeploymentHealth.load(dataDir: try dataDir())[source], .notCollected,
            "a kind nobody collected stays not collected")
    }

    func testPatchTitlesSaysAPlainFileKindFolderIsUnreadable() throws {
        let dir = try dataDir()
        try plantPlainFile(dir, kind: ReportEngine.patchTitleConfigurationsKind)
        let store = StateFileStore(directory: dir.appendingPathComponent("state"))
        let titles = DeploymentHealth.patchTitles(dataDir: dir, store: store, now: Date())
        XCTAssertEqual(
            DeploymentHealth.titleLookup(titles, policiesStamp: Date()),
            .unavailable(.titlesNotRead))
    }
}
