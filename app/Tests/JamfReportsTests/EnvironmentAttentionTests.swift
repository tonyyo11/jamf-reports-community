import XCTest
@testable import JamfReports

/// A workspace whose `profiles:` block nothing can run for makes no backup, collect or report, and
/// no run record says so. Needs attention does, where a schedule on this Mac covers it.
final class EnvironmentAttentionTests: XCTestCase {
    private var root: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-cannot-run-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func workspace(_ name: String, _ yaml: String) throws {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try yaml.write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
    }

    private func schedule(
        for profile: String? = nil, excluding: [String]? = nil, enabled: Bool = true,
        mode: Schedule.RunMode = .jamfCLIFull
    ) -> Schedule {
        var made = Schedule(
            name: "daily", profile: profile ?? "other", schedule: "Daily 06:00", cadence: "daily",
            mode: mode, next: "—", last: "—", lastStatus: .ok, artifacts: [], enabled: enabled,
            launchAgentLabel: "com.example.daily")
        if profile == nil { made.multiTarget = MultiTarget(scope: .all) }
        made.excludedProfiles = excluding
        return made
    }

    private func items(_ profiles: [String], _ schedules: [Schedule]) -> [AttentionItem] {
        EnvironmentAttention.items(profiles: profiles, now: now, schedules: schedules)
    }

    /// The first shape is what Disconnect left in a Protect-only workspace before 3.0, the second
    /// what Reconnect did with the name its form held.
    func testEachBlockThatCannotRunIsListedByWorkspace() throws {
        try workspace("disconnected", "profiles: {}\n")
        try workspace("renamed", "profiles:\n  protect: protect\n")
        try workspace("both", "profiles:\n  jamf_pro: both\n  jamf_school: both\n")
        try workspace("fine", "profiles:\n  jamf_pro: fine\n")
        try workspace("old", "jamf_cli:\n  data_dir: jamf-cli-data\n")
        let names = ["disconnected", "renamed", "both", "fine", "old", "unassigned"]
        let found = items(names, [schedule()])
        XCTAssertEqual(found.map(\.profile), ["disconnected", "renamed", "both"])
        for item in found {
            XCTAssertEqual(item.code, .environmentCannotRun)
            XCTAssertTrue(item.message.hasPrefix("Nothing runs for \(item.profile): "), item.message)
            XCTAssertLessThan(item.message.count, AttentionItem.maxMessageLength, "not cut")
        }
        let renamed = try XCTUnwrap(found.first { $0.profile == "renamed" }).message
        XCTAssertTrue(renamed.contains("profiles.protect"), renamed)
        XCTAssertFalse(renamed.contains(": protect"), "the other login is not named")
        XCTAssertEqual(AttentionCode.environmentCannotRun.destination, .configDoctor)
    }

    func testOnlyAScheduleThatWouldRunItRaisesIt() throws {
        try workspace("ws", "profiles: {}\n")
        XCTAssertEqual(items(["ws"], [schedule(for: "ws")]).count, 1)
        for quiet in [
            [], [schedule(for: "another")], [schedule(excluding: ["ws"])],
            [schedule(enabled: false)], [schedule(for: "ws", mode: .jamfCLIOnly)],
        ] {
            XCTAssertEqual(items(["ws"], quiet), [])
        }
    }

    /// Tied to the names in the block, whatever the date of the file, and over once the workspace
    /// has run again.
    func testADismissalHoldsForThatBlockUntilItIsPutRight() throws {
        let defaults = try XCTUnwrap(InMemoryDefaults(suiteName: "jrc-cannot-run"))
        /// Whether the item of `ws` with this block, in a file always dated the same, is hidden.
        func hidden(_ block: String) throws -> Bool {
            try workspace("ws", block)
            try FileManager.default.setAttributes(
                [.modificationDate: now],
                ofItemAtPath: root.appendingPathComponent("ws/config.yaml").path)
            let open = items(["ws"], [schedule()])
            AttentionDismissals.forgetCleared(open, profiles: ["ws"], in: defaults)
            return AttentionDismissals.isDismissed(try XCTUnwrap(open.first), in: defaults)
        }
        let empty = "profiles: {}\n"
        XCTAssertFalse(try hidden(empty))
        AttentionDismissals.dismiss(items(["ws"], [schedule()]), in: defaults)
        XCTAssertTrue(try hidden(empty))
        XCTAssertTrue(try hidden("display:\n  percent_decimals: 1\n" + empty), "the same block")
        XCTAssertFalse(try hidden("profiles:\n  protect: another\n"), "another block")

        AttentionDismissals.dismiss(items(["ws"], [schedule()]), in: defaults)
        XCTAssertFalse(try hidden("profiles:\n  protect: third\n"), "the same refusal")

        // Each name counts, those that do not decide the refusal too.
        let base = "profiles:\n  jamf_pro: other\n"
        let keys = try ["", "  platform: x\n", "  protect: x\n", "  security_cloud: x\n"].map {
            try workspace("ws", base + $0)
            return try XCTUnwrap(items(["ws"], [schedule()]).first?.dismissKey)
        } + ["jamf_school: other", "jamf_school: another"].map {
            try workspace("ws", "profiles:\n  \($0)\n")
            return try XCTUnwrap(items(["ws"], [schedule()]).first?.dismissKey)
        }
        XCTAssertEqual(Set(keys).count, keys.count)

        try workspace("ws", empty)
        AttentionDismissals.dismiss(items(["ws"], [schedule()]), in: defaults)
        try workspace("ws", "profiles:\n  jamf_pro: ws\n")
        AttentionDismissals.forgetCleared([], profiles: ["another"], in: defaults)
        XCTAssertTrue(try hidden(empty), "nobody looked at this one")
        AttentionDismissals.forgetCleared([], profiles: ["ws"], in: defaults)
        XCTAssertFalse(try hidden(empty), "put right, and then the same again")
    }

    /// The app may be closed while the block is right: a run that finds it right ends the
    /// dismissal, and one that is refused keeps it.
    func testAScheduledRunEndsTheDismissalOfWhatWasPutRight() async throws {
        let empty = "profiles: {}\n"
        addTeardownBlock { AppSupport.defaults.removeObject(forKey: AttentionDismissals.key) }
        func hiddenAfterARun(of block: String) async throws -> Bool {
            try workspace("ws", empty)
            AttentionDismissals.dismiss(items(["ws"], [schedule()]))
            try workspace("ws", block)
            _ = await runSchedule(schedule(for: "ws", mode: .snapshotOnly), verbose: false)
            try workspace("ws", empty)
            return AttentionDismissals.isDismissed(
                try XCTUnwrap(items(["ws"], [schedule()]).first))
        }
        let refused = try await hiddenAfterARun(of: empty)
        let unread = try await hiddenAfterARun(of: "profiles: [\n")
        let right = try await hiddenAfterARun(of: "profiles:\n  jamf_pro: ws\n")
        XCTAssertEqual([refused, unread, right], [true, true, false])

        AttentionDismissals.dismiss(items(["ws"], [schedule()]))
        let folder = root.appendingPathComponent("ws"), away = root.appendingPathComponent("away")
        try FileManager.default.moveItem(at: folder, to: away)
        EnvironmentAttention.noteRun(profile: "ws", config: nil)
        try FileManager.default.moveItem(at: away, to: folder)
        XCTAssertTrue(AttentionDismissals.isDismissed(
            try XCTUnwrap(items(["ws"], [schedule()]).first)), "a share that was away")
    }

    /// The list the app shows has to hold the workspace, or the item is never asked for and nobody
    /// can open it to put it right: jamf-cli says its login is a Protect one, which is no workspace.
    func testAWorkspaceThatLostItsLoginIsStillListedAndNotRun() throws {
        try workspace("disconnected", "profiles: {}\n")
        try workspace("renamed", "profiles:\n  protect: protect\n")
        try workspace("leftover", "jamf_cli:\n  data_dir: jamf-cli-data\n")
        let logins = ["disconnected", "renamed", "leftover", "unassigned"].map { name in
            var login = JamfCLIProfile(name: name, url: "", schedules: 0, status: .ok)
            login.product = .protect
            return login
        }
        let listed = ProfileService.droppingPairedProductProfiles(logins)
        XCTAssertEqual(listed.map(\.name), ["disconnected", "renamed"])
        XCTAssertEqual(ProfileService.runnableWorkspaces(listed, excluding: []).map(\.name), [])
        XCTAssertEqual(
            items(listed.map(\.name), [schedule()]).map(\.profile), ["disconnected", "renamed"])
    }

    /// The button opens the Doctor of the workspace the item is about.
    func testTheButtonOpensThatWorkspacesDoctor() throws {
        try workspace("ws", "profiles: {}\n")
        let found = items(["ws"], [schedule()])
        XCTAssertEqual(
            GlobalHealthBanner.primaryAction(freshness: [], canCollect: true, attention: found),
            .openConfigDoctor)
        XCTAssertEqual(GlobalHealthBanner.doctorWorkspace(attention: found, leads: true), "ws")
        XCTAssertNil(GlobalHealthBanner.doctorWorkspace(attention: found, leads: false))
        XCTAssertNil(GlobalHealthBanner.doctorWorkspace(attention: [], leads: true))
    }

    /// An all-workspaces run still runs the others and says why it leaves this one out.
    func testAnAllWorkspacesRunLeavesItOutWithTheReason() throws {
        try workspace("ws", "profiles: {}\n")
        try workspace("fine", "profiles:\n  jamf_pro: fine\n")
        var login = JamfCLIProfile(name: "ws", url: "", schedules: 0, status: .ok)
        login.product = .protect
        let fine = JamfCLIProfile(name: "fine", url: "", schedules: 0, status: .ok)
        XCTAssertEqual(
            ProfileService.runnableWorkspaces([login, fine], excluding: []).map(\.name), ["fine"])
        XCTAssertTrue(
            ProfileService.skippedReason(login).contains("names neither profiles.jamf_pro"),
            ProfileService.skippedReason(login))
    }
}
