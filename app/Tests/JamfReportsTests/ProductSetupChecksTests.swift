import XCTest
@testable import JamfReports

final class ProductSetupChecksTests: XCTestCase {

    private func failure(_ exit: Int32, _ message: String) -> ConnectionCheck.Attempt {
        let object: [String: Any] = ["error": "request failed", "message": message]
        return (exitCode: exit, stdout: (try? JSONSerialization.data(withJSONObject: object))
            ?? Data())
    }

    func testTheCheckIsOneReadTheCollectAlsoMakesOnTheSavedProfile() {
        XCTAssertEqual(ProductSetupChecks.credentialArguments(.protect, profile: "-p2"),
                       ["-p", "-p2", "--no-input", "protect", "plans", "list", "--output", "json"])
        XCTAssertEqual(ProductSetupChecks.credentialArguments(.school, profile: "ExampleSchool"),
                       ["-p", "ExampleSchool", "--no-input", "school", "locations", "list",
                        "--output", "json"])
    }

    func testOnlyAFailedReadStopsTheConnection() {
        XCTAssertEqual(ProductSetupChecks.verdict((0, Data("[]".utf8)), product: .school),
                       .accepted)
        guard case .failed(let text) = ProductSetupChecks.verdict(
            failure(1, "401 Unauthorized"), product: .school) else {
            return XCTFail("a failed read is not recorded")
        }
        XCTAssertTrue(text.contains("exit 1: 401 Unauthorized"), text)
        XCTAssertTrue(text.contains("network ID and API key"), text)
        guard case .failed(let protect) = ProductSetupChecks.verdict(
            (3, Data()), product: .protect) else { return XCTFail("exit 3 is a failure") }
        XCTAssertTrue(protect.contains("client ID and secret"), protect)
        guard case .failed(let long) = ProductSetupChecks.verdict(
            failure(1, String(repeating: "x", count: 500)), product: .protect) else {
            return XCTFail("exit 1 is a failure")
        }
        XCTAssertFalse(long.contains(String(repeating: "x", count: 201)), "the text is capped")
    }

    /// A server that did not answer says nothing about the key or password.
    func testAnUnreachableServerConnectsNothingAndBlamesNoCredential() throws {
        let envelope = try JSONSerialization.data(withJSONObject: [
            "error": "general",
            "message": "jamfprotect: authentication failed: requesting token: Post "
                + "https://x.example.com/token: dial tcp: lookup x.example.com: no such host",
        ])

        let verdict = ProductSetupChecks.verdict((1, envelope), product: .protect)

        guard case .failed(let text) = verdict else { return XCTFail("\(verdict)") }
        XCTAssertTrue(text.contains("could not reach the server"), text)
        XCTAssertTrue(text.contains("lookup x.example.com: no such host"), text)
        XCTAssertFalse(text.contains("client ID"), text)
    }

    func testATimeoutNoLaunchOrMissingPermissionStillConnectsWithANote() {
        for attempt: ConnectionCheck.Attempt? in [
            (CLIBridge.exitCodeTimedOut, Data()), nil, (CLIBridge.exitCodeRateLimited, Data()),
            failure(CLIBridge.exitCodePermissionDenied, "permission denied (HTTP 403)"),
        ] {
            guard case .note = ProductSetupChecks.verdict(attempt, product: .protect) else {
                return XCTFail("\(String(describing: attempt)) blocks the connection")
            }
        }
    }

    func testTheDefaultIsPutBackOnlyWhenSetupReplacedAnother() {
        XCTAssertEqual(ProductSetupChecks.setDefaultArguments(previous: "-prod", setUp: "prot"),
                       ["config", "set-default", "--", "-prod"])
        XCTAssertNil(ProductSetupChecks.setDefaultArguments(previous: "prot", setUp: "prot"))
        XCTAssertNil(ProductSetupChecks.setDefaultArguments(previous: nil, setUp: "prot"))
    }

    func testNotesJoinInOrderAndNoneIsNil() {
        XCTAssertEqual(ProductSetupChecks.joined("a", nil, "", "b"), "a b")
        XCTAssertNil(ProductSetupChecks.joined(nil, ""))
    }

    /// An unsigned file named `jamf-cli` is never launched to put the default back; the note
    /// tells the person how to do it instead.
    func testAnUnverifiedJamfCLIIsNotLaunchedToRestoreTheDefault() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-RestoreDefault-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        JamfCLIIdentity.clearVerificationCacheForTesting()
        defer { JamfCLIIdentity.clearVerificationCacheForTesting() }
        let marker = dir.appendingPathComponent("ran")
        let fake = dir.appendingPathComponent("jamf-cli")
        try Data("#!/bin/sh\ntouch '\(marker.path)'\n".utf8).write(to: fake)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: fake.path)

        let note = await ProductSetupChecks.restoreDefault(
            previous: (readable: true, name: "prod"), setUp: "prot", binary: fake)

        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path),
                       "an unverified jamf-cli must not be launched")
        XCTAssertNotNil(note)
    }
}
