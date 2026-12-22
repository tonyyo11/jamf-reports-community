import XCTest
@testable import JamfReports

/// A save refuses a workspaces folder reached through a link that sits in or leads to shared or
/// synced storage.
/// `configURL` resolves the root before the folder check runs, so a root replaced by a link
/// used to read as the plain local folder it led to. A link made on a local disk still works.
final class ConfigLinkedRootSaveTests: XCTestCase {
    private let profile = "linked-root-test"
    private var home: URL!

    override func setUpWithError() throws {
        // Home-relative: `WorkspaceRootStore.validate` denies the system temp folder.
        home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-linkedroot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let top = home!
        addTeardownBlock { try? FileManager.default.removeItem(at: top) }
    }

    /// A path the storage check reads as a provider mount, made under the test folder so
    /// nothing is created in the real `~/Library/CloudStorage`.
    private func mountPath() throws -> URL {
        let mount = home.appendingPathComponent(
            "Library/CloudStorage/OneDrive-JRCTest", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        return mount.appendingPathComponent("Jamf-Reports", isDirectory: true)
    }

    /// A folder the storage check reads as a provider's mount, by its path.
    private func sharedFolder(_ name: String) throws -> URL {
        let url = home.appendingPathComponent(
            "Library/CloudStorage/OneDrive-JRCTest/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func folder(_ name: String) throws -> URL {
        let url = home.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func link(_ at: URL, to target: URL) throws {
        try FileManager.default.createSymbolicLink(at: at, withDestinationURL: target)
    }

    private func save(_ root: URL) throws {
        _ = try ConfigService.save(
            profile: profile, state: ConfigState.defaultState, existingDocument: nil,
            workspaceRoot: root)
    }

    private func saveNotify(_ root: URL) throws {
        _ = try ConfigService.saveBlock(key: "notify", profile: profile, workspaceRoot: root) {
            NotifyConfigWriter.apply(
                enabled: false, provider: "teams", url: "", detail: "full", to: &$0)
        }
    }

    private func entries(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    /// The refusal's text, for a test that reads what a person is told.
    @discardableResult
    private func assertRefused(
        leadingTo shown: String = "~/", _ attempt: () throws -> Void, line: UInt = #line
    ) -> String {
        var text = ""
        XCTAssertThrowsError(try attempt(), line: line) { error in
            guard case ConfigService.ConfigError.linkedWorkspacesFolder = error else {
                return XCTFail("expected linkedWorkspacesFolder, got \(error)", line: line)
            }
            text = (error as? LocalizedError)?.errorDescription ?? ""
            XCTAssertTrue(text.contains("nothing was saved"), line: line)
            XCTAssertTrue(text.contains("is a symbolic link to \(shown)"), text, line: line)
        }
        return text
    }

    /// A path as the refusal shows it: `~` for the home folder.
    private func shown(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }

    func testALinkedRootOnSharedStorageIsRefusedAndNothingIsWritten() throws {
        let target = try folder("elsewhere")
        let root = try mountPath()
        try link(root, to: target)

        let text = assertRefused { try save(root) }
        assertRefused { try saveNotify(root) }

        XCTAssertTrue(text.contains("symbolic link to \(shown(target)). It sits"), text)
        XCTAssertEqual(try entries(in: target), [], "the link's target gained nothing")
    }

    func testTheRefusalIsLoggedWithTheOperationAndNoPath() throws {
        let start = Date().addingTimeInterval(-1)
        let root = try mountPath()
        try link(root, to: try folder("elsewhere"))
        assertRefused { try save(root) }

        let lines = LogBuffer.shared.snapshot(minLevel: .error, since: start).map(\.message)
        XCTAssertTrue(
            lines.contains(
                "config save refused: the workspaces folder is reached through a link that sits in or "
                    + "leads to shared storage"),
            "\(lines)")
        XCTAssertFalse(lines.contains { $0.contains(home.path) })
    }

    func testARealFolderOnSharedStorageStillSaves() throws {
        let root = try mountPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try save(root)
        try saveNotify(root)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("\(profile)/config.yaml").path))
    }

    func testALinkSwappedInAfterASaveIsRefusedTheNextTime() throws {
        let root = try mountPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try save(root)

        let target = try folder("planted")
        try FileManager.default.moveItem(
            at: root, to: root.deletingLastPathComponent().appendingPathComponent("moved-aside"))
        try link(root, to: target)

        assertRefused { try save(root) }
        assertRefused { try saveNotify(root) }
        XCTAssertEqual(try entries(in: target), [])
    }

    func testALinkedRootOnALocalDiskStillSaves() throws {
        let target = try folder("local-target")
        let root = home.appendingPathComponent("local-root", isDirectory: true)
        try link(root, to: target)
        try save(root)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent("\(profile)/config.yaml").path))
    }

    func testChoosingTheFolderAgainInSettingsMakesTheSaveWork() throws {
        let suite = "jrc.linkedroot.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let target = try folder("real-root")
        let root = try mountPath()
        try link(root, to: target)
        assertRefused { try save(root) }

        try WorkspaceRootStore.set(root, defaults: defaults)
        let chosen = WorkspaceRootStore.current(defaults: defaults, environment: [:])
        XCTAssertFalse(FileManager.isLink(chosen), "the stored root is the folder, not the link")
        try save(chosen)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent("\(profile)/config.yaml").path))
    }

    func testALocalLinkToAShareLinkThatAPeerPointedBackAtALocalFolderIsRefused() throws {
        let planted = try folder("planted")
        let shared = try mountPath()
        try link(shared, to: planted)
        let root = home.appendingPathComponent("local-link", isDirectory: true)
        try link(root, to: shared)

        assertRefused { try save(root) }
        assertRefused { try saveNotify(root) }
        XCTAssertEqual(try entries(in: planted), [], "the peer's folder gained nothing")
    }

    func testAChainOfLinksOnALocalDiskStillSaves() throws {
        let target = try folder("chain-target")
        let middle = home.appendingPathComponent("chain-middle", isDirectory: true)
        try link(middle, to: target)
        let root = home.appendingPathComponent("chain-root", isDirectory: true)
        try link(root, to: middle)
        try save(root)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent("\(profile)/config.yaml").path))
    }

    func testARootWrittenWithATrailingDotIsStillJudged() throws {
        let root = try mountPath()
        try link(root, to: try folder("elsewhere"))
        let dotted = URL(fileURLWithPath: root.path + "/.", isDirectory: true)
        assertRefused { try save(dotted) }
    }

    func testAMountedVolumeIsSharedForTheRefusalOnlyWhenItsVolumeIsNotLocal() {
        // Nothing is mounted here: the judgement reads the path and the injected volume answer.
        let disk = URL(fileURLWithPath: "/Volumes/JRCTestDisk/Jamf-Reports", isDirectory: true)
        XCTAssertFalse(
            ConfigService.sharedForLinkRefusal(disk, volumeIsLocal: { _ in true }),
            "a folder on an external disk is on a local disk")
        XCTAssertTrue(
            ConfigService.sharedForLinkRefusal(disk, volumeIsLocal: { _ in false }), "a share")
        XCTAssertTrue(
            ConfigService.sharedForLinkRefusal(disk, volumeIsLocal: { _ in nil }),
            "a volume that does not answer")
    }

    func testALinkToAFolderOnAnExternalDiskIsJudgedByItsVolume() throws {
        let root = home.appendingPathComponent("disk-link", isDirectory: true)
        // Nothing is mounted there: the judgement reads the link's text and the injected answer.
        try link(root, to: URL(
            fileURLWithPath: "/Volumes/JRCTestDisk-\(UUID().uuidString)/Jamf-Reports",
            isDirectory: true))
        func judge(volumeIsLocal answer: Bool?) throws {
            try ConfigService.rejectLinkedWorkspacesFolder(
                for: "test", under: root,
                isSharedStorage: {
                    ConfigService.sharedForLinkRefusal(
                        $0, volumeIsLocal: { $0.path.hasPrefix("/Volumes/") ? answer : true })
                })
        }
        XCTAssertNoThrow(try judge(volumeIsLocal: true), "an external disk is a local disk")
        assertRefused(leadingTo: "/Volumes/") { try judge(volumeIsLocal: false) }
        assertRefused(leadingTo: "/Volumes/") { try judge(volumeIsLocal: nil) }
    }

    func testALinkAboveTheRootsLastComponentIsJudged() throws {
        let planted = try folder("planted")
        let inside = planted.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        let shared = try sharedFolder("Team")
        try link(shared.appendingPathComponent("dir"), to: planted)
        let root = shared.appendingPathComponent("dir/Jamf-Reports", isDirectory: true)

        assertRefused { try save(root) }
        assertRefused { try saveNotify(root) }
        XCTAssertEqual(try entries(in: inside), [], "the folder the link leads to gained nothing")
    }

    func testAHopBelowALinkedFolderIsJudged() throws {
        let end = try folder("end")
        let area = try folder("local-area")
        try link(area.appendingPathComponent("hop"), to: end)
        let shared = try sharedFolder("Team")
        try link(shared.appendingPathComponent("dir"), to: area)
        let root = home.appendingPathComponent("hop-root", isDirectory: true)
        try link(root, to: shared.appendingPathComponent("dir/hop", isDirectory: true))

        assertRefused { try save(root) }
        assertRefused { try saveNotify(root) }
        XCTAssertEqual(try entries(in: end), [], "the end of the chain gained nothing")
    }

    func testARelativeTargetIsResolvedAfterALinkedFolderAsTheKernelDoes() throws {
        let team = try sharedFolder("Team")
        let sub = try sharedFolder("Team/sub")
        let end = try folder("end")
        try link(home.appendingPathComponent("via"), to: sub)
        try link(team.appendingPathComponent("Jamf-Reports"), to: end)
        // `via/..` is the folder holding what `via` leads to (Team), not the folder holding `via`.
        let root = home.appendingPathComponent("rel-root", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            atPath: root.path, withDestinationPath: "via/../Jamf-Reports")

        assertRefused { try save(root) }
        XCTAssertEqual(try entries(in: end), [], "the end of the chain gained nothing")
    }

    func testARootBelowALocalLinkedFolderStillSaves() throws {
        let area = try folder("real-area")
        try FileManager.default.createDirectory(
            at: area.appendingPathComponent("Jamf-Reports"), withIntermediateDirectories: true)
        try link(home.appendingPathComponent("area-link"), to: area)
        try save(home.appendingPathComponent("area-link/Jamf-Reports", isDirectory: true))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: area.appendingPathComponent("Jamf-Reports/\(profile)/config.yaml").path))
    }

    /// The folder is on shared storage (a sync marker) and no link leads into it: the link on
    /// the way leads to a local folder, as `/var` does.
    func testARealSharedFolderReachedThroughALocalLinkedFolderStillSaves() throws {
        let area = try folder("real-area")
        let shared = area.appendingPathComponent("Team", isDirectory: true)
        try FileManager.default.createDirectory(
            at: shared.appendingPathComponent(".stfolder"), withIntermediateDirectories: true)
        try link(home.appendingPathComponent("area-link"), to: area)
        let root = home.appendingPathComponent("area-link/Team", isDirectory: true)

        try save(root)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: shared.appendingPathComponent("\(profile)/config.yaml").path))
    }

    func testAPlainLocalRootStillSaves() throws {
        let root = try folder("plain-root")
        try save(root)
        try saveNotify(root)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: root.appendingPathComponent("\(profile)/config.yaml").path))
    }

    private func kernelPath(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        return realpath(path, &buffer).map { String(cString: $0) }
    }

    func testTheWalkEndsWhereTheKernelAndTheSaveResolveTheRoot() throws {
        let inner = try folder("w/a/b/c")
        _ = try folder("w/a/b/x")
        _ = try folder("w/a/x")
        try link(home.appendingPathComponent("via"), to: inner)
        try FileManager.default.createSymbolicLink(
            atPath: inner.appendingPathComponent("rel").path, withDestinationPath: "../x")
        try link(home.appendingPathComponent("abs"), to: home.appendingPathComponent("w/a"))

        let shapes = [
            "via/../x", "via/rel", "abs/b/../x", "abs/./b//c/", "w/a/b/c", "via/rel/../..",
        ]
        for path in shapes {
            let full = home.path + "/" + path
            let walked = ConfigService.LinkWalk(full).end.path
            XCTAssertEqual(walked, kernelPath(full), path)
            let saved = try ConfigService.configURL(
                for: profile, workspaceRoot: URL(fileURLWithPath: full, isDirectory: true))
            XCTAssertEqual(
                saved.deletingLastPathComponent().deletingLastPathComponent().path, walked, path)
        }
    }

    func testTheWalkStopsWhereTheKernelDoes() throws {
        let one = home.appendingPathComponent("loop-a")
        let other = home.appendingPathComponent("loop-b")
        try link(one, to: other)
        try link(other, to: one)
        var info = stat()
        XCTAssertFalse(ConfigService.LinkWalk(one.path).finished, "a loop")
        XCTAssertNotEqual(stat(one.path, &info), 0)
        XCTAssertEqual(errno, ELOOP)

        var previous = try folder("chain-tail")
        for count in 1...(ConfigService.LinkWalk.maxLinks + 1) {
            let next = home.appendingPathComponent("hop\(count)")
            try link(next, to: previous)
            previous = next
            // `stat` is the kernel's own lookup (`realpath(3)` counts the links its own way).
            XCTAssertEqual(
                ConfigService.LinkWalk(previous.path).finished, stat(previous.path, &info) == 0,
                "\(count) links")
        }
        XCTAssertFalse(ConfigService.LinkWalk(previous.path).finished)
    }

    func testTheRefusalShowsTheWholePathOfBothFolders() throws {
        let target = try folder("a-folder-with-a-long-name-the-link-leads-to-for-this-test")
        let root = try mountPath()
        try link(root, to: target)
        XCTAssertGreaterThan(shown(root).count, 60)
        XCTAssertGreaterThan(shown(target).count, 60)

        let text = assertRefused { try save(root) }
        let sentence = "location \(shown(root)) is a symbolic link to \(shown(target)). It sits"
        XCTAssertTrue(text.contains(sentence), text)
        XCTAssertFalse(text.contains("…"), text)
    }

    /// A line that leaves the app (a run log, a record, a card) names no local path; the
    /// screen's own text keeps both.
    func testTheRefusalsTextForALogNamesNoPath() throws {
        let target = try folder("real-target")
        let link = try sharedFolder("Jamf-Reports")
        let errors: [ConfigService.ConfigError] = [
            .linkedWorkspacesFolder(link: link, target: target),
            .symlinkDestination(link.appendingPathComponent("acme")),
            .missingConfig(target.appendingPathComponent("acme/config.yaml")),
        ]
        for error in errors {
            let log = error.englishDescription
            XCTAssertFalse(log.contains("/"), "\(error): \(log)")
            XCTAssertFalse(log.contains("~"), "\(error): \(log)")
            XCTAssertFalse(log.contains(home.lastPathComponent), "\(error): \(log)")
            XCTAssertTrue(
                error.localizedDescription.contains(home.lastPathComponent),
                "the screen's text names the folder: \(error.localizedDescription)")
        }
        XCTAssertTrue(errors[0].englishDescription.contains("symbolic link"))
        XCTAssertTrue(errors[1].englishDescription.hasSuffix("acme"))
        XCTAssertTrue(errors[2].englishDescription.hasSuffix("acme"))
    }

    func testTheRefusalShowsNoControlCharacterOfALinkTarget() throws {
        let target = try folder("planted\u{1B}[2J\u{202E}name")
        let root = try mountPath()
        try link(root, to: target)

        let text = assertRefused { try save(root) }
        XCTAssertTrue(text.contains("planted[2Jname. It sits"), text)
        XCTAssertFalse(text.contains("\u{1B}"), "an escape sequence")
        XCTAssertFalse(text.contains("\u{202E}"), "a right-to-left override")
    }

    func testAPathPastTheDisplayLimitSaysItWasCut() {
        let long = URL(
            fileURLWithPath: "/" + String(repeating: "a", count: 1100), isDirectory: true)
        let error = ConfigService.ConfigError.linkedWorkspacesFolder(link: long, target: long)
        let text = error.errorDescription ?? ""
        XCTAssertTrue(text.contains(String(repeating: "a", count: 1000)), "most of it is shown")
        XCTAssertFalse(text.contains(String(repeating: "a", count: 1100)), "not all of it")
        XCTAssertEqual(text.components(separatedBy: "(truncated)").count - 1, 2, text)
    }

    func testTheSeamJudgesTheRootsParentAndWhereTheLinkLeads() throws {
        let root = home.appendingPathComponent("a-link", isDirectory: true)
        let target = try folder("a-target")
        try link(root, to: target)
        let parent = home.standardizedFileURL.path
        let resolved = target.resolvingSymlinksInPath().standardizedFileURL.path

        func refused(shared: @escaping (URL) -> Bool) -> Bool {
            do {
                try ConfigService.rejectLinkedWorkspacesFolder(
                    for: "test", under: root, isSharedStorage: shared)
                return false
            } catch { return true }
        }
        func path(_ url: URL) -> String { url.standardizedFileURL.path }
        XCTAssertTrue(refused { path($0) == parent }, "only the parent is shared")
        XCTAssertTrue(refused { path($0) == resolved }, "only where the link leads is shared")
        XCTAssertFalse(refused { _ in false })
        XCTAssertNoThrow(try ConfigService.rejectLinkedWorkspacesFolder(
            for: "test", under: target, isSharedStorage: { _ in true }), "a real folder")
    }
}
