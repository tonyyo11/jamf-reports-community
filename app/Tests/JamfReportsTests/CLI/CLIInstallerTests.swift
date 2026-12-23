import XCTest
@testable import JamfReports

/// CLIInstaller symlink behavior — exercised against temp dirs so no test ever
/// touches the real `/usr/local/bin`.
final class CLIInstallerTests: XCTestCase {
    private var tmp: URL!
    private var source: URL!

    override func setUpWithError() throws {
        tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("clii-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        source = tmp.appendingPathComponent("JamfReports")
        try Data("#!/bin/sh\n".utf8).write(to: source)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    func testInstallsSymlinkIntoWritableDir() throws {
        let binDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        let outcome = CLIInstaller.install(source: source, targetDir: binDir)
        let dest = binDir.appendingPathComponent(CLIInstaller.linkName)
        XCTAssertEqual(outcome, .installed(path: dest.path))

        let target = try FileManager.default.destinationOfSymbolicLink(atPath: dest.path)
        XCTAssertEqual(URL(fileURLWithPath: target).resolvingSymlinksInPath().path,
                       source.resolvingSymlinksInPath().path)
    }

    func testSecondInstallIsIdempotent() throws {
        let binDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        _ = CLIInstaller.install(source: source, targetDir: binDir)
        let outcome = CLIInstaller.install(source: source, targetDir: binDir)
        XCTAssertEqual(outcome, .alreadyInstalled(path: binDir.appendingPathComponent("jamf-reports").path))
    }

    func testMissingTargetDirOffersTheSudoCommandOnlyForAnAppInApplications() {
        let missing = tmp.appendingPathComponent("does-not-exist", isDirectory: true)
        // The test binary sits in a temp folder this account can change: no sudo link to it.
        guard case let .failed(reason) = CLIInstaller.install(source: source, targetDir: missing)
        else { return XCTFail("a sudo link to a user-writable app must not be offered") }
        XCTAssertTrue(reason.contains("/Applications"), reason)
        XCTAssertNil(CLIInstaller.sudoRefusal(source: URL(
            fileURLWithPath: "/Applications/JamfReports.app/Contents/MacOS/JamfReports")))
        XCTAssertNotNil(CLIInstaller.sudoRefusal(source: URL(
            fileURLWithPath: "/Users/someone/Downloads/JamfReports.app/Contents/MacOS/JamfReports")))
    }

    func testNeverClobbersARealFile() throws {
        let binDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        // A real file sitting where the symlink would go must not be removed.
        let dest = binDir.appendingPathComponent(CLIInstaller.linkName)
        try Data("real file".utf8).write(to: dest)

        let outcome = CLIInstaller.install(source: source, targetDir: binDir)
        guard case .failed = outcome else { return XCTFail("expected .failed, got \(outcome)") }
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "real file")
    }

    func testManualCommandQuotesEveryPath() {
        let command = CLIInstaller.manualCommand(
            source: URL(
                fileURLWithPath: "/Applications/Jamf Reports.app/Contents/MacOS/JamfReports"),
            targetDir: URL(fileURLWithPath: "/usr/local/bin", isDirectory: true))
        XCTAssertEqual(
            command,
            "sudo mkdir -p '/usr/local/bin' && sudo ln -sn "
                + "'/Applications/Jamf Reports.app/Contents/MacOS/JamfReports' "
                + "'/usr/local/bin/jamf-reports'")
    }

    /// Double quotes still run `$(…)` and backticks, so a path holding either ran code when
    /// the copied command was pasted into a terminal.
    func testManualCommandKeepsAHostilePathInsideSingleQuotes() {
        let command = CLIInstaller.manualCommand(
            source: URL(fileURLWithPath: "/tmp/$(touch pwned)/`id`/a\"b'c/JamfReports"),
            targetDir: URL(fileURLWithPath: "/opt/$(id)/bin", isDirectory: true))
        XCTAssertEqual(
            command,
            "sudo mkdir -p '/opt/$(id)/bin' && sudo ln -sn "
                + "'/tmp/$(touch pwned)/`id`/a\"b'\\''c/JamfReports' "
                + "'/opt/$(id)/bin/jamf-reports'")
    }

    // MARK: - Whose link is it

    private static let ourIdentifier = "com.tonyyo.jamfreports"

    private func binFolder(_ name: String = "bin") throws -> URL {
        let url = tmp.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// An app bundle with an Info.plist, returning its executable.
    private func makeBundle(_ app: String, identifier: String, executable: String = "JamfReports")
        throws -> URL {
        let root = tmp.appendingPathComponent(app, isDirectory: true)
        let macOS = root.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let plist: NSDictionary = [
            "CFBundleIdentifier": identifier, "CFBundleExecutable": executable,
        ]
        try plist.write(to: root.appendingPathComponent("Contents/Info.plist"))
        let exe = macOS.appendingPathComponent(executable)
        try Data("#!/bin/sh\n".utf8).write(to: exe)
        return exe
    }

    private func plant(_ dest: URL, pointingAt target: URL) throws {
        try FileManager.default.createSymbolicLink(at: dest, withDestinationURL: target)
    }

    private func target(of link: URL) throws -> String {
        try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
    }

    private func install(
        _ name: String, into dir: URL, source: URL? = nil
    ) -> CLIInstaller.Outcome {
        CLIInstaller.install(
            name: name, ownBundleIdentifier: Self.ourIdentifier, source: source ?? self.source,
            targetDir: dir)
    }

    func testAnotherToolsLinkIsLeftAloneForBothNames() throws {
        for name in [CLIInstaller.linkName, "othertool"] {
            let bin = try binFolder("bin-\(name)")
            let other = try makeBundle("Other-\(name).app", identifier: "com.example.other",
                                      executable: "other")
            let dest = bin.appendingPathComponent(name)
            try plant(dest, pointingAt: other)

            guard case let .leftAlone(path, _) = install(name, into: bin) else {
                return XCTFail("\(name): expected .leftAlone")
            }
            XCTAssertEqual(path, dest.path)
            XCTAssertEqual(try target(of: dest), other.path, "\(name): the link was replaced")
        }
    }

    func testALinkToAPlainFileOfAnotherToolIsLeftAlone() throws {
        let bin = try binFolder()
        let stale = tmp.appendingPathComponent("old-binary")
        try Data("old".utf8).write(to: stale)
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: stale)

        guard case .leftAlone = install(CLIInstaller.linkName, into: bin) else {
            return XCTFail("a link to a file that is not this app's must stay")
        }
        XCTAssertEqual(try target(of: dest), stale.path)
    }

    func testALinkToAFolderIsNotEnteredOrReplaced() throws {
        let bin = try binFolder()
        let folder = try binFolder("a-folder")
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: folder)

        guard case .leftAlone = install(CLIInstaller.linkName, into: bin) else {
            return XCTFail("a link to a folder is not ours")
        }
        XCTAssertEqual(try target(of: dest), folder.path)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [],
                       "nothing may be created inside the folder the link points at")
    }

    func testALinkToAnotherCopyOfThisAppIsRepointed() throws {
        let bin = try binFolder()
        let older = try makeBundle("Older.app", identifier: Self.ourIdentifier)
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: older)

        XCTAssertEqual(install(CLIInstaller.linkName, into: bin), .installed(path: dest.path))
        XCTAssertEqual(URL(fileURLWithPath: try target(of: dest)).resolvingSymlinksInPath().path,
                       source.resolvingSymlinksInPath().path)
    }

    func testADanglingLinkOfOursIsRepaired() throws {
        let bin = try binFolder()
        let gone = tmp.appendingPathComponent("Moved.app/Contents/MacOS/JamfReports")
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: gone)

        XCTAssertEqual(install(CLIInstaller.linkName, into: bin), .installed(path: dest.path))
    }

    func testADanglingLinkToAnotherExecutableIsLeftAlone() throws {
        let bin = try binFolder()
        let gone = tmp.appendingPathComponent("Moved.app/Contents/MacOS/other-tool")
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: gone)

        guard case .leftAlone = install(CLIInstaller.linkName, into: bin) else {
            return XCTFail("a dangling link that is not ours must stay")
        }
        XCTAssertEqual(try target(of: dest), gone.path)
    }

    /// The manual command is `sudo`: it is offered only where the name is free or already ours.
    func testNoManualCommandIsOfferedOverAnotherToolsLink() throws {
        let appSource = URL(fileURLWithPath:
            "/Applications/JamfReportsL1-\(UUID().uuidString).app/Contents/MacOS/JamfReports")
        let bin = try binFolder()
        let other = try makeBundle(
            "Other.app", identifier: "com.example.other", executable: "other")
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: other)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bin.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: bin.path)
        }

        guard case .leftAlone = install(CLIInstaller.linkName, into: bin, source: appSource) else {
            return XCTFail("no sudo command may be offered over another tool's link")
        }
        let free = try binFolder("bin-free")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: free.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: free.path)
        }
        guard case let .manual(command) = install(
            CLIInstaller.linkName, into: free, source: appSource)
        else { return XCTFail("a free name in a folder the app cannot write gets the command") }
        XCTAssertTrue(command.contains("ln -sn "), command)
    }

    func testTheRootCommandReplacesOnlyOurOwnLink() throws {
        let appSource = URL(fileURLWithPath:
            "/Applications/JamfReportsL1-\(UUID().uuidString).app/Contents/MacOS/JamfReports")
        let bin = try binFolder()
        try plant(bin.appendingPathComponent(CLIInstaller.linkName), pointingAt: URL(
            fileURLWithPath: "/Applications/Gone-\(UUID().uuidString).app"
                + "/Contents/MacOS/JamfReports"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bin.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: bin.path)
        }
        guard case let .manual(command) = install(
            CLIInstaller.linkName, into: bin, source: appSource)
        else { return XCTFail("our own link in a folder the app cannot write gets the command") }
        XCTAssertTrue(command.contains("ln -sfn "), command)
    }

    /// Our link is removed, then creating fails: the name is free, so the command may not force.
    func testAFailedCreateOffersNoForcedCommand() throws {
        final class NoLinks: FileManager, @unchecked Sendable {
            override func createSymbolicLink(at url: URL, withDestinationURL dest: URL) throws {
                throw CocoaError(.fileWriteFileExists)
            }
        }
        let appSource = URL(fileURLWithPath:
            "/Applications/JamfReportsL1-\(UUID().uuidString).app/Contents/MacOS/JamfReports")
        let bin = try binFolder()
        try plant(bin.appendingPathComponent(CLIInstaller.linkName), pointingAt: URL(
            fileURLWithPath: "/Applications/Gone-\(UUID().uuidString).app"
                + "/Contents/MacOS/JamfReports"))
        let outcome = CLIInstaller.install(
            ownBundleIdentifier: Self.ourIdentifier, source: appSource, targetDir: bin,
            fileManager: NoLinks())
        guard case let .manual(command) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(command.contains("ln -sn "), command)
    }

    /// Ownership is for a file in the bundle's `Contents/MacOS`, not for the bundle or the rest.
    func testALinkElsewhereInOurBundleIsNotOurs() throws {
        let exe = try makeBundle("Ours.app", identifier: Self.ourIdentifier)
        let contents = exe.deletingLastPathComponent().deletingLastPathComponent()
        let resource = contents.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: resource)
        for target in [contents.deletingLastPathComponent(), resource] {
            XCTAssertFalse(CLIInstaller.isOurs(
                target: target, executableName: "JamfReports",
                bundleIdentifier: Self.ourIdentifier), target.path)
        }
        XCTAssertTrue(CLIInstaller.isOurs(
            target: exe, executableName: "JamfReports", bundleIdentifier: Self.ourIdentifier))
    }

    func testTheSecondNameInstallsBesideTheFirst() throws {
        let bin = try binFolder()
        XCTAssertEqual(install(CLIInstaller.linkName, into: bin),
                       .installed(path: bin.appendingPathComponent(CLIInstaller.linkName).path))
        XCTAssertEqual(install("othertool", into: bin),
                       .installed(path: bin.appendingPathComponent("othertool").path))
    }

    // MARK: - A same-named tool earlier on PATH

    private func plantTool(_ name: String, in dir: URL) throws -> String {
        let file = dir.appendingPathComponent(name)
        try Data("#!/bin/sh\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file.path
    }

    func testAToolEarlierOnThePathIsReported() throws {
        let first = try binFolder("first"), second = try binFolder("second")
        let other = try plantTool("jamf-reports", in: first)
        let found = CLIInstaller.shadowingTool(
            named: "jamf-reports", installedIn: second, searchPath: "\(first.path):\(second.path)")
        XCTAssertEqual(found, other)
    }

    func testNothingIsReportedWhenOursComesFirstOrNothingElseExists() throws {
        let first = try binFolder("first"), second = try binFolder("second")
        _ = try plantTool("jamf-reports", in: second)
        XCTAssertNil(CLIInstaller.shadowingTool(
            named: "jamf-reports", installedIn: second, searchPath: "\(first.path):\(second.path)"))
        _ = try plantTool("jamf-reports", in: first)
        XCTAssertNil(CLIInstaller.shadowingTool(
            named: "jamf-reports", installedIn: first, searchPath: "\(first.path):\(second.path)"))
    }

    func testAnEarlierFolderWithoutAnExecutableOfThatNameIsSkipped() throws {
        let first = try binFolder("first"), second = try binFolder("second")
        // Not executable.
        try Data("x".utf8).write(to: first.appendingPathComponent("jamf-reports"))
        XCTAssertNil(CLIInstaller.shadowingTool(
            named: "jamf-reports", installedIn: second, searchPath: "\(first.path):\(second.path)"))
    }

    func testTheSystemSearchPathReadsThePathsFileThenTheDropInsInNameOrder() throws {
        let etc = try binFolder("etc")
        try Data("/usr/local/bin\n/usr/bin\n\n".utf8).write(to: etc.appendingPathComponent("paths"))
        let dropIns = etc.appendingPathComponent("paths.d", isDirectory: true)
        try FileManager.default.createDirectory(at: dropIns, withIntermediateDirectories: true)
        try Data("/opt/b\r\n/opt/c\r\n".utf8).write(to: dropIns.appendingPathComponent("20-b"))
        try Data("/opt/a\n".utf8).write(to: dropIns.appendingPathComponent("10-a"))
        XCTAssertEqual(CLIInstaller.systemSearchPath(etc: etc.path),
                       "/usr/local/bin:/usr/bin:/opt/a:/opt/b:/opt/c")
    }

    func testAnInfoPlistOverTheReadLimitDoesNotMakeALinkOurs() throws {
        let exe = try makeBundle("Big.app", identifier: "com.tonyyo.jamfreports")
        let plist: NSDictionary = [
            "CFBundleIdentifier": "com.tonyyo.jamfreports",
            "Pad": String(repeating: "x", count: 2 << 20),
        ]
        try plist.write(to: exe.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Info.plist"))
        XCTAssertFalse(CLIInstaller.isOurs(
            target: exe, executableName: "JamfReports",
            bundleIdentifier: "com.tonyyo.jamfreports"))
    }

    // MARK: - relaunchPath

    private func makeApp() throws -> (link: String, real: String) {
        let macOS = tmp.appendingPathComponent("JamfReports.app/Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let exe = macOS.appendingPathComponent("JamfReports")
        try Data().write(to: exe)
        let link = tmp.appendingPathComponent(CLIInstaller.linkName)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: exe)
        let real = try XCTUnwrap(realpath(exe.path, nil))
        defer { free(real) }
        return (link.path, String(cString: real))
    }

    func testRelaunchesThroughLinkIntoAppBundle() throws {
        let app = try makeApp()
        XCTAssertEqual(
            CLIInstaller.relaunchPath(bundleIdentifier: nil, executablePath: app.link), app.real)
    }

    func testNoRelaunchWhenBundleIdentifierIsKnown() throws {
        let app = try makeApp()
        XCTAssertNil(CLIInstaller.relaunchPath(
            bundleIdentifier: "com.tonyyo.jamfreports", executablePath: app.link))
    }

    func testNoRelaunchForTheRealExecutable() throws {
        let app = try makeApp()
        XCTAssertNil(CLIInstaller.relaunchPath(bundleIdentifier: nil, executablePath: app.real))
    }

    func testNoRelaunchForLinkOutsideAnApp() throws {
        // `swift run`: .build/debug is a link to the arch folder, with no bundle around it.
        let link = tmp.appendingPathComponent("debug-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertNil(CLIInstaller.relaunchPath(bundleIdentifier: nil, executablePath: link.path))
    }

    func testNoRelaunchForDanglingLink() throws {
        let link = tmp.appendingPathComponent("moved")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: tmp.appendingPathComponent("Gone.app/Contents/MacOS/X"))
        XCTAssertNil(CLIInstaller.relaunchPath(bundleIdentifier: nil, executablePath: link.path))
        XCTAssertNil(CLIInstaller.relaunchPath(bundleIdentifier: nil, executablePath: nil))
    }
}
