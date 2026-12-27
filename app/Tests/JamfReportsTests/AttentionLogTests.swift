import XCTest
@testable import JamfReports

/// Attention items (2.11): kept in status files, coalesced per code, cleared by the check that
/// passes, and never written into a workspace a run refused.
final class AttentionLogTests: XCTestCase {
    nonisolated(unsafe) private var root: URL!
    private let profile = "attn"

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("attention-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workspaces.appendingPathComponent(profile).appendingPathComponent("automation"),
            withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func automation() throws -> URL {
        try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("automation", isDirectory: true)
    }

    private func at(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_790_000_000 + seconds)
    }

    /// One run: `body` inside a log for `profile`, committed at `now`.
    private func run(
        into status: String? = nil, usesAppRecord: Bool = true, now: Date,
        _ body: () -> Void
    ) throws {
        let log = AttentionLog(profile: profile, usesAppRecord: usesAppRecord)
        if let status {
            log.record(into: try automation().appendingPathComponent("\(status)_status.json"),
                       runLog: "\(status).20261020-090000.log")
        }
        AttentionLog.$current.withValue(log) { body() }
        log.commit(now: now)
    }

    private func item(_ code: AttentionCode, profile: String? = nil, seen: Date) -> AttentionItem {
        AttentionItem(code: code, message: code.rawValue, firstSeen: seen, lastSeen: seen,
                      count: 1, profile: profile ?? self.profile, runLog: nil)
    }

    // MARK: - Merging

    func testARepeatCountsUpAndKeepsTheFirstSighting() {
        let first = AttentionItem.merging(
            [], [.schoolZeroDevices: .raised("a")], profile: profile, runLog: "1.log", now: at(0))
        let again = AttentionItem.merging(
            first, [.schoolZeroDevices: .raised("b")], profile: profile, runLog: "2.log",
            now: at(3600))
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(again[0].count, 2)
        XCTAssertEqual(again[0].firstSeen, at(0))
        XCTAssertEqual(again[0].lastSeen, at(3600))
        XCTAssertEqual(again[0].message, "b")
        XCTAssertEqual(again[0].runLog, "2.log")
    }

    func testACountAtTheTopStopsThereInsteadOfOverflowing() {
        var top = item(.schoolZeroDevices, seen: at(0))
        top.count = Int.max
        let merged = AttentionItem.merging(
            [top], [.schoolZeroDevices: .raised("a")], profile: profile, runLog: nil, now: at(1))
        XCTAssertEqual(merged[0].count, AttentionItem.maxCount)
    }

    func testAPlantedCountIsClampedWhenReadAndARepeatAfterItDoesNotCrash() throws {
        let planted = #"{"code":"eaSnapshotUnreadable","message":"x","count":9223372036854775807,"#
            + #""profile":"attn","first_seen":"2026-10-20T08:00:00Z","#
            + #""last_seen":"2026-10-20T09:00:00Z"}"#
        let negative = #"{"code":"schoolZeroDevices","message":"x","count":-5,"profile":"attn","#
            + #""first_seen":"2026-10-20T08:00:00Z","last_seen":"2026-10-20T09:00:00Z"}"#
        try Data((#"{"label":"peer","attention_at":1790000000,"#
            + #""attention":[\#(planted),\#(negative)]}"#).utf8).write(to: try automation().appendingPathComponent("peer_status.json"))
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.count),
                       [AttentionItem.maxCount, 1])
        try run(into: "mine", now: at(60)) {
            AttentionLog.raise(.eaSnapshotUnreadable, "again")
        }
        let item = AttentionLog.openItems(profile: profile)
            .first { $0.code == .eaSnapshotUnreadable }
        XCTAssertEqual(item?.count, AttentionItem.maxCount)
        XCTAssertEqual(item?.message, "again")
    }

    /// A scheduled run whose recorder could not open its log has no status file of its own: the
    /// item goes into the one its label names, and the next run that records clears it.
    func testARunThatCouldNotWriteItsRunLogRaisesAnItemUntilARecordedRunClearsIt() throws {
        let label = "\(LaunchAgentWriter.labelPrefix).attn.daily"
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try run(usesAppRecord: false, now: at(0)) {
            AttentionLog.raiseRunLogNotWritten(workspace: workspace, label: label)
        }
        let open = AttentionLog.openItems(profile: profile)
        XCTAssertEqual(open.map(\.code), [.runLogNotWritten])
        XCTAssertNil(open.first?.runLog, "no run log was written to name")
        XCTAssertEqual(AttentionCode.runLogNotWritten.destination, .runHistory)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: try automation().appendingPathComponent("\(label)_status.json").path))

        try run(into: "daily", usesAppRecord: false, now: at(100)) {
            AttentionLog.clear(.runLogNotWritten)
        }
        XCTAssertTrue(AttentionLog.openItems(profile: profile).isEmpty)
    }

    /// The label names a file: one that is not a label this app wrote names nothing.
    func testAnInvalidLabelRaisesNothingAndWritesNoFile() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try run(usesAppRecord: false, now: at(0)) {
            AttentionLog.raiseRunLogNotWritten(workspace: workspace, label: "../escape")
        }
        XCTAssertTrue(AttentionLog.openItems(profile: profile).isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(
            atPath: try automation().path), [])
    }

    func testAClearRemovesOnlyThatCodeOfThatProfile() {
        let open = [item(.schoolZeroDevices, seen: at(0)), item(.webhookRejected, seen: at(0)),
                    item(.schoolZeroDevices, profile: "other", seen: at(0))]
        let merged = AttentionItem.merging(
            open, [.schoolZeroDevices: .cleared], profile: profile, runLog: nil, now: at(1))
        XCTAssertEqual(merged.map(\.code), [.webhookRejected, .schoolZeroDevices])
        XCTAssertEqual(merged.last?.profile, "other")
    }

    func testAMessageCarriesNoURL() {
        let text = "webhook rejected (HTTP 404) posting to "
            + "https://hooks.example.test/incoming/abc?sig=s3cr3t"
        let clean = AttentionItem.sanitized(text, profile: profile)
        XCTAssertTrue(clean.contains("HTTP 404"), clean)
        XCTAssertFalse(clean.contains("://"), clean)
        XCTAssertFalse(clean.contains("hooks.example.test"), clean)
        XCTAssertFalse(clean.contains("s3cr3t"), clean)
    }

    // MARK: - Persistence

    func testARunsItemsLandInItsStatusFileCoalesceAndALaterPassingCheckClearsThem() throws {
        try run(into: "a", now: at(0)) { AttentionLog.raise(.schoolZeroDevices, "0 devices") }
        var open = AttentionLog.openItems(profile: profile)
        XCTAssertEqual(open.map(\.code), [.schoolZeroDevices])
        XCTAssertEqual(open.first?.runLog, "a.20261020-090000.log")
        let file = try automation().appendingPathComponent("a_status.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        try run(into: "b", now: at(3600)) { AttentionLog.raise(.schoolZeroDevices, "0 devices") }
        open = AttentionLog.openItems(profile: profile)
        XCTAssertEqual(open.count, 1, "an hourly repeat is one item")
        XCTAssertEqual(open.first?.count, 2)
        XCTAssertEqual(open.first?.firstSeen, at(0))
        XCTAssertEqual(open.first?.lastSeen, at(3600))

        // A GUI collect, which writes the app record, lands devices.
        try run(now: at(7200)) { AttentionLog.clear(.schoolZeroDevices) }
        XCTAssertTrue(AttentionLog.openItems(profile: profile).isEmpty)
    }

    /// The items worked out at each refresh are never logged, so one in a status file is not shown.
    func testAStatusFileHoldsNoItemThatIsWorkedOut() throws {
        try run(into: "a", now: at(0)) {
            for code in AttentionDismissals.workedOut { AttentionLog.raise(code, "planted") }
            AttentionLog.raise(.schoolZeroDevices, "0 devices")
        }
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.schoolZeroDevices])
    }

    func testAPeerWithAClockAheadCannotHideThisMacsLaterCommits() throws {
        // A peer stamped its set an hour ahead of this Mac's clock.
        let peer = #"{"code":"schoolZeroDevices","message":"0","count":1,"profile":"attn","#
            + #""first_seen":"2026-10-20T08:00:00Z","last_seen":"2026-10-20T08:00:00Z"}"#
        try Data((#"{"label":"peer","attention_at":\#(at(3600).timeIntervalSince1970),"#
            + #""attention":[\#(peer)]}"#).utf8)
            .write(to: try automation().appendingPathComponent("peer_status.json"))

        try run(into: "a", now: at(0)) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
        XCTAssertEqual(Set(AttentionLog.openItems(profile: profile).map(\.code)),
                       [.schoolZeroDevices, .webhookRejected], "the raise is not lost")
        try run(into: "b", now: at(60)) { AttentionLog.clear(.webhookRejected) }
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.schoolZeroDevices],
                       "nor is the clear")
    }

    /// A peer's status file, with keys of its own beside the attention ones.
    private func writePeer(ahead: Double, _ items: [String]) throws {
        try writePeer(stamp: "\(Date().timeIntervalSince1970 + ahead)", items)
    }

    private func writePeer(
        stamp: String, _ items: [String], name: String = "peer"
    ) throws {
        try Data((#"{"label":"peer","exit_code":3,"attention_at":"# + stamp
            + #","attention":["# + items.joined(separator: ",") + "]}").utf8)
            .write(to: try automation().appendingPathComponent("\(name)_status.json"))
    }

    private func planted(
        _ code: AttentionCode, _ message: String = "x", profile: String? = nil
    ) -> String {
        #"{"code":"\#(code.rawValue)","message":"\#(message)","count":1,"#
            + #""profile":"\#(profile ?? self.profile)","#
            + #""first_seen":"2026-10-20T08:00:00Z","last_seen":"2099-10-20T08:00:00Z"}"#
    }

    private func status(_ name: String) throws -> [String: Any] {
        let url = try automation().appendingPathComponent("\(name)_status.json")
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// As `days` later: every stamp in the folder is that much older.
    private func letPass(days: Double) throws {
        let folder = try automation()
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let url = folder.appendingPathComponent(name)
            var json = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            guard let at = json["attention_at"] as? Double else { continue }
            json["attention_at"] = at - days * 86_400
            try JSONSerialization.data(withJSONObject: json).write(to: url)
        }
    }

    /// A set from a Mac whose clock is ahead is shown, and the next commit takes it over with the
    /// real time, whatever its stamp: by minutes, by days, or one no clock could have made.
    func testASetStampedAheadIsShownAndTakenOverByTheNextCommit() throws {
        let day: Double = 86_400
        for ahead in [300, 0.9 * day, 1.1 * day, 3 * day, 3e10, 1e15] {
            let what = "\(ahead) s ahead"
            try writePeer(ahead: ahead, [planted(.schoolZeroDevices)])
            XCTAssertEqual(
                AttentionLog.openItems(profile: profile).map(\.code), [.schoolZeroDevices], what)
            try run(into: "a", now: Date()) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
            XCTAssertEqual(
                Set(AttentionLog.openItems(profile: profile).map(\.code)),
                [.schoolZeroDevices, .webhookRejected], what)
            let at = try XCTUnwrap(try status("a")["attention_at"] as? Double)
            XCTAssertLessThan(at, Date().timeIntervalSince1970 + day, what)
            XCTAssertGreaterThan(at, Date().timeIntervalSince1970 - 60, "not older: \(what)")
            // Either file alone holds the merged set, whichever a sync brings first.
            let peer = try status("peer")
            XCTAssertEqual((peer["attention"] as? [Any])?.count, ahead > day ? 2 : 1, what)
            XCTAssertLessThan(
                try XCTUnwrap(peer["attention_at"] as? Double),
                Date().timeIntervalSince1970 + day, what)
            XCTAssertEqual(peer["exit_code"] as? Int, 3, "the run's own record stays: \(what)")
            try run(into: "a", now: Date()) { AttentionLog.clear(.webhookRejected) }
            XCTAssertEqual(
                AttentionLog.openItems(profile: profile).map(\.code), [.schoolZeroDevices], what)
            try FileManager.default.removeItem(
                at: try automation().appendingPathComponent("a_status.json"))
        }
    }

    /// A stamp no clock writes is taken over like any other ahead.
    func testAStampNoClockWritesIsTakenOverByTheNextCommit() throws {
        let largest = Double.greatestFiniteMagnitude
        let stamps = [
            "1e12", "2e12", "1e300", "\(largest.nextDown)", "\(largest)", "18446744073709551615",
            "999999999999.99999999999999999999", "0", "-1", "-1e300",
        ]
        for stamp in stamps {
            try writePeer(stamp: stamp, [planted(.schoolZeroDevices)])
            XCTAssertEqual(
                AttentionLog.openItems(profile: profile).map(\.code), [.schoolZeroDevices], stamp)
            try run(into: "a", now: Date()) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
            XCTAssertEqual(
                Set(AttentionLog.openItems(profile: profile).map(\.code)),
                [.schoolZeroDevices, .webhookRejected], stamp)
            for name in ["a", "peer"] {
                XCTAssertLessThan(
                    try XCTUnwrap(try status(name)["attention_at"] as? Double),
                    Date().timeIntervalSince1970 + 60, "\(name), \(stamp)")
            }
            try run(into: "a", now: Date()) { AttentionLog.clear(.schoolZeroDevices) }
            XCTAssertEqual(
                AttentionLog.openItems(profile: profile).map(\.code), [.webhookRejected], stamp)
            try FileManager.default.removeItem(
                at: try automation().appendingPathComponent("a_status.json"))
        }
    }

    /// A value that cannot be written back is null after it, and the rest of the record stays.
    func testAValueThatCannotBeWrittenBackStopsNoCommit() throws {
        let file = try automation().appendingPathComponent("a_status.json")
        try Data(#"{"label":"a","exit_code":3,"odd":-1e999,"attention_at":-1e999}"#.utf8)
            .write(to: file)
        try run(into: "a", now: Date()) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.webhookRejected])
        let written = try status("a")
        XCTAssertEqual(written["exit_code"] as? Int, 3)
        XCTAssertTrue(written["odd"] is NSNull)
    }

    /// A number JSON cannot hold, which its reader takes (`-1e999`), stops no commit that rewrites
    /// the file, wherever it stands: the rest of the record and the other items stay.
    func testANumberJSONCannotHoldInTheRewrittenFileStopsNoCommit() throws {
        let odd = planted(.schoolZeroDevices).replacingOccurrences(
            of: #""count":1"#, with: #""count":1,"odd":-1e999"#)
        try writePeer(ahead: -60, [odd, planted(.webhookRejected)])
        let file = try automation().appendingPathComponent("peer_status.json")
        let record: [String: Any] = ["exit_code": 4, "odd": -Double.infinity]
        try ScheduledRunRecorder.replaceStatusFile(
            at: file, with: record.merging(AttentionLog.storedKeys(in: file)) { run, _ in run })
        XCTAssertTrue(
            AttentionLog.openItems(profile: profile).map(\.code).contains(.webhookRejected))
        try run(into: "peer", now: Date()) { AttentionLog.raise(.runLogNotWritten, "x") }
        let written = try status("peer")
        XCTAssertEqual(written["exit_code"] as? Int, 4)
        XCTAssertTrue(written["odd"] is NSNull)
        XCTAssertTrue(AttentionLog.openItems(profile: profile).map(\.code)
            .contains(.runLogNotWritten))
    }

    /// A set more than a year ahead stands behind the others and none of its items is lost.
    func testASetPastTheLimitBesideANewerOneKeepsItsItems() throws {
        try run(into: "a", now: Date()) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
        try writePeer(ahead: 400 * 86_400, [planted(.schoolZeroDevices)])
        XCTAssertEqual(
            Set(AttentionLog.openItems(profile: profile).map(\.code)),
            [.schoolZeroDevices, .webhookRejected])
        try run(into: "b", now: Date()) { AttentionLog.clear(.webhookRejected) }
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.schoolZeroDevices])
        try run(into: "a", now: Date()) { AttentionLog.clear(.schoolZeroDevices) }
        XCTAssertTrue(AttentionLog.openItems(profile: profile).isEmpty)
    }

    /// Every such set, however many there are.
    func testSeveralSetsPastTheLimitAllKeepTheirItems() throws {
        let now = Date().timeIntervalSince1970
        try run(into: "a", now: Date()) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
        try writePeer(stamp: "\(now + 400 * 86_400)", [planted(.schoolZeroDevices)])
        try writePeer(stamp: "\(now + 500 * 86_400)", [planted(.runLogNotWritten)], name: "other")
        XCTAssertEqual(
            Set(AttentionLog.openItems(profile: profile).map(\.code)),
            [.schoolZeroDevices, .webhookRejected, .runLogNotWritten])
    }

    /// A clock half a day fast is believed, so the commit that puts another file right is stamped
    /// after that set too.
    func testACommitBesideAFileAheadStandsAfterEverySetItBelieves() throws {
        let now = Date().timeIntervalSince1970
        try writePeer(stamp: "\(now - 3600)", [], name: "old")
        try writePeer(stamp: "\(now + 43_200)", [planted(.webhookRejected)], name: "fast")
        try writePeer(
            stamp: "\(now + 3 * 86_400)", [planted(.webhookRejected), planted(.schoolZeroDevices)])
        try run(into: "a", now: Date()) { AttentionLog.clear(.webhookRejected) }
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.schoolZeroDevices])
    }

    /// Another Mac's file written while a commit puts the ones ahead right keeps what it says.
    func testAFileAnotherMacWritesMeanwhileIsLeftAlone() throws {
        let now = Date().timeIntervalSince1970
        for index in 0..<200 {
            try writePeer(stamp: "\(now + 200_000 + Double(index))", [], name: "ahead\(index)")
        }
        // Put right last, so there is time to write it after this run's own file is there.
        let last = try automation().appendingPathComponent("last_status.json")
        try writePeer(stamp: "\(now + 300_000)", [], name: "last")
        let own = try automation().appendingPathComponent("a_status.json").path
        let theirs = Data((#"{"label":"last","attention_at":\#(now),"attention":["#
            + planted(.schoolZeroDevices) + "]}").utf8)
        let written = expectation(description: "the other Mac wrote its file")
        Thread.detachNewThread {
            while !FileManager.default.fileExists(atPath: own) { usleep(100) }
            try? theirs.write(to: last, options: .atomic)
            written.fulfill()
        }
        try run(into: "a", now: Date()) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
        wait(for: [written], timeout: 10)
        XCTAssertEqual(try Data(contentsOf: last), theirs)
    }

    /// What is open for one code is that code's item, never another's.
    func testTheOpenItemOfACodeIsNotAnothers() throws {
        try run(into: "a", now: Date()) {
            AttentionLog.raise(.webhookRejected, "HTTP 404")
            AttentionLog.raise(.runLogNotWritten, "no log")
        }
        try run(into: "b", now: Date()) {
            XCTAssertEqual(AttentionLog.openItem(.webhookRejected)?.message, "HTTP 404")
            XCTAssertEqual(AttentionLog.openItem(.runLogNotWritten)?.message, "no log")
            XCTAssertNil(AttentionLog.openItem(.schoolZeroDevices))
        }
    }

    /// To a clock years behind every set is past the limit: its commit carries the newest over and
    /// brings back nothing that an older file still holds.
    func testAMacWithAClockYearsBehindCarriesOnlyTheNewestSet() throws {
        try writePeer(ahead: -3600, [planted(.webhookRejected)])
        try FileManager.default.moveItem(
            at: try automation().appendingPathComponent("peer_status.json"),
            to: try automation().appendingPathComponent("older_status.json"))
        try writePeer(ahead: -60, [planted(.schoolZeroDevices)])
        try run(into: "behind", now: Date(timeIntervalSince1970: 1_000_000_000)) {
            AttentionLog.raise(.runLogNotWritten, "x")
        }
        XCTAssertEqual(
            Set(AttentionLog.openItems(profile: profile).map(\.code)),
            [.schoolZeroDevices, .runLogNotWritten])
    }

    /// A file with a stamp ahead that this Mac may not rewrite stays as it is, and what a later
    /// commit raised or cleared of its own still counts.
    func testAFileAheadThatCannotBeRewrittenHidesNoLaterCommit() throws {
        let peer = try automation().appendingPathComponent("peer_status.json").path
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: peer) }
        let now = Date().timeIntervalSince1970
        let day: Double = 86_400
        let stamps: [Double] = [now + 3 * day, now + 366 * day - 1, 1e12, 1e300]
        let twoDays: Double = now + 2 * day
        for stamp in stamps {
            try writePeer(stamp: "\(stamp)", [planted(.schoolZeroDevices)])
            let before = try Data(contentsOf: URL(fileURLWithPath: peer))
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: peer)
            for name in ["a", "b", "c", "d", "e", "f"] {
                try run(into: name, now: Date()) { AttentionLog.raise(.webhookRejected, name) }
                let open = AttentionLog.openItems(profile: profile)
                XCTAssertEqual(
                    Set(open.map(\.code)), [.schoolZeroDevices, .webhookRejected], "\(stamp)")
                XCTAssertEqual(
                    open.first { $0.code == .webhookRejected }?.message, name, "\(stamp)")
            }
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: peer)), before)
            // Nor does it keep another one from being put right, before or after it by date.
            for other in ["\(twoDays)", "2e300"] {
                let second = try automation().appendingPathComponent("second_status.json")
                try Data(#"{"label":"second","attention_at":\#(other),"attention":[]}"#.utf8)
                    .write(to: second)
                try run(into: "a", now: Date()) { AttentionLog.raise(.webhookRejected, "a") }
                XCTAssertLessThan(
                    try XCTUnwrap(try status("second")["attention_at"] as? Double), now + 3600,
                    "\(other) beside \(stamp)")
                try FileManager.default.removeItem(at: second)
            }
            try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: peer)
            for name in ["a", "b", "c", "d", "e", "f"] {
                try FileManager.default.removeItem(
                    at: try automation().appendingPathComponent("\(name)_status.json"))
            }
        }
    }

    /// Nor does it come back when its day comes: what was raised since would be gone and what was
    /// cleared would be open again.
    func testASetStampedAheadDoesNotReplaceNewerItemsWhenItsDayComes() throws {
        try writePeer(ahead: 3 * 86_400, [planted(.schoolZeroDevices)])
        try run(into: "a", now: Date()) {
            AttentionLog.raise(.webhookRejected, "HTTP 404")
            AttentionLog.clear(.schoolZeroDevices)
        }
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.webhookRejected])
        try letPass(days: 2.5)
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.webhookRejected])
    }

    /// To a Mac whose clock is days slow every other one is ahead. Its commit loses nothing, and
    /// theirs after it go on from there. Nor does one of several files ahead come back.
    func testAMacWithASlowClockAndSeveralFilesAheadLoseNothing() throws {
        try writePeer(ahead: -60, [planted(.schoolZeroDevices)])
        try FileManager.default.copyItem(
            at: try automation().appendingPathComponent("peer_status.json"),
            to: try automation().appendingPathComponent("second_status.json"))
        try run(into: "slow", now: Date(timeIntervalSinceNow: -5 * 86_400)) {
            AttentionLog.raise(.webhookRejected, "HTTP 404")
        }
        XCTAssertEqual(
            Set(AttentionLog.openItems(profile: profile).map(\.code)),
            [.schoolZeroDevices, .webhookRejected])
        try run(into: "right", now: Date()) { AttentionLog.clear(.schoolZeroDevices) }
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.webhookRejected])
        try letPass(days: 6)
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.webhookRejected])
    }

    /// A sighting still to come is one of the commit that took it over, and what is raised after
    /// that stands before it; a carried message is held to its length.
    func testACommitStoresACarriedItemAsSeenThenAndCut() throws {
        let long = String(repeating: "x", count: 5_000)
        try writePeer(ahead: -60, [planted(.schoolZeroDevices, long)])
        let then = Date(timeIntervalSinceNow: -3600)
        try run(into: "a", now: then) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
        let items = try XCTUnwrap(try status("a")["attention"] as? [[String: Any]])
        let carried = try XCTUnwrap(items.first { $0["code"] as? String == "schoolZeroDevices" })
        XCTAssertEqual((carried["message"] as? String)?.count, AttentionItem.maxMessageLength)
        XCTAssertEqual(carried["last_seen"] as? String, ISO8601Time.string(then))
    }

    /// The app's own fixed messages read back as they are in a workspace named after a word in one.
    func testAFixedMessageIsNotCleanedInAWorkspaceNamedAfterAWordInIt() throws {
        let text = "Jamf School returned 0 devices"
        let folder = root.appendingPathComponent(
            "Jamf-Reports/School/automation", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertNotEqual(LogRedactor.redactedForSharing(text, profile: "School"), text)
        let log = AttentionLog(profile: "School", usesAppRecord: true)
        AttentionLog.$current.withValue(log) { AttentionLog.raise(.schoolZeroDevices, fixed: text) }
        log.commit()
        XCTAssertEqual(AttentionLog.openItems(profile: "School").map(\.message), [text])
    }

    /// A commit writes one item for each code. A file with more, or full of other workspaces'
    /// items, hides none of this one's and does not grow with every commit.
    func testAStatusFileCountsOnceForEachCodeAndKeepsThisWorkspacesItems() throws {
        let others = (0..<300).map { planted(.webhookRejected, profile: "other-\($0)") }
        let own = (0..<4).map { planted(.webhookRejected, "m\($0)") }
            + [planted(.schoolZeroDevices, "0")]
        try writePeer(ahead: -60, others + own)
        let open = AttentionLog.openItems(profile: profile)
        XCTAssertEqual(open.map(\.message), ["m0", "0"])
        XCTAssertTrue(open.allSatisfy { $0.lastSeen <= Date() }, "not one still to come")
        XCTAssertEqual(
            AttentionLog.openItems(profile: profile, code: .schoolZeroDevices).map(\.message),
            ["0"])

        try run(into: "a", now: Date()) { AttentionLog.raise(.runLogNotWritten, "log") }
        XCTAssertEqual(
            Set(AttentionLog.openItems(profile: profile).map(\.message)), ["m0", "0", "log"])
        XCTAssertEqual(
            (try status("a")["attention"] as? [Any])?.count, AttentionLog.maxOtherItems + 3)
    }

    /// A status file is the workspace's, which another Mac may write: what it says is cleaned and
    /// cut as it is when this Mac writes it, and a message of this Mac's own reads back unchanged.
    func testAStoredMessageIsCleanedWhenItIsRead() throws {
        let long = String(repeating: "word ", count: 80)
        let planted = #"{"code":"webhookRejected","message":"see https://files.example.test/x \#(long)","#
            + #""count":1,"profile":"attn","#
            + #""first_seen":"2026-10-20T08:00:00Z","last_seen":"2026-10-20T08:00:00Z"}"#
        let file = try automation().appendingPathComponent("peer_status.json")
        try Data(#"{"label":"p","attention_at":1790000000,"attention":[\#(planted)]}"#.utf8)
            .write(to: file)
        let read = try XCTUnwrap(AttentionLog.openItems(profile: profile).first).message
        XCTAssertFalse(read.contains("files.example.test"), read)
        XCTAssertLessThanOrEqual(read.count, AttentionItem.maxMessageLength)

        let own = "Rejected at https://files.example.test/x by server jamf.example.com:8443 for "
            + "admin@example.com"
        try run(into: "own", now: at(60)) { AttentionLog.raise(.webhookRejected, own) }
        let stored = try String(
            contentsOf: try automation().appendingPathComponent("own_status.json"), encoding: .utf8)
        let shown = try XCTUnwrap(AttentionLog.openItems(profile: profile).first).message
        XCTAssertFalse(shown.contains("files.example.test"), shown)
        XCTAssertEqual(AttentionItem.sanitized(shown, profile: profile), shown)
        XCTAssertTrue(stored.replacingOccurrences(of: "\\/", with: "/").contains(shown), stored)
    }

    func testARunThatCheckedNothingChangesNothing() throws {
        try run(into: "a", now: at(0)) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
        try run(into: "b", now: at(60)) {}
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: try automation().appendingPathComponent("b_status.json").path))
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.webhookRejected])
    }

    func testAScheduledRunRefusedBeforeItsRecorderWritesNothing() throws {
        try run(usesAppRecord: false, now: at(0)) {
            AttentionLog.raise(.webhookRejected, "HTTP 404")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(
            atPath: try automation().path), [])
    }

    func testNoAutomationFolderIsCreated() throws {
        try FileManager.default.removeItem(at: try automation())
        try run(now: at(0)) { AttentionLog.raise(.webhookRejected, "HTTP 404") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try automation().path))
    }

    func testStatusFilesWithoutAttentionOrWithAnUnknownCodeReadLeniently() throws {
        let folder = try automation()
        try Data(#"{"label":"old","finished_at":"2026-10-20T09:00:00Z","success":true}"#.utf8)
            .write(to: folder.appendingPathComponent("old_status.json"))
        XCTAssertTrue(AttentionLog.openItems(profile: profile).isEmpty)

        let known = #"{"code":"webhookRejected","message":"HTTP 404","count":3,"profile":"attn","#
            + #""first_seen":"2026-10-20T08:00:00Z","last_seen":"2026-10-20T09:00:00Z"}"#
        let unknown = #"{"code":"fromANewerBuild","message":"x","count":1,"profile":"attn","#
            + #""first_seen":"2026-10-20T08:00:00Z","last_seen":"2026-10-20T09:00:00Z"}"#
        try Data(#"{"label":"new","attention_at":1790000000,"attention":[\#(unknown),\#(known)]}"#
            .utf8).write(to: folder.appendingPathComponent("new_status.json"))
        let open = AttentionLog.openItems(profile: profile)
        XCTAssertEqual(open.map(\.code), [.webhookRejected])
        XCTAssertEqual(open.first?.count, 3)
        XCTAssertNil(open.first?.runLog)
    }

    func testTheRecorderKeepsTheOpenItemsWhenItRewritesItsStatusFile() throws {
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        let recorder = try XCTUnwrap(
            ScheduledRunRecorder(workspace: workspace, label: WorkspaceStore.appCollectRunLabel))
        try run(now: at(0)) { AttentionLog.raise(.lostModeStripFailed, "not saved") }
        recorder.finish(outcome: .ok)
        XCTAssertEqual(AttentionLog.openItems(profile: profile).map(\.code), [.lostModeStripFailed])
        let json = try JSONSerialization.jsonObject(
            with: Data(contentsOf: recorder.statusURL)) as? [String: Any]
        XCTAssertEqual(json?["exit_code"] as? Int, 0)
    }

    func testRecordingJoinsARunOfTheSameProfileOnly() async {
        let outer = AttentionLog(profile: profile, usesAppRecord: false)
        await AttentionLog.$current.withValue(outer) {
            await AttentionLog.recording(profile: profile) {
                AttentionLog.raise(.webhookRejected, "HTTP 404")
            }
            await AttentionLog.recording(profile: "other") {
                AttentionLog.raise(.schoolZeroDevices, "0 devices")
            }
        }
        XCTAssertEqual(Array(outer.changes.keys), [.webhookRejected])
    }

    // MARK: - Webhook

    private func writeNotify(heartbeat: Bool) throws {
        let config = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("config.yaml")
        try ("notify:\n  enabled: true\n  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n"
            + (heartbeat ? "  heartbeat: true\n" : ""))
            .write(to: config, atomically: true, encoding: .utf8)
    }

    func testARejectedHeartbeatNeedsAttentionWithItsStatusAndTheNextSendClearsIt() async throws {
        WebhookCapture.start()
        defer { WebhookCapture.stop(); WebhookCapture.respond(with: 200) }
        try writeNotify(heartbeat: true)
        let beats = root.appendingPathComponent("beats")
        WebhookCapture.respond(with: 404)
        await ScheduledRunSignals.notifyHeartbeats(profiles: [profile], stateRoot: beats)
        let open = AttentionLog.openItems(profile: profile)
        XCTAssertEqual(open.map(\.code), [.webhookRejected])
        let message = try XCTUnwrap(open.first?.message)
        XCTAssertTrue(message.contains("HTTP 404"), message)
        XCTAssertFalse(message.contains(WebhookCapture.captureHost), message)

        WebhookCapture.respond(with: 200)
        await ScheduledRunSignals.notifyHeartbeats(profiles: [profile], stateRoot: beats)
        XCTAssertTrue(AttentionLog.openItems(profile: profile).isEmpty)
    }

    func testARejectedFailureCardIsTheRunsAndARefusedRunKeepsNone() async throws {
        WebhookCapture.start()
        defer { WebhookCapture.stop(); WebhookCapture.respond(with: 200) }
        try writeNotify(heartbeat: false)
        let config = try ConfigLoader.load(from: try XCTUnwrap(
            ProfileService.workspaceURL(for: profile)).appendingPathComponent("config.yaml"))
        WebhookCapture.respond(with: 403)
        func card(_ key: String) async {
            await ScheduledRunSignals.notifyScheduledRunFailure(
                config: config, profile: profile, mode: .snapshotOnly,
                errorDescription: "collect failed", recorder: nil, scheduleKey: key,
                stateRoot: root.appendingPathComponent("cards"))
        }
        // Refused: no recorder, so nothing is written.
        await AttentionLog.recording(profile: profile, usesAppRecord: false) { await card("r") }
        XCTAssertTrue(AttentionLog.openItems(profile: profile).isEmpty)

        let status = try automation().appendingPathComponent("run_status.json")
        await AttentionLog.recording(profile: profile, usesAppRecord: false) {
            AttentionLog.current?.record(into: status, runLog: "run.log")
            await card("s")
        }
        let open = AttentionLog.openItems(profile: profile)
        XCTAssertEqual(open.map(\.code), [.webhookRejected])
        XCTAssertTrue(open.first?.message.contains("HTTP 403") == true)
        XCTAssertEqual(open.first?.runLog, "run.log")
    }

    func testARejectedRunDigestNeedsAttentionWithItsStatus() async throws {
        WebhookCapture.start()
        defer { WebhookCapture.stop(); WebhookCapture.respond(with: 200) }
        let status = try automation().appendingPathComponent("run_status.json")
        WebhookCapture.respond(with: 410)
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try ("notify:\n  enabled: true\n  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n")
            .write(to: workspace.appendingPathComponent("config.yaml"),
                   atomically: true, encoding: .utf8)
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        await AttentionLog.recording(profile: profile, usesAppRecord: false) {
            AttentionLog.current?.record(into: status, runLog: "run.log")
            await ScheduledRunSignals.notifyScheduledRun(
                config: config, profile: profile, mode: .snapshotOnly, artifact: nil,
                partial: false, recorder: nil)
        }
        let open = AttentionLog.openItems(profile: profile)
        XCTAssertEqual(open.map(\.code), [.webhookRejected])
        XCTAssertTrue(open.first?.message.contains("HTTP 410") == true, "\(open)")
    }

    func testARejectedAlertCardNeedsAttentionAndAnAcceptedOneClearsIt() async throws {
        WebhookCapture.start()
        defer { WebhookCapture.stop(); WebhookCapture.respond(with: 200) }
        let status = try automation().appendingPathComponent("run_status.json")
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try ("notify:\n  enabled: true\n  provider: teams\n  url: \"\(WebhookCapture.webhookURL)\"\n"
            + "alerts:\n  enabled: true\n  rules:\n"
            + "    - {metric: \"total_devices\", when: \"above\", threshold: 0}\n")
            .write(to: workspace.appendingPathComponent("config.yaml"),
                   atomically: true, encoding: .utf8)
        let config = try ConfigLoader.load(from: workspace.appendingPathComponent("config.yaml"))
        let summaries = try WorkspacePaths.summariesDir(for: profile)
        try FileManager.default.createDirectory(at: summaries, withIntermediateDirectories: true)
        let today = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        try #"{"date":"\#(today)","totalDevices":5,"source":"jamf-cli"}"#.write(
            to: summaries.appendingPathComponent("summary_\(today).json"),
            atomically: true, encoding: .utf8)
        func alert() async {
            await AttentionLog.recording(profile: profile, usesAppRecord: false) {
                AttentionLog.current?.record(into: status, runLog: "run.log")
                await ScheduledRunSignals.notifyMetricAlerts(
                    config: config, profile: profile, workspace: workspace, recorder: nil,
                    now: .testNoon)
            }
        }
        WebhookCapture.respond(with: 429)
        await alert()
        XCTAssertEqual(WebhookCapture.posted.count, 1)
        let open = AttentionLog.openItems(profile: profile)
        XCTAssertEqual(open.map(\.code), [.webhookRejected])
        XCTAssertTrue(open.first?.message.contains("HTTP 429") == true, "\(open)")

        WebhookCapture.respond(with: 200)
        await alert()
        XCTAssertEqual(WebhookCapture.posted.count, 2, "the unsent card is tried again")
        XCTAssertTrue(AttentionLog.openItems(profile: profile).isEmpty)
    }

    func testARejectedOverdueCardNeedsAttentionForEveryProfileOnItAndASentOneClearsIt()
        async throws {
        WebhookCapture.start()
        defer { WebhookCapture.stop(); WebhookCapture.respond(with: 200) }
        let other = "attn-b"
        let otherWorkspace = try XCTUnwrap(ProfileService.workspaceURL(for: other))
        try FileManager.default.createDirectory(
            at: otherWorkspace.appendingPathComponent("automation"),
            withIntermediateDirectories: true)
        let notify = NotifyConfig(
            enabled: true, provider: "teams", url: WebhookCapture.webhookURL, detail: nil)
        let targets = try [profile, other].map { name in
            OverdueDigestRouting.Target(
                profile: name, notify: notify,
                workspace: try XCTUnwrap(ProfileService.workspaceURL(for: name)),
                sentToday: false)
        }
        let issue = AutomationHealthIssue(
            label: "fleet", displayName: "fleet", kind: .overdue, isMulti: true,
            profile: "", expectedFire: nil, lastRunFinishedAt: nil)
        let batch = OverdueDigestRouting.Batch(targets: targets, notify: notify, issues: [issue])
        let marker = DayMarker(name: "overdue-notify")

        WebhookCapture.respond(with: 404)
        let failed = await postOverdueDigest(batch, marker: marker, today: "2026-10-20")
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(WebhookCapture.posted.count, 1, "one card for both profiles")
        for name in [profile, other] {
            let open = AttentionLog.openItems(profile: name)
            XCTAssertEqual(open.map(\.code), [.webhookRejected], name)
            XCTAssertTrue(open.first?.message.contains("HTTP 404") == true, "\(open)")
        }

        WebhookCapture.respond(with: 200)
        let sent = await postOverdueDigest(batch, marker: marker, today: "2026-10-20")
        XCTAssertEqual(sent, .sent)
        for name in [profile, other] {
            XCTAssertTrue(AttentionLog.openItems(profile: name).isEmpty, name)
        }
    }
}
