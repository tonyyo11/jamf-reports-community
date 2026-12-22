import Foundation
import XCTest
@testable import JamfReports

/// `check` and `check --json` are pasted into issues and kept in CI logs, so every value they
/// print goes through one mask (`CheckMasker`) and one escape (`CLIRun.terminalSafe`). The class:
/// a value printed beside the seam, not through it. Three of its sites were a finding's `id`,
/// the data folder's path, and the hosts and other workspaces' names a run could not hide
/// because the mask was never told them.
final class CheckMaskingClassTests: XCTestCase {

    private func source(_ path: String) throws -> String {
        try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/\(path)"),
            encoding: .utf8)
    }

    /// The text from `start` to the first line that is only a closing brace at column 0.
    private func body(_ text: String, from start: String) throws -> String {
        let begin = try XCTUnwrap(text.range(of: start), "lost \(start)")
        let end = text.range(of: "\n}\n", range: begin.upperBound..<text.endIndex)
        return String(text[begin.lowerBound..<(end?.lowerBound ?? text.endIndex)])
    }

    /// The `id` is built from EA, agent and baseline names and, for a peer row, a Mac's name; a
    /// script reads it, and the document is kept as a whole.
    func testAFindingIdIsMaskedWithTheTextBesideIt() throws {
        let rows = [DoctorRow(
            id: "cloud.peer.Avas-Studio./Users/jdoe.admin", severity: .warn, title: "t",
            detail: "d", hint: nil, names: ["Avas-Studio"])]
        let text = try CheckJSON.document(
            profile: "acme", report: DoctorReport(rows: rows), masker: CheckMasker())
        XCTAssertFalse(text.localizedCaseInsensitiveContains("Avas-Studio"), text)
        XCTAssertFalse(text.contains("jdoe"), text)
    }

    /// The mask knows nothing of a run's server hosts or the other workspaces' names unless the
    /// entry point hands them over, so each `check` entry point does, before its first line.
    func testEveryCheckEntryPointPreparesTheMaskBeforeItsFirstLine() throws {
        let headless = try source("App/HeadlessRun.swift")
        for function in ["func runCheck(profile: String)", "func runSchoolCheck(profile: String)"] {
            let text = try body(headless, from: function)
            let prepare = try XCTUnwrap(
                text.range(of: "CheckMasker.shared.prepare(profile: profile)"),
                "\(function) never prepares the mask")
            let first = try XCTUnwrap(text.range(of: "checkLine("))
            XCTAssertLessThan(prepare.lowerBound, first.lowerBound,
                              "\(function) prints before it prepares the mask")
        }
        let command = try source("CLI/UtilityCommands.swift")
        let run = try body(command, from: "struct Check: AsyncParsableCommand")
        XCTAssertTrue(run.contains("masker: CheckMasker.prepared(for: profile)"),
                      "check --json writes a document with a mask nobody prepared")
    }

    /// A `data_dir` is from config.yaml, which a peer on a shared workspace can write, and a path
    /// is not text `terminalSafe` is meant to keep: a line feed in it started a line of its own.
    func testNoCheckLineInterpolatesTheDataFolderPathRaw() throws {
        let headless = try source("App/HeadlessRun.swift")
        for function in ["func runCheck(profile: String)", "func runSchoolCheck(profile: String)"] {
            let text = try body(headless, from: function)
            for line in text.split(separator: "\n") where line.contains("\\(dataDir.path)") {
                XCTFail("a check line prints the data folder's path as it is: \(line)")
            }
            // A Foundation error names the file it failed on, and the file is the peer's.
            XCTAssertEqual(
                text.components(separatedBy: "error.englishDescription").count,
                text.components(separatedBy: "fullDisplayText(error.englishDescription)").count,
                "\(function) prints an error's description without cleaning the name in it")
        }
    }

    // MARK: - what a prepared mask knows

    /// The jamf-cli config, the connections and the timestamp authority name the hosts a run
    /// reaches; the generic patterns catch only `https://host` and `*.jamfcloud.com`, so a bare
    /// on-prem host with a port reached the output.
    private func prepared(
        hosts: [String] = ["jss.example.org:8443", "jss.example.org"],
        workspaces: [String] = ["acme-prod", "Acme-Prod", "other-site", "Other-Site-Protect"]
    ) -> CheckMasker {
        let masker = CheckMasker()
        masker.prepare(
            profile: "acme-prod", serverHosts: { _ in hosts }, localWorkspaces: { workspaces })
        return masker
    }

    func testABareServerHostAndAnotherWorkspacesNameAreMasked() {
        let shown = prepared().mask(
            "[warn] jss.example.org:8443 refused; other-site shares acme-prod "
                + "with Other-Site-Protect")
        XCTAssertFalse(shown.contains("jss.example.org"), shown)
        XCTAssertFalse(shown.localizedCaseInsensitiveContains("other-site"), shown)
        XCTAssertTrue(shown.contains("acme-prod"), "the run's own workspace stays: \(shown)")
    }

    func testAnUnpreparedMaskHidesNothingItWasNotTold() {
        let shown = CheckMasker().mask("[warn] jss.example.org:8443 refused for other-site")
        XCTAssertTrue(shown.contains("other-site"), "why every entry point prepares the mask")
    }

    func testTheJSONDocumentMasksTheHostAndTheNamesInEveryString() throws {
        let rows = [DoctorRow(
            id: "ea.other-site.jss.example.org", severity: .warn, title: "other-site",
            detail: "calls jss.example.org:8443 from /Users/jdoe.admin/acme-prod",
            hint: "ask other-site")]
        let text = try CheckJSON.document(
            profile: "acme-prod", report: DoctorReport(rows: rows), masker: prepared())
        for leaked in ["jss.example.org", "other-site", "jdoe"] {
            XCTAssertFalse(text.localizedCaseInsensitiveContains(leaked), "\(leaked): \(text)")
        }
        XCTAssertTrue(text.contains("acme-prod"), "the profile stays: \(text)")
    }

    func testOnePreparedMaskGivesOneNameOnePlaceholderAcrossLines() {
        let masker = prepared()
        let first = masker.mask("[warn] other-site is behind")
        let second = masker.mask("[warn] other-site again")
        func word(_ text: String) -> Substring { text.split(separator: " ")[1] }
        XCTAssertEqual(word(first), word(second), "\(first) / \(second)")
    }

    func testAPathWithALineBreakIsOneLineOfText() {
        let url = URL(fileURLWithPath: "/w/inside\n[ok] forged row\u{202E}")
        let text = checkPathText(url)
        XCTAssertFalse(text.contains("\n"), text)
        XCTAssertFalse(text.contains("\u{202E}"), text)
        XCTAssertTrue(text.hasPrefix("/w/inside"), text)
    }
}
