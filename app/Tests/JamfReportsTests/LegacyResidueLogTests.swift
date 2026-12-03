import Foundation
import XCTest
@testable import JamfReports

/// The per-Mac `legacy-cleanup.log` and its once-a-day stamps (`LegacyResidueLog`).
final class LegacyResidueLogTests: XCTestCase {
    private var root: URL!
    private var logs: URL { root.appendingPathComponent("Logs/JamfReports", isDirectory: true) }
    private var support: URL { root.appendingPathComponent("support", isDirectory: true) }
    private var log: URL { logs.appendingPathComponent(LegacyResidueLog.fileName) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("legacy-log-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func mode(_ url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private func lines() throws -> [String] {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            .map { String($0.split(separator: " ", maxSplits: 1).last ?? "") }
    }

    func testAppendWritesAnOwnerOnlyLogInAnOwnerOnlyFolder() throws {
        try LegacyResidueLog.append("retired 1 schedule", in: logs)
        XCTAssertEqual(try lines(), ["retired 1 schedule"])
        XCTAssertEqual(try mode(log), 0o600)
        XCTAssertEqual(try mode(logs), 0o700)
        XCTAssertEqual(log.lastPathComponent, "legacy-cleanup.log")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: logs.appendingPathComponent(FleetReportEmitter.logFileName).path))
    }

    /// A Mac from before 2.8 already has the folder, made by launchd at the default mode.
    func testAnExistingWiderFolderIsMadeOwnerOnly() throws {
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        chmod(logs.path, 0o755)
        try LegacyResidueLog.append("retired 1 schedule", in: logs)
        XCTAssertEqual(try mode(logs), 0o700)
    }

    func testALinkedLogsFolderIsRefusedAndItsTargetKeepsItsMode() throws {
        let target = root.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        chmod(target.path, 0o755)
        try FileManager.default.createDirectory(
            at: logs.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: logs, withDestinationURL: target)
        XCTAssertThrowsError(try LegacyResidueLog.append("retired 1 schedule", in: logs))
        XCTAssertEqual(try mode(target), 0o755)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: target.appendingPathComponent(LegacyResidueLog.fileName).path))
    }

    func testOncePerDayLogsEachKeyOnceADay() throws {
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        let nextDay = day.addingTimeInterval(86_400)
        func once(_ key: String, _ line: String, _ now: Date) throws -> Bool {
            try LegacyResidueLog.appendOncePerDay(
                key: key, line, now: now, in: logs, appSupport: support)
        }
        XCTAssertTrue(try once("plist", "kept a.plist", day))
        XCTAssertFalse(try once("plist", "kept a.plist", day))
        XCTAssertTrue(try once("folder", "kept b", day))
        XCTAssertTrue(try once("plist", "kept a.plist", nextDay))
        XCTAssertEqual(try lines(), ["kept a.plist", "kept b", "kept a.plist"])
        XCTAssertEqual(try mode(support.appendingPathComponent(LegacyResidueLog.daysFileName)),
                       0o600)
    }

    /// A day is handed out once per key; the stamps share the file `appendOncePerDay` keeps.
    func testClaimDayHandsEachKeyOutOnceADay() throws {
        let day = Date(timeIntervalSince1970: 1_790_000_000)
        func claim(_ key: String, _ now: Date) -> Bool {
            LegacyResidueLog.claimDay(key: key, now: now, appSupport: support)
        }
        XCTAssertTrue(claim("r10", day))
        XCTAssertFalse(claim("r10", day))
        XCTAssertTrue(claim("other", day))
        XCTAssertTrue(claim("r10", day.addingTimeInterval(86_400)))
        XCTAssertTrue(try LegacyResidueLog.appendOncePerDay(
            key: "plist", "kept a.plist", now: day, in: logs, appSupport: support))
        XCTAssertFalse(claim("r10", day.addingTimeInterval(86_400)), "the log kept the stamp")
    }

    /// A day that cannot be stamped is not handed out, so a failing store skips the pass.
    func testClaimDayIsFalseWhenTheStampCannotBeWritten() throws {
        let blocker = root.appendingPathComponent("blocker")
        try Data().write(to: blocker)
        XCTAssertFalse(LegacyResidueLog.claimDay(key: "r10", appSupport: blocker))
    }

    /// With no day stamp the line is not appended either: it would repeat on every wake and the
    /// 1 MB cap would then empty the log of the record it keeps.
    func testALineIsNotAppendedWhenTheDayCannotBeStamped() throws {
        let blocker = root.appendingPathComponent("blocker")
        try Data().write(to: blocker)
        for _ in 0..<2 {
            XCTAssertThrowsError(try LegacyResidueLog.appendOncePerDay(
                key: "plist", "kept a.plist", in: logs, appSupport: blocker))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.path))
    }

    /// A stamp file that cannot be read logs again rather than staying silent.
    func testUnreadableStampFileStillLogs() throws {
        try Data("not json".utf8).write(
            to: support.appendingPathComponent(LegacyResidueLog.daysFileName))
        XCTAssertTrue(try LegacyResidueLog.appendOncePerDay(
            key: "plist", "kept a.plist", in: logs, appSupport: support))
        XCTAssertEqual(try lines(), ["kept a.plist"])
    }
}
