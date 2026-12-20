import XCTest

@testable import JamfReports

/// `BoundedFile.copy` is the one copy the workspace merge makes: checked open of the source,
/// exclusive 0600 creation of the destination, the source's size and modification time kept
/// or refused. The cases: a second hard link with the target absent, a swap after the checks,
/// the mode and extended attributes, a name already taken.
final class BoundedFileCopyTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory
            .appendingPathComponent("jrc-copy-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
    }

    private func file(_ name: String, _ bytes: Data = Data("hello".utf8)) throws -> URL {
        let url = root.appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return url
    }

    private func copy(_ source: URL, to name: String) throws -> URL {
        let destination = root.appendingPathComponent(name)
        try fm.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try BoundedFile.copy(from: source, to: destination, inside: root)
        return destination
    }

    private func mtime(_ url: URL) -> timespec {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        return info.st_mtimespec
    }

    func testACopyHasTheBytesTheModificationTimeAndMode0600() throws {
        let big = Data((0..<(2_500_000)).map { UInt8($0 % 251) })
        let source = try file("src/big.bin", big)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path)
        var times = [timeval(tv_sec: 1_700_000_000, tv_usec: 123_000),
                     timeval(tv_sec: 1_700_000_000, tv_usec: 123_000)]
        XCTAssertEqual(utimes(source.path, &times), 0)
        let copied = try copy(source, to: "out/big.bin")
        XCTAssertEqual(try Data(contentsOf: copied), big)
        XCTAssertEqual(mtime(copied).tv_sec, 1_700_000_000)
        XCTAssertEqual(mtime(copied).tv_nsec, mtime(source).tv_nsec)
        XCTAssertEqual(try fm.attributesOfItem(atPath: copied.path)[.posixPermissions] as? Int, 0o600)
    }

    func testAnEmptyFileIsCopied() throws {
        let copied = try copy(try file("src/empty", Data()), to: "out/empty")
        XCTAssertEqual(try Data(contentsOf: copied), Data())
    }

    func testExtendedAttributesAreNotCopied() throws {
        let source = try file("src/x")
        XCTAssertEqual(setxattr(source.path, "org.jrc.test", "v", 1, 0, 0), 0)
        let copied = try copy(source, to: "out/x")
        XCTAssertEqual(getxattr(copied.path, "org.jrc.test", nil, 0, 0, 0), -1)
        XCTAssertEqual(errno, ENOATTR)
    }

    /// A file with another name has bytes reachable from outside the workspace, so it is not copied.
    func testASecondHardLinkIsRefusedAndLeavesNothingBehind() throws {
        let source = try file("src/linked")
        try fm.linkItem(at: source, to: root.appendingPathComponent("elsewhere-name"))
        let destination = root.appendingPathComponent("out/linked")
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertThrowsError(try BoundedFile.copy(from: source, to: destination, inside: root)) {
            XCTAssertEqual($0 as? BoundedFile.Failure, .unreadable(EMLINK))
        }
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
    }

    func testALinkedSourceOrLinkedFolderIsRefused() throws {
        let real = try file("real/data")
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let folderLink = root.appendingPathComponent("folder-link")
        try fm.createSymbolicLink(
            at: folderLink, withDestinationURL: real.deletingLastPathComponent())
        for source in [link, folderLink.appendingPathComponent("data")] {
            XCTAssertThrowsError(try copy(source, to: "out-\(UUID().uuidString)"), source.path)
        }
    }

    func testAFifoIsRefusedWithoutBlocking() throws {
        let fifo = root.appendingPathComponent("fifo")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        XCTAssertThrowsError(try copy(fifo, to: "out")) {
            XCTAssertEqual($0 as? BoundedFile.Failure, .notRegular)
        }
    }

    func testAnExistingDestinationIsKeptAndALinkedOneIsNeverWrittenThrough() throws {
        let source = try file("src/a")
        let taken = try file("out/taken", Data("keep".utf8))
        XCTAssertThrowsError(try BoundedFile.copy(from: source, to: taken, inside: root)) {
            XCTAssertEqual($0 as? BoundedFile.CopyFailure, .cannotWrite(EEXIST))
        }
        XCTAssertEqual(try Data(contentsOf: taken), Data("keep".utf8))
        let victim = try file("out/victim", Data("victim".utf8))
        let planted = root.appendingPathComponent("out/planted")
        try fm.createSymbolicLink(at: planted, withDestinationURL: victim)
        XCTAssertThrowsError(try BoundedFile.copy(from: source, to: planted, inside: root))
        XCTAssertEqual(try Data(contentsOf: victim), Data("victim".utf8))
    }

    func testASourceThatChangesWhileCopyingIsRefusedAndRemoved() throws {
        for change in ["grow", "shrink", "touch", "chmod"] {
            let source = try file("src/\(change)")
            let destination = root.appendingPathComponent("out-\(change)")
            XCTAssertThrowsError(
                try BoundedFile.$afterCopyOpen.withValue({
                    if change == "grow" {
                        let handle = try? FileHandle(forWritingTo: source)
                        _ = try? handle?.seekToEnd()
                        try? handle?.write(contentsOf: Data("more".utf8))
                        try? handle?.close()
                    } else if change == "shrink" {
                        truncate(source.path, 2)
                    } else if change == "chmod" {
                        // Only the change time moves; a writer cannot put that back.
                        chmod(source.path, 0o640)
                    } else {
                        var times = [timeval(tv_sec: 1_600_000_000, tv_usec: 0),
                                     timeval(tv_sec: 1_600_000_000, tv_usec: 0)]
                        utimes(source.path, &times)
                    }
                }) { try BoundedFile.copy(from: source, to: destination, inside: root) }, change
            ) {
                XCTAssertEqual($0 as? BoundedFile.CopyFailure, .changedWhileCopying, change)
            }
            XCTAssertFalse(fm.fileExists(atPath: destination.path), change)
        }
    }

    func testASourceOutsideTheRootIsRefused() throws {
        let other = fm.temporaryDirectory
            .appendingPathComponent("jrc-copy-other-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: other) }
        let source = other.appendingPathComponent("f")
        try Data("x".utf8).write(to: source)
        XCTAssertThrowsError(try copy(source, to: "out"))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("out").path))
    }
}
