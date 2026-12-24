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
            XCTAssertEqual(
                Array(new.dropFirst(3)),
                old.map(ConfigSchema.displayText).filter { !old.contains($0) })
        }
    }

    func testTheRunsOwnLongNameGoesInEveryShapeALineWritesIt() {
        XCTAssertNotEqual(cut, long)
        for (line, kept) in [
            ("[error] Invalid profile '\(cut)'", "Invalid profile"),
            ("[ok] \(cut) is pinned on this Mac.", "pinned on this Mac"),
            ("[warn] \(cut): no daily summary could be read", "no daily summary"),
            ("Backups are old (\(cut))", "Backups are old"), ("left out: alpha; \(cut)", "alpha"),
        ] {
            let out = shared(line, profile: long)
            XCTAssertFalse(out.contains("AcmeHoldings"), out)
            XCTAssertTrue(out.contains(kept), out)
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
        XCTAssertTrue(out.contains("was refused"), out)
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
        XCTAssertTrue(out.contains("linked workspace"), out)
    }

    func testALongNamesFolderFormGoesCutToo() throws {
        let folder = ProfileName.pathComponent("Acme: " + long)
        _ = try workspace(folder)
        let line = "[warn] \(ConfigSchema.displayText(folder)): not merged"
        let out = shared(line, profile: "harbor")
        XCTAssertFalse(out.contains("AcmeHoldings"), out)
    }

    /// A soft hyphen keeps the name from being a log word until a message cleans it.
    func testANameThatCleansToALogWordMasksNoWord() throws {
        _ = try workspace(ProfileName.pathComponent("wa\u{AD}rn"))
        _ = try workspace(ProfileName.pathComponent("error\u{AD} "))
        let out = shared("2 warn lines and 1 error line", profile: "harbor")
        XCTAssertTrue(out.contains("warn lines") && out.contains("error line"), out)
    }

    func testCheckLeavesTheRunsOwnLongNameReadable() throws {
        let name = "Acme: " + long
        _ = try workspace(ProfileName.pathComponent(name))
        let masker = CheckMasker()
        masker.prepare(
            profile: name, showingConfigValues: true, serverHosts: { _ in [] },
            scopeIDs: { _ in [] })
        let written = ConfigSchema.displayText(ProfileName.pathComponent(name))
        let out = masker.mask("[warn] \(written): not read")
        XCTAssertTrue(out.contains(written), out)
    }
}
