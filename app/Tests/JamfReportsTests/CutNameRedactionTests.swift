import XCTest
@testable import JamfReports

/// A message writes a long name cut (`ConfigSchema.displayText`), so redaction hides that form too.
final class CutNameRedactionTests: XCTestCase {
    private var root: URL!
    private let long = "AcmeHoldingsInternational" + String(repeating: "x", count: 50)
    private var cut: String { ConfigSchema.displayText(long) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-cut-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private func workspace(_ name: String) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("config.yaml"))
        return folder
    }

    private func shared(_ line: String, profile: String) -> String {
        LogRedactor.redactedForSharing(
            line, profiles: [profile], scopeIDs: { _ in [] }, serverHosts: { _ in [] })
    }

    /// Every form hidden before the cut one was added is still listed.
    func testTheWrittenFormsKeepTheOldOnes() {
        for name in ["Acme Corp", "acme/eu", long, "Acme\u{200B}Lab"] {
            let old = [name, ProfileName.pathComponent(name), ProfileName.labelComponent(name)]
            let new = LogRedactor.writtenForms(of: name)
            XCTAssertEqual(Array(new.prefix(3)), old)
            XCTAssertEqual(Array(new.dropFirst(3)), [ConfigSchema.displayText(name)])
            print("forms \(name.debugDescription): old \(old) new \(new)")
        }
    }

    func testTheRunsOwnLongNameGoesInEveryShapeALineWritesIt() {
        XCTAssertNotEqual(cut, long)
        for line in [
            "[error] Invalid profile '\(cut)'", "[ok] \(cut) is pinned on this Mac.",
            "[warn] \(cut): no daily summary could be read", "Backups are old (\(cut))",
            "left out: alpha; \(cut)",
        ] {
            let out = shared(line, profile: long)
            XCTAssertFalse(out.contains("AcmeHoldings"), out)
        }
    }

    func testAnotherWorkspacesLongNameGoesCutToo() throws {
        _ = try workspace(long)
        let out = shared("[warn] \(cut): not read", profile: "harbor")
        XCTAssertFalse(out.contains("AcmeHoldings"), out)
        XCTAssertTrue(out.contains("not read"), out)
    }

    func testASavedLoginsLongNameGoesCutToo() throws {
        // A profile of its own: the result's folder outlives the test.
        let url = try SourceTimingService.fileURL(profile: "cut-login")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let record = SourceTiming(
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), jamfCLIVersion: "1.38.0",
            commands: [SourceTiming.Command(
                kind: "computers", product: "pro", command: "pro computers list", login: long,
                outcome: .finished, exitCode: 0, wallSeconds: 2, callsSeen: 0, droppedLines: 0,
                throttleWaitSeconds: nil, approxBytesTotal: 10, nonSuccessCalls: 0,
                retriedCalls: 0, calls: [])])
        try SourceTiming.encoder().encode(record).write(to: url)

        let out = shared("[warn] login '\(cut)' was refused", profile: "cut-login")
        XCTAssertFalse(out.contains("AcmeHoldings"), out)
    }

    /// `treat-as-shared` shows config values, so a linked workspace's name is added on its own.
    func testCheckHidesALinkedWorkspacesLongNameCut() throws {
        let own = try workspace("harbor")
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent(long), withDestinationURL: own)
        let masker = CheckMasker()
        masker.prepare(
            profile: "harbor", showingConfigValues: true, serverHosts: { _ in [] },
            localWorkspaces: { [] }, scopeIDs: { _ in [] })
        let out = masker.mask("linked workspace \(cut)")
        XCTAssertFalse(out.contains("AcmeHoldings"), out)
    }
}
