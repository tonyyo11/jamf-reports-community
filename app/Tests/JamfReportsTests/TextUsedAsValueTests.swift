import XCTest
@testable import JamfReports

/// A sentence shown to a person, or logged, is not a value to decide on: reworded or translated,
/// it stops matching and the branch it guarded silently changes (CLAUDE.md Localization, "never
/// wrap a string that is also a value"). The decision is carried by a type; the text is what
/// that type says.
final class TextUsedAsValueTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Sources/JamfReports/\(path)"),
            encoding: .utf8)
    }

    /// Whether the Platform checks run in the audit, are unknown or have nothing to run is read
    /// from why the route is unavailable, a case and not the `[skip]` sentence.
    func testThePlatformRouteIsJudgedByItsReasonNotItsText() throws {
        let rows = try source("Models/AuditRows.swift")
        XCTAssertFalse(rows.contains("EnvironmentProfiles.noPlatformReason"),
                       "AuditRows compares the reason sentence")
        XCTAssertTrue(rows.contains("why != .noProfile"), "the route's reason is a case")
    }

    /// Each unavailable reason keeps the sentence the `[skip]` and `[plan]` lines carry.
    func testEachUnavailablePlatformReasonKeepsItsSentence() {
        XCTAssertEqual(PlatformUnavailable.noProfile.reason, EnvironmentProfiles.noPlatformReason)
        XCTAssertEqual(
            PlatformUnavailable.invalidName.reason, EnvironmentProfiles.invalidPlatformReason)
        XCTAssertEqual(PlatformUnavailable.held.reason, EnvironmentProfiles.heldPlatformReason)
    }
}
