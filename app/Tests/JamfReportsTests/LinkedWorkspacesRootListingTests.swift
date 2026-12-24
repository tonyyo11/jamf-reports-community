import XCTest

@testable import JamfReports

/// A workspaces folder that is itself a symbolic link (a synced or team folder reached through a
/// link) must list like the folder behind it: `FileManager.contentsOfDirectory(at:)` fails with
/// Cocoa 256 on a URL that is a link, so every listing of the root goes through
/// `ProfileService.rootEntries`. Each test reads the same workspaces once through the real folder
/// and once through the link and expects the same answer.
@MainActor
final class LinkedWorkspacesRootListingTests: XCTestCase {
    private let fileManager = FileManager.default
    private var base: URL!
    private var real: URL!
    private var link: URL!

    override func setUp() async throws {
        base = fileManager.temporaryDirectory
            .appendingPathComponent("jrc-linkroot-\(UUID().uuidString)", isDirectory: true)
        real = base.appendingPathComponent("real", isDirectory: true)
        link = base.appendingPathComponent("link", isDirectory: true)
        try fileManager.createDirectory(at: real, withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: link, withDestinationURL: real)
        try workspace("alpha", "profiles:\n  jamf_pro: alpha\n  protect: shared-protect\n")
        try workspace("bravo", "profiles:\n  jamf_pro: bravo\n  protect: shared-protect\n")
    }

    override func tearDown() async throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? fileManager.removeItem(at: base)
    }

    private func workspace(_ name: String, _ config: String) throws {
        let folder = real.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try config.write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func useRoot(_ root: URL) { setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1) }

    func testTheSeamListsThroughALinkAndKeepsTheRootsOwnSpelling() throws {
        let names = try ProfileService.rootEntries(of: link, options: [.skipsHiddenFiles])
        XCTAssertEqual(names.map(\.lastPathComponent).sorted(), ["alpha", "bravo"])
        XCTAssertTrue(names.allSatisfy { $0.deletingLastPathComponent().path == link.path },
                      "entries stay under the link, so a caller's link checks still see it")
    }

    func testTheSeamStillThrowsForAFolderThatIsNotThere() {
        XCTAssertThrowsError(try ProfileService.rootEntries(
            of: base.appendingPathComponent("absent"), options: []))
    }

    func testLocalOnlyDiscoveryFindsTheWorkspacesBehindALink() {
        XCTAssertEqual(
            ProfileService.localOnlyWorkspaces(under: real, cliNames: []).sorted(),
            ["alpha", "bravo"])
        XCTAssertEqual(
            ProfileService.localOnlyWorkspaces(under: link, cliNames: []).sorted(),
            ["alpha", "bravo"])
    }

    func testTheMaintenanceSweepListsTheRootBehindALink() {
        useRoot(link)
        let result = WorkspaceMigration.run(
            defaults: InMemoryDefaults(suiteName: "jrc-linkroot-\(UUID().uuidString)")!,
            isSharedStorage: { _ in false })
        XCTAssertFalse(result.rootUnlistable, "the sweep was never recorded as done and reran")
        XCTAssertEqual(result.profiles.map(\.profile).sorted(), ["alpha", "bravo"])
    }

    /// A root link that sits in or leads to shared storage is one a peer could repoint, so the sweep
    /// (it chmods, drops a marker and turns indexing off) stops there, as a config save does. It
    /// does not count as done: it is the state the sweep was in before the root could be listed.
    func testTheSweepWritesNothingThroughARootLinkIntoSharedStorage() throws {
        useRoot(link)
        let marker = real.appendingPathComponent("alpha/.metadata_never_index")
        // Only the folder the link leads to counts as shared: the temp folder's own links
        // (/var, /tmp) must not be what refuses.
        let target = real.resolvingSymlinksInPath().path
        let result = WorkspaceMigration.run(
            defaults: InMemoryDefaults(suiteName: "jrc-linkroot-\(UUID().uuidString)")!,
            isSharedStorage: { $0.resolvingSymlinksInPath().path == target })
        XCTAssertTrue(result.profiles.isEmpty)
        XCTAssertTrue(result.rootLinkedToSharedStorage)
        XCTAssertFalse(result.allSucceeded)
        XCTAssertFalse(fileManager.fileExists(atPath: marker.path), "nothing was written")
        XCTAssertEqual(result.tightened, 0)
    }

    /// The same root link with storage that is not shared is swept: the refusal is about where the
    /// link leads, not that there is a link.
    func testTheSweepStillRunsThroughARootLinkThatLeadsToLocalStorage() throws {
        useRoot(link)
        let elsewhere = base.appendingPathComponent("elsewhere", isDirectory: true).path
        let result = WorkspaceMigration.run(
            defaults: InMemoryDefaults(suiteName: "jrc-linkroot-\(UUID().uuidString)")!,
            isSharedStorage: { $0.resolvingSymlinksInPath().path == elsewhere })
        XCTAssertFalse(result.rootLinkedToSharedStorage)
        XCTAssertEqual(result.profiles.map(\.profile).sorted(), ["alpha", "bravo"])
    }

    /// C-13 on the rebuilt URLs: a link planted inside a linked root still reports itself as a
    /// link, so neither discovery nor the sweep follows it to a folder outside the root.
    func testALinkEntryUnderALinkedRootIsStillNeverFollowed() throws {
        let elsewhere = base.appendingPathComponent("elsewhere", isDirectory: true)
        try fileManager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try "profiles:\n  jamf_pro: evil\n".write(
            to: elsewhere.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        try fileManager.createSymbolicLink(
            at: real.appendingPathComponent("evil"), withDestinationURL: elsewhere)
        XCTAssertEqual(
            ProfileService.localOnlyWorkspaces(under: link, cliNames: []).sorted(),
            ["alpha", "bravo"])
        useRoot(link)
        let result = WorkspaceMigration.run(
            defaults: InMemoryDefaults(suiteName: "jrc-linkroot-\(UUID().uuidString)")!,
            isSharedStorage: { _ in false })
        XCTAssertEqual(result.profiles.map(\.profile).sorted(), ["alpha", "bravo"])
        XCTAssertFalse(
            fileManager.fileExists(atPath: elsewhere.appendingPathComponent(".metadata_never_index").path))
    }

    func testTheDoctorFindsTheOtherWorkspacesThroughALink() throws {
        func rows(_ root: URL) throws -> [String] {
            useRoot(root)
            let config = try ConfigLoader.load(
                from: real.appendingPathComponent("alpha/config.yaml"))
            return ConfigDoctorService.profileSharedRows(profile: "alpha", config: config)
                .map(\.id)
        }
        let direct = try rows(real)
        XCTAssertFalse(direct.isEmpty, "the two workspaces share a Protect login")
        XCTAssertEqual(try rows(link), direct)
    }

    /// A folder that cannot be listed, or a config.yaml that does not load, is "not checked", never
    /// "no other workspace has this login".
    func testTheDoctorSaysWhenItCouldNotCompareTheOtherWorkspaces() throws {
        useRoot(real)
        let config = try ConfigLoader.load(
            from: real.appendingPathComponent("alpha/config.yaml"))
        func rows() -> [DoctorRow] {
            ConfigDoctorService.profileSharedRows(profile: "alpha", config: config)
        }
        try workspace("broken", "profiles: [\n")
        let one = rows()
        XCTAssertEqual(
            one.map(\.id),
            ["environment.profile_shared", "environment.profile_shared_unchecked"])
        XCTAssertEqual(one.last?.severity, .warn)
        XCTAssertTrue(one.last?.detail.hasPrefix("'broken' was not compared") == true)
        try fileManager.createDirectory(
            at: real.appendingPathComponent("empty"), withIntermediateDirectories: true)
        XCTAssertEqual(rows().count, 2, "a folder with no config.yaml is no workspace")

        chmod(real.path, 0o300)
        defer { chmod(real.path, 0o700) }
        try XCTSkipIf(
            FileManager.default.isReadableFile(atPath: real.path), "the folder stayed readable")
        let none = rows()
        XCTAssertEqual(none.map(\.id), ["environment.profile_shared_unchecked"])
        XCTAssertTrue(none.first?.detail.contains("workspaces folder could not be read") == true)
    }

    /// Past the number of folders it looks at, one left out is one workspace, not "1 workspaces".
    func testTheDoctorCountsTheWorkspacesItLeftOut() throws {
        useRoot(real)
        let config = try ConfigLoader.load(
            from: real.appendingPathComponent("alpha/config.yaml"))
        func left() -> String? {
            ConfigDoctorService.profileSharedRows(profile: "alpha", config: config)
                .last { $0.id == "environment.profile_shared_unchecked" }?.detail
        }
        for n in 3...201 { try workspace("ws-\(n)", "profiles:\n  jamf_pro: ws-\(n)\n") }
        XCTAssertEqual(
            left(), "One other workspace was not compared, because there are more than 200.")
        try workspace("ws-202", "profiles:\n  jamf_pro: ws-202\n")
        XCTAssertTrue(left()?.hasPrefix("2 other workspaces were not compared") == true)
    }

    func testTheRedactorSeedsOtherWorkspaceNamesThroughALink() throws {
        try workspace("Fabrikam", "profiles:\n  jamf_pro: Fabrikam\n")
        useRoot(real)
        let direct = LogRedactor.localWorkspaceNameForms()
        XCTAssertTrue(direct.contains("Fabrikam"))
        useRoot(link)
        XCTAssertEqual(LogRedactor.localWorkspaceNameForms().sorted(), direct.sorted())
    }

    /// The class: no file lists the workspaces folder with `contentsOfDirectory(at:)` on the root
    /// as given. A new site that does is the next one to fail on a linked folder.
    func testNoSourceListsTheWorkspacesRootWithoutTheSeam() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let walker = try XCTUnwrap(fileManager.enumerator(at: sources, includingPropertiesForKeys: nil))
        let pattern = try NSRegularExpression(
            pattern: #"contentsOfDirectory\(\s*at:\s*(ProfileService\.workspacesRoot\(\)|root)\s*,"#)
        // The backups folder's own listing is `root` there: a folder inside one workspace, where a
        // link is refused by design.
        var hits: [String] = []
        var visited = 0
        for case let url as URL in walker
        where url.pathExtension == "swift" && url.lastPathComponent != "BackupMaintenance.swift" {
            visited += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            if pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
                hits.append(url.lastPathComponent)
            }
        }
        XCTAssertGreaterThan(visited, 100, "the scan found the sources")
        XCTAssertEqual(hits, [], "list the root through ProfileService.rootEntries")
    }
}
