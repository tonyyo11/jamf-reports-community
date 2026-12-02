import Foundation
import XCTest
@testable import JamfReports

// Tests for M-01: the JamfCLIIdentity verified-fingerprint cache that
// allows CLIBridge.run / runAndCapture to short-circuit repeat
// verifications cheaply. A cache miss falls through to a full
// CodeSignVerifier check; a hit (same path + size + mtime) skips it.
// A binary swap changes either size or mtime, invalidating the cache.
final class JamfCLIIdentityVerificationCacheTests: XCTestCase {

    nonisolated(unsafe) private var tempDir: URL!
    nonisolated(unsafe) private var binary: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("JamfCLIIdentity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        binary = tempDir.appendingPathComponent("jamf-cli")
        try Data("fake-jamf-cli-v1".utf8).write(to: binary)
        JamfCLIIdentity.clearVerificationCacheForTesting()
    }

    override func tearDownWithError() throws {
        JamfCLIIdentity.clearVerificationCacheForTesting()
        if let dir = tempDir {
            try? FileManager.default.removeItem(at: dir)
        }
        tempDir = nil
        binary = nil
        try super.tearDownWithError()
    }

    // MARK: - Verifier is invoked on cache miss

    func testFullVerifyOnCacheMiss() {
        let counter = SendableCounter()
        let verify: @Sendable (URL, String) -> Bool = { _, _ in
            counter.increment()
            return true
        }
        let result = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertNoThrow(try result.get(), "Successful verify must succeed")
        XCTAssertEqual(counter.value, 1, "Verifier must be invoked once on a fresh cache")
    }

    // MARK: - Verifier is skipped on cache hit

    func testCacheHitSkipsRepeatVerify() {
        let counter = SendableCounter()
        let verify: @Sendable (URL, String) -> Bool = { _, _ in
            counter.increment()
            return true
        }
        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertEqual(counter.value, 1,
                       "Verifier must be invoked exactly once across repeat calls with unchanged (path,size,mtime)")
    }

    // MARK: - Size change invalidates the cache

    func testCacheInvalidatedOnSizeChange() throws {
        let counter = SendableCounter()
        let verify: @Sendable (URL, String) -> Bool = { _, _ in
            counter.increment()
            return true
        }
        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertEqual(counter.value, 1)

        // Rewrite the binary with a different size.
        try Data("fake-jamf-cli-v2-longer-bytes".utf8).write(to: binary)

        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertEqual(counter.value, 2, "A binary swap (different size) must re-trigger verification")
    }

    // MARK: - mtime change invalidates the cache

    func testCacheInvalidatedOnMtimeChange() throws {
        let counter = SendableCounter()
        let verify: @Sendable (URL, String) -> Bool = { _, _ in
            counter.increment()
            return true
        }
        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertEqual(counter.value, 1)

        // Same content, but bump mtime forward — e.g. a homebrew upgrade
        // that happens to land identical bytes still touches mtime.
        let future = Date().addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: future],
                                              ofItemAtPath: binary.path)

        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertEqual(counter.value, 2, "An mtime bump (e.g. legitimate upgrade) must re-trigger verification")
    }

    // MARK: - The launch uses what was verified

    /// The launch URL is the file the gate verified, and a link repointed since launches
    /// nothing: the gate here approves only `a`.
    func testTheLaunchURLIsTheVerifiedTargetAndARepointedLinkLaunchesNothing() throws {
        let a = tempDir.appendingPathComponent("a-cli")
        let b = tempDir.appendingPathComponent("b-cli")
        try Data("a".utf8).write(to: a)
        try Data("b".utf8).write(to: b)
        let bin = tempDir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let link = bin.appendingPathComponent("jamf-cli")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        let approved = a.resolvingSymlinksInPath().path
        let verify: @Sendable (URL, String) -> Bool = { url, _ in url.path == approved }

        XCTAssertEqual(JamfCLIIdentity.verifiedLaunchURL(
            for: link, expectedTeamID: "TEAM", verify: verify)?.path, approved)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: b)
        XCTAssertNil(JamfCLIIdentity.verifiedLaunchURL(
            for: link, expectedTeamID: "TEAM", verify: verify))
        XCTAssertEqual(JamfCLIIdentity.verifiedLaunchURL(
            for: b, expectedTeamID: "TEAM", verify: verify), b, "another binary runs as given")
    }

    /// The file fingerprinted is turned into a link to the signed binary while the check runs,
    /// then put back: the check saw another file, so nothing is cached and nothing launches.
    func testAFileSwappedForALinkDuringTheCheckIsNeitherCachedNorLaunched() throws {
        let good = tempDir.appendingPathComponent("signed-cli")
        try Data("signed".utf8).write(to: good)
        let bin = tempDir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let bad = bin.appendingPathComponent("jamf-cli")
        try Data("bad".utf8).write(to: bad)
        let aside = bin.appendingPathComponent("aside")
        let approved = good.resolvingSymlinksInPath().path
        // A checker that follows links, as codesign does, approving only the signed file.
        let swapping: @Sendable (URL, String) -> Bool = { url, _ in
            rename(bad.path, aside.path)
            symlink(good.path, bad.path)
            return url.resolvingSymlinksInPath().path == approved
        }

        XCTAssertNil(JamfCLIIdentity.verifiedLaunchURL(
            for: bad, expectedTeamID: "TEAM", verify: swapping), "nothing launches")
        unlink(bad.path)
        rename(aside.path, bad.path)
        XCTAssertNil(JamfCLIIdentity.verifiedLaunchURL(
            for: bad, expectedTeamID: "TEAM", verify: { _, _ in false }), "nothing was cached")
    }

    // MARK: - A symlinked path is fingerprinted by what it points at

    /// Homebrew's `/opt/homebrew/bin/jamf-cli` is a symlink into the Cellar. `attributesOfItem`
    /// on the link describes the link, whose size and mtime never change when the target is
    /// swapped in place, so a long-lived process kept trusting the swapped binary.
    func testCacheInvalidatedWhenSymlinkTargetChanges() throws {
        let target = tempDir.appendingPathComponent("real-jamf-cli")
        try Data("target-v1".utf8).write(to: target)
        let link = tempDir.appendingPathComponent("link-to-jamf-cli")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let counter = SendableCounter()
        let verify: @Sendable (URL, String) -> Bool = { _, _ in
            counter.increment()
            return true
        }
        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: link, verify: verify)
        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: link, verify: verify)
        XCTAssertEqual(counter.value, 1, "An unchanged target stays cached through its link")

        try Data("target-v2-swapped-in-place".utf8).write(to: target)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: target.path)

        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: link, verify: verify)
        XCTAssertEqual(counter.value, 2, "A changed link target must be verified again")
    }

    /// Same path, size and mtime, different file: an attacker who restores the mtime is still a
    /// different inode.
    func testCacheInvalidatedWhenTheFileIsReplacedWithTheSameSizeAndMtime() throws {
        let counter = SendableCounter()
        let verify: @Sendable (URL, String) -> Bool = { _, _ in
            counter.increment()
            return true
        }
        let pinned = Date(timeIntervalSinceReferenceDate: 800_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: pinned], ofItemAtPath: binary.path)
        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertEqual(counter.value, 1)

        let size = try Data(contentsOf: binary).count
        try FileManager.default.removeItem(at: binary)
        try Data(String(repeating: "x", count: size).utf8).write(to: binary)
        try FileManager.default.setAttributes(
            [.modificationDate: pinned], ofItemAtPath: binary.path)

        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertEqual(counter.value, 2, "A replaced file (new inode) must be verified again")
    }

    /// Overwriting the same inode in place and restoring mtime keeps path, size, mtime and inode.
    /// ctime cannot be set from userland, so it is the field that still moves.
    func testCacheInvalidatedWhenOverwrittenInPlaceWithMtimeRestored() throws {
        let counter = SendableCounter()
        let verify: @Sendable (URL, String) -> Bool = { _, _ in
            counter.increment()
            return true
        }
        let pinned = Date(timeIntervalSinceReferenceDate: 800_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: pinned], ofItemAtPath: binary.path)
        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertEqual(counter.value, 1)

        let size = try Data(contentsOf: binary).count
        let handle = try FileHandle(forWritingTo: binary)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(String(repeating: "x", count: size).utf8))
        try handle.close()
        try FileManager.default.setAttributes(
            [.modificationDate: pinned], ofItemAtPath: binary.path)

        _ = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertEqual(counter.value, 2, "An in-place overwrite with restored mtime must be verified again")
    }

    // MARK: - Verifier failure returns an error and does not cache

    func testVerifierFailureReturnsUntrustedAndDoesNotCache() {
        let counter = SendableCounter()
        let verify: @Sendable (URL, String) -> Bool = { _, _ in
            counter.increment()
            return false
        }
        let result = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertThrowsError(try result.get()) { error in
            guard case JamfCLIIdentity.VerifyError.untrusted = error else {
                XCTFail("Expected .untrusted, got \(error)")
                return
            }
        }
        // A second call must still invoke the verifier — a failed verify
        // must NOT be cached as success.
        let again = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: binary, verify: verify)
        XCTAssertThrowsError(try again.get())
        XCTAssertEqual(counter.value, 2, "Failed verifications must not be cached")
    }

    // MARK: - Missing executable

    func testMissingExecutableFailsClean() {
        let phantom = tempDir.appendingPathComponent("does-not-exist")
        let result = JamfCLIIdentity.ensureVerifiedJamfCLI(executable: phantom, verify: { _, _ in true })
        XCTAssertThrowsError(try result.get()) { error in
            guard case JamfCLIIdentity.VerifyError.probeFailed = error else {
                XCTFail("Expected .probeFailed, got \(error)")
                return
            }
        }
    }

    // MARK: - Enforcement off

    func testGateIsNoOpWhenEnforcementOff() {
        let counter = SendableCounter()
        let verify: @Sendable (URL, String) -> Bool = { _, _ in
            counter.increment()
            return true
        }
        let result = JamfCLIIdentity.ensureVerifiedJamfCLI(
            executable: binary,
            expectedTeamID: nil,
            verify: verify
        )
        XCTAssertNoThrow(try result.get(), "expectedTeamID=nil disables the gate")
        XCTAssertEqual(counter.value, 0, "Verifier must not be invoked when enforcement is off")
    }
}

/// Thread-safe Sendable counter used so `@Sendable` verifier closures
/// can record call counts without tripping Swift 6 strict concurrency.
final class SendableCounter: @unchecked Sendable {
    private var count = 0
    private let lock = NSLock()
    func increment() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
    }
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
