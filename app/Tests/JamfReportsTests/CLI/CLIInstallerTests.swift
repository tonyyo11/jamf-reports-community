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
        XCTAssertNil(CLIInstaller.sharedLinkRefusal(source: URL(
            fileURLWithPath: "/Applications/JamfReports.app/Contents/MacOS/JamfReports")))
        XCTAssertNotNil(CLIInstaller.sharedLinkRefusal(source: URL(
            fileURLWithPath: "/Users/someone/Downloads/Junco.app/Contents/MacOS/JamfReports")))
        // An account's own Applications folder is not the shared one.
        XCTAssertNotNil(CLIInstaller.sharedLinkRefusal(source: URL(
            fileURLWithPath: "/Users/someone/Applications/Junco.app/Contents/MacOS/JamfReports")))
    }

    func testNeverClobbersARealFile() throws {
        let binDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        // A real file sitting where the symlink would go must not be removed.
        let dest = binDir.appendingPathComponent(CLIInstaller.linkName)
        try Data("real file".utf8).write(to: dest)

        let outcome = CLIInstaller.install(source: source, targetDir: binDir)
        guard case let .failed(reason) = outcome else {
            return XCTFail("expected .failed, got \(outcome)")
        }
        XCTAssertTrue(reason.contains("not a symlink"), reason)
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

    /// The command that replaces a link is run some time after it is shown, so it is run here,
    /// with a `sudo` that only passes through, against temp folders.
    func testTheCommandToReplaceRunsOnlyWhileTheLinkReadsTheSame() throws {
        let tools = try binFolder("tools")
        let sudo = tools.appendingPathComponent("sudo")
        try Data("#!/bin/sh\necho \"$1\" >> \"$0.log\"\nexec \"$@\"\n".utf8).write(to: sudo)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sudo.path)
        let bin = try binFolder("o'b $(id) bin")
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        let judged = "/tmp/old `id` o'k/JamfReports"
        let command = CLIInstaller.manualCommand(
            source: source, targetDir: bin, replacing: judged)

        func asked() throws -> [String] {
            try String(contentsOfFile: sudo.path + ".log", encoding: .utf8)
                .split(separator: "\n").map(String.init)
        }
        func runCommand() throws -> (status: Int32, said: String) {
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
            shell.arguments = ["-f", "-c", command]
            // No /usr/bin: the real sudo is then never found, stub or not.
            shell.environment = ["PATH": "\(tools.path):/bin"]
            let errors = Pipe()
            shell.standardError = errors
            try shell.run()
            shell.waitUntilExit()
            let said = errors.fileHandleForReading.readDataToEndOfFile()
            return (shell.terminationStatus, String(decoding: said, as: UTF8.self))
        }

        try FileManager.default.createSymbolicLink(
            atPath: dest.path, withDestinationPath: "/usr/bin/true")
        let refused = try runCommand()
        XCTAssertNotEqual(refused.status, 0)
        XCTAssertTrue(refused.said.contains("Not replaced"), refused.said)
        XCTAssertEqual(try target(of: dest), "/usr/bin/true")
        XCTAssertEqual(try asked(), ["mkdir"])

        try FileManager.default.removeItem(at: dest)
        try FileManager.default.createSymbolicLink(
            atPath: dest.path, withDestinationPath: judged)
        XCTAssertEqual(try runCommand().status, 0)
        XCTAssertEqual(try target(of: dest), source.path)
        XCTAssertEqual(try asked(), ["mkdir", "mkdir", "ln"])
    }

    /// The card's install reads folders on disk, so it is off the main actor, one at a time.
    func testTheCardInstallsOffTheMainActorOneAtATime() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let code = try String(contentsOf: app.appendingPathComponent(
            "Sources/JamfReports/Views/SettingsView.swift"), encoding: .utf8)
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("//") }.joined(separator: "\n")
        for lines in [
            "installCommandLineTool()\n}\n.disabled(isInstallingCLI)",
            "guard !isInstallingCLI else { return }\nisInstallingCLI = true",
            "(cliInstallMessage, cliInstallCommand) = (nil, nil)\nTask {",
            """
            let report = await Task.detached {
            CLIInstaller.report(CLIInstaller.installCommands())
            }.value
            cliInstallMessage = report.message
            cliInstallCommand = report.command
            isInstallingCLI = false
            """,
        ] {
            XCTAssertTrue(code.contains(lines), lines)
        }
    }

    // MARK: - Both names

    private func result(
        _ name: String, _ outcome: CLIInstaller.Outcome, shadow: String? = nil,
        fileAtName: Bool = false
    ) -> CLIInstaller.LinkResult {
        CLIInstaller.LinkResult(
            name: name, outcome: outcome, shadow: shadow, fileAtName: fileAtName)
    }

    private func count(_ part: String, in text: String) -> Int {
        text.components(separatedBy: part).count - 1
    }

    private func both(into bin: URL, shared: URL? = nil) -> [CLIInstaller.LinkResult] {
        CLIInstaller.installCommands(
            source: source, targetDir: bin,
            sharedDir: shared ?? tmp.appendingPathComponent("shared", isDirectory: true),
            searchPath: bin.path)
    }

    private let copied = "Commands copied from this app begin with junco"

    func testTheButtonMakesBothNamesTheNewOneFirst() throws {
        let bin = try binFolder()

        let results = both(into: bin)

        XCTAssertEqual(results.map(\.name), ["junco", "jamf-reports"])
        for name in ["junco", "jamf-reports"] {
            XCTAssertEqual(
                try target(of: bin.appendingPathComponent(name)),
                source.resolvingSymlinksInPath().path, name)
        }
    }

    func testEachNameIsTakenWhileTheOtherIsFree() throws {
        for (taken, free) in [("junco", "jamf-reports"), ("jamf-reports", "junco")] {
            let bin = try binFolder("bin-\(taken)")
            try plant(
                bin.appendingPathComponent(taken), pointingAt: URL(fileURLWithPath: "/bin/ls"))

            let results = both(into: bin)

            XCTAssertEqual(
                results.first { $0.name == taken }?.outcome,
                .leftAlone(path: bin.appendingPathComponent(taken).path, pointsTo: "/bin/ls"))
            XCTAssertEqual(
                results.first { $0.name == free }?.outcome,
                .installed(path: bin.appendingPathComponent(free).path))
            XCTAssertEqual(try target(of: bin.appendingPathComponent(taken)), "/bin/ls")
        }
    }

    func testAFileAtTheNameIsMarkedAndALinkIsNot() throws {
        let bin = try binFolder()
        try Data("mine".utf8).write(to: bin.appendingPathComponent("junco"))

        let results = both(into: bin)

        XCTAssertEqual(results.map(\.fileAtName), [true, false])
    }

    func testACopyOutsideApplicationsIsRefusedInOneSentence() throws {
        let shared = try binFolder("shared")

        let report = CLIInstaller.report(both(into: shared, shared: shared))

        XCTAssertEqual(count("/Applications", in: report.message), 1, report.message)
        XCTAssertNil(report.command)
    }

    func testASuccessIsSaidOnceAndNamesTheFirstNameThatWorked() {
        let junco = "/usr/local/bin/junco", old = "/usr/local/bin/jamf-reports"
        let fresh = CLIInstaller.report([
            result("junco", .installed(path: junco)),
            result("jamf-reports", .installed(path: old)),
        ])
        XCTAssertEqual(
            fresh.message,
            "Installed — open a new Terminal and run `junco --help`. (\(junco))")
        XCTAssertNil(fresh.command)

        let upgraded = CLIInstaller.report([
            result("junco", .alreadyInstalled(path: junco)),
            result("jamf-reports", .installed(path: old)),
        ])
        XCTAssertEqual(upgraded.message, fresh.message)

        let again = CLIInstaller.report([
            result("junco", .alreadyInstalled(path: junco)),
            result("jamf-reports", .alreadyInstalled(path: old)),
        ])
        XCTAssertEqual(again.message, "Already installed at \(junco).")
    }

    func testOneNameLeftAloneIsSaidBesideTheOtherSuccess() {
        let junco = "/usr/local/bin/junco", old = "/usr/local/bin/jamf-reports"
        let oldTaken = CLIInstaller.report([
            result("junco", .installed(path: junco)),
            result("jamf-reports", .leftAlone(path: old, pointsTo: "/opt/other")),
        ])
        XCTAssertTrue(oldTaken.message.contains("run `junco --help`"), oldTaken.message)
        XCTAssertTrue(oldTaken.message.contains("\(old) already points to /opt/other"))
        XCTAssertFalse(oldTaken.message.contains(copied), oldTaken.message)

        let juncoTaken = CLIInstaller.report([
            result("junco", .leftAlone(path: junco, pointsTo: "/opt/other")),
            result("jamf-reports", .installed(path: old)),
        ])
        XCTAssertTrue(
            juncoTaken.message.contains("run `jamf-reports --help`"), juncoTaken.message)
        XCTAssertTrue(juncoTaken.message.contains("\(junco) already points to /opt/other"))
        XCTAssertTrue(juncoTaken.message.contains(copied), juncoTaken.message)
    }

    func testAnInstalledNameBesideOneByHandOffersThatCommand() {
        let report = CLIInstaller.report([
            result("junco", .alreadyInstalled(path: "/usr/local/bin/junco")),
            result("jamf-reports", .manual(command: "sudo two")),
        ])

        XCTAssertTrue(
            report.message.hasPrefix("Already installed at /usr/local/bin/junco."), report.message)
        XCTAssertTrue(report.message.contains("The app can't write"), report.message)
        XCTAssertEqual(report.command, "sudo two")
    }

    func testBothByHandAreOneLineNewNameFirstAndOneSentence() {
        let report = CLIInstaller.report([
            result("junco", .manual(command: "sudo one")),
            result("jamf-reports", .manual(command: "sudo two")),
        ])

        XCTAssertEqual(report.command, "sudo one; sudo two")
        XCTAssertEqual(count("The app can't write", in: report.message), 1, report.message)
        XCTAssertFalse(report.message.contains("Installed"), report.message)
    }

    func testANameLeftAloneGetsNoCommandAndIsNamed() {
        let report = CLIInstaller.report([
            result("junco", .leftAlone(path: "/usr/local/bin/junco", pointsTo: "/opt/other")),
            result("jamf-reports", .manual(command: "sudo two")),
        ])

        XCTAssertEqual(report.command, "sudo two")
        XCTAssertTrue(report.message.contains("/usr/local/bin/junco already points to"))
        XCTAssertTrue(report.message.contains(copied), report.message)
    }

    func testTheSameFailureIsSaidOnceAndNeverAsSuccess() {
        let report = CLIInstaller.report([
            result("junco", .failed(reason: "no room")),
            result("jamf-reports", .failed(reason: "no room")),
        ])
        XCTAssertEqual(report.message, "Couldn't install: no room")

        let one = CLIInstaller.report([
            result("junco", .failed(reason: "no room")),
            result("jamf-reports", .installed(path: "/usr/local/bin/jamf-reports")),
        ])
        XCTAssertTrue(one.message.contains("Couldn't install: no room"), one.message)
        XCTAssertFalse(one.message.contains("that other tool"), one.message)
    }

    func testAJuncoThatFailsBesideTheOtherNameIsSaidForEach() {
        let old = "/usr/local/bin/jamf-reports", why = "could not create /usr/local/bin/junco: no"
        let worked: [CLIInstaller.Outcome] = [
            .installed(path: old), .alreadyInstalled(path: old),
        ]
        for outcome in worked {
            let message = CLIInstaller.report([
                result("junco", .failed(reason: why)), result("jamf-reports", outcome),
            ]).message
            XCTAssertTrue(message.contains("jamf-reports"), message)
            XCTAssertTrue(message.contains("Couldn't install: \(why)"), message)
            XCTAssertTrue(message.contains("\(copied), which was not installed."), message)
        }

        let neither = CLIInstaller.report([
            result("junco", .failed(reason: why)),
            result("jamf-reports", .failed(reason: "no room")),
        ]).message
        XCTAssertFalse(neither.contains(copied), neither)

        let oldFailed = CLIInstaller.report([
            result("junco", .installed(path: "/usr/local/bin/junco")),
            result("jamf-reports", .failed(reason: "no room")),
        ]).message
        XCTAssertFalse(oldFailed.contains(copied), oldFailed)
    }

    func testTheHintNeverNamesACommandAnotherToolAnswers() {
        let junco = "/usr/local/bin/junco", old = "/usr/local/bin/jamf-reports"
        func message(juncoShadow: String?, oldShadow: String?, already: Bool = false) -> String {
            CLIInstaller.report([
                result(
                    "junco",
                    already ? .alreadyInstalled(path: junco) : .installed(path: junco),
                    shadow: juncoShadow),
                result("jamf-reports", .installed(path: old), shadow: oldShadow),
            ]).message
        }
        for already in [false, true] {
            let shadowed = message(
                juncoShadow: "/opt/x/junco", oldShadow: nil, already: already)
            XCTAssertTrue(shadowed.contains("run `jamf-reports --help`. (\(old))"), shadowed)
            XCTAssertFalse(shadowed.contains("run `junco --help`"), shadowed)
        }
        let both = message(juncoShadow: "/opt/x/junco", oldShadow: "/opt/x/jamf-reports")
        XCTAssertTrue(both.contains("run `\(junco) --help`"), both)
        XCTAssertFalse(both.contains("run `junco --help`"), both)
        XCTAssertFalse(both.contains("run `jamf-reports --help`"), both)

        let oldOnly = message(juncoShadow: nil, oldShadow: "/opt/x/jamf-reports")
        XCTAssertTrue(oldOnly.contains("run `junco --help`. (\(junco))"), oldOnly)
    }

    func testAnEarlierToolIsNamedForItsOwnName() {
        let junco = "/usr/local/bin/junco", old = "/usr/local/bin/jamf-reports"
        let ahead = CLIInstaller.report([
            result("junco", .installed(path: junco), shadow: "/opt/x/junco"),
            result("jamf-reports", .installed(path: old)),
        ])
        XCTAssertTrue(ahead.message.contains("Another junco is at /opt/x/junco."), ahead.message)
        XCTAssertTrue(ahead.message.contains(copied), ahead.message)

        let oldOnly = CLIInstaller.report([
            result("junco", .installed(path: junco)),
            result("jamf-reports", .installed(path: old), shadow: "/opt/x/jamf-reports"),
        ])
        XCTAssertTrue(
            oldOnly.message.contains("Another jamf-reports is at /opt/x/jamf-reports."),
            oldOnly.message)
        XCTAssertFalse(oldOnly.message.contains(copied), oldOnly.message)

        let aFile = CLIInstaller.report([
            result("junco", .failed(reason: "exists"), fileAtName: true),
            result("jamf-reports", .installed(path: old)),
        ])
        XCTAssertTrue(aFile.message.contains(copied), aFile.message)
    }

    func testTheButtonLooksForAnEarlierToolUnderEachName() throws {
        let first = try binFolder("first"), bin = try binFolder()
        let tool = try plantTool("junco", in: first)

        let results = CLIInstaller.installCommands(
            source: source, targetDir: bin,
            sharedDir: tmp.appendingPathComponent("shared", isDirectory: true),
            searchPath: "\(first.path):\(bin.path)")

        XCTAssertEqual(results.map(\.shadow), [tool, nil])
    }

    /// The line is pasted some time after it is shown: it is run here with a `sudo` that only
    /// passes through. Each name keeps its own guard, and the second runs when the first fails.
    func testTheOneLineForBothNamesRunsEachCommandByItself() throws {
        let tools = try binFolder("tools")
        let sudo = tools.appendingPathComponent("sudo")
        try Data("#!/bin/sh\nexec \"$@\"\n".utf8).write(to: sudo)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sudo.path)
        let appSource = URL(fileURLWithPath:
            "/Applications/JamfReportsL1-\(UUID().uuidString).app/Contents/MacOS/JamfReports")
        let old = "/Applications/Gone-\(UUID().uuidString).app/Contents/MacOS/JamfReports"
        let bin = try binFolder()
        let junco = bin.appendingPathComponent("junco")
        let former = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(former, pointingAt: URL(fileURLWithPath: old))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bin.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: bin.path)
        }
        let line = try XCTUnwrap(CLIInstaller.report(CLIInstaller.installCommands(
            source: appSource, targetDir: bin,
            sharedDir: tmp.appendingPathComponent("shared", isDirectory: true),
            searchPath: bin.path)).command)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        XCTAssertFalse(line.contains("\n"), line)

        func runLine() throws {
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
            shell.arguments = ["-f", "-c", line]
            // No /usr/bin: the real sudo is then never found, stub or not.
            shell.environment = ["PATH": "\(tools.path):/bin"]
            shell.standardError = Pipe()
            try shell.run()
            shell.waitUntilExit()
        }

        try runLine()
        XCTAssertEqual(try target(of: junco), appSource.path)
        XCTAssertEqual(try target(of: former), appSource.path)

        try FileManager.default.removeItem(at: junco)
        try Data("mine".utf8).write(to: junco)
        try FileManager.default.removeItem(at: former)
        try FileManager.default.createSymbolicLink(
            atPath: former.path, withDestinationPath: old)
        try runLine()
        XCTAssertEqual(try String(contentsOf: junco, encoding: .utf8), "mine")
        XCTAssertEqual(try target(of: former), appSource.path, "the second still ran")
    }

    func testTheSentenceThatGivesTheCommandIsTheLastOne() {
        let report = CLIInstaller.report([
            result("junco", .manual(command: "sudo one"), shadow: "/opt/x/junco"),
            result("jamf-reports", .manual(command: "sudo two")),
        ])

        XCTAssertTrue(report.message.hasSuffix("finish installing:"), report.message)
    }

    // MARK: - Whose link is it

    private static let ourIdentifier = "com.tonyyo.jamfreports"

    /// The upgrade leaves a link at the old app name, so a command link that still names it
    /// reaches this app today and stops when that link goes: it is written again.
    func testALinkThroughTheOldAppNameIsWrittenAgain() throws {
        let app = try makeBundle("Junco.app", identifier: Self.ourIdentifier)
        let oldApp = tmp.appendingPathComponent("JamfReports.app")
        try FileManager.default.createSymbolicLink(
            atPath: oldApp.path, withDestinationPath: "Junco.app")
        let bin = try binFolder()
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: oldApp.appendingPathComponent("Contents/MacOS/JamfReports"))

        XCTAssertEqual(
            install(CLIInstaller.linkName, into: bin, source: app), .installed(path: dest.path))
        XCTAssertEqual(try target(of: dest), app.resolvingSymlinksInPath().path)
    }

    /// An administrator's own link in between is written again too: only the running app's own
    /// path counts as installed.
    func testALinkThroughAnotherLinkIsWrittenAgain() throws {
        let app = try makeBundle("Junco.app", identifier: Self.ourIdentifier)
        let hop = tmp.appendingPathComponent("jr")
        try FileManager.default.createSymbolicLink(at: hop, withDestinationURL: app)
        let bin = try binFolder()
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: hop)

        XCTAssertEqual(
            install(CLIInstaller.linkName, into: bin, source: app), .installed(path: dest.path))
        XCTAssertEqual(try target(of: dest), app.resolvingSymlinksInPath().path)
    }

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
            // Named as our executable is: only the identifier and the file being there tell.
            let other = try makeBundle("Other-\(name).app", identifier: "com.example.other")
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

    /// A link made before 3.0 names the old program file. With that app gone it is still ours,
    /// although the running program is `Junco` now.
    func testADanglingLinkToTheFormerProgramNameIsRepaired() throws {
        let program = try makeBundle(
            "Junco.app", identifier: Self.ourIdentifier, executable: "Junco")
        let bin = try binFolder()
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: tmp.appendingPathComponent(
            "Moved.app/Contents/MacOS/JamfReports"))

        XCTAssertEqual(
            install(CLIInstaller.linkName, into: bin, source: program),
            .installed(path: dest.path))
        XCTAssertEqual(try target(of: dest), program.resolvingSymlinksInPath().path)
    }

    /// The link inside the bundle stays for old paths; a command link that names it is not
    /// "already installed" and moves to the program.
    func testALinkNamingTheInBundleLinkIsWrittenAgain() throws {
        let program = try makeBundle(
            "Junco.app", identifier: Self.ourIdentifier, executable: "Junco")
        let former = program.deletingLastPathComponent().appendingPathComponent("JamfReports")
        try FileManager.default.createSymbolicLink(
            atPath: former.path, withDestinationPath: "Junco")
        let bin = try binFolder()
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: former)

        XCTAssertEqual(
            install(CLIInstaller.linkName, into: bin, source: program),
            .installed(path: dest.path))
        XCTAssertEqual(try target(of: dest), program.resolvingSymlinksInPath().path)
    }

    /// Whose link it is, over every shape of target, asked by 2.x's program name and by 3.0's:
    /// the answers differ only for a gone program of the new name.
    func testTheRenameChangesOnlyWhoseAGoneNewNameIs() throws {
        let present = try ["Ours.app": Self.ourIdentifier, "Other.app": "com.example.other"]
            .map { name, identifier in
                try makeBundle(name, identifier: identifier, executable: "Junco")
                    .deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent()
            }
        let inside = [
            "Contents/MacOS/Junco", "Contents/MacOS/JamfReports", "Contents/MacOS/other-tool",
        ]
        // A bundle that says who it is settles it; a gone one only by the program's name.
        let byTheOldName = [
            "Ours.app": inside, "Other.app": [], "Gone.app": ["Contents/MacOS/JamfReports"],
        ]
        for app in present + [tmp.appendingPathComponent("Gone.app")] {
            let name = app.lastPathComponent
            for path in inside + ["Contents/Resources/JamfReports"] {
                let target = app.appendingPathComponent(path)
                let was = try XCTUnwrap(byTheOldName[name]).contains(path)
                XCTAssertEqual(
                    CLIInstaller.isOurs(
                        target: target, executableName: "JamfReports",
                        bundleIdentifier: Self.ourIdentifier),
                    was, "\(name)/\(path) by the old name")
                XCTAssertEqual(
                    CLIInstaller.isOurs(
                        target: target, executableName: "Junco",
                        bundleIdentifier: Self.ourIdentifier),
                    was || (name == "Gone.app" && path == "Contents/MacOS/Junco"),
                    "\(name)/\(path) by the new name")
            }
        }
    }

    /// A bundle that says it is another app settles it, even with its executable gone.
    func testALinkIntoAnotherAppWhoseFileIsGoneIsLeftAlone() throws {
        let bin = try binFolder()
        let other = try makeBundle("Other.app", identifier: "com.example.other")
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: other)
        try FileManager.default.removeItem(at: other)

        guard case .leftAlone = install(CLIInstaller.linkName, into: bin) else {
            return XCTFail("another app's link must stay")
        }
        XCTAssertEqual(try target(of: dest), other.path)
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
        guard case let .manual(command) = install("othertool", into: free, source: appSource)
        else { return XCTFail("a free name in a folder the app cannot write gets the command") }
        XCTAssertTrue(command.contains("ln -sn "), command)
        XCTAssertTrue(command.hasSuffix("/othertool'"), command)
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
        let link = try target(of: bin.appendingPathComponent(CLIInstaller.linkName))
        XCTAssertEqual(command, CLIInstaller.manualCommand(
            source: appSource, targetDir: bin, replacing: link))
        XCTAssertTrue(command.contains("ln -sfn "), command)

        // A relative link is compared as `readlink` prints it, not resolved.
        let other = try binFolder("relative")
        let relative = "../Gone-\(UUID().uuidString).app/Contents/MacOS/JamfReports"
        try FileManager.default.createSymbolicLink(
            atPath: other.appendingPathComponent(CLIInstaller.linkName).path,
            withDestinationPath: relative)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: other.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: other.path)
        }
        guard case let .manual(again) = install(
            CLIInstaller.linkName, into: other, source: appSource)
        else { return XCTFail("our own relative link gets the command") }
        XCTAssertEqual(again, CLIInstaller.manualCommand(
            source: appSource, targetDir: other, replacing: relative))
    }

    /// What is pasted must read as it runs, so such a link gets no command.
    func testALinkTextThatDoesNotShowAsWrittenGetsNoCommand() throws {
        let appSource = URL(fileURLWithPath:
            "/Applications/JamfReportsL1-\(UUID().uuidString).app/Contents/MacOS/JamfReports")
        for (index, hidden) in ["\u{15}", "\n", "\u{202E}", "\u{2028}"].enumerated() {
            let bin = try binFolder("bin\(index)")
            let dest = bin.appendingPathComponent(CLIInstaller.linkName)
            let text = "/Applications/Gone-\(UUID().uuidString)\(hidden).app"
                + "/Contents/MacOS/JamfReports"
            try FileManager.default.createSymbolicLink(
                atPath: dest.path, withDestinationPath: text)
            // Ours, so what is refused is the command and not the link.
            XCTAssertTrue(CLIInstaller.isOurs(
                target: URL(fileURLWithPath: text), executableName: "JamfReports",
                bundleIdentifier: Self.ourIdentifier), "\(index)")
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o555], ofItemAtPath: bin.path)
            addTeardownBlock {
                try? FileManager.default.setAttributes(
                    [.posixPermissions: 0o755], ofItemAtPath: bin.path)
            }
            XCTAssertEqual(
                install(CLIInstaller.linkName, into: bin, source: appSource),
                .leftAlone(path: dest.path, pointsTo: text), "\(index)")
        }
    }

    /// A folder the app can write is not one to `sudo` into: the card says what went wrong.
    func testAFailedCreateIsReportedWithTheReason() throws {
        final class NoLinks: FileManager {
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
        guard case let .failed(reason) = outcome else { return XCTFail("\(outcome)") }
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        XCTAssertTrue(reason.hasPrefix("could not create \(dest.path): "), reason)
    }

    /// Ownership is for a file in the bundle's `Contents/MacOS`, not for the bundle or the rest.
    func testALinkElsewhereInOurBundleIsNotOurs() throws {
        let exe = try makeBundle("Ours.app", identifier: Self.ourIdentifier)
        let contents = exe.deletingLastPathComponent().deletingLastPathComponent()
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let resource = resources.appendingPathComponent("notes.txt")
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
        for name in [CLIInstaller.linkName, "othertool"] {
            let link = try target(of: bin.appendingPathComponent(name))
            XCTAssertEqual(URL(fileURLWithPath: link).resolvingSymlinksInPath().path,
                           source.resolvingSymlinksInPath().path, name)
        }
    }

    func testADanglingLinkOutsideABundleIsLeftAloneWhateverItsName() throws {
        let bin = try binFolder()
        let gone = tmp.appendingPathComponent("nowhere/JamfReports")
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: gone)

        guard case .leftAlone = install(CLIInstaller.linkName, into: bin) else {
            return XCTFail("only a link into a bundle can be ours")
        }
        XCTAssertEqual(try target(of: dest), gone.path)
    }

    func testARelativeLinkToAnotherCopyIsRepointed() throws {
        let bin = try binFolder()
        _ = try makeBundle("Older.app", identifier: Self.ourIdentifier)
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try FileManager.default.createSymbolicLink(
            atPath: dest.path, withDestinationPath: "../Older.app/Contents/MacOS/JamfReports")

        XCTAssertEqual(install(CLIInstaller.linkName, into: bin), .installed(path: dest.path))
    }

    func testALinkIntoAFolderThisAccountCannotReadIsLeftAlone() throws {
        let bin = try binFolder()
        let locked = try binFolder("locked")
        let other = try makeBundle("locked/Other.app", identifier: "com.example.other")
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: other)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }

        guard case .leftAlone = install(CLIInstaller.linkName, into: bin) else {
            return XCTFail("a target that cannot be read is not known to be gone")
        }
        XCTAssertEqual(try target(of: dest), other.path)
    }

    func testALinkThatCannotBeRemovedIsReportedWithTheReason() throws {
        let bin = try binFolder()
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        try plant(dest, pointingAt: tmp.appendingPathComponent(
            "Moved.app/Contents/MacOS/JamfReports"))
        XCTAssertEqual(lchflags(dest.path, UInt32(UF_IMMUTABLE)), 0)
        addTeardownBlock { _ = lchflags(dest.path, 0) }

        let outcome = install(CLIInstaller.linkName, into: bin)
        guard case let .failed(reason) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(reason.hasPrefix("could not remove \(dest.path): "), reason)
    }

    /// The link judged ours is looked at again before it is removed.
    func testALinkThatChangedAfterItWasJudgedIsNotRemoved() throws {
        final class Swapped: FileManager {
            var reads = 0
            override func destinationOfSymbolicLink(atPath path: String) throws -> String {
                reads += 1
                return reads == 1
                    ? try super.destinationOfSymbolicLink(atPath: path) : "/somewhere-else"
            }
        }
        let appSource = URL(fileURLWithPath:
            "/Applications/JamfReportsL1-\(UUID().uuidString).app/Contents/MacOS/JamfReports")
        let bin = try binFolder()
        let dest = bin.appendingPathComponent(CLIInstaller.linkName)
        let gone = tmp.appendingPathComponent("Moved.app/Contents/MacOS/JamfReports")
        try plant(dest, pointingAt: gone)

        let outcome = CLIInstaller.install(
            ownBundleIdentifier: Self.ourIdentifier, source: appSource, targetDir: bin,
            fileManager: Swapped())
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try target(of: dest), gone.path)
    }

    // MARK: - The folder every account shares

    private func installShared(_ shared: URL, source: URL) -> CLIInstaller.Outcome {
        CLIInstaller.install(
            ownBundleIdentifier: Self.ourIdentifier, source: source, targetDir: shared,
            sharedDir: shared)
    }

    private func copyInApplications() -> URL {
        URL(fileURLWithPath:
            "/Applications/JamfReportsL1-\(UUID().uuidString).app/Contents/MacOS/JamfReports")
    }

    /// A copy outside /Applications is not linked into the folder every account shares, and an
    /// earlier link to it is not reported as installed.
    func testACopyOutsideApplicationsIsNotLinkedIntoTheSharedFolder() throws {
        let shared = try binFolder("shared")
        let dest = shared.appendingPathComponent(CLIInstaller.linkName)

        guard case let .failed(reason) = installShared(shared, source: source)
        else { return XCTFail("a link was made to a copy outside /Applications") }
        XCTAssertTrue(reason.contains("/Applications"), reason)
        XCTAssertFalse(reason.contains(dest.path), reason)
        XCTAssertNil(try? target(of: dest))

        // Another spelling of the folder is the same folder.
        let alias = tmp.appendingPathComponent("shared-alias")
        try plant(alias, pointingAt: shared)
        let throughAlias = CLIInstaller.install(
            ownBundleIdentifier: Self.ourIdentifier, source: source, targetDir: alias,
            sharedDir: shared)
        guard case .failed = throughAlias else { return XCTFail("\(throughAlias)") }
        XCTAssertNil(try? target(of: dest))

        // And the other way round: the folder every account shares, given by another spelling.
        let aliasedRule = CLIInstaller.install(
            ownBundleIdentifier: Self.ourIdentifier, source: source, targetDir: shared,
            sharedDir: alias)
        guard case .failed = aliasedRule else { return XCTFail("\(aliasedRule)") }
        XCTAssertNil(try? target(of: dest))

        try plant(dest, pointingAt: source)
        guard case let .failed(stillThere) = installShared(shared, source: source)
        else { return XCTFail("a copy outside /Applications was reported as installed") }
        XCTAssertTrue(stillThere.contains(dest.path), stillThere)
        XCTAssertEqual(try target(of: dest), source.path)
    }

    /// An earlier link to another copy of this app outside /Applications is said to run, and one
    /// left by a copy since removed is not.
    func testAnEarlierLinkToAnotherCopyOutsideApplicationsIsSaidToRun() throws {
        let shared = try binFolder("shared")
        let dest = shared.appendingPathComponent(CLIInstaller.linkName)
        let other = try makeBundle("Other.app", identifier: Self.ourIdentifier)
        try plant(dest, pointingAt: other)

        guard case let .failed(reason) = installShared(shared, source: source)
        else { return XCTFail("the link was repointed") }
        XCTAssertTrue(reason.contains(dest.path), reason)
        XCTAssertEqual(try target(of: dest), other.path)

        try FileManager.default.removeItem(at: other)
        guard case let .failed(gone) = installShared(shared, source: source)
        else { return XCTFail("the link was repointed") }
        XCTAssertFalse(gone.contains(dest.path), gone)
    }

    func testTheFolderRuleIsSaidWhateverElseIsAtTheName() throws {
        let shared = try binFolder("shared")
        let dest = shared.appendingPathComponent(CLIInstaller.linkName)
        let another = URL(fileURLWithPath: "/usr/bin/true")
        try plant(dest, pointingAt: another)

        let outcome = installShared(shared, source: source)
        guard case let .failed(reason) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertTrue(reason.contains("/Applications"), reason)
        // Another tool's link is not said to run a copy of this app.
        XCTAssertFalse(reason.contains(dest.path), reason)
        XCTAssertEqual(try target(of: dest), another.path)
    }

    /// Settings installs with the defaults, so the folder the rule guards has to be the one it
    /// writes to. Read from the source: a call with the defaults would name the real folder.
    func testTheDefaultsGuardTheFolderTheyWriteTo() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Services/CLIInstaller.swift")
        let defaults = "targetDir: URL = defaultTargetDir,\n"
            + "        sharedDir: URL = defaultTargetDir,"
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(defaults))
        XCTAssertEqual(CLIInstaller.defaultTargetDir.path, "/usr/local/bin")
    }

    func testALinkIntoApplicationsIsNotRepointedToACopyOutsideIt() throws {
        let shared = try binFolder("shared")
        let dest = shared.appendingPathComponent(CLIInstaller.linkName)
        let installed = copyInApplications()
        try plant(dest, pointingAt: installed)

        guard case .failed = installShared(shared, source: source)
        else { return XCTFail("the link was repointed") }
        XCTAssertEqual(try target(of: dest), installed.path)
    }

    func testACopyInApplicationsIsLinkedIntoTheSharedFolder() throws {
        let shared = try binFolder("shared")

        XCTAssertEqual(
            installShared(shared, source: copyInApplications()),
            .installed(path: shared.appendingPathComponent(CLIInstaller.linkName).path))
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
        // Ours by another spelling of its folder.
        let alias = tmp.appendingPathComponent("alias")
        try plant(alias, pointingAt: second)
        XCTAssertNil(CLIInstaller.shadowingTool(
            named: "jamf-reports", installedIn: second, searchPath: "\(alias.path):\(first.path)"))
    }

    /// `/etc/paths` lists `/usr/local/bin` first, so only the folders a shell setup puts ahead
    /// of it can run instead of the link.
    func testAToolInAShellSetupFolderIsReportedThoughOursLeadsTheSystemPath() throws {
        let installed = try binFolder("usr-local-bin")
        let etc = try binFolder("etc")
        try Data("\(installed.path)\n/usr/bin\n".utf8)
            .write(to: etc.appendingPathComponent("paths"))
        let home = try binFolder("home")
        for folder in ["home/.local/bin", "home/bin"] {
            let other = try plantTool("jr-shadow-probe", in: try binFolder(folder))
            let found = CLIInstaller.shadowingTool(
                named: "jr-shadow-probe", installedIn: installed,
                searchPath: CLIInstaller.terminalSearchPath(home: home.path, etc: etc.path))
            XCTAssertEqual(found, other, folder)
            try FileManager.default.removeItem(atPath: other)
        }
    }

    func testALinkToTheSameBinaryInAnEarlierFolderIsNotReported() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)
        let first = try binFolder("first"), second = try binFolder("second")
        try plant(first.appendingPathComponent("jamf-reports"), pointingAt: source)
        try plant(second.appendingPathComponent("jamf-reports"), pointingAt: source)
        XCTAssertNil(CLIInstaller.shadowingTool(
            named: "jamf-reports", installedIn: second, searchPath: "\(first.path):\(second.path)"))
    }

    func testTheCardOffersNoCommandOverAnotherLinkAndNamesAnEarlierTool() {
        func one(
            _ outcome: CLIInstaller.Outcome, shadow: String? = nil
        ) -> (message: String, command: String?) {
            CLIInstaller.report([result("jamf-reports", outcome, shadow: shadow)])
        }
        let kept = one(.leftAlone(path: "/usr/local/bin/jamf-reports", pointsTo: "/opt/other"))
        XCTAssertNil(kept.command)
        XCTAssertTrue(kept.message.contains("/opt/other"), kept.message)
        let done = one(
            .installed(path: "/usr/local/bin/jamf-reports"), shadow: "/opt/x/jamf-reports")
        XCTAssertNil(done.command)
        XCTAssertTrue(done.message.contains("/opt/x/jamf-reports"), done.message)
        XCTAssertEqual(one(.manual(command: "sudo x")).command, "sudo x")
        let byHand = one(.manual(command: "sudo x"), shadow: "/opt/x/jamf-reports")
        XCTAssertTrue(byHand.message.contains("/opt/x/jamf-reports"), byHand.message)
    }

    /// The other link's text is shown beside a `sudo` command, so it is shown as plain text.
    func testTheOtherLinksTextIsShownWithoutControlCharacters() {
        let message = CLIInstaller.report([result("jamf-reports", .leftAlone(
            path: "/usr/local/bin/jamf-reports", pointsTo: "/opt/o\u{202E}th\ner"
        ))]).message
        XCTAssertTrue(message.contains("/opt/other"), message)
        XCTAssertFalse(message.contains("\u{202E}"), message)
    }

    /// Terminal runs the first one it finds: what is behind it does not run.
    func testALinkToOursAheadOfAnotherToolHidesIt() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: source.path)
        let first = try binFolder("first"), second = try binFolder("second")
        let installed = try binFolder("installed")
        try plant(first.appendingPathComponent("jamf-reports"), pointingAt: source)
        _ = try plantTool("jamf-reports", in: second)
        try plant(installed.appendingPathComponent("jamf-reports"), pointingAt: source)
        XCTAssertNil(CLIInstaller.shadowingTool(
            named: "jamf-reports", installedIn: installed,
            searchPath: "\(first.path):\(second.path):\(installed.path)"))
    }

    func testAnEarlierFolderWithoutAnExecutableOfThatNameIsSkipped() throws {
        let first = try binFolder("first"), second = try binFolder("second")
        // Not executable, and a folder of the name.
        try Data("x".utf8).write(to: first.appendingPathComponent("jamf-reports"))
        let third = try binFolder("third")
        _ = try binFolder("third/jamf-reports")
        XCTAssertNil(CLIInstaller.shadowingTool(
            named: "jamf-reports", installedIn: second,
            searchPath: "\(first.path):\(third.path):\(second.path)"))
    }

    func testTheSystemSearchPathReadsThePathsFileThenTheDropInsInNameOrder() throws {
        let etc = try binFolder("etc")
        try Data("/usr/local/bin\n/usr/bin\n\n   \n".utf8)
            .write(to: etc.appendingPathComponent("paths"))
        let dropIns = etc.appendingPathComponent("paths.d", isDirectory: true)
        try FileManager.default.createDirectory(at: dropIns, withIntermediateDirectories: true)
        try Data("/opt/b\r\n/opt/c\r\n".utf8).write(to: dropIns.appendingPathComponent("20-b"))
        try Data("/opt/a\n".utf8).write(to: dropIns.appendingPathComponent("10-a"))
        XCTAssertEqual(CLIInstaller.systemSearchPath(etc: etc.path),
                       "/usr/local/bin:/usr/bin:/opt/a:/opt/b:/opt/c")
        // A byte that is not UTF-8 costs its own entry, not the file.
        var bytes = Data("/opt/d\n/opt/".utf8)
        bytes.append(0xFF)
        try bytes.write(to: dropIns.appendingPathComponent("30-c"))
        let read = CLIInstaller.systemSearchPath(etc: etc.path)
        XCTAssertTrue(read.contains(":/opt/c:/opt/d:/opt/"), read)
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
