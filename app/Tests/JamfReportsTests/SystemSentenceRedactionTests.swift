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

    func testAnotherSystemsSentenceIsLeftAsItIs() {
        let offline = systemError(
            "The Internet connection appears to be offline.", domain: NSURLErrorDomain,
            code: -1009)

        XCTAssertEqual(
            DiagnosticRedactor().redactText(offline.englishDescription),
            "The Internet connection appears to be offline. (NSURLErrorDomain -1009)")
    }
}
