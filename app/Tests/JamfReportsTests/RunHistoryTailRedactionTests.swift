import XCTest
@testable import JamfReports

/// Run History reads the tail of a log larger than 5 MB and redacts it, and a line is shared from
/// there. A cut that lands inside a key leaves a line no pattern matches (`en=<value>`), so the
/// tail starts at its first whole line.
final class RunHistoryTailRedactionTests: XCTestCase {
    private var root: URL!
    private var xdgBefore: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-run-history-tail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        root = folder
        setenv("JRC_TEST_WORKSPACES_ROOT", folder.path, 1)
        // Redaction seeds from the jamf-cli config: none here, never this Mac's.
        xdgBefore = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"]
        setenv("XDG_CONFIG_HOME", folder.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        if let xdgBefore { setenv("XDG_CONFIG_HOME", xdgBefore, 1) } else {
            unsetenv("XDG_CONFIG_HOME")
        }
        try super.tearDownWithError()
    }

    /// A workspace named like a marker is hidden in the text, not in the `[partial]` marker Run
    /// History and the explainer read.
    func testAWorkspaceNamedLikeAMarkerLeavesTheMarkerInSharedText() {
        let shared = LogRedactor.redactedForSharing(
            "[partial] partial left a source\n[error] error reading partial", profile: "partial")

        XCTAssertTrue(shared.hasPrefix("[partial] "), shared)
        XCTAssertTrue(shared.contains("\n[error] "), shared)
        XCTAssertFalse(shared.contains("] partial left"), shared)
        XCTAssertFalse(shared.contains("reading partial"), shared)
    }

    /// Only a marker at the start of its line is a run's marker.
    func testAPartialMarkerIsReadAtTheStartOfALineOnly() {
        XCTAssertTrue(RunHistoryService.isPartialRun(logTailText: "x\n  [partial] 1 source"))
        XCTAssertFalse(RunHistoryService.isPartialRun(
            logTailText: "[info] the server said [partial] in its message"))
    }

    private func log(_ name: String) throws -> URL {
        let logs = root.appendingPathComponent("tailed/automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs.appendingPathComponent(name)
    }

    /// A workspace linked to another's folder shows that folder's logs, so a share hides what
    /// either of them wrote there.
    func testASharedLogOfALinkedWorkspaceHidesTheOtherWorkspacesIDs() throws {
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try Data("jamf_cli:\n  profile: real\n".utf8)
            .write(to: real.appendingPathComponent("config.yaml"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked"), withDestinationURL: real)

        let own = root.appendingPathComponent("unrelated", isDirectory: true)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)

        XCTAssertEqual(
            Set(LogRedactor.workspacesSharingFolder(with: "linked")), ["linked", "real"])
        for (shown, other) in [("linked", "real"), ("real", "linked")] {
            let shared = LogRedactor.redactedForSharing(
                "[error] Environment 'env-\(other)-0001' not found", profile: shown,
                scopeIDs: { ["env-\($0)-0001"] }, serverHosts: { _ in [] },
                localWorkspaces: { [] }, savedLogins: { _ in [] })

            XCTAssertFalse(shared.contains("env-\(other)-0001"), "\(shown): \(shared)")
            XCTAssertTrue(
                shared.hasPrefix("[error] Environment 'org-") && shared.hasSuffix("' not found"),
                "\(shown): \(shared)")
        }
    }

    /// A moved workspaces root leaves the default one behind: a workspace there that links to
    /// this folder is found too.
    func testAWorkspaceUnderTheOtherRootThatSharesTheFolderIsFound() throws {
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let other = ProfileService.defaultSearchRoot
        XCTAssertNotEqual(other, WorkspaceRootStore.defaultRoot, "tests list no real home folder")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: other) }
        try FileManager.default.createSymbolicLink(
            at: other.appendingPathComponent("stale"), withDestinationURL: real)

        XCTAssertEqual(LogRedactor.workspacesSharingFolder(with: "real"), ["real", "stale"])
    }

    /// A workspace folder that cannot be searched is still a workspace: its name is hidden.
    func testAWorkspaceFolderThatCannotBeSearchedKeepsItsNameHidden() throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let closed = root.appendingPathComponent("closedteam", isDirectory: true)
        try FileManager.default.createDirectory(at: closed, withIntermediateDirectories: true)
        try Data("jamf_cli:\n  profile: closedteam\n".utf8)
            .write(to: closed.appendingPathComponent("config.yaml"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: closed.path)
        }

        let names = LogRedactor.localWorkspaceNameForms()

        XCTAssertTrue(names.contains("closedteam"), "\(names)")
    }

    /// A card is sent with no one to tell, so it leaves the error text out when the names in it
    /// could not all be listed.
    func testAFailureCardKeepsTheErrorBackWhenWorkspacesCannotBeListed() throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let path = try XCTUnwrap(root).path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        }

        let facts = failureFacts(
            detail: .full, profile: "real", mode: .jamfCLIFull,
            errorDescription: "peerteam said no", scopeIDs: { _ in [] })

        let error = try XCTUnwrap(facts.first { $0.label == "Error" }?.value)
        XCTAssertFalse(error.contains("peerteam"), error)
        XCTAssertTrue(error.contains("could not be read"), error)

        // The pass that redacts reports it, and a failure inside it counts outside too.
        let outer = LogRedactor.noticingGaps {
            LogRedactor.noticingGaps { LogRedactor.localWorkspaceNameForms() }.listed
        }
        XCTAssertFalse(outer.value)
        XCTAssertFalse(outer.listed)
    }

    private func listed(_ work: () -> Void) -> Bool {
        LogRedactor.noticingGaps { work() }.listed
    }

    /// The default folder not made yet has no names to hide: a fresh install, or a Mac with no
    /// second workspaces folder, is not told something could not be read.
    func testAWorkspacesFolderThatDoesNotExistIsNoGap() {
        XCTAssertTrue(listed { _ = LogRedactor.localWorkspaceNameForms() }, "no second folder")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: ProfileService.defaultSearchRoot.path))
        setenv("JRC_TEST_WORKSPACES_ROOT", ProfileService.defaultSearchRoot.path, 1)

        XCTAssertTrue(listed { _ = LogRedactor.localWorkspaceNameForms() })
        XCTAssertTrue(listed { _ = LogRedactor.workspacesSharingFolder(with: "real") })
        let facts = failureFacts(
            detail: .full, profile: "real", mode: .jamfCLIFull,
            errorDescription: "peerteam said no", scopeIDs: { _ in [] })
        XCTAssertEqual(facts.first { $0.label == "Error" }?.value, "peerteam said no")
    }

    /// The default folder that is there and cannot be listed may hold workspaces: unlike one not
    /// made yet, it is a gap and the card says so.
    func testADefaultWorkspacesFolderThatCannotBeListedIsAGap() throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let other = ProfileService.defaultSearchRoot
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: other.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: other.path)
            try? FileManager.default.removeItem(at: other)
        }

        XCTAssertFalse(listed { _ = LogRedactor.localWorkspaceNameForms() })
        let facts = failureFacts(
            detail: .full, profile: "real", mode: .jamfCLIFull,
            errorDescription: "peerteam said no", scopeIDs: { _ in [] })
        let error = try XCTUnwrap(facts.first { $0.label == "Error" }?.value)
        XCTAssertFalse(error.contains("peerteam"), error)
        XCTAssertTrue(error.contains("could not be read"), error)
    }

    /// A folder someone chose that is missing is one this Mac cannot read, such as an unmounted
    /// share: its names are not nothing.
    func testAChosenWorkspacesFolderThatIsMissingIsAGap() throws {
        XCTAssertTrue(listed { _ = LogRedactor.localWorkspaceNameForms() }, "there and listable")
        setenv("JRC_TEST_WORKSPACES_ROOT", root.appendingPathComponent("never-made").path, 1)

        XCTAssertFalse(listed { _ = LogRedactor.localWorkspaceNameForms() })
        let facts = failureFacts(
            detail: .full, profile: "real", mode: .jamfCLIFull,
            errorDescription: "peerteam said no", scopeIDs: { _ in [] })
        let error = try XCTUnwrap(facts.first { $0.label == "Error" }?.value)
        XCTAssertFalse(error.contains("peerteam"), error)
        XCTAssertTrue(error.contains("could not be read"), error)
    }

    /// A file where the folder should be, or a link to nothing, is something there that cannot
    /// be listed.
    func testAWorkspacesFolderThatCannotBeListedIsAGap() throws {
        let file = root.appendingPathComponent("a-file")
        try Data().write(to: file)
        let dangling = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(
            at: dangling, withDestinationURL: root.appendingPathComponent("gone"))
        for url in [file, dangling] {
            setenv("JRC_TEST_WORKSPACES_ROOT", url.path, 1)

            XCTAssertFalse(
                listed { _ = LogRedactor.localWorkspaceNameForms() }, url.lastPathComponent)
        }
    }

    /// config.yaml names logins and a time-stamp server to hide; one that is there and cannot be
    /// read hides less, so the copy says so.
    func testAConfigThatCannotBeReadIsAGap() throws {
        let workspace = root.appendingPathComponent("latin", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        XCTAssertTrue(listed { _ = LogRedactor.profileNameForms(of: "latin") }, "no file")
        XCTAssertTrue(listed { _ = DiagnosticBundleService.timestampAuthorityHosts(
            profile: "latin") })

        try Data([0x61, 0x3A, 0x20, 0xE9, 0x0A])
            .write(to: workspace.appendingPathComponent("config.yaml"))

        XCTAssertFalse(listed { _ = LogRedactor.profileNameForms(of: "latin") })
        XCTAssertFalse(listed { _ = DiagnosticBundleService.timestampAuthorityHosts(
            profile: "latin") })
    }

    func testAJamfCLIConfigOrConnectionsFileThatCannotBeReadIsAGap() throws {
        let absent = root.appendingPathComponent("absent.yaml")
        let folder = root.appendingPathComponent("a-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let latin = root.appendingPathComponent("latin.yaml")
        try Data([0xE9]).write(to: latin)
        let dangling = root.appendingPathComponent("dangling.yaml")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: absent)
        for (url, expected) in [
            (absent, true), (folder, false), (latin, false), (dangling, false),
        ] {
            let name = url.lastPathComponent

            XCTAssertEqual(listed { _ = DiagnosticBundleService.serverHosts(
                profile: "real", configURL: url, connections: ConnectionStore(url: absent),
                includingTimestampAuthority: false) }, expected, name)
            XCTAssertEqual(listed { _ = DiagnosticBundleService.scopeIDs(
                profile: "real", configURL: url, connections: ConnectionStore(url: absent),
                connectedProfiles: []) }, expected, name)
            XCTAssertEqual(listed { _ = ConnectionStore(url: url).load() }, expected, name)
        }
    }

    /// A workspace left under the default folder after a move is still a name to hide.
    func testAWorkspaceUnderTheDefaultFolderIsHidden() throws {
        let left = ProfileService.defaultSearchRoot
            .appendingPathComponent("left-behind-team", isDirectory: true)
        try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: ProfileService.defaultSearchRoot)
        }
        try Data().write(to: left.appendingPathComponent("config.yaml"))

        XCTAssertTrue(LogRedactor.localWorkspaceNameForms().contains("left-behind-team"))
    }

    /// Names past the cap are not hidden, so the copy says so.
    func testMoreWorkspacesThanAreReadIsAGap() throws {
        func make(_ index: Int) throws {
            let folder = root.appendingPathComponent("fleet-\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("config.yaml"))
        }
        for index in 1...200 { try make(index) }
        XCTAssertTrue(listed { _ = LogRedactor.localWorkspaceNameForms() })

        try make(201)

        XCTAssertFalse(listed { _ = LogRedactor.localWorkspaceNameForms() })
    }

    /// A connections file nothing can read is a gap at every read, not only the first.
    func testEveryReadOfAnUnreadableConnectionsFileIsAGap() throws {
        let url = root.appendingPathComponent("connections.json")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let store = ConnectionStore(url: url)

        XCTAssertFalse(listed { _ = store.load() })
        XCTAssertFalse(listed { _ = store.load() })
    }

    /// A pin that cannot be read holds logins and a file prefix nobody can add.
    func testAPinThatCannotBeReadIsAGap() throws {
        let url = try XCTUnwrap(SharedConfigPin.storeURL(workspace: "real", appSupport: root))
        XCTAssertTrue(listed { _ = SharedConfigPin.load(profile: "real", appSupport: root) })

        try Data("not a pin".utf8).write(to: url)

        XCTAssertFalse(listed { _ = SharedConfigPin.load(profile: "real", appSupport: root) })
    }

    /// A Source timing result holds logins config.yaml may no longer name.
    func testASourceTimingResultThatCannotBeReadIsAGap() throws {
        // A profile of its own: the result's folder outlives the test.
        let url = try SourceTimingService.fileURL(profile: "timing-gap")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertTrue(listed { _ = SourceTimingService.loginForms(profile: "timing-gap") })

        try Data("not a result".utf8).write(to: url)

        XCTAssertFalse(listed { _ = SourceTimingService.loginForms(profile: "timing-gap") })
    }

    /// The bundle hides the names its snapshots hold, so one it cannot read is said.
    func testASnapshotTheBundleCannotReadIsAGap() throws {
        let data = root.appendingPathComponent("data", isDirectory: true)
        XCTAssertTrue(listed { _ = DiagnosticRedactor().seedFromWorkspace(data) }, "no folder")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        // jamf-cli writes `null` for an empty list: read whole, with no name in it.
        try Data("null\n".utf8).write(to: data.appendingPathComponent("empty.json"))
        XCTAssertTrue(listed { _ = DiagnosticRedactor().seedFromWorkspace(data) }, "empty list")
        try Data("[{\"name\":".utf8).write(to: data.appendingPathComponent("cut.json"))

        XCTAssertFalse(listed { _ = DiagnosticRedactor().seedFromWorkspace(data) })
    }

    /// A folder the walk cannot open is a gap, and the walk goes on to the snapshots after it.
    func testAnUnreadableDataFolderIsAGapAndTheWalkGoesOn() throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let data = root.appendingPathComponent("walk", isDirectory: true)
        let locked = data.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        // More snapshots than could all come before the locked folder by chance.
        let devices = (1...8).map { "zzqx lab mac \($0)" }
        for (index, device) in devices.enumerated() {
            try Data("[{\"computerName\":\"\(device)\"}]".utf8)
                .write(to: data.appendingPathComponent("s\(index).json"))
        }
        try lock(locked)
        let redactor = DiagnosticRedactor()

        let wasListed = listed { _ = redactor.seedFromWorkspace(data) }

        XCTAssertFalse(wasListed)
        XCTAssertEqual(devices.filter { redactor.redactText($0).contains($0) }, [])
    }

    func testASnapshotThatCannotBeOpenedIsAGap() throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        let data = root.appendingPathComponent("shut", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let file = data.appendingPathComponent("computers.json")
        try Data("[]".utf8).write(to: file)
        try lock(file)

        XCTAssertFalse(listed { _ = DiagnosticRedactor().seedFromWorkspace(data) })
    }

    private func lock(_ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    /// The capital is part of the folder's name, not of the match.
    func testALinkedWorkspaceWithACapitalKeepsItsRunLogs() throws {
        let elsewhere = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-linked-capital-\(UUID().uuidString)", isDirectory: true)
        let logs = elsewhere.appendingPathComponent("automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("Acme"), withDestinationURL: elsewhere)

        XCTAssertTrue(RunHistoryService.isLinkedWorkspaceLogsFolder(
            logs.resolvingSymlinksInPath(), of: "Acme"))
    }

    /// A linked workspace folder lists the path the link leads to, outside the workspaces root;
    /// its log reads like any other, and a linked logs folder inside it still does not.
    func testALinkedWorkspacesLogReads() throws {
        let elsewhere = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-linked-logs-\(UUID().uuidString)", isDirectory: true)
        let logs = elsewhere.appendingPathComponent("automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked"), withDestinationURL: elsewhere)
        let log = logs.appendingPathComponent("a.log")
        try Data("[info] here\n".utf8).write(to: log)

        XCTAssertEqual(
            RunHistoryService.loadLog(log.resolvingSymlinksInPath()).map(\.text), ["[info] here"])

        let outside = elsewhere.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("[info] not ours\n".utf8).write(to: outside.appendingPathComponent("b.log"))
        try FileManager.default.removeItem(at: logs)
        try FileManager.default.createSymbolicLink(at: logs, withDestinationURL: outside)

        XCTAssertEqual(
            RunHistoryService.loadLog(logs.appendingPathComponent("b.log")).map(\.text),
            ["[warn] this log could not be read"], "nothing from there, and it says so")
    }

    func testALogThatCannotBeReadSaysSo() throws {
        let file = try log("locked.log")
        try Data("[info] started\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)

        let lines = RunHistoryService.loadLog(file).map(\.text)

        XCTAssertEqual(lines, ["[warn] this log could not be read"])
    }

    /// The last bytes of a log can start inside a character; the footer on its last line still
    /// reads.
    func testATailCutInsideACharacterStillReadsItsFooter() throws {
        let footer = "[info] exit 0 after 5s outcome=ok\n"
        for limit in [1024, 2048] {
            let block = String(repeating: "é", count: limit)
            var body = block + "\n" + footer
            if (body.utf8.count - limit) % 2 == 0 { body = block + "a\n" + footer }
            let file = try log("cut-\(limit).log")
            try Data(body.utf8).write(to: file)

            let exit = limit == 1024
                ? RunHistoryService.parseLogTail(from: file).0
                : LaunchAgentService.parseLogTail(from: file).exitCode

            XCTAssertEqual(exit, 0, "\(limit)")
        }
    }

    private let token = "AbCdEfGhIjKlMnOpQrStUvWxYz0123456789abcd"

    /// A log past the limit whose cut lands inside an `Authorization: Bearer` line, the token on
    /// the next one: the line the cut drops is what says the next is a credential.
    private func logCutAfterBearer() -> Data {
        let limit = 5 * 1024 * 1024
        let kept = token + "\n"
        // Words, since one long word behind a bearer token is taken for a token too.
        let count = limit - kept.utf8.count - 4
        let rest = String(repeating: "yyy ", count: count / 4 + 1).prefix(count) + "\n"
        return Data(("first line\nAuthorization: Bearer\n" + kept + rest).utf8)
    }

    func testRunHistoryRedactsATokenWhoseKeyTheCutDrops() throws {
        let file = try log("run.log")
        try logCutAfterBearer().write(to: file)

        let lines = RunHistoryService.loadLog(file).map(\.text)

        XCTAssertFalse(lines.contains { $0.contains(token) }, "\(lines.prefix(3))")
        XCTAssertTrue(lines.contains { $0.hasPrefix("yyy") })
    }

    /// The bundle's run logs and its legacy cleanup log take the same cut.
    func testTheBundleRedactsATokenWhoseKeyTheCutDrops() throws {
        let logs = root.appendingPathComponent("cut/automation/logs", isDirectory: true)
        let staging = root.appendingPathComponent("cut-staging", isDirectory: true)
        for folder in [logs, staging] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try logCutAfterBearer().write(to: logs.appendingPathComponent("run.log"))
        let cleanup = root.appendingPathComponent("legacy-cleanup.log")
        try logCutAfterBearer().write(to: cleanup)
        var sources = DiagnosticBundleService.Sources(
            workspaceName: "cut", workspaceRoot: root.appendingPathComponent("cut"),
            logsDir: logs, summariesDir: root.appendingPathComponent("cut/summaries"),
            configURL: root.appendingPathComponent("cut/config.yaml"),
            dataDir: root.appendingPathComponent("cut/jamf-cli-data"))
        sources.legacyCleanupLog = cleanup

        _ = try DiagnosticBundleService.stageFiles(
            sources: sources, into: staging, redactor: DiagnosticRedactor(), options: .init(),
            now: Date())

        for name in ["logs/run.log", "legacy-cleanup.log"] {
            let staged = try String(
                contentsOf: staging.appendingPathComponent(name), encoding: .utf8)
            XCTAssertFalse(staged.contains(token), "\(name): \(staged.prefix(80))")
            XCTAssertTrue(staged.contains("yyy"), name)
        }
    }

    /// The excerpt handed to the explainer is cut to its last lines after it is redacted.
    func testTheExplainerExcerptRedactsATokenWhoseKeyTheCutDrops() {
        let filler = Array(repeating: "line", count: RunFailureInput.maxExcerptLines - 1)
        let raw = (["Authorization: Bearer", token] + filler).joined(separator: "\n")

        let excerpt = RunFailureInput.redactedExcerpt(from: raw, profile: nil)

        XCTAssertFalse(excerpt.contains(token), String(excerpt.prefix(80)))
    }

    /// The window the redactor reads keeps its cut first line, which may name the next one, and
    /// that line is dropped from what it returns, even when redaction shrinks the rest.
    func testTheCutFirstLineOfTheWindowIsReadAndNotKept() throws {
        let limit = 200
        let key = "Authorization: Bearer\n", value = token + "\n"
        // The window starts five bytes into the key line.
        let size = limit + BoundedFile.tailContext + 5 - key.utf8.count - value.utf8.count
        let filler = String(repeating: "qqqqqqqqq\n", count: size / 10)
            + String(repeating: "r", count: max(size % 10 - 1, 0)) + (size % 10 > 0 ? "\n" : "")
        let file = try log("window.log")
        try Data(("first line\n" + key + value + filler).utf8).write(to: file)

        let tail = try BoundedFile.redactedTail(file, limit: limit) { read in
            LogRedactor.redact(String(decoding: read, as: UTF8.self))
                .replacingOccurrences(of: "qqqqqqqqq\n", with: "")
        }

        let kept = String(decoding: tail.data, as: UTF8.self)
        XCTAssertFalse(kept.contains(token), kept)
        XCTAssertFalse(kept.contains("Authorization"), kept)
        XCTAssertTrue(tail.truncated)
    }

    func testAWindowThatStartsInsideACharacterDecodesWhole() throws {
        let file = try log("accents.log")
        let filler = "a" + String(repeating: "é", count: 40_000)
        try Data((filler + "\nlast\n").utf8).write(to: file)

        var decodes = false
        _ = try BoundedFile.redactedTail(file, limit: 101) { read in
            decodes = String(data: read, encoding: .utf8) != nil
            return String(decoding: read, as: UTF8.self)
        }

        XCTAssertTrue(decodes)
        let raw = try BoundedFile.readTail(file, limit: 101 + BoundedFile.tailContext)
        XCTAssertNil(String(data: raw.data, encoding: .utf8), "the window starts inside a character")
    }

    /// Redaction can grow a file that fit the limit past it, so the cut is judged on what it
    /// returns, and says it cut.
    func testRedactionThatGrowsTheTextPastTheLimitIsCutAndSaysSo() throws {
        let file = try log("grown.log")
        try Data(String(repeating: "x\n", count: 40).utf8).write(to: file)

        let tail = try BoundedFile.redactedTail(file, limit: 100) { read in
            String(decoding: read, as: UTF8.self).replacingOccurrences(of: "x", with: "xxxx")
        }

        XCTAssertTrue(tail.truncated)
        XCTAssertLessThanOrEqual(tail.data.count, 100)
        XCTAssertTrue(String(decoding: tail.data, as: UTF8.self).hasPrefix("xxxx\n"))
    }

    func testTheTailOfALargeLogStartsAtItsFirstWholeLine() throws {
        let logs = root.appendingPathComponent("tailed/automation/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let limit = 5 * 1024 * 1024
        let cutLine = "en=SECRETVALUE1234\n"
        let rest = String(repeating: "y", count: limit - cutLine.utf8.count - 1) + "\n"
        let log = logs.appendingPathComponent("run.log")
        try Data(("first line\ntok" + cutLine + rest).utf8).write(to: log)

        let lines = RunHistoryService.loadLog(log).map(\.text)
        XCTAssertEqual(lines.first, "[truncated — showing tail]")
        XCTAssertFalse(lines.contains { $0.contains("SECRETVALUE1234") }, "\(lines.prefix(3))")
        XCTAssertEqual(lines.count, 2, "the notice and the one whole line")
    }
}
