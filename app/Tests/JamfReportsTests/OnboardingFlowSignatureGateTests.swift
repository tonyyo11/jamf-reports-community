import XCTest
@testable import JamfReports

/// Tests for the B-07 codesign gate in OnboardingFlow.registerJamfCLIProfile.
///
/// Exercises the three scenarios flagged in the Codex GPT-5.5 security review:
/// 1. reject-untrusted: enforcement on, verifier returns false → FlowError thrown
/// 2. enforcement-disabled: enforce=false → no throw, verifier not called
/// 3. redacted output: failure message must not leak the team ID value
///
/// Tests target `OnboardingFlow.signatureGate(binary:enforce:expectedTeamID:verify:)`
/// directly — the seam added to make the gate testable without spawning a PTY or
/// requiring a live signed binary.
@MainActor
final class OnboardingFlowSignatureGateTests: XCTestCase {

    // Shared dummy binary URL — the verifier closure is stubbed, so the file
    // doesn't need to exist.
    private let dummyBinary = URL(fileURLWithPath: "/tmp/fake-jamf-cli")

    // MARK: - reject-untrusted

    /// When enforcement is active and the verifier returns false, the gate must
    /// throw FlowError.processFailed with a generic, non-sensitive message.
    func test_rejectUntrusted_throwsWhenVerifierReturnsFalse() throws {
        XCTAssertThrowsError(
            try OnboardingFlow.signatureGate(
                binary: dummyBinary,
                enforce: true,
                expectedTeamID: "483DWKW443",
                verify: { _, _ in false }
            )
        ) { error in
            guard let flowError = error as? OnboardingFlow.FlowError else {
                XCTFail("Expected FlowError, got \(type(of: error))")
                return
            }
            guard case .processFailed(let message) = flowError else {
                XCTFail("Expected processFailed, got \(flowError)")
                return
            }
            XCTAssertTrue(
                message.contains("signature verification failed"),
                "Error message must describe the failure; got: \(message)"
            )
        }
    }

    /// When enforcement is active but expectedTeamID is nil, the gate must throw
    /// rather than silently skipping — nil team ID with enforce=true is a
    /// misconfiguration, not a skip path.
    func test_rejectUntrusted_throwsWhenTeamIDIsNil() throws {
        let calls = PathRecorder()

        XCTAssertThrowsError(
            try OnboardingFlow.signatureGate(
                binary: dummyBinary,
                enforce: true,
                expectedTeamID: nil,
                verify: { _, _ in
                    calls.record("called")
                    return true
                }
            )
        )
        XCTAssertTrue(calls.paths.isEmpty, "Verifier must not be called when teamID is nil")
    }

    // MARK: - enforcement-disabled

    /// When enforce=false the gate must not call the verifier and must not throw.
    func test_enforcementDisabled_doesNotCallVerifierAndDoesNotThrow() throws {
        let calls = PathRecorder()

        XCTAssertNoThrow(
            try OnboardingFlow.signatureGate(
                binary: dummyBinary,
                enforce: false,
                expectedTeamID: "483DWKW443",
                verify: { _, _ in
                    calls.record("called")
                    return false  // Would fail if reached
                }
            )
        )
        XCTAssertEqual(
            calls.paths.count, 0,
            "Verifier must not be invoked when enforcement is disabled"
        )
    }

    /// When enforce=false and teamID is nil the gate must still not throw —
    /// the skip path is the same regardless of team ID presence.
    func test_enforcementDisabled_nilTeamIDDoesNotThrow() throws {
        XCTAssertNoThrow(
            try OnboardingFlow.signatureGate(
                binary: dummyBinary,
                enforce: false,
                expectedTeamID: nil,
                verify: { _, _ in false }
            )
        )
    }

    // MARK: - redacted output

    /// The error message surfaced to the user must not contain the raw team ID
    /// value. The message is a hardcoded generic string; the team ID must stay
    /// internal to the gate's log output only, never leaked to the UI.
    func test_redactedOutput_errorMessageDoesNotLeakTeamID() throws {
        let sensitiveTeamID = "SENSITIVE-TEAM-ID-123"

        var capturedMessage: String?
        XCTAssertThrowsError(
            try OnboardingFlow.signatureGate(
                binary: dummyBinary,
                enforce: true,
                expectedTeamID: sensitiveTeamID,
                verify: { _, _ in false }
            )
        ) { error in
            if let flowError = error as? OnboardingFlow.FlowError,
               case .processFailed(let message) = flowError {
                capturedMessage = message
            }
        }

        let message = try XCTUnwrap(capturedMessage, "Expected a processFailed error")
        XCTAssertFalse(
            message.contains(sensitiveTeamID),
            "Error message must not contain the raw team ID; got: \(message)"
        )
        XCTAssertFalse(
            message.contains("SENSITIVE"),
            "Error message must not contain any fragment of the team ID; got: \(message)"
        )
    }

    /// Passing a failure message with a simulated sensitive token through the
    /// verify closure must not cause that token to appear in the thrown error —
    /// confirming the gate always throws its own generic string, not verifier output.
    func test_redactedOutput_genericMessageIsIndependentOfVerifierOutput() throws {
        // The verifier is a black box; whatever "internal" string it might
        // associate with failure must not leak. The gate synthesizes its own message.
        var capturedMessage: String?
        XCTAssertThrowsError(
            try OnboardingFlow.signatureGate(
                binary: dummyBinary,
                enforce: true,
                expectedTeamID: "AnyTeamID",
                verify: { _, _ in false }
            )
        ) { error in
            if let flowError = error as? OnboardingFlow.FlowError,
               case .processFailed(let message) = flowError {
                capturedMessage = message
            }
        }

        let message = try XCTUnwrap(capturedMessage)
        // The exact wording is hardcoded in the gate — assert it matches the
        // documented generic string so a future edit can't silently interpolate
        // dynamic values into it.
        XCTAssertEqual(
            message,
            "jamf-cli signature verification failed — binary may be untrusted",
            "Error message must be the hardcoded generic string, not interpolated"
        )
    }

    override func setUp() {
        super.setUp()
        JamfCLIIdentity.clearVerificationCacheForTesting()
    }

    // MARK: - gate at launch

    /// The file the check saw must be the file launched: one replaced while the check ran is refused.
    func test_runWithPTY_refusesAFileReplacedDuringVerification() async throws {
        let dir = try makeStubDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (stub, marker) = try makeMarkerStub(in: dir)

        do {
            _ = try await OnboardingFlow.runWithPTY(
                executable: stub, arguments: [marker.path], stdin: Data(),
                expectedTeamID: "TEAM",
                verify: { url, _ in
                    try? FileManager.default.removeItem(at: url)
                    try? Data("#!/bin/sh\ntouch \"$1\"\n".utf8).write(to: url)
                    try? FileManager.default.setAttributes(
                        [.posixPermissions: 0o755], ofItemAtPath: url.path)
                    return true
                })
            XCTFail("A file replaced after the check must not launch")
        } catch let OnboardingFlow.FlowError.processFailed(message) {
            XCTAssertTrue(message.contains("signature verification failed"), message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    /// The gate at registration time is followed by a version probe of up to 60 s, so the check
    /// that matters is the one immediately before the child is spawned.
    func test_runWithPTY_failingVerifierStopsTheLaunch() async throws {
        let dir = try makeStubDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (stub, marker) = try makeMarkerStub(in: dir)

        do {
            _ = try await OnboardingFlow.runWithPTY(
                executable: stub, arguments: [marker.path], stdin: Data(),
                expectedTeamID: "TEAM", verify: { _, _ in false }
            )
            XCTFail("An untrusted binary must not launch")
        } catch let OnboardingFlow.FlowError.processFailed(message) {
            XCTAssertTrue(message.contains("signature verification failed"), message)
        }
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: marker.path),
            "The child must not have run")
    }

    /// The check does not depend on the file's name.
    func test_runWithPTY_refusesAnyFileNameWhenVerifierFails() async throws {
        let dir = try makeStubDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (jamf, marker) = try makeMarkerStub(in: dir)
        let other = dir.appendingPathComponent("not-jamf")
        try FileManager.default.copyItem(at: jamf, to: other)

        do {
            _ = try await OnboardingFlow.runWithPTY(
                executable: other, arguments: [marker.path], stdin: Data(),
                expectedTeamID: "TEAM", verify: { _, _ in false })
            XCTFail("An untrusted binary must not launch, whatever its name")
        } catch let OnboardingFlow.FlowError.processFailed(message) {
            XCTAssertTrue(message.contains("signature verification failed"), message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    /// The verified path and the launched path are the same symlink-resolved file.
    func test_runWithPTY_verifiesAndLaunchesTheResolvedPath() async throws {
        let dir = try makeStubDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (stub, marker) = try makeMarkerStub(in: dir)
        let linkDir = dir.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: linkDir, withIntermediateDirectories: true)
        let link = linkDir.appendingPathComponent("jamf-cli")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: stub)

        let seen = PathRecorder()
        let result = try await OnboardingFlow.runWithPTY(
            executable: link, arguments: [marker.path], stdin: Data(),
            expectedTeamID: "TEAM",
            verify: { url, _ in seen.record(url.path); return true }
        )
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(seen.paths, [stub.resolvingSymlinksInPath().path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    private func makeStubDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("OnboardingGate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A script that creates the file named by its first argument. Named `jamf-cli`, the one name
    /// the launch gate (`JamfCLIIdentity.verifiedLaunchURL`) checks.
    private func makeMarkerStub(in dir: URL) throws -> (stub: URL, marker: URL) {
        let stub = dir.appendingPathComponent("jamf-cli")
        try Data("#!/bin/sh\ntouch \"$1\"\n".utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        return (stub, dir.appendingPathComponent("launched"))
    }
}

private final class PathRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    func record(_ path: String) { lock.lock(); stored.append(path); lock.unlock() }
    var paths: [String] { lock.lock(); defer { lock.unlock() }; return stored }
}
