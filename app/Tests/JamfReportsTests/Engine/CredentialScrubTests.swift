import Foundation
import os
import XCTest
@testable import JamfReports

/// R8 and R9: old `config.yaml.bak-*` copies and run logs lose their credentials in place, once
/// a local day, keeping each file's mode and date (case matrix rows C1-C7, C9).
final class CredentialScrubTests: XCTestCase {

    private var workspace: URL!
    private var agents: URL!
    private var outside: URL!
    private var dataDir: URL { workspace.appendingPathComponent("jamf-cli-data") }
    private var logs: URL { workspace.appendingPathComponent("automation/logs") }
    private var marker: URL {
        dataDir.appendingPathComponent("state/\(ReportEngine.credentialScrubMarker)")
    }

    private static let webhook = "https://hooks.slack.com/services/T0000/B0000/abcdefABCDEF1234"
    private static let configText = "jamf_cli:\n  profile: ws\nnotify:\n  enabled: true\n"
        + "  url: \"\(webhook)\"\n"
    /// One line per `LogRedactor` pattern, plus a line ending in a separator before a marker.
    private static let dirtyLog = [
        "[info] Authorization: Bearer abcdefghijklmnopqrstuvwxyz0123",
        "client_secret: \"abcdefgh12345678\"",
        "client_id=0123456789abcdef0123456789abcdef",
        "token eyJhbGciOiJIUzI1.eyJzdWIiOiIxMjM0.SflKxwRJSMeKKF2QT4",
        "{\"access_token\": \"tok123\", \"refresh_token\": \"ref456\"}",
        "Authorization: Basic dXNlcjpwYXNzd29yZDEy",
        "webhook_url=https://example.invalid/hook",
        "posting to \(webhook)",
        "https://x.logic.azure.com/workflows/1?sig=abcdef123456",
        "password=hunter22",
        "api_key: abcdefgh12345",
        "password:",
        "[partial] summary not written: test",
    ].joined(separator: "\n") + "\n"

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CredentialScrub-\(UUID().uuidString)", isDirectory: true)
        workspace = root.appendingPathComponent("ws", isDirectory: true)
        agents = root.appendingPathComponent("LaunchAgents", isDirectory: true)
        outside = root.appendingPathComponent("outside", isDirectory: true)
        for dir in [logs, dataDir, agents!, outside!] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: - Helpers

    private static let day1 = Date(timeIntervalSince1970: 1_780_000_000)
    private static let day2 = day1.addingTimeInterval(86_400)
    private static let old = timespec(tv_sec: 1_700_000_000, tv_nsec: 123_456_789)

    @discardableResult
    private func write(_ text: String, _ url: URL, mode: mode_t = 0o644,
                       modified: timespec = old) throws -> URL {
        try Data(text.utf8).write(to: url)
        chmod(url.path, mode)
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), modified]
        XCTAssertEqual(utimensat(AT_FDCWD, url.path, &times, AT_SYMLINK_NOFOLLOW), 0)
        return url
    }

    private func stat(_ url: URL) -> Darwin.stat {
        var info = Darwin.stat()
        XCTAssertEqual(lstat(url.path, &info), 0, url.lastPathComponent)
        return info
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ line: CLIBridge.LogLine) { lock.withLock { items.append(line.text) } }
        var all: [String] { lock.withLock { items } }
    }

    @discardableResult
    private func scrub(_ now: Date = day1, stillHolds: @escaping @Sendable () -> Bool = { true })
        -> [String] {
        let lines = Lines()
        ReportEngine.scrubCredentials(
            workspace: workspace, dataDir: dataDir, now: now, agentsDir: agents,
            workspacesRoot: workspace.deletingLastPathComponent(),
            appSupport: workspace.deletingLastPathComponent(),
            stillHolds: stillHolds, onLine: lines.add)
        return lines.all
    }

    private func backup(_ stamp: String = "20250101-120000") -> URL {
        workspace.appendingPathComponent("config.yaml.bak-\(stamp)")
    }

    private func day(_ date: Date) -> String { SummaryJSONParser.dateFormatter.string(from: date) }

    // MARK: - Merged folders

    func testCredentialsAreRemovedFromAMergedFoldersCopiesAndLogs() throws {
        let root = workspace.deletingLastPathComponent()
        let merged = root.appendingPathComponent("_merged/oldsite-20260101-120000")
        func plant(_ text: String, _ path: String) throws -> URL {
            let url = merged.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return try write(text, url)
        }
        let settings = "jamf_cli:\n  profile: oldsite\n  keep_account_names: true\n"
            + "  data_dir: kept-folder\nnotify:\n  url: \"\(Self.webhook)\"\n"
        let configs = try [
            "workspace/config.yaml", "workspace/config.yaml.bak-20250101-120000",
            "archive/config/config.yaml",
        ].map { try plant(settings, $0) }
        let runLogs = try [
            "workspace/automation/logs/a.20250101-120000.log",
            "archive/runHistory/logs/b.20250101-120000.log",
        ].map { try plant(Self.dirtyLog, $0) }
        let live = try write(Self.configText, workspace.appendingPathComponent("config.yaml"))
        let locked = root.appendingPathComponent(
            "_merged/othersite-20260101-120000/archive/runHistory/logs")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        chmod(locked.path, 0)
        addTeardownBlock { chmod(locked.path, 0o700) }

        let lines = scrub()

        for file in configs {
            let now = try text(file)
            XCTAssertFalse(now.contains("hooks.slack.com/services/T0000"), file.path)
            XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(text: now), .keep, file.path)
            XCTAssertTrue(now.contains("data_dir: kept-folder"), now)
        }
        for file in runLogs { XCTAssertFalse(try text(file).contains("hunter22"), file.path) }
        XCTAssertEqual(try text(live), Self.configText)
        XCTAssertEqual(lines, [
            "[warn] credential scrub: removed credentials from 3 config.yaml backup copies and "
                + "2 run logs; not checked: a merged folder (could not be listed); checked again "
                + "tomorrow"
        ])
    }

    /// `old` in the workspaces folder is a link into a merged folder, so that folder's
    /// `workspace` is one in use.
    func testTheConfigOfALinkedWorkspaceStaysAsItIs() throws {
        let root = workspace.deletingLastPathComponent()
        let folder = "_merged/old-20260101-120000"
        func plant(_ path: String) throws -> URL {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return try write(Self.configText, url)
        }
        let inUse = try ["workspace/config.yaml", "workspace/config.yaml.recovered-17"]
            .map { try plant("\(folder)/\($0)") }
        let copies = try [
            "\(folder)/workspace/config.yaml.bak-20250101-120000",
            "\(folder)/archive/config/config.yaml",
            "_merged/other-20260101-120000/workspace/config.yaml",
        ].map(plant)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("old").path,
            withDestinationPath: "\(folder)/workspace")

        // Another workspace's pass, then the linked workspace's own.
        for (day, run) in [(Self.day1, "ws"), (Self.day2, "old")] {
            if run == "old" { workspace = root.appendingPathComponent("old", isDirectory: true) }
            try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
            scrub(day)
            for file in inUse { XCTAssertEqual(try text(file), Self.configText, "\(run) \(file.path)") }
        }
        for file in copies {
            XCTAssertFalse(try text(file).contains("hooks.slack.com/services/T0000"), file.path)
        }
    }

    func testARecoveredConfigCopyInAMergedFolderIsScrubbed() throws {
        let folder = workspace.deletingLastPathComponent()
            .appendingPathComponent("_merged/old-20260101-120000/workspace")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Named by the app's own function, as a failed swap back leaves it.
        let aside = try write(Self.configText,
                              folder.appendingPathComponent(".config.yaml.tmp-\(UUID().uuidString)"))
        let recovered = AtomicInstall.recover(
            aside, of: folder.appendingPathComponent("config.yaml"), because: "test")
        XCTAssertTrue(recovered.lastPathComponent.hasPrefix("config.yaml.recovered-"))

        scrub()

        XCTAssertFalse(try text(recovered).contains("hooks.slack.com/services/T0000"))
    }

    /// A merged folder that waits, or cannot be looked into, is said in the run log with no
    /// folder name, and the day is still recorded.
    func testMergedFoldersThatWereNotCheckedAreSaid() throws {
        let root = workspace.deletingLastPathComponent()
        let name = "old-20260101-120000"
        let at = { root.appendingPathComponent($0) }
        func plant(_ text: String, _ path: String) throws {
            try FileManager.default.createDirectory(
                at: at(path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try write(text, at(path))
        }
        func link(_ path: String, to destination: String) throws {
            try FileManager.default.createSymbolicLink(
                atPath: at(path).path, withDestinationPath: destination)
        }
        let config = "_merged/\(name)/workspace/config.yaml"
        // A claim is read below the app's workspaces root.
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let stamp = ISO8601DateFormatter()
        let cases: [(String, () throws -> Void)] = [
            ("_merged is a link", {
                try plant(Self.configText, "elsewhere/\(name)/workspace/config.yaml")
                try link("_merged", to: "elsewhere")
            }),
            ("_merged cannot be listed", {
                try plant(Self.configText, config)
                chmod(at("_merged").path, 0)
            }),
            ("one merged folder cannot be listed", {
                try plant(Self.configText, config)
                chmod(at("_merged/\(name)").path, 0)
            }),
            ("one merged folder is a link", {
                try plant(Self.configText, "elsewhere/workspace/config.yaml")
                try FileManager.default.createDirectory(
                    at: at("_merged"), withIntermediateDirectories: true)
                try link("_merged/\(name)", to: "../elsewhere")
            }),
            ("another Mac's claim", {
                try plant(Self.configText, config)
                try plant(#"{"host":{"id":"other-mac","name":"Other"},"operation":"collect","#
                    + #""startedAt":"\#(stamp.string(from: Date()))","#
                    + #""expiresAt":"\#(stamp.string(from: Date().addingTimeInterval(3600)))","#
                    + #""pid":1,"appVersion":"3.0"}"#, "peer/automation/.workspace-claim.json")
            }),
        ]
        for (what, arrange) in cases {
            try arrange()
            let lines = scrub()
            XCTAssertEqual(lines, ["[warn] credential scrub: not checked: merged folders (a link, "
                + "not listable, or waiting for a merge or another Mac); checked again tomorrow"],
                           what)
            XCTAssertFalse(lines.joined().contains(name), what)
            XCTAssertEqual(try text(marker), day(Self.day1), what)
            chmod(at("_merged").path, 0o700)
            chmod(at("_merged/\(name)").path, 0o700)
            for path in ["_merged", "elsewhere", "peer", "ws/jamf-cli-data/state"] {
                try? FileManager.default.removeItem(at: at(path))
            }
        }
    }

    /// A link below a merged folder that is otherwise checked is said for that folder.
    func testALinkBelowAMergedFolderIsSaid() throws {
        let root = workspace.deletingLastPathComponent()
        let folder = root.appendingPathComponent("_merged/old-20260101-120000/workspace")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(Self.configText, folder.appendingPathComponent("config.yaml"))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("elsewhere"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: folder.deletingLastPathComponent().appendingPathComponent("archive").path,
            withDestinationPath: "../../elsewhere")
        let lines = scrub()
        XCTAssertTrue(
            lines.joined().contains("not checked: a merged folder (a link or outside"), "\(lines)")
        XCTAssertFalse(lines.joined().contains("merged folders ("), "\(lines)")
    }

    // MARK: - C1 and R9

    func testC1EveryFileIsCheckedAndTheMarkerWritten() throws {
        let bak = try write(Self.configText, backup(), mode: 0o640)
        let log = try write(Self.dirtyLog, logs.appendingPathComponent("a.20250101-120000.log"))
        let config = try write(Self.configText, workspace.appendingPathComponent("config.yaml"))
        let configInode = stat(config).st_ino

        let lines = scrub()

        XCTAssertFalse(try text(bak).contains("hooks.slack.com/services/T0000"))
        XCTAssertTrue(try text(bak).contains("url: \"\""))
        XCTAssertFalse(try text(log).contains("hunter22"))
        XCTAssertEqual(try text(config), Self.configText, "config.yaml is never touched")
        XCTAssertEqual(stat(config).st_ino, configInode)
        XCTAssertEqual(stat(bak).st_mode & 0o777, 0o640, "the backup keeps its mode")
        XCTAssertEqual(stat(bak).st_mtimespec.tv_sec, Self.old.tv_sec, "and its date")
        XCTAssertEqual(stat(bak).st_mtimespec.tv_nsec, Self.old.tv_nsec)
        XCTAssertEqual(stat(log).st_mode & 0o777, 0o644, "the log keeps its mode")
        XCTAssertEqual(try text(marker), day(Self.day1))
        XCTAssertEqual(lines, ["[info] credential scrub: removed credentials from 1 config.yaml "
            + "backup copies and 1 run logs"])
    }

    func testOnlyTheBackUpNamesAreScrubbed() throws {
        let lookalikes = ["config.yaml.bak-2025010-120000", "config.yaml.bak-20250101-12000x",
                          "other.yaml.bak-20250101-120000", "config.yaml.bak-20250101-120000.txt"]
        for name in lookalikes {
            try write(Self.configText, workspace.appendingPathComponent(name))
        }
        scrub()
        for name in lookalikes {
            XCTAssertEqual(try text(workspace.appendingPathComponent(name)), Self.configText, name)
        }
    }

    // MARK: - Lines

    func testALogIsRedactedLineByLine() throws {
        let log = try write(Self.dirtyLog, logs.appendingPathComponent("a.20250101-120000.log"))
        scrub()
        let lines = try text(log).components(separatedBy: "\n")
        XCTAssertEqual(lines.count, 14)
        XCTAssertEqual(lines[11], "password:")
        XCTAssertEqual(lines[12], "[partial] summary not written: test",
                       "a pattern must not reach across a line break")
        XCTAssertEqual(try text(log), Self.dirtyLog.components(separatedBy: "\n")
            .map(LogRedactor.redact).joined(separator: "\n"))
    }

    /// A pass that died between its swap and its unlink leaves the unscrubbed original at a
    /// hidden staging name; a failed swap-back leaves it at `<name>.recovered-<stamp>`. The next
    /// pass removes the first and scrubs the second.
    func testLeftoversOfAnInterruptedPassDoNotKeepTheSecret() throws {
        let stagedBak = try write(Self.configText,
                                  workspace.appendingPathComponent(".\(backup().lastPathComponent)"
                                      + ".tmp-\(UUID().uuidString)"))
        let stagedLog = try write(Self.dirtyLog, logs.appendingPathComponent(
            ".a.20250101-120000.log.tmp-\(UUID().uuidString)"))
        let recoveredBak = try write(Self.configText, workspace.appendingPathComponent(
            "\(backup().lastPathComponent).recovered-1700000000"))
        let recoveredLog = try write(Self.dirtyLog, logs.appendingPathComponent(
            "a.20250101-120000.log.recovered-1700000000"))

        underMtimeStagingClock { scrub() }

        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedBak.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stagedLog.path))
        XCTAssertFalse(try text(recoveredBak).contains("hooks.slack.com/services/T0000"))
        XCTAssertFalse(try text(recoveredLog).contains("hunter22"))
    }

    /// A line with one byte that is not UTF-8 still loses its secret; the bad byte becomes U+FFFD
    /// only on a line that changed.
    func testALineWithABadByteStillLosesItsSecret() throws {
        let log = logs.appendingPathComponent("a.20250101-120000.log")
        var bytes = Data("password=hunter22 ".utf8)
        bytes.append(0xff)
        bytes.append(0x0A)
        try bytes.write(to: log)
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), Self.old]
        XCTAssertEqual(utimensat(AT_FDCWD, log.path, &times, 0), 0)
        scrub()
        XCTAssertEqual(try text(log), "password=REDACTED_PASSWORD \u{FFFD}\n")
    }

    // MARK: - C2, C3

    func testC2AHeldLogIsSkippedAndTheMarkerAdvances() throws {
        let log = try write(Self.dirtyLog, logs.appendingPathComponent("a.20250101-120000.log"))
        let fd = open(log.path, O_RDONLY)
        defer { close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX), 0)

        scrub()

        XCTAssertEqual(try text(log), Self.dirtyLog)
        XCTAssertEqual(try text(marker), day(Self.day1))
    }

    func testC3ALogARemainingPlistNamesIsSkippedAndTheMarkerAdvances() throws {
        let named = try write(Self.dirtyLog, logs.appendingPathComponent("label.out.log"))
        let other = try write(Self.dirtyLog, logs.appendingPathComponent("label.err.log"))
        let plist: [String: Any] = ["Label": "label", "StandardOutPath": named.path]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: agents.appendingPathComponent("label.plist"))

        scrub()

        XCTAssertEqual(try text(named), Self.dirtyLog)
        XCTAssertNotEqual(try text(other), Self.dirtyLog)
        XCTAssertEqual(try text(marker), day(Self.day1))
    }

    /// Every log is left, but the marker advances: one unreadable plist from any vendor would
    /// otherwise make every collect walk and warn again.
    func testAPlistThatCannotBeReadLeavesEveryLogAndTriesAgainTomorrow() throws {
        let log = try write(Self.dirtyLog, logs.appendingPathComponent("a.20250101-120000.log"))
        let bak = try write(Self.configText, backup())
        let target = try write("<plist/>", outside.appendingPathComponent("x.plist"))
        try FileManager.default.createSymbolicLink(
            at: agents.appendingPathComponent("label.plist"), withDestinationURL: target)

        let lines = scrub()

        XCTAssertEqual(try text(log), Self.dirtyLog)
        XCTAssertNotEqual(try text(bak), Self.configText, "backups are still scrubbed")
        XCTAssertEqual(try text(marker), day(Self.day1))
        XCTAssertEqual(lines, ["[warn] credential scrub: removed credentials from 1 config.yaml "
            + "backup copies and 0 run logs; not checked: run logs (a file in "
            + "~/Library/LaunchAgents could not be read); checked again tomorrow"])
    }

    // MARK: - C4, C5

    func testC4OnlyAMarkerNamingTodaySkipsThePass() throws {
        try FileManager.default.createDirectory(
            at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bak = try write(Self.configText, backup())

        try write(day(Self.day1), marker)
        scrub()
        XCTAssertEqual(try text(bak), Self.configText, "today's marker skips the pass")

        try write(day(Self.day2), marker)
        scrub()
        XCTAssertNotEqual(try text(bak), Self.configText, "a future marker skips nothing")
    }

    /// Each Mac keeps its own marker: a peer that collected first today does not keep this
    /// Mac's pass off, and neither does the name earlier builds of this PR wrote.
    func testTheMarkerIsThisMacsOwn() throws {
        let stem = SharedWorkspace.fileStem(for: SharedWorkspace.currentHost)
        XCTAssertEqual(ReportEngine.credentialScrubMarker, "credential-scrub.\(stem).done")
        let state = marker.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        for name in ["credential-scrub.0000-peer.done", "credential-scrub.done"] {
            try write(day(Self.day1), state.appendingPathComponent(name))
        }
        let bak = try write(Self.configText, backup())
        scrub()
        XCTAssertNotEqual(try text(bak), Self.configText)
        XCTAssertEqual(try text(marker), day(Self.day1))
    }

    /// A log written in the last six hours may be a peer's run still writing it.
    func testARecentLogIsLeftForTomorrow() throws {
        func at(_ hoursAgo: Double) -> timespec {
            timespec(tv_sec: Int(Self.day1.timeIntervalSince1970 - hoursAgo * 3600), tv_nsec: 0)
        }
        let recent = try write(Self.dirtyLog, logs.appendingPathComponent("a.1.log"),
                               modified: at(5))
        let older = try write(Self.dirtyLog, logs.appendingPathComponent("a.2.log"),
                              modified: at(7))
        let lines = scrub()
        XCTAssertEqual(try text(recent), Self.dirtyLog)
        XCTAssertNotEqual(try text(older), Self.dirtyLog)
        XCTAssertEqual(try text(marker), day(Self.day1))
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(lines[0].hasPrefix("[info]"), "\(lines)")
    }

    /// The hold can be given up mid-pass (the six-hour heartbeat): no write after that, and
    /// the marker waits for a pass that finishes.
    func testNoWriteOnceTheLockIsNoLongerHeld() throws {
        let bak = try write(Self.configText, backup())
        scrub(stillHolds: { false })
        XCTAssertEqual(try text(bak), Self.configText)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    /// By default the pass writes only while this task's run holds the tick lock.
    func testByDefaultNothingIsWrittenWithoutAHold() throws {
        let bak = try write(Self.configText, backup())
        ReportEngine.scrubCredentials(
            workspace: workspace, dataDir: dataDir, now: Self.day1, agentsDir: agents,
            onLine: { _ in })
        XCTAssertEqual(try text(bak), Self.configText)
    }

    func testC5ALateCopyIsScrubbedTheNextDay() throws {
        scrub(Self.day1)
        let late = try write(Self.configText, backup("20240101-000000"))
        scrub(Self.day1)
        XCTAssertEqual(try text(late), Self.configText, "the marker gates the rest of the day")
        scrub(Self.day2)
        XCTAssertNotEqual(try text(late), Self.configText)
        XCTAssertEqual(try text(marker), day(Self.day2))
    }

    // MARK: - C6, C7

    func testC6AnOldLogKeepsItsDateAndIsPrunedBeforeANewerOne() throws {
        let oldLog = try write(Self.dirtyLog, logs.appendingPathComponent("a.20250101-120000.log"))
        let newer = try write(
            "clean\n", logs.appendingPathComponent("a.20250102-120000.log"),
            modified: timespec(tv_sec: Self.old.tv_sec + 60, tv_nsec: 0))

        scrub()

        XCTAssertNotEqual(try text(oldLog), Self.dirtyLog)
        let kept = stat(oldLog).st_mtimespec
        XCTAssertEqual(kept.tv_sec, Self.old.tv_sec)
        XCTAssertEqual(kept.tv_nsec, Self.old.tv_nsec)
        ScheduledRunRecorder.pruneRunLogs(in: logs, keep: 1, label: "a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldLog.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newer.path))
    }

    func testC7ARerunChangesNoByte() throws {
        let bak = try write(Self.configText, backup())
        let log = try write(Self.dirtyLog, logs.appendingPathComponent("a.20250101-120000.log"))
        scrub(Self.day1)
        let (bakInode, logInode) = (stat(bak).st_ino, stat(log).st_ino)
        let (bakText, logText) = (try text(bak), try text(log))

        let lines = scrub(Self.day2)

        XCTAssertEqual(stat(bak).st_ino, bakInode)
        XCTAssertEqual(stat(log).st_ino, logInode)
        XCTAssertEqual(try text(bak), bakText)
        XCTAssertEqual(try text(log), logText)
        XCTAssertEqual(lines, [], "nothing changed, nothing said")
    }

    func testC7ATeamsBackupIsStableOnARerun() throws {
        let teams = "https://contoso.webhook.office.com/webhookb2/abc@def/IncomingWebhook/1/2"
        let bak = try write("notify:\n  url: \"\(teams)\"\n", backup())
        scrub(Self.day1)
        let first = try text(bak)
        XCTAssertFalse(first.contains("webhookb2"), first)
        XCTAssertTrue(first.contains("(was contoso.webhook.office.com)"), first)
        let inode = stat(bak).st_ino
        scrub(Self.day2)
        XCTAssertEqual(stat(bak).st_ino, inode)
    }

    /// A copy already there loses its web addresses in the daily pass, once.
    func testAnExistingCopyLosesItsWebAddresses() throws {
        let bak = try write(
            "# see https://docs.example.com/abc123\nthresholds:\n  stale_device_days: 45\n",
            backup())
        scrub(Self.day1)
        XCTAssertEqual(try text(bak), "# see <removed>\nthresholds:\n  stale_device_days: 45\n")
        let inode = stat(bak).st_ino
        scrub(Self.day2)
        XCTAssertEqual(stat(bak).st_ino, inode)
    }

    /// A copy 2.10 to 2.12 already scrubbed names the host with a scheme and `/…`: unchanged.
    func testAnAlreadyScrubbedCopyComesBackByteIdentical() {
        for host in ["contoso.webhook.office.com", "prod-1.westus.logic.azure.com",
                     "hooks.slack.com", "tsa.example.test"] {
            for end in ["\n  enabled: true\n", "\r\n  enabled: true\r\n", "\n", ""] {
                let text = "notify:\n  url: \"\"\n  # notify.url removed from this copy (was "
                    + "https://\(host)/…)" + end
                XCTAssertEqual(
                    ConfigService.scrubbedForBackup(Data(text.utf8)), Data(text.utf8),
                    "\(host) \(end.debugDescription)")
            }
        }
    }

    /// An address in a comment that carries more than its host is removed.
    func testAnAddressWithMoreThanItsHostIsRemovedFromACopy() throws {
        for host in ["tsa.example.test", "files.example.com"] {
            for address in [
                "\(host)/…/abc123", "\(host)/…?x=abc123", "\(host)/…#abc123", "\(host)/…,abc123",
                "\(host)/…)abc123", "\(host)/…)?x=abc123", "\(host)/…abc123)", "\(host)/…&abc123",
                "a:abc123@\(host)/…)", "abc123@\(host)/…", "\(host)?x=abc123/…)",
                "\(host)#abc123/…)",
            ].map({ "https://" + $0 }) {
                for text in [
                    "# was \(address)\norg: a\n", "# was \(address)", "org: a # \(address) b\n",
                ] {
                    let scrubbed = try XCTUnwrap(String(
                        data: ConfigService.scrubbedForBackup(Data(text.utf8)), encoding: .utf8))
                    XCTAssertFalse(scrubbed.contains("abc123"), "\(text) → \(scrubbed)")
                    XCTAssertTrue(scrubbed.contains("<removed>"), "\(text) → \(scrubbed)")
                }
            }
        }
    }

    /// A value that is not a web address is not hunted through the rest of the file.
    func testANonURLValueIsNotRemovedElsewhere() throws {
        let text = "notify:\n  url: \"none\"\nbranding:\n  org_name: none\n# none yet\n"
        let scrubbed = try XCTUnwrap(String(
            data: ConfigService.scrubbedForBackup(Data(text.utf8)), encoding: .utf8))
        XCTAssertTrue(scrubbed.contains("org_name: none\n# none yet\n"), scrubbed)
        XCTAssertFalse(scrubbed.contains("<removed>"), scrubbed)
    }

    // MARK: - Bytes

    /// Lines that are UTF-8 are redacted; a line that is not keeps its bytes.
    func testALogWithALineThatIsNotUTF8IsStillRedacted() throws {
        let log = logs.appendingPathComponent("a.20250101-120000.log")
        var bytes = Data("bad \u{0}".utf8)
        bytes.append(0xff)
        bytes.append(contentsOf: Data("\npassword=hunter22\n".utf8))
        try bytes.write(to: log)
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), Self.old]
        XCTAssertEqual(utimensat(AT_FDCWD, log.path, &times, 0), 0)
        scrub()
        var expected = Data("bad \u{0}".utf8)
        expected.append(0xff)
        expected.append(contentsOf: Data("\npassword=REDACTED_PASSWORD\n".utf8))
        XCTAssertEqual(try Data(contentsOf: log), expected)
    }

    func testACRLFLogKeepsItsLineEndings() throws {
        let log = try write("ok\r\npassword=hunter22\r\nBearer abcdefghijklmnopqrstuvwxyz0\r\n",
                            logs.appendingPathComponent("a.20250101-120000.log"))
        scrub()
        XCTAssertEqual(try text(log),
                       "ok\r\npassword=REDACTED_PASSWORD\r\nBearer REDACTED_BEARER\r\n")
    }

    // MARK: - C9 and links

    func testC9ALogOverTheLimitIsSkippedAndCounted() throws {
        let big = Self.dirtyLog + String(repeating: "x", count: BoundedFile.documentLimit)
        let log = try write(big, logs.appendingPathComponent("a.20250101-120000.log"))

        let lines = scrub()

        XCTAssertEqual(try text(log), big)
        XCTAssertEqual(lines, ["[warn] credential scrub: 1 files not checked (over the size "
            + "limit, a link, not a regular file or not downloaded); checked again tomorrow"])
        XCTAssertEqual(try text(marker), day(Self.day1))
    }

    /// A backup is a copy of config.yaml, so it is read up to config.yaml's own limit.
    func testABackupOverTheLogLimitIsStillScrubbed() throws {
        let padding = "# " + String(repeating: "x", count: BoundedFile.documentLimit) + "\n"
        let bak = try write(Self.configText + padding, backup())
        let lines = scrub()
        XCTAssertFalse(try text(bak).contains("hooks.slack.com/services/T0000"), "\(lines)")
    }

    func testALinkIsNeverFollowed() throws {
        let target = try write(Self.dirtyLog, outside.appendingPathComponent("target.log"))
        let link = logs.appendingPathComponent("a.20250101-120000.log")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let bakTarget = try write(Self.configText, outside.appendingPathComponent("bak"))
        try FileManager.default.createSymbolicLink(at: backup(), withDestinationURL: bakTarget)

        scrub()

        XCTAssertEqual(try text(target), Self.dirtyLog)
        XCTAssertEqual(try text(bakTarget), Self.configText)
        XCTAssertEqual(stat(link).st_mode & S_IFMT, S_IFLNK)
        XCTAssertEqual(stat(backup()).st_mode & S_IFMT, S_IFLNK)
    }

    func testALinkedLogsFolderIsNotUsed() throws {
        try FileManager.default.removeItem(at: logs)
        let target = try write(Self.dirtyLog, outside.appendingPathComponent("a.log"))
        try FileManager.default.createSymbolicLink(at: logs, withDestinationURL: outside)
        scrub()
        XCTAssertEqual(try text(target), Self.dirtyLog)
    }

    /// A workspace folder that is itself a link (a synced or moved root) is used where it leads.
    func testAWorkspaceReachedThroughALinkIsScrubbed() throws {
        let bak = try write(Self.configText, backup())
        let log = try write(Self.dirtyLog, logs.appendingPathComponent("a.20250101-120000.log"))
        let linked = outside.appendingPathComponent("linked-ws")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: workspace)

        ReportEngine.scrubCredentials(
            workspace: linked, dataDir: linked.appendingPathComponent("jamf-cli-data"),
            now: Self.day1, agentsDir: agents, stillHolds: { true }, onLine: { _ in })

        XCTAssertNotEqual(try text(bak), Self.configText)
        XCTAssertNotEqual(try text(log), Self.dirtyLog)
    }

    /// Under shared storage a peer can plant that link, so nothing is rewritten through it.
    func testAWorkspaceLinkOnSharedStorageIsNotScrubbedThrough() throws {
        let bak = try write(Self.configText, backup())
        let log = try write(Self.dirtyLog, logs.appendingPathComponent("a.20250101-120000.log"))
        let linked = outside.appendingPathComponent("linked-ws")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: workspace)
        let lines = Lines()

        ReportEngine.scrubCredentials(
            workspace: linked, dataDir: linked.appendingPathComponent("jamf-cli-data"),
            now: Self.day1, agentsDir: agents, stillHolds: { true },
            isSharedStorage: { _ in true }, onLine: lines.add)

        XCTAssertEqual(try text(bak), Self.configText)
        XCTAssertEqual(try text(log), Self.dirtyLog)
        XCTAssertEqual(lines.all.count, 1, "\(lines.all)")
        XCTAssertTrue(lines.all.first?.contains("link on shared storage") == true, "\(lines.all)")
        XCTAssertFalse(lines.all.joined().contains(outside.path), "\(lines.all)")
    }

    func testALinkedAutomationFolderIsRefusedAndSaidSo() throws {
        let automation = workspace.appendingPathComponent("automation")
        try FileManager.default.removeItem(at: automation)
        try FileManager.default.createDirectory(
            at: outside.appendingPathComponent("logs"), withIntermediateDirectories: true)
        let target = try write(Self.dirtyLog, outside.appendingPathComponent("logs/a.log"))
        try FileManager.default.createSymbolicLink(at: automation, withDestinationURL: outside)

        let lines = scrub()

        XCTAssertEqual(try text(target), Self.dirtyLog)
        XCTAssertTrue(lines.contains { $0.hasPrefix("[warn] automation/logs is not used") },
                      "\(lines)")
    }

    func testALinkedStateFolderGetsNoMarker() throws {
        let state = dataDir.appendingPathComponent("state")
        try FileManager.default.createSymbolicLink(at: state, withDestinationURL: outside)
        let bak = try write(Self.configText, backup())
        scrub()
        XCTAssertEqual(try text(bak), Self.configText, "no pass without its own state folder")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: outside.appendingPathComponent(ReportEngine.credentialScrubMarker).path))
    }

    func testOnlyLogFilesInTheLogsFolderAreRewritten() throws {
        let other = try write(Self.dirtyLog, logs.appendingPathComponent("notes.txt"))
        scrub()
        XCTAssertEqual(try text(other), Self.dirtyLog)
    }

    /// A folder over the listing cap is not walked; it is said, and tried again tomorrow.
    func testAnOverfullLogsFolderIsNotWalked() throws {
        let dirty = try write(Self.dirtyLog, logs.appendingPathComponent("a.log"))
        for index in 0..<LegacyResidueCleanup.maxEntries {
            try write("", logs.appendingPathComponent("x.\(index).log"))
        }
        let lines = scrub()
        XCTAssertEqual(try text(dirty), Self.dirtyLog)
        XCTAssertEqual(try text(marker), day(Self.day1))
        XCTAssertEqual(lines, ["[warn] credential scrub: not checked: logs (over 500 entries); "
            + "checked again tomorrow"])
    }

    /// A file that could not be read or written holds the marker, so the next collect retries.
    func testAFailedWriteHoldsTheMarker() throws {
        let log = try write(Self.dirtyLog, logs.appendingPathComponent("a.20250101-120000.log"))
        chmod(logs.path, 0o555)
        defer { chmod(logs.path, 0o755) }
        let lines = scrub()
        XCTAssertEqual(try text(log), Self.dirtyLog)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(lines, ["[warn] credential scrub: 1 files could not be checked; tried "
            + "again on the next collect"])
    }
}

/// The workspace passes run only while this process holds the tick lock: each place that
/// claims it binds `TickLock.bodyHoldsLock` true, and false when the claim was `.writeFailed`.
@MainActor
final class BodyHoldsLockTests: XCTestCase {

    private func lock(writable: Bool) -> TickLock {
        let dir = FileManager.default.temporaryDirectory
        let lock = TickLock(url: writable
            ? dir.appendingPathComponent("tick-\(UUID().uuidString).lock")
            : dir.appendingPathComponent("missing-\(UUID().uuidString)/tick.lock"))
        addTeardownBlock { try? FileManager.default.removeItem(at: lock.url) }
        return lock
    }

    func testHoldingForRunBindsItOnlyWithTheLock() async throws {
        XCTAssertFalse(TickLock.bodyHoldsLock)
        let held = await lock(writable: true).holdingForRun { TickLock.bodyHoldsLock }
        XCTAssertEqual(held, true)
        let unheld = await lock(writable: false).holdingForRun { TickLock.bodyHoldsLock }
        XCTAssertEqual(unheld, false)
    }

    /// A hold the heartbeat gave up no longer counts as holding the lock.
    func testAGivenUpHoldNoLongerCounts() async throws {
        let seen = await lock(writable: true).holdingForRun(
            beatEvery: .milliseconds(10), limit: .milliseconds(30)
        ) { () -> [Bool] in
            let before = TickLock.bodyHoldsLock
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while TickLock.bodyHoldsLock, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            return [before, TickLock.bodyHoldsLock]
        }
        XCTAssertEqual(seen, [true, false])
    }

    func testTheBridgeHoldsBindItOnlyWithTheLock() async throws {
        _ = useTemporaryTickLock()
        let collect = try await CLIBridge.holdingTickLock { TickLock.bodyHoldsLock }
        let generate = try await CLIBridge.holdingGenerate {
            try await CLIBridge.holdingTickLock { TickLock.bodyHoldsLock }
        }
        let unwritable = lock(writable: false)
        CLIBridge.tickLock = { unwritable }
        let unlockedCollect = try await CLIBridge.holdingTickLock { TickLock.bodyHoldsLock }
        let unlockedGenerate = try await CLIBridge.holdingGenerate { TickLock.bodyHoldsLock }
        XCTAssertEqual([collect, generate, unlockedCollect, unlockedGenerate],
                       [true, true, false, false])
    }
}

/// End to end through a real entry point: the CLI's `collect` holds the tick lock through
/// `CLIRun.exclusively`, so the trailing pass runs and the workspace is cleaned.
final class CredentialScrubWiringTests: XCTestCase {

    func testTheCLICollectRunsThePassUnderItsLock() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CredentialScrubWiring-\(UUID().uuidString)", isDirectory: true)
        let profile = "scrubwire"
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let dirty = "notify:\n  url: \"https://hooks.slack.com/services/T0/B0/abcdef\"\n"
        let bak = workspace.appendingPathComponent("config.yaml.bak-20250101-120000")
        try dirty.write(to: bak, atomically: true, encoding: .utf8)
        let lock = TickLock(url: root.appendingPathComponent(".tick.lock"))

        try await CLIRun.exclusively(profile: profile, lock: lock) {
            try await Collect.perform(
                profile: profile, tiers: [.refresh], force: true, config: nil,
                proCollect: { _, _, _, _, _, _, _ in .collected })
        }

        XCTAssertNotEqual(try String(contentsOf: bak, encoding: .utf8), dirty)
        let marker = try WorkspacePaths.stateDir(for: profile)
            .appendingPathComponent(ReportEngine.credentialScrubMarker)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    private static let namesSnapshot = #"""
        [{"id":"1","general":{"name":"Mac-A","lastLoggedInUsernameMdm":"placeholder-user"},
          "userAndLocation":{"username":"placeholder-user","realname":"Placeholder Name"}}]
        """#

    /// A local workspace the automatic account-name pass would reduce (readable config.yaml,
    /// a snapshot holding account names), plus the dirty backup the scrub would clean.
    private func makeReducibleWorkspace(
        _ profile: String, peer: Bool
    ) throws -> (bak: URL, dirty: String, lock: TickLock) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScrubPeer-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        let automation = workspace.appendingPathComponent("automation", isDirectory: true)
        let computers = workspace.appendingPathComponent("jamf-cli-data/computers", isDirectory: true)
        try FileManager.default.createDirectory(at: automation, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: computers, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try "jamf_cli:\n  profile: \"\(profile)\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        try Data(Self.namesSnapshot.utf8).write(
            to: computers.appendingPathComponent("computers_2026-01-01T000000.json"))
        let dirty = "notify:\n  url: \"https://hooks.slack.com/services/T0/B0/abcdef\"\n"
        let bak = workspace.appendingPathComponent("config.yaml.bak-20250101-120000")
        try dirty.write(to: bak, atomically: true, encoding: .utf8)
        if peer {
            let claim = SharedWorkspace.Claim(
                host: .init(id: "other-mac-id", name: "Other Mac"), operation: "merge",
                startedAt: Date(), expiresAt: Date().addingTimeInterval(1800), pid: 1,
                appVersion: "test")
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(claim).write(
                to: automation.appendingPathComponent(SharedWorkspace.claimFilename))
        }
        return (bak, dirty, TickLock(url: root.appendingPathComponent(".tick.lock")))
    }

    private func routedCollect(
        _ profile: String, lock: TickLock, lines: OSAllocatedUnfairLock<[String]>
    ) async throws {
        try await CLIRun.exclusively(profile: profile, lock: lock) {
            try await CollectRouter.run(
                workspace: try WorkspaceID(validating: profile), tiers: [.refresh], force: true,
                config: nil,
                proCollect: { _, _, _, _, _, _, _ in .collected },
                gate: { _, _, _, _, _, _ in .proceed(holdsClaim: false, coordinating: false) },
                onLine: { line in lines.withLock { $0.append(line.text) } })
        }
    }

    /// Control for the peer test: with no claim the same workspace is scrubbed and the
    /// automatic account-name pass writes its result file.
    func testWithoutAPeerBothPassesRun() async throws {
        let profile = "scrubnopeer"
        let (bak, dirty, lock) = try makeReducibleWorkspace(profile, peer: false)
        try await routedCollect(profile, lock: lock, lines: OSAllocatedUnfairLock(initialState: []))

        XCTAssertNotEqual(try String(contentsOf: bak, encoding: .utf8), dirty)
        let result = try WorkspacePaths.stateDir(for: profile)
            .appendingPathComponent(ReportEngine.accountNamesResultFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.path))
    }

    /// A peer holds the shared-workspace claim (a forced run proceeds beside it without holding
    /// one): both passes wait, write no day marker or result and say so.
    func testAPeersLiveClaimDefersTheScrubWithoutAMarker() async throws {
        let profile = "scrubpeer"
        let (bak, dirty, lock) = try makeReducibleWorkspace(profile, peer: true)
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        try await routedCollect(profile, lock: lock, lines: lines)

        XCTAssertEqual(try String(contentsOf: bak, encoding: .utf8), dirty, "left as it was")
        let marker = try WorkspacePaths.stateDir(for: profile)
            .appendingPathComponent(ReportEngine.credentialScrubMarker)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertEqual(lines.withLock {
            $0.filter {
                $0.hasPrefix(
                    "[info] credential scrub, account-name, stale history and change log passes "
                        + "skipped")
            }
        }.count, 1)
        let result = try WorkspacePaths.stateDir(for: profile)
            .appendingPathComponent(ReportEngine.accountNamesResultFile)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.path),
                       "the account-name pass waits for the peer too")
    }

    /// The app's own merge, a link back at the old name, then the target's collect.
    func testALinkBackToAMergedFolderKeepsItsWebhook() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScrubLink-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        let url = { root.appendingPathComponent($0) }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        for name in ["Cloud", "OnPrem"] {
            try FileManager.default.createDirectory(
                at: url("\(name)/jamf-cli-data"), withIntermediateDirectories: true)
            try ("jamf_cli:\n  profile: \"\(name)\"\nnotify:\n  enabled: true\n  provider: slack\n"
                + "  url: \"https://hooks.slack.com/services/T0/B0/abcdefABCDEF1234\"\n").write(
                    to: url("\(name)/config.yaml"), atomically: true, encoding: .utf8)
        }
        let plan = try WorkspaceMergePlan.make(source: "Cloud", target: "OnPrem", root: root)
        try await WorkspaceMergeExecutor.run(
            WorkspaceMergeJournal(plan: plan, done: 0), deps: .init(
                hold: { try await $0() }, acquireClaim: { _ in .acquire }, releaseClaim: { _ in },
                writePlatformSlot: { _, _ in }, copyBenchmarks: { _, _ in },
                retargetSchedules: { _, _, _ in }, rewritePolicy: { _, _, _ in },
                forgetTiming: { _ in },
                appSupport: url(".app-support")))
        let name = URL(fileURLWithPath: plan.mergedFolder).lastPathComponent
        try FileManager.default.createSymbolicLink(
            atPath: url("Cloud").path, withDestinationPath: "_merged/\(name)/workspace")
        let before = try String(contentsOf: url("Cloud/config.yaml"), encoding: .utf8)

        try await routedCollect(
            "OnPrem", lock: TickLock(url: url(".tick.lock")),
            lines: OSAllocatedUnfairLock(initialState: []))

        XCTAssertEqual(try String(contentsOf: url("Cloud/config.yaml"), encoding: .utf8), before)
        XCTAssertTrue(NotifyConfigLoader.load(profile: "Cloud").isUsable)
    }
}
