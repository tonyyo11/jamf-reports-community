import XCTest
@testable import JamfReports

/// macOS words its file errors in the Mac's language and can name folders in them, so text that
/// leaves the Mac keeps the error's domain and code and not the sentence. The run log keeps both.
final class SystemSentenceRedactionTests: XCTestCase {
    private static let german =
        "Sie haben nicht die Zugriffsrechte, um die Datei „r.xlsx“ im Ordner „AcmeReports“ zu "
        + "sichern."

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-sentence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func systemError(
        _ sentence: String, domain: String = NSCocoaErrorDomain, code: Int = 513
    ) -> any Error {
        NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: sentence])
    }

    func testAGermanSystemSentenceIsWithheldFromSharedTextAndKeptInTheRunLog() {
        for (domain, code) in [(NSCocoaErrorDomain, 513), (NSPOSIXErrorDomain, 13)] {
            let error = systemError(Self.german, domain: domain, code: code)
            let line = "[warn] CSV folder not written: " + error.englishDescription

            XCTAssertTrue(LogRedactor.redact(line).contains(Self.german), line)
            XCTAssertEqual(
                DiagnosticRedactor().redactText(line),
                "[warn] CSV folder not written: [macOS error] (\(domain) \(code))")
        }
    }

    /// The real archive move: its sentence names the archive folder, which no folder rule finds.
    func testAFailedArchiveMoveKeepsItsFolderOutOfSharedText() throws {
        let fm = FileManager.default
        let root = try temporaryFolder()
        let archive = root.appendingPathComponent("AcmeArchive", isDirectory: true)
        try fm.createDirectory(at: archive, withIntermediateDirectories: true)
        let report = root.appendingPathComponent("r.xlsx")
        try Data("x".utf8).write(to: report)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: archive.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: archive.path)
            try? fm.removeItem(at: root)
        }
        let lines = AuditRunTestCase.Lines()

        XCTAssertFalse(ReportEngine.moveToArchive(report, archiveDir: archive) { lines.add($0) })

        let line = try XCTUnwrap(lines.all.first)
        XCTAssertTrue(line.contains("AcmeArchive"), line)
        XCTAssertEqual(
            DiagnosticRedactor().redactText(line),
            "[warn] Could not archive r.xlsx: [macOS error] (NSCocoaErrorDomain 513)")
    }

    func testAReportWriteFailureLosesTheSystemsReason() {
        let underlying = NSError(
            domain: NSCocoaErrorDomain, code: 640,
            userInfo: [NSLocalizedFailureReasonErrorKey:
                "Das Volume “a” ist voll:\nAcmeShare."])
        let failure = ReportWriteFailure(
            file: "r.xlsx", folder: "AcmeReports", underlying: underlying)

        XCTAssertTrue(failure.englishDescription.contains("AcmeShare"))
        XCTAssertEqual(
            DiagnosticRedactor().redactText(failure.englishDescription),
            "“r.xlsx” could not be written in the folder “REDACTED_FOLDER”: "
                + "[macOS error] (NSCocoaErrorDomain 640)")
    }

    /// A sentence over two lines, or cut before its code, leaves nothing behind.
    func testASentenceSplitOrCutShortIsStillWithheld() {
        let split = systemError("Der Ordner „AcmeShare“\nfehlt.").englishDescription
        let redactor = DiagnosticRedactor()

        XCTAssertEqual(redactor.redactText(split), "[macOS error] (NSCocoaErrorDomain 513)")
        XCTAssertEqual(
            redactor.redactText("[warn] x: " + String(split.prefix(30)) + "\n[ok] next line"),
            "[warn] x: [macOS error]\n[ok] next line")
    }

    /// A peer names the files in a shared folder, and macOS quotes them in its sentence.
    func testAFileNameSpellingACodeDoesNotEndTheCut() {
        let error = systemError(
            "„b (NSPOSIXErrorDomain 1).xlsx“ kann nicht im Ordner „AcmeArchive“ liegen.")

        XCTAssertEqual(
            DiagnosticRedactor().redactText("[warn] x: " + error.englishDescription),
            "[warn] x: [macOS error] (NSCocoaErrorDomain 513)")
    }

    /// A Mac named "macOS" is a name to hide, and hiding it first would rewrite the marker.
    func testAMacNamedAfterTheMarkerDoesNotStopTheCut() {
        let shared = LogRedactor.redactedForSharing(
            "[warn] x: " + systemError(Self.german).englishDescription,
            profiles: [], namesFirst: ["macOS"])

        XCTAssertFalse(shared.contains("AcmeReports"), shared)
    }

    /// Jamf names often start "[macOS]", which is not the marker.
    func testAJamfNameWithABracketedPlatformIsNotCut() {
        let line = "[warn] EA [macOS] FileVault Status: column missing"
        XCTAssertEqual(DiagnosticRedactor().redactText(line), line)
    }

    func testCocoasPlainFailureKeepsTheCodeUnderIt() {
        let error = CocoaError(.fileWriteUnknown, userInfo: [
            NSUnderlyingErrorKey: POSIXError(.ENOSPC)])

        XCTAssertEqual(
            DiagnosticRedactor().redactText(error.englishDescription),
            "[macOS error] (NSCocoaErrorDomain 512) (NSPOSIXErrorDomain 28)")
    }

    /// The app's own words, so shared text keeps them.
    func testAClaimRefusalKeepsItsReason() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let claim = root.appendingPathComponent("send.claim", isDirectory: true)
        try FileManager.default.createDirectory(at: claim, withIntermediateDirectories: true)

        XCTAssertThrowsError(
            try AutomationStateFile.claimExclusively(claim, staleAfter: 60)
        ) {
            XCTAssertEqual(
                DiagnosticRedactor().redactText($0.englishDescription),
                "claim send.claim: a folder is at the claim name")
        }
    }

    func testTheLogsFolderAndRefreshRequestLinesCarryTheMarker() throws {
        let fm = FileManager.default
        let closed = try temporaryFolder()
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: closed.path)
        defer {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path)
            try? fm.removeItem(at: closed)
        }
        let start = Date().addingTimeInterval(-1)

        XCTAssertNil(ScheduledRunRecorder(
            workspace: closed,
            label: "com.github.tonyyo11.jamf-reports-community.sentence.run"))
        ManualRefreshRequest.post(appSupport: closed)

        let lines = LogBuffer.shared.snapshot(minLevel: .error, since: start).map(\.message)
        for opening in ["the logs folder could not be created: [macOS error] ",
                        "manual refresh request not written: [macOS error] "] {
            XCTAssertTrue(lines.contains { $0.contains(opening) }, "\(opening) \(lines)")
        }
    }

    /// `redactedForSharing` cuts before it hides names, then `redactText` cuts again, and shared
    /// text can be shared again: the code stays.
    func testTheCodeSurvivesASecondCut() {
        let line = "[warn] CSV folder not written: "
            + systemError(Self.german).englishDescription
        let expected = "[warn] CSV folder not written: [macOS error] (NSCocoaErrorDomain 513)"

        XCTAssertEqual(shared(line), expected)
        XCTAssertEqual(
            DiagnosticRedactor().redactText(DiagnosticRedactor().redactText(line)), expected)
    }

    func testCutTwiceEqualsCutOnce() {
        let german = systemError(Self.german).englishDescription
        let both = CocoaError(.fileWriteUnknown, userInfo: [
            NSUnderlyingErrorKey: POSIXError(.ENOSPC)]).englishDescription
        let lines: [(line: String, once: String)] = [
            ("[warn] x: " + german, "[warn] x: [macOS error] (NSCocoaErrorDomain 513)"),
            (both, "[macOS error] (NSCocoaErrorDomain 512) (NSPOSIXErrorDomain 28)"),
            ("[warn] x: [macOS error] Sie haben keine Rechte.", "[warn] x: [macOS error]"),
            (german + ". Open Settings.",
             "[macOS error] (NSCocoaErrorDomain 513). Open Settings."),
            ("[warn] x: " + systemError(
                "„b (NSPOSIXErrorDomain 1).xlsx“ fehlt.").englishDescription,
             "[warn] x: [macOS error] (NSCocoaErrorDomain 513)"),
            ("[macOS error]", "[macOS error]"),
        ]
        for (line, once) in lines {
            XCTAssertEqual(DiagnosticRedactor.cutSystemSentences(line), once, line)
            XCTAssertEqual(DiagnosticRedactor.cutSystemSentences(once), once, line)
            XCTAssertEqual(shared(line), once, line)
            XCTAssertEqual(shared(shared(line)), once, line)
        }
    }

    /// A folder named after the marker is a folder, not an error: its line keeps the closing
    /// quote the folder rule needs.
    func testAFolderNameHoldingTheMarkerIsStillHidden() {
        let line = #"[warn] retention.archive_dir "/Volumes/Acme[macOS error]x" is not used: "#
            + "a link. Archiving to _archive in the workspace instead."
        let expected = #"[warn] retention.archive_dir "REDACTED_FOLDER" is not used: "#
            + "a link. Archiving to _archive in the workspace instead."

        XCTAssertEqual(DiagnosticRedactor().redactText(line), expected)
        XCTAssertEqual(shared(line), expected)
    }

    /// The other passes `redactedForSharing` runs twice must not change their own output.
    func testSharingSharedTextAgainChangesNothing() {
        let lines = [
            "[info] GET https://jss.example.org:8443/api/v1/computers Authorization: Bearer abc.def",
            "[info] serial C02XG0FDH7JY id 7f1c2a9e-4b3d-4c8a-9e21-5d6f7a8b9c0d user@example.org",
            "[warn] /Users/jdoe/Library/Logs: The folder “AcmeShare” doesn’t exist",
            #"[warn] output_dir "/Volumes/Acme" is not used; client_secret=abc123"#,
            "[info] host jss.example.org 10.1.2.3 +1 (555) 010-0100",
            "[warn] AcmeCorp on C02XG0FDH7JY-mac: not collected",
        ]
        for line in lines {
            let once = shared(line)
            XCTAssertNotEqual(once, line, "the line holds something to hide")
            XCTAssertEqual(unnumbered(shared(once)), unnumbered(once), line)
        }
    }

    /// A second pass gives a `/Users/` account placeholder a new number: the path pattern cannot
    /// tell it from an account name. Nothing more is shown.
    private func unnumbered(_ text: String) -> String {
        text.replacingOccurrences(
            of: "(?<=/Users/user)-[0-9a-f]{8}", with: "-#", options: .regularExpression)
    }

    private func shared(_ text: String) -> String {
        LogRedactor.redactedForSharing(
            text, profiles: [], otherNames: ["AcmeCorp"], namesFirst: ["C02XG0FDH7JY-mac"],
            localWorkspaces: { [] })
    }

    func testAnotherSystemsSentenceIsLeftAsItIs() {
        let offline = systemError(
            "The Internet connection appears to be offline.", domain: NSURLErrorDomain,
            code: -1009)

        XCTAssertEqual(
            DiagnosticRedactor().redactText(offline.englishDescription),
            "The Internet connection appears to be offline. (NSURLErrorDomain -1009)")
    }
}
