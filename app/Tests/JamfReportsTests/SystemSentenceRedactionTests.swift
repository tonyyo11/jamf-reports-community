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

    /// The real archive move. The system's sentence for a file that replaces nothing names the
    /// archive folder, which no folder rule finds; the one for a file that may replace does not.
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
        let codes = [false: "NSCocoaErrorDomain 513", true: "NSPOSIXErrorDomain 13"]
        for (replacing, code) in codes {
            let lines = AuditRunTestCase.Lines()
            XCTAssertFalse(ReportEngine.moveToArchive(
                report, archiveDir: archive, replacing: replacing) { lines.add($0) })

            let line = try XCTUnwrap(lines.all.first)
            XCTAssertEqual(line.contains("AcmeArchive"), !replacing, line)
            XCTAssertEqual(
                DiagnosticRedactor().redactText(line),
                "[warn] Could not archive r.xlsx: [macOS error] (\(code))")
        }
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
            XCTAssertEqual(DiagnosticRedactor().cutSystemSentences(line), once, line)
            XCTAssertEqual(DiagnosticRedactor().cutSystemSentences(once), once, line)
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

    /// A name or folder someone chose is hidden whole, whatever it is called.
    func testAChosenNameIsHiddenWholeInSharedText() {
        let error = systemError(Self.german).englishDescription
        let marked = "Cedar [macOS error] Ops"
        let coded = "Cedar (NSPOSIXErrorDomain 2) Ops"
        let lines = [
            "[warn] \(marked): not collected",
            "[warn] x: \(error) while writing \(coded)",
            "[plan] profile \(marked) — collecting protect",
        ]
        for plan in [lines[2], "\(ReportEngine.platformRunsAsPlanPrefix)\(marked)"] {
            assertHidden(["Cedar", "Ops"], in: plan) { DiagnosticRedactor().redactText($0) }
        }
        XCTAssertEqual(
            LogRedactor.redactedForSharing(
                lines[1], profiles: [], otherNames: [coded], localWorkspaces: { [] }),
            "[warn] [macOS error] (NSPOSIXErrorDomain 2)\nREDACTED_REST")
        for line in lines {
            assertHidden(["Cedar", "Ops"], in: line) {
                LogRedactor.redactedForSharing(
                    $0, profiles: [], otherNames: [marked, coded], localWorkspaces: { [] })
            }
            assertHidden(["Cedar", "Ops"], in: line) {
                LogRedactor.redactedForSharing(
                    $0, profiles: [], namesFirst: [marked, coded], localWorkspaces: { [] })
            }
            assertHidden(["Cedar", "Ops"], in: line) {
                LogRedactor.redactedForSharing(
                    $0, profiles: [], localWorkspaces: { [] },
                    loginRules: [RunRecordLogins(
                        logins: [(marked, "protect"), (coded, "protect")], own: "other")])
            }
        }
    }

    func testAChosenFolderIsHiddenWholeInSharedText() {
        let error = systemError(Self.german).englishDescription
        let lines = [
            #"[warn] output_dir "/opt/Larch [macOS error] Share" is not used: a link."#,
            "[warn] x: \(error); "
                + #"archive_dir "/opt/Larch (NSPOSIXErrorDomain 2) Share" is not used: a link."#,
            "[warn] Path '/opt/Larch [macOS error] Share' escapes workspace root Larch",
            "[warn] “r.xlsx” could not be written in the folder “/opt/Larch [macOS error] Share”: "
                + "[macOS error] full (NSCocoaErrorDomain 640)",
            "[warn] “OneDrive-Larch [macOS error] Share” could not be written "
                + "in the folder “x”: no",
            "[warn] The folder “/opt/Larch [macOS error] Share” doesn’t exist.",
            "[warn] The file “/opt/Larch [macOS error] Share” couldn’t be saved in the folder “x”.",
            #"[warn] archive_dir "x" is not used: /opt/Larch [macOS error] Share" is not used"#,
            "[warn] The file “a” couldn’t be saved in the folder “/opt/Larch [macOS error] Share”.",
            "[warn] “r.xlsx” could not be written in the folder “/opt/Larch” Share [macOS error] "
                + "x”: [macOS error] full (NSCocoaErrorDomain 640)",
            "[warn] x: \(error); kept in "
                + "/Library/CloudStorage/OneDrive-Larch (NSPOSIXErrorDomain 2) Share/x",
        ]
        for line in lines {
            assertHidden(["/opt/Larch", "OneDrive-Larch", "Share"], in: line) { shared($0) }
            assertHidden(["/opt/Larch", "OneDrive-Larch", "Share"], in: line) {
                DiagnosticRedactor().redactText($0)
            }
        }
    }

    /// Taking a name whole never gives up the cut itself, or another name it touches.
    func testHidingAChosenNameWholeKeepsTheErrorCut() {
        let sentence = "[warn] x: [macOS error] The file “Plan.xlsx” (NSCocoaErrorDomain 513)"
        XCTAssertEqual(
            LogRedactor.redactedForSharing(
                sentence, profiles: [], namesFirst: ["[macOS error] The"], localWorkspaces: { [] }),
            "[warn] x: [macOS error] (NSCocoaErrorDomain 513)")
        XCTAssertEqual(
            LogRedactor.redactedForSharing(
                "Mac 01 Acme [macOS error] x (NSCocoaErrorDomain 4)", profiles: [],
                otherNames: ["Acme [macOS error] x"], namesFirst: ["Mac 01 Acme"],
                localWorkspaces: { [] }),
            "[macOS error] (NSCocoaErrorDomain 4)")
        // One name across two cuts of a line keeps the line's last code.
        XCTAssertEqual(
            DiagnosticRedactor().redactText(
                "x: [macOS error] Fehler (NSCocoaErrorDomain 513); "
                    + #"output_dir "/opt/Larch (NSPOSIXErrorDomain 2) [macOS error] Share" "#
                    + "is not used"),
            "[macOS error] (NSPOSIXErrorDomain 2)\nREDACTED_REST")
    }

    /// A name the sentence holds whole goes with it and costs the line none of its own words.
    func testANameInsideASentenceLeavesTheLineItsWords() {
        XCTAssertEqual(
            LogRedactor.redactedForSharing(
                "[warn] x: [macOS error] Cedar is gone. (NSCocoaErrorDomain 4)",
                profiles: [], namesFirst: ["Cedar"], localWorkspaces: { [] }),
            "[warn] x: [macOS error] (NSCocoaErrorDomain 4)")
    }

    /// Nothing under a line cut short is shared: a value there may be named only by that line.
    func testNothingUnderALineCutShortIsShared() {
        let lines = "[warn] Ridge [macOS error] Mac (NSCocoaErrorDomain 4) client_secret:\n"
            + "  s3cr3tValue99"
        XCTAssertEqual(
            LogRedactor.redactedForSharing(
                lines, profiles: [], namesFirst: ["Ridge [macOS error] Mac"],
                localWorkspaces: { [] }),
            "[warn] [macOS error] (NSCocoaErrorDomain 4)\nREDACTED_REST")
        // A line with no level takes none from the line under it.
        XCTAssertEqual(
            LogRedactor.redactedForSharing(
                "Ridge [macOS error] Mac (NSCocoaErrorDomain 4)\n[warn] later", profiles: [],
                namesFirst: ["Ridge [macOS error] Mac"], localWorkspaces: { [] }),
            "[macOS error] (NSCocoaErrorDomain 4)\nREDACTED_REST")
    }

    /// A kind of name the user left readable ends no text.
    func testADeviceNameLeftReadableEndsNoText() throws {
        let data = FileManager.default.temporaryDirectory
            .appendingPathComponent("sentence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: data) }
        try #"[{"computerName": "Ridge [macOS error] Mac"}]"#.write(
            to: data.appendingPathComponent("computers.json"), atomically: true, encoding: .utf8)
        let redactor = DiagnosticRedactor(redactDeviceNames: false)
        XCTAssertEqual(redactor.seedFromWorkspace(data), 1)

        let out = redactor.redactText(
            "[warn] Ridge [macOS error] Mac (NSCocoaErrorDomain 4)\n[info] next")

        XCTAssertTrue(out.hasSuffix("\n[info] next"), out)
    }

    /// What stands above the line that ends the text is shared as usual.
    func testTheLinesAboveALineCutShortAreShared() {
        let lines = "[warn] a [macOS error] x (NSCocoaErrorDomain 4)\n[info] plain\n"
            + "[warn] Ridge [macOS error] Mac (NSCocoaErrorDomain 5)\n"
        func ridge(_ text: String) -> String {
            LogRedactor.redactedForSharing(
                text, profiles: [], namesFirst: ["Ridge [macOS error] Mac"],
                localWorkspaces: { [] })
        }
        let shown = "[warn] a [macOS error] (NSCocoaErrorDomain 4)\n[info] plain\n"
            + "[warn] [macOS error] (NSCocoaErrorDomain 5)"
        XCTAssertEqual(ridge(lines), shown + "\n")
        // The first such line ends the text, whatever follows it.
        XCTAssertEqual(
            ridge(lines + "[warn] Ridge [macOS error] Mac (NSCocoaErrorDomain 6)"),
            shown + "\nREDACTED_REST")
        // A name with a line break in it ends the text from its first line.
        XCTAssertEqual(
            LogRedactor.redactedForSharing(
                "[warn] Cedar\n[macOS error] x (NSCocoaErrorDomain 4)", profiles: [],
                namesFirst: ["Cedar\n[macOS error] x"], localWorkspaces: { [] }),
            "[warn] [macOS error] (NSCocoaErrorDomain 4)")
    }

    /// A name that runs over a line break into the line that ends the text ends it where it starts.
    func testANameRunningIntoACutShortLineEndsTheTextWhereItStarts() {
        let lines = "[info] first\n[info] host Cedar\n"
            + "[warn] Ridge [macOS error] Mac (NSCocoaErrorDomain 4)"
        XCTAssertEqual(
            LogRedactor.redactedForSharing(
                lines, profiles: [], otherNames: ["Cedar\n[warn] Ridge"],
                namesFirst: ["Ridge [macOS error] Mac"], localWorkspaces: { [] }),
            "[info] first\n[warn] [macOS error] (NSCocoaErrorDomain 4)")
    }

    /// Each name that runs into the dropped lines moves the cut up, however many there are.
    func testNamesRunningIntoEachOtherEndTheTextWhereTheFirstStarts() {
        let lines = "[info] first\n[info] host Larch\nQuill Cedar\n"
            + "[warn] Ridge [macOS error] Mac (NSCocoaErrorDomain 4)"
        let out = LogRedactor.redactedForSharing(
            lines, profiles: [], otherNames: ["Larch\nQuill", "Cedar\n[warn] Ridge"],
            namesFirst: ["Ridge [macOS error] Mac"], localWorkspaces: { [] })
        XCTAssertFalse(out.contains("Larch"), out)
        XCTAssertTrue(out.hasPrefix("[info] first\n"), out)
    }

    /// A second write failure on a line does not end the text.
    func testASecondWriteFailureOnALineKeepsTheFollowingLines() {
        let out = shared(
            "[warn] “a.html” could not be written in the folder “R”: [macOS error] You can’t save "
                + "the file in the folder “R”. (NSCocoaErrorDomain 513); “b.html” could not be "
                + "written in the folder “R”: the system gave no reason\n[info] next")
        XCTAssertTrue(out.hasSuffix("\n[info] next"), out)
    }

    /// A synced folder named before a sentence costs no other line.
    func testASyncedFolderBeforeASentenceKeepsTheFollowingLines() {
        let out = shared(
            "[warn] unchecked: /Users/x/Library/CloudStorage/OneDrive-Larch "
                + "([macOS error] The folder can’t be opened. (NSCocoaErrorDomain 257))\n"
                + "[info] next")
        XCTAssertFalse(out.contains("Larch"), out)
        XCTAssertTrue(out.contains("unchecked: "), out)
        XCTAssertTrue(out.hasSuffix("\n[info] next"), out)
    }

    /// A folder warning's folder stays hidden whatever else on its line is a name.
    func testAFolderStaysHiddenBesideAName() {
        let line = #"[warn] retention.archive_dir "/opt/Larch" is not used: "#
            + "[macOS error] The folder “x” doesn’t exist. (NSCocoaErrorDomain 4)"
        assertHidden(["Larch"], in: line) {
            LogRedactor.redactedForSharing(
                $0, profiles: [], namesFirst: ["is not used: [macOS error]"],
                localWorkspaces: { [] })
        }
    }

    /// A secret whose closing quote would be dropped goes with the text that holds it.
    func testAValueRunningIntoACutShortLineIsNotLeftBehind() {
        let lines = "[info] first\n\"access_token\": \"\nqzmvbxkplrtwyhgfdsnacjeu\n"
            + "[warn] Ridge [macOS error] Mac (NSCocoaErrorDomain 4)\n\""
        let out = LogRedactor.redactedForSharing(
            lines, profiles: [], namesFirst: ["Ridge [macOS error] Mac"], localWorkspaces: { [] })
        XCTAssertFalse(out.contains("qzmvbxkplrtwyhgfdsnacjeu"), out)
        XCTAssertTrue(out.hasPrefix("[info] first\n"), out)
        XCTAssertTrue(out.hasSuffix("\nREDACTED_REST"), out)
    }

    /// Punctuation after a sentence's codes is nothing left of a folder's name.
    func testASyncedFolderClosedBeforeTheCodesKeepsTheFollowingLines() {
        let folder = "in the folder “OneDrive-Larch”"
        let out = shared(
            "[warn] “a.html” could not be written \(folder): [macOS error] You can’t save the "
                + "file \(folder). (NSCocoaErrorDomain 513); “b.html” could not be written "
                + "\(folder): the system gave no reason\n[info] next")
        XCTAssertFalse(out.contains("Larch"), out)
        XCTAssertTrue(out.hasSuffix("\n[info] next"), out)
    }

    /// The warnings whose folder runs to the end of their line, after a sentence took the words
    /// that open them.
    func testAFolderNamedAfterASentenceOnItsLineIsHiddenWhole() {
        let sentence = "[warn] x: [macOS error] Fehler. (NSCocoaErrorDomain 513); "
        for opener in [
            "Could not create archive dir ", "Disallowed absolute path: ",
            "World-readable folder: ", "into a sensitive path: ",
        ] {
            let line = sentence + opener + "/opt/Larch (NSPOSIXErrorDomain 2) Share"
            assertHidden(["Larch", "Share"], in: line) { shared($0) }
        }
        // One whose own sentence follows its folder costs no other line.
        let honest = shared(
            "[warn] Could not create archive dir /opt/Larch: [macOS error] full "
                + "(NSCocoaErrorDomain 640)\n[info] next")
        XCTAssertTrue(honest.hasSuffix("\n[info] next"), honest)
    }

    /// A log of many cut lines that each name a synced folder is read once.
    func testManyCutLinesNamingASyncedFolderAreReadOnce() {
        let line = "[warn] x /Users/a/Library/CloudStorage/OneDrive-Larch/r.xlsx: [macOS error] "
            + "The file couldn’t be opened. (NSCocoaErrorDomain 260)\n"
        assertReadOnce("", line, count: 20_000, within: .seconds(6)) {
            _ = DiagnosticRedactor().cutSystemSentences($0)
        }
    }

    /// The error's own codes after the cut are not more of a synced folder's name.
    func testAFileProviderCodeAfterASyncedFolderKeepsTheFollowingLines() {
        let out = shared(
            "[warn] r: [macOS error] The file “r.xlsx” couldn’t be saved in the folder "
                + "“OneDrive - Larch”. (NSCocoaErrorDomain 512) "
                + "(NSFileProviderErrorDomain -1005)\n[info] next")
        XCTAssertFalse(out.contains("Larch"), out)
        XCTAssertTrue(out.hasSuffix("(NSFileProviderErrorDomain -1005)\n[info] next"), out)
    }

    /// Every line break crossed by a secret: the walk up to where the text ends is one pass.
    func testSecretsCrossingEveryLineBreakAreReadOnce() {
        let tail = "abcdefghij Ridge [macOS error] Mac (NSCocoaErrorDomain 4)"
        assertReadOnce("", "abcdefghij client_secret:\n", count: 20_000, within: .seconds(6)) {
            _ = DiagnosticRedactor().cutSystemSentences(
                $0 + tail, names: ["Ridge [macOS error] Mac"])
        }
    }

    /// A long log with a sentence on every line is rewritten once, not once for each cut.
    func testManySentencesAreCutInOnePass() {
        let line = "[warn] x: [macOS error] y (NSCocoaErrorDomain 4)\n"
        assertReadOnce("", line, count: 160_000, within: .seconds(6)) {
            _ = DiagnosticRedactor().cutSystemSentences($0)
        }
    }

    /// A host or an ID from a settings file is a name too.
    func testASeededHostOrIDIsHiddenWholeInSharedText() {
        let value = "Larch [macOS error] Share.example.org"
        let line = "[warn] tsa \(value): no reply"
        assertHidden(["Larch", "Share"], in: line) {
            LogRedactor.redactedForSharing(
                $0, profiles: [], otherHosts: [value], localWorkspaces: { [] })
        }
        assertHidden(["Larch", "Share"], in: line) {
            LogRedactor.redactedForSharing(
                $0, profiles: [], extraScopeIDs: [value], localWorkspaces: { [] })
        }
    }

    /// Host names left readable end no text.
    func testAHostNameLeftReadableEndsNoText() {
        let value = "Larch [macOS error] Share.example.org"
        func shared(hidingHosts: Bool) -> String {
            let redactor = DiagnosticRedactor(redactHostnames: hidingHosts)
            redactor.seedServerHosts([value])
            return redactor.redactText(
                "[warn] tsa \(value) (NSCocoaErrorDomain 4)\n[info] next")
        }

        XCTAssertTrue(shared(hidingHosts: false).hasSuffix("\n[info] next"))
        XCTAssertTrue(shared(hidingHosts: true).hasSuffix("\nREDACTED_REST"))
    }

    /// The marker is found by its characters' codes, so a mark joined to its bracket is no cover.
    func testAMarkJoinedToTheMarkerStillCuts() {
        XCTAssertEqual(
            DiagnosticRedactor().redactText("a\u{0600}[macOS error] Plan.xlsx"),
            "a\u{0600}[macOS error]")
    }

    /// A sentence can hold other kinds of line break; a line is the log's own, ended by "\n".
    func testAnotherKindOfLineBreakInsideASentenceIsSafe() {
        let line = "[warn] [macOS error] a\u{2028}b (NSCocoaErrorDomain 4) Cedar [macOS error] x"
        assertHidden(["Cedar"], in: line) {
            LogRedactor.redactedForSharing(
                $0, profiles: [], namesFirst: ["Cedar [macOS error] x"], localWorkspaces: { [] })
        }
    }

    /// Nothing of `parts` is shown, the marker and the line's level stay, and sharing the result
    /// again changes nothing.
    private func assertHidden(
        _ parts: [String], in line: String, file: StaticString = #filePath, at: UInt = #line,
        by share: (String) -> String
    ) {
        let once = share(line)
        for part in parts {
            XCTAssertFalse(once.contains(part), "\(line) -> \(once)", file: file, line: at)
        }
        XCTAssertTrue(
            once.contains(Localization.systemSentenceMarker), "\(line) -> \(once)",
            file: file, line: at)
        XCTAssertTrue(
            once.hasPrefix(String(line.prefix { $0 != " " })), "\(line) -> \(once)",
            file: file, line: at)
        XCTAssertEqual(unnumbered(share(once)), unnumbered(once), line, file: file, line: at)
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
            XCTAssertTrue(once.hasPrefix(String(line.prefix(7))), "\(line) -> \(once)")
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
