import XCTest
@testable import JamfReports

/// A `schedules.json` that cannot be read is not "no schedules". What acts on the answer
/// (registering or unregistering the background item, a write, a merge plan, the tick) reads
/// through `ScheduleStore.read()`, which throws. The sites below read through `loadOrEmpty()`
/// or `loadSchedules`, which list nothing for an unreadable file: each is a screen or a figure
/// built from the list, never a decision to remove or skip anything. A screen that counts or
/// words the list reads through `loadScheduleList`, whose reason it shows. A count must equal its
/// allowance: a new site decides which side it is on, and is listed here with its reason.
final class ScheduleStoreReadScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    private static let emptyReads = try! NSRegularExpression(
        pattern: #"\.loadOrEmpty\(\)|(?<!func )loadSchedules\(|readLogged\(\)\s*\?\?|"#
            + #"try\?[^\n]*\.read\(\)\)?\s*\?\?|loadWithReason\(\)\.records|"#
            + #"loadScheduleList\((?:[^()]|\([^()]*\))*\)\.schedules"#)
    // shortcut: a line at a time, one level of nested parentheses; a call that wraps onto the next
    // line is not seen, upgrade to a multi-line match when a site is written that way.

    static func emptyReadSites(in source: String) -> Int {
        source.split(separator: "\n", omittingEmptySubsequences: false).filter {
            let line = String($0)
            return emptyReads.firstMatch(
                in: line, range: NSRange(location: 0, length: line.utf16.count)) != nil
        }.count
    }

    func testTheScanSeesBothFormsAndNotTheDefinitions() {
        XCTAssertEqual(Self.emptyReadSites(in: "let a = ScheduleStore().loadOrEmpty()"), 1)
        XCTAssertEqual(Self.emptyReadSites(in: "let a = WorkspaceStore.loadSchedules(base: p)"), 1)
        XCTAssertEqual(Self.emptyReadSites(in: "static func loadSchedules(policy: P)"), 0)
        XCTAssertEqual(Self.emptyReadSites(in: "func loadOrEmpty() -> [ScheduleRecord]"), 0)
        XCTAssertEqual(Self.emptyReadSites(in: "let a = try ScheduleStore().read()"), 0)
        // The other two ways to turn an unreadable file into an empty list.
        XCTAssertEqual(Self.emptyReadSites(in: "let a = store.readLogged() ?? []"), 1)
        XCTAssertEqual(Self.emptyReadSites(in: "let a = (try? store.read()) ?? []"), 1)
        XCTAssertEqual(Self.emptyReadSites(in: "let a = store.readLogged()"), 0)
        // Asking whether the file is unreadable is the right use, not an empty read.
        XCTAssertEqual(Self.emptyReadSites(in: "guard (try? store.read()) == nil else {}"), 0)
        // The reads that carry a reason, taken as the list alone, drop it the same way.
        XCTAssertEqual(Self.emptyReadSites(in: "let a = store.loadWithReason().records"), 1)
        XCTAssertEqual(
            Self.emptyReadSites(in: "let a = Self.loadScheduleList(baseProfile: p).schedules"), 1)
        XCTAssertEqual(Self.emptyReadSites(
            in: "let a = Self.loadScheduleList(baseProfile: managed(p)).schedules"), 1)
        XCTAssertEqual(Self.emptyReadSites(in: "let read = store.loadWithReason()"), 0)
        XCTAssertEqual(
            Self.emptyReadSites(in: "let list = Self.loadScheduleList(baseProfile: p)"), 0)
        XCTAssertEqual(Self.emptyReadSites(in: "static func loadScheduleList(policy: P) -> L"), 0)
    }

    private static let allowed: [String: Int] = [
        // `loadOrEmpty` itself, the one place the logged read becomes an empty list.
        "Services/ScheduleStore.swift": 1,
        // Groups the schedules by workspace for a screen.
        "Services/ProfileService.swift": 1,
        // `loadSchedules`, which takes `loadScheduleList(...).schedules` as the list. The store's
        // own screens (its launch, a reload, a profile switch) read `loadScheduleList`, which
        // says why a list is missing, so the Schedules screen and the sidebar do not count zero
        // for a file nobody could read.
        "Services/WorkspaceStore.swift": 1,
        // Whether a backup schedule has run on this Mac: `ProBackup.plan` keeps Jamf Pro backups
        // on synced storage for a workspace that relied on them. An unreadable store counts as
        // no history, which holds the run and says so (`scheduleListUnreadable`) and never runs
        // or deletes a backup unasked; the failure is logged.
        "Services/BackupMaintenance.swift": 1,
        // Whether the backups a schedule promises still arrive: with the list unreadable only the
        // managed schedules are judged. That the hand-built ones could not be read is told on the
        // Schedules screen, in the app-wide banner, and by the background item in its own record.
        "Services/BackupFreshness.swift": 1,
        // Which workspaces a schedule covers whose `profiles:` block nothing can run for: told as
        // the line above says when the hand-built ones could not be read.
        "Services/EnvironmentAttention.swift": 1,
        // The overdue digest's list: an unreadable store leaves hand-built schedules out of it;
        // `overdueDigestListWarning` logs that, and the tick records the failure that wake.
        "App/HeadlessRun.swift": 1,
        // Config Doctor's rows about pre-2.8 files: with the list unreadable each file is judged
        // by its own times, and nothing is removed from here.
        "Services/ConfigDoctorService+LegacyResidue.swift": 1,
        // `schedules run` reads the store first and stops with the reason when it cannot.
        "CLI/ScheduleCommands.swift": 1,
        // The consolidation card's labels: with the list unreadable it offers nothing to retire,
        // and the app-wide banner says why (the failure is logged).
        "Views/AutomationView.swift": 1,
    ]

    /// A writer that copied an invalid file aside returns the copy, and a caller that talks to the
    /// user says so. A bare `try ...upsert(` or `.remove(label:` in `Sources` drops that: bind the
    /// result (`let aside = try ...`, `Schedules.writing { try ... }` in the CLI, a
    /// `ScheduleWriteAlert` raise on the Schedules screen, or `_ =` with a reason where there is
    /// no screen to tell).
    private static let bareWrites = try! NSRegularExpression(
        pattern: #"(?<!= )(?<!= Schedules\.writing \{ )(?<!noteSetAside\()try[?!]? "#
            + #"(ScheduleStore\([^)]*\)|(?:self\.)?(?:scheduleStore|store))\.(upsert|remove)\("#)

    func testTheScanSeesABareWriteAndNotABoundOne() {
        func hits(_ line: String) -> Int {
            Self.bareWrites.numberOfMatches(
                in: line, range: NSRange(location: 0, length: line.utf16.count))
        }
        XCTAssertEqual(hits("do { try ScheduleStore().upsert(record) } catch {"), 1)
        XCTAssertEqual(hits("    try store.remove(label: label)"), 1)
        XCTAssertEqual(hits("try? ScheduleStore(url: url).upsert(record)"), 1)
        XCTAssertEqual(hits("try! store.remove(label: label)"), 1)
        XCTAssertEqual(hits("let aside = try ScheduleStore().upsert(record)"), 0)
        XCTAssertEqual(hits("_ = try store.upsert(record)"), 0)
        XCTAssertEqual(hits("do { noteSetAside(try ScheduleStore().upsert(record)) } catch {"), 0)
        XCTAssertEqual(
            hits("let aside = Schedules.writing { try ScheduleStore().upsert(record) }"), 0)
        // The helper carries the result out; a call that drops it drops the copy, as a bare try
        // does.
        XCTAssertEqual(hits("Schedules.writing { try ScheduleStore().upsert(record) }"), 1)
        XCTAssertEqual(
            hits("    _ = Schedules.writing { try ScheduleStore().remove(label: l) }"), 0)
        // The other names a store is held under.
        XCTAssertEqual(hits("try self.store.upsert(record)"), 1)
        XCTAssertEqual(hits("try scheduleStore.remove(label: label)"), 1)
        XCTAssertEqual(hits("let aside = try self.store.upsert(record)"), 0)
    }

    func testNoWriterInSourcesDropsTheSetAsideFile() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.sources, includingPropertiesForKeys: nil))
        var found: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let bare = text.split(separator: "\n").filter {
                Self.bareWrites.firstMatch(
                    in: String($0), range: NSRange(location: 0, length: $0.utf16.count)) != nil
            }
            if !bare.isEmpty {
                found.append(String(url.path.dropFirst(Self.sources.path.count + 1)))
            }
        }
        XCTAssertEqual(found, [], "bind the writer's result and tell the user")
    }

    func testNoSiteReadsTheStoreAsEmptyWithoutAReason() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.sources, includingPropertiesForKeys: nil))
        var found: [String: Int] = [:]
        for case let url as URL in files where url.pathExtension == "swift" {
            let count = Self.emptyReadSites(in: try String(contentsOf: url, encoding: .utf8))
            if count > 0 { found[String(url.path.dropFirst(Self.sources.path.count + 1))] = count }
        }
        XCTAssertEqual(found, Self.allowed)
    }
}
