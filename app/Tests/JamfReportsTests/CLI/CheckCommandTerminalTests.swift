import Foundation
import XCTest
@testable import JamfReports

/// `jamf-reports check` prints names from config.yaml and the EA results, which a peer on a shared
/// workspace can write. On a terminal they go through `CLIRun.write`, which escapes control
/// characters; a bare `print` let an escape sequence reach the admin's terminal.
@MainActor
final class CheckCommandTerminalTests: XCTestCase {

    private static let hostile = "Falcon \u{1B}]0;owned\u{07} State \u{202E}"

    /// The process-wide mask is prepared by whichever `check` ran last; start from no hosts and no
    /// other workspaces, so a workspace named like text printed here cannot mask it.
    override func setUp() async throws {
        CheckMasker.shared.prepare(
            profile: "unmasked", serverHosts: { _ in [] }, localWorkspaces: { [] })
    }

    private func report() -> DoctorReport {
        DoctorReport(rows: [
            DoctorRow(
                id: "ea.test", severity: .warn, title: "EA mapping",
                detail: "no values for \(Self.hostile)", hint: "check \(Self.hostile)"),
            DoctorRow(id: "ok.test", severity: .pass, title: "Fine", detail: "", hint: nil),
        ])
    }

    /// A pseudo-terminal: `isatty` is true on the slave, and what is written there comes out of
    /// the master. Returns the text written by `body`.
    private func onATerminal(_ body: (FileHandle) -> Void) throws -> String {
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        try XCTSkipIf(master < 0, "no pseudo-terminal available")
        defer { close(master) }
        XCTAssertEqual(grantpt(master), 0)
        XCTAssertEqual(unlockpt(master), 0)
        let slave = open(String(cString: ptsname(master)), O_RDWR | O_NOCTTY)
        try XCTSkipIf(slave < 0, "no pseudo-terminal slave")
        defer { close(slave) }
        XCTAssertEqual(isatty(slave), 1)
        body(FileHandle(fileDescriptor: slave, closeOnDealloc: false))
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 16_384)
        let count = read(master, &buffer, buffer.count)
        return String(decoding: buffer.prefix(max(count, 0)), as: UTF8.self)
    }

    func testARowsNamesReachATerminalWithNoControlCharacter() throws {
        let shown = try onATerminal { _ = printDoctorReport(report(), to: $0) }
        XCTAssertTrue(shown.contains("EA mapping"), "the row is printed: \(shown)")
        XCTAssertFalse(shown.contains("\u{1B}"), "an escape reached the terminal")
        XCTAssertFalse(shown.contains("\u{07}"))
        XCTAssertFalse(shown.contains("\u{202E}"))
        XCTAssertTrue(shown.contains("\\u001b"), "written as text so the admin can see it")
    }

    /// Reverses the pipe test of 2f0bf528: `check` is read by a person, and `check | tee log`,
    /// `| less -R` or a captured log reaches a terminal later, so a pipe gets the escaped text.
    func testTheSameReportToAPipeIsEscapedToo() throws {
        let pipe = Pipe()
        _ = printDoctorReport(report(), to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let bytes = try XCTUnwrap(try pipe.fileHandleForReading.readToEnd())
        let shown = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(shown.contains("EA mapping"), shown)
        XCTAssertFalse(shown.contains("\u{1B}"), "an escape reached a captured log")
        XCTAssertTrue(shown.contains("\\u001b"), shown)
    }

    /// A line feed in a name from a peer's file cannot start a line that reads as a row.
    func testALineFeedInANameDoesNotStartAForgedRow() throws {
        let forged = DoctorReport(rows: [DoctorRow(
            id: "ea.forged", severity: .warn, title: "EA coverage dropped",
            detail: "'real\n[ok] config checks passed: 99' fell 20 points", hint: nil)])
        let pipe = Pipe()
        _ = printDoctorReport(forged, to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let shown = String(decoding: try XCTUnwrap(try pipe.fileHandleForReading.readToEnd()),
                           as: UTF8.self)
        let rows = shown.split(separator: "\n").filter { $0.hasPrefix("[") }
        XCTAssertEqual(rows.count, 3, "the pass count, the one row and the summary: \(shown)")
        XCTAssertFalse(rows.contains { $0.contains("passed: 99") }, shown)
        XCTAssertTrue(shown.contains("            [ok] config checks passed: 99"),
                      "the forged text is there, as a continuation of the row: \(shown)")
    }

    /// A path in a row's detail names the account's home folder, and `check` output is pasted
    /// into issues. The user name is masked as it is in a shared log; the rest of the line (the
    /// profile and workspace names an operator reads it for) is kept.
    func testAHomePathInACheckLineIsMaskedLikeASharedLog() throws {
        let rows = DoctorReport(rows: [DoctorRow(
            id: "path.test", severity: .warn, title: "Data folder",
            detail: "/Users/jdoe.admin/Jamf-Reports/acme-prod/jamf-cli-data is empty",
            hint: "look in /Users/jdoe.admin/Jamf-Reports/acme-prod")])
        let pipe = Pipe()
        _ = printDoctorReport(rows, to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let shown = String(decoding: try XCTUnwrap(try pipe.fileHandleForReading.readToEnd()),
                           as: UTF8.self)
        XCTAssertFalse(shown.contains("jdoe"), shown)
        XCTAssertTrue(shown.contains("/Users/user-"), shown)
        XCTAssertTrue(shown.contains("/Jamf-Reports/acme-prod/jamf-cli-data is empty"), shown)
    }

    /// `check --json` is kept by a CI log and pasted into issues as the text is, so a finding's
    /// title, detail and fix mask the home folder's user name the same way. The key a script
    /// reads (`id`), the profile and the workspace names an operator reads it for stay.
    func testAHomePathInACheckJSONFindingIsMaskedLikeACheckLine() throws {
        let report = DoctorReport(rows: [
            DoctorRow(
                id: "path.test", severity: .warn, title: "Folder /Users/jdoe.admin/Reports",
                detail: "/Users/jdoe.admin/Jamf-Reports/acme-prod/jamf-cli-data is empty",
                hint: "look in /Users/jdoe.admin/Jamf-Reports/acme-prod"),
            DoctorRow(id: "plain.test", severity: .suggest, title: "T", detail: "d", hint: nil),
        ])
        let text = try CheckJSON.document(
            profile: "acme-prod", report: report, masker: CheckMasker())
        XCTAssertFalse(text.contains("jdoe"), text)
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(object["profile"] as? String, "acme-prod")
        let findings = try XCTUnwrap(object["findings"] as? [[String: Any]])
        let first = try XCTUnwrap(findings.first)
        XCTAssertEqual(first["id"] as? String, "path.test")
        for key in ["title", "detail", "fix"] {
            XCTAssertTrue((first[key] as? String)?.contains("/Users/user-") == true, "\(key)")
        }
        XCTAssertTrue(
            (first["detail"] as? String)?.contains("/Jamf-Reports/acme-prod/jamf-cli-data is empty")
                == true, "the workspace name stays")
        XCTAssertTrue(findings[1]["fix"] is NSNull, "no repair stays null")
    }

    /// The JSON encoder escapes ESC and the other C0 controls and nothing more, so a
    /// right-to-left override in a peer's name would reach a file raw; each is written out as
    /// text, as `check` lines do. The `id` is built from the same names, which its row declares
    /// (`DoctorRow.idParts`), so it is cleaned too.
    func testAHostileNameInACheckJSONFindingIsWrittenOutAsText() throws {
        let report = DoctorReport(rows: [DoctorRow(
            id: "custom_ea.\(Self.hostile).true_value", idParts: [Self.hostile], severity: .warn,
            title: "EA \(Self.hostile)", detail: "no values for \(Self.hostile)",
            hint: "check \(Self.hostile)")])
        let text = try CheckJSON.document(
            profile: "acme", report: report, masker: CheckMasker())
        for scalar in ["\u{1B}", "\u{07}", "\u{202E}"] {
            XCTAssertFalse(text.contains(scalar), "a raw control or override character")
        }
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let first = try XCTUnwrap((object["findings"] as? [[String: Any]])?.first)
        for key in ["id", "title", "detail", "fix"] {
            XCTAssertTrue((first[key] as? String)?.contains("\\u202e") == true, "\(key)")
        }
    }

    /// `check --json` goes out through `CLIRun.write`, as the text path does, to a pipe (what a
    /// CI step captures) and to a terminal, and arrives with no raw control or override
    /// character and one line feed after the document.
    func testCheckJSONReachesAPipeAndATerminalWithNoRawHostileCharacter() throws {
        let hostileReport = DoctorReport(rows: [DoctorRow(
            id: "custom_ea.\(Self.hostile).true_value", severity: .warn,
            title: "EA \(Self.hostile)", detail: "no values for \(Self.hostile)",
            hint: "check \(Self.hostile)")])
        let pipe = Pipe()
        try CheckJSON.write(
            profile: "acme", report: hostileReport, masker: CheckMasker(),
            to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let piped = String(decoding: try XCTUnwrap(try pipe.fileHandleForReading.readToEnd()),
                           as: UTF8.self)
        let shown = try onATerminal { try? CheckJSON.write(
            profile: "acme", report: hostileReport, masker: CheckMasker(), to: $0) }
        for (name, text) in [("pipe", piped), ("terminal", shown)] {
            for scalar in ["\u{1B}", "\u{07}", "\u{202E}"] {
                XCTAssertFalse(text.contains(scalar), "\(name) got a raw control or override")
            }
            XCTAssertTrue(text.contains("\"findings\""), "\(name): the document is written")
            XCTAssertTrue(text.contains("no values for Falcon"), "\(name): with its findings' words")
            // A pseudo-terminal turns the line feed into CR LF.
            let ended = text.hasSuffix("}\n") || text.hasSuffix("}\r\n")
            XCTAssertTrue(ended, "\(name): the document ends in a line")
        }
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(piped.utf8)))
    }

    /// The masking is in the one writer every `check` line passes, not in each line that
    /// happens to name a path: the three lines that print `configURL.path` and `dataDir.path`
    /// and every row's detail share it.
    func testTheCheckLineWriterMasksTheHomePath() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/App/HeadlessRun.swift"),
            encoding: .utf8)
        let writer = try XCTUnwrap(source.range(of: "private func checkLine("))
        let body = source[writer.lowerBound...].prefix(600)
        XCTAssertTrue(body.contains("CheckMasker.shared.mask("), String(body))
    }

    // MARK: A missing config.yaml

    /// A profile with no folder is a mistyped `--profile`: "restore a copy of the file" would
    /// send the person after a file that never existed. A folder with no config.yaml keeps the
    /// restore line; neither line carries a path.
    func testAMistypedProfileIsNotToldToRestoreAConfig() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("check-missing-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        // The workspaces folder is there: a profile folder missing from it is a spelling slip.
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let absent = root.appendingPathComponent("acmee", isDirectory: true)
        let none = missingConfigLine(profile: "acmee", workspace: absent)
        XCTAssertEqual(
            none, "[error] No workspace for profile 'acmee'; check the spelling of --profile")
        XCTAssertFalse(none.contains(root.path), none)

        let present = root.appendingPathComponent("acme", isDirectory: true)
        try fm.createDirectory(at: present, withIntermediateDirectories: true)
        let bare = missingConfigLine(profile: "acme", workspace: present)
        XCTAssertEqual(
            bare, "[error] config.yaml is missing, so the app did not read it; "
                + "restore a copy of the file")
    }

    /// `check --json` reads the doctor's rows, not the text path's line, so the doctor says it too:
    /// a profile with no folder is a spelling mistake, and a folder with no file keeps the repair.
    func testTheDoctorTellsAMistypedProfileFromAMissingFile() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("doctor-missing-\(UUID().uuidString)")
        try fm.createDirectory(
            at: root.appendingPathComponent("acme", isDirectory: true),
            withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let typo = try XCTUnwrap(ConfigDoctorService.run(
            profile: "acmee", workspaceRoot: root, includeProbes: false).rows
            .first { $0.id == "config.parse" })
        XCTAssertTrue(typo.detail.contains("No workspace for profile 'acmee'"), typo.detail)
        XCTAssertFalse((typo.hint ?? "").localizedCaseInsensitiveContains("restore"), typo.hint ?? "")
        let bare = try XCTUnwrap(ConfigDoctorService.run(
            profile: "acme", workspaceRoot: root, includeProbes: false).rows
            .first { $0.id == "config.parse" })
        XCTAssertFalse(bare.detail.contains("No workspace"), bare.detail)
        XCTAssertTrue((bare.hint ?? "").contains("Restore a copy"), bare.hint ?? "")
    }

    // MARK: One mask for the run, and the other Macs' names

    private static let twoPaths = DoctorReport(rows: [
        DoctorRow(id: "a", severity: .warn, title: "A", detail: "/Users/jdoe.admin/one", hint: nil),
        DoctorRow(id: "b", severity: .warn, title: "B", detail: "/Users/jdoe.admin/two",
                  hint: "/Users/jdoe.admin/three"),
    ])

    private func placeholders(in text: String) throws -> [String] {
        let regex = try NSRegularExpression(pattern: "/Users/(user-[0-9a-f]{8})")
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    /// A redactor draws its own placeholders, and one per line made a single home folder read as
    /// a different user on every line of the output.
    func testOneHomeFolderReadsAsTheSameUserOnEveryCheckLine() throws {
        let pipe = Pipe()
        _ = printDoctorReport(Self.twoPaths, to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let found = try placeholders(in: text)
        XCTAssertEqual(found.count, 3, text)
        XCTAssertEqual(Set(found).count, 1, "one user, three lines: \(text)")
        XCTAssertFalse(text.contains("jdoe"), text)
    }

    func testOneHomeFolderReadsAsTheSameUserThroughoutCheckJSON() throws {
        let text = try CheckJSON.document(
            profile: "acme", report: Self.twoPaths, masker: CheckMasker())
        // The encoder writes `/` as `\/`, so read the strings back before matching a path.
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let strings = (object["findings"] as? [[String: Any]] ?? []).flatMap { finding in
            ["title", "detail", "fix"].compactMap { finding[$0] as? String }
        }.joined(separator: "\n")
        let found = try placeholders(in: strings)
        XCTAssertEqual(found.count, 3, strings)
        XCTAssertEqual(Set(found).count, 1, strings)
    }

    /// The shared-workspace rows print the other Macs' names, which are not a home folder or a
    /// host in a URL, so nothing masked them: the rows carry the names they print.
    func testTheOtherMacsNamesAHealthRowPrintsAreMaskedInBothForms() throws {
        let rows = [DoctorRow(
            id: "cloud.peers", severity: .warn, title: "2 other Mac(s) share this workspace",
            detail: "Last collects: Avas-Studio 2 hours ago, loaner-mba-14 (no collect recorded).",
            hint: "Ask Avas-Studio's owner.", names: ["Avas-Studio", "loaner-mba-14"])]
        let pipe = Pipe()
        _ = printDoctorReport(DoctorReport(rows: rows), to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let json = try CheckJSON.document(
            profile: "acme", report: DoctorReport(rows: rows), masker: CheckMasker())
        for shown in [text, json] {
            XCTAssertFalse(shown.localizedCaseInsensitiveContains("Avas-Studio"), shown)
            XCTAssertFalse(shown.localizedCaseInsensitiveContains("loaner-mba"), shown)
            XCTAssertTrue(shown.contains("2 hours ago"), "the row's own words stay: \(shown)")
        }
    }

    func testZeroWidthAndTagCharactersAreWrittenOutToo() {
        XCTAssertEqual(CLIRun.terminalSafe("a\u{200B}b\u{FEFF}c\u{2060}d\u{061C}e"),
                       "a\\u200bb\\ufeffc\\u2060d\\u061ce")
        // U+E0041 (a tag letter) as the surrogate pair a JSON reader expects.
        XCTAssertEqual(CLIRun.terminalSafe("x\u{E0041}y"), "x\\udb40\\udc41y")
        XCTAssertEqual(CLIRun.terminalSafe("Büro-Mac — 15.7 ✓ 日本語"), "Büro-Mac — 15.7 ✓ 日本語")
    }

    /// Every line `check` writes goes through the one writer. A `data_dir` a peer wrote names the
    /// folder, and a bare `print` is buffered while the writer is not, so one stray line also
    /// comes out of order when stdout is a pipe.
    func testNoCheckCommandLineIsABarePrintOrFputs() throws {
        let command = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/CLI/UtilityCommands.swift"),
            encoding: .utf8)
        // `check --json` is the command's own output, not a `runCheck` line.
        let checkStart = try XCTUnwrap(command.range(of: "struct Check: AsyncParsableCommand"))
        let checkEnd = try XCTUnwrap(
            command.range(of: "\n}\n", range: checkStart.upperBound..<command.endIndex))
        let checkJSON = try XCTUnwrap(command.range(of: "struct CheckJSON: Encodable"))
        let jsonEnd = try XCTUnwrap(
            command.range(of: "\n}\n", range: checkJSON.upperBound..<command.endIndex))
        let checkBody = command[checkStart.lowerBound..<checkEnd.lowerBound]
        XCTAssertTrue(checkBody.contains("CheckJSON.write"), "check --json uses the writer")
        for line in (checkBody + command[checkJSON.lowerBound..<jsonEnd.lowerBound])
            .split(separator: "\n") {
            XCTAssertFalse(
                line.contains("print(") || line.contains("fputs("),
                "a check --json line written without the terminal writer: \(line)")
        }
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/App/HeadlessRun.swift"),
            encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "func runCheck(profile: String)"))
        let end = try XCTUnwrap(source.range(of: "private func checkLine("))
        let body = source[start.lowerBound..<end.lowerBound]
        XCTAssertGreaterThan(body.components(separatedBy: "checkLine(").count - 1, 8)
        let school = try XCTUnwrap(source.range(of: "func runSchoolCheck(profile: String)"))
        let schoolEnd = try XCTUnwrap(
            source.range(of: "\n}\n", range: school.upperBound..<source.endIndex))
        for line in (body + source[school.lowerBound..<schoolEnd.lowerBound]).split(separator: "\n") {
            XCTAssertFalse(
                line.contains("print(") || line.contains("fputs("),
                "a check line written without the terminal writer: \(line)")
        }
    }
}
