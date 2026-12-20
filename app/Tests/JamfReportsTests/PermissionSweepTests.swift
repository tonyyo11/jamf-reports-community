import XCTest
@testable import JamfReports

final class PermissionSweepTests: XCTestCase {
    /// A sweep from a nonisolated test: the hardener no longer needs the main actor.
    func testSweepLeavesARightModeAloneAndFixesAWrongOne() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-sweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let right = root.appendingPathComponent("right.json")
        let wrong = root.appendingPathComponent("wrong.json")
        for url in [right, wrong] { try Data("{}".utf8).write(to: url) }
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: right.path)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: wrong.path)
        let before = try status(of: right)

        let result = WorkspacePermissionHardener.tighten(directory: root)

        XCTAssertEqual(result.touched, 2)
        XCTAssertEqual(result.failed, 0)
        XCTAssertEqual(try status(of: wrong).st_mode & 0o777, 0o600)
        // chmod updates ctime even when the mode does not change, so an equal ctime means no chmod.
        let after = try status(of: right)
        XCTAssertEqual(after.st_ctimespec.tv_sec, before.st_ctimespec.tv_sec)
        XCTAssertEqual(after.st_ctimespec.tv_nsec, before.st_ctimespec.tv_nsec)
    }

    /// A folder that is not a workspace is never followed: a link at the root leaves the folder
    /// behind it at its mode, while the default still follows one (a workspace may be a synced
    /// folder) and sets it.
    func testALinkAtANonWorkspaceRootIsRefusedAndItsTargetKeepsItsMode() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-sweep-\(UUID().uuidString)", isDirectory: true)
        let target = base.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        chmod(target.path, 0o755)
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let refused = WorkspacePermissionHardener.tighten(directory: link, followingRootLink: false)
        XCTAssertFalse(refused.enumerated)
        XCTAssertEqual(try status(of: target).st_mode & 0o777, 0o755)

        WorkspacePermissionHardener.tighten(directory: link)
        XCTAssertEqual(try status(of: target).st_mode & 0o777, 0o700)
    }

    /// An entry swapped for a link after the walk saw it: its chmod does not reach the target.
    func testAnEntrySwappedForALinkLeavesItsTargetAlone() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-sweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = root.appendingPathComponent("a.json")
        try Data("{}".utf8).write(to: entry)
        chmod(entry.path, 0o644)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-sweep-target-\(UUID().uuidString).json")
        try Data("{}".utf8).write(to: outside)
        chmod(outside.path, 0o644)
        defer { try? FileManager.default.removeItem(at: outside) }

        WorkspacePermissionHardener.tighten(directory: root, beforeChmod: { url in
            guard url.lastPathComponent == "a.json" else { return }
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.createSymbolicLink(at: url, withDestinationURL: outside)
        })

        XCTAssertEqual(try status(of: outside).st_mode & 0o777, 0o644)
    }

    /// A parent folder swapped for a link after the walk entered it: nothing behind the link is
    /// chmodded, and the refusal is counted.
    func testAParentSwappedForALinkLeavesTheTargetAlone() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-sweep-\(UUID().uuidString)", isDirectory: true)
        let sub = root.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("{}".utf8).write(to: sub.appendingPathComponent("a.json"))
        chmod(sub.appendingPathComponent("a.json").path, 0o644)
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-sweep-outside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let target = outside.appendingPathComponent("a.json")
        try Data("{}".utf8).write(to: target)
        chmod(target.path, 0o644)

        let result = WorkspacePermissionHardener.tighten(directory: root, beforeChmod: { url in
            guard url.lastPathComponent == "a.json" else { return }
            try? FileManager.default.moveItem(at: sub, to: root.appendingPathComponent("aside"))
            try? FileManager.default.createSymbolicLink(at: sub, withDestinationURL: outside)
        })

        XCTAssertEqual(try status(of: target).st_mode & 0o777, 0o644)
        XCTAssertEqual(result.failed, 1)
    }

    private func status(of url: URL) throws -> stat {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return info
    }
}
