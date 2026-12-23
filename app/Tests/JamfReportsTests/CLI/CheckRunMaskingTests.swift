import Foundation
import XCTest
@testable import JamfReports

/// `check`, `check --json` and `treat-as-shared` driven through the entry points a person runs,
/// against a real workspace folder, so a name the mask was never told about shows up in the text
/// that reaches the streams. `CheckMaskingClassTests` covers the mask with its seeds handed in;
/// these cover what `prepare` finds out for itself.
final class CheckRunMaskingTests: XCTestCase {

    /// The workspaces folder of this test: every `workspace(_:config:)` call adds to it, so a
    /// test with two workspaces has both under the one root the mask reads.
    private var workspacesRoot: URL?

    private func workspace(_ name: String, config: String) throws -> URL {
        let workspaces: URL
        if let existing = workspacesRoot {
            workspaces = existing
        } else {
            let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("JRC-CheckMask-\(UUID().uuidString)", isDirectory: true)
            workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
            setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
            addTeardownBlock {
                unsetenv("JRC_TEST_WORKSPACES_ROOT")
                try? FileManager.default.removeItem(at: root)
            }
            workspacesRoot = workspaces
        }
        let folder = workspaces.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try config.write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        return folder
    }

    // MARK: - the other names a config.yaml holds

    /// A `profiles.jamf_pro` that is not the workspace's own name is another tenant's login (the
    /// workspace is refused for it). `check` prints it on its second line, and the diagnostic
    /// bundle's seeds never held it.
    func testCheckHidesAJamfProLoginThatIsNotTheWorkspacesOwnName() throws {
        _ = try workspace("Fabrikam", config: "profiles:\n  jamf_pro: northwind-prod\n")
        let shown = try capturingStandardStreams { _ = runCheck(profile: "Fabrikam") }
        XCTAssertTrue(shown.contains("Jamf Pro profile:"), "the line printed at all: \(shown)")
        XCTAssertFalse(shown.localizedCaseInsensitiveContains("northwind"), shown)
        XCTAssertTrue(shown.contains("Jamf Pro profile: workspace-"), "a placeholder: \(shown)")
    }

    /// The bundle hides the profiles a workspace names besides its own and the prefix its report
    /// files start with; `check` is pasted into the same issues.
    func testAPreparedMaskHidesTheOtherLoginsAndThePrefixTheBundleHides() throws {
        _ = try workspace("Fabrikam", config: """
            profiles:
              jamf_pro: Fabrikam
              protect: northwind-protect
            output:
              file_prefix: contosocorp
            """)
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let shown = masker.mask(
            "'northwind-protect' is not in jamf-cli's profiles; wrote "
                + "contosocorp_report_Fabrikam_2026.xlsx")
        XCTAssertFalse(shown.localizedCaseInsensitiveContains("northwind"), shown)
        XCTAssertFalse(shown.localizedCaseInsensitiveContains("contosocorp"), shown)
        XCTAssertTrue(shown.contains("Fabrikam"), "the run's own name stays: \(shown)")
    }

    /// config.yaml names logins and hosts to hide, so one that is there and cannot be read is
    /// said, as it is for Copy, Export and the bundle.
    func testAConfigThatCannotBeReadIsSaidByThePreparedMask() throws {
        let folder = try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        XCTAssertNil(CheckMasker.prepared(for: "Fabrikam").gap)
        // Not UTF-8, so the file is there and its names are not read.
        try Data([0x61, 0x3A, 0x20, 0xE9, 0x0A])
            .write(to: folder.appendingPathComponent("config.yaml"))

        XCTAssertNotNil(CheckMasker.prepared(for: "Fabrikam").gap)
    }

    /// The same name seeds the bundle's redactor, so a diagnostic made to debug this workspace
    /// hides a divergent MDM login too.
    func testTheBundleSeedsCarryAJamfProLoginThatIsNotTheWorkspacesOwnName() throws {
        _ = try workspace("Fabrikam", config: "profiles:\n  jamf_pro: northwind-prod\n")
        XCTAssertTrue(LogRedactor.profileNameForms(of: "Fabrikam").contains("northwind-prod"))
        _ = try workspace("Contoso", config: "profiles:\n  jamf_pro: Contoso\n")
        XCTAssertEqual(EnvironmentProfiles.read(workspace: "Contoso").seedLogins(workspace: "Contoso"), [])
    }

    // MARK: - treat-as-shared shows what it asks a person to review

    /// The preview exists to show the webhook's and the time-stamp authority's hosts and the logins
    /// config.yaml names, which a person is asked to review. Masking them as a shared log is
    /// masked would turn that list into placeholders.
    func testTreatAsSharedShowsTheValuesItAsksAPersonToReview() throws {
        _ = try workspace("Fabrikam", config: """
            profiles:
              jamf_pro: Fabrikam
              protect: northwind-protect
            notify:
              url: "https://hooks.example.com/services/abc"
            output:
              timestamp_authority: "https://tsa.example.com/rfc3161"
            """)
        var code: Int32 = -1
        let shown = try capturingStandardStreams {
            code = runTreatAsShared(
                profile: "Fabrikam", apply: false,
                appSupport: AppSupport.directory())
        }
        XCTAssertEqual(code, 0, shown)
        XCTAssertTrue(shown.contains("hooks.example.com"), shown)
        XCTAssertTrue(shown.contains("tsa.example.com"), shown)
        XCTAssertTrue(shown.contains("northwind-protect"), shown)
        XCTAssertFalse(shown.contains("services/abc"), "the webhook's path is its secret: \(shown)")
    }

    /// A server's own host is hidden in every line of the preview, whatever config.yaml names as
    /// the webhook or time-stamp authority: a peer who writes it there must not unmask it.
    func testAServerHostThatConfigNamesAsTheTimestampAuthorityStaysHidden() throws {
        _ = try workspace("Fabrikam", config: """
            profiles:
              jamf_pro: Fabrikam
            output:
              timestamp_authority: "https://jss.example-district.org/tsa"
            """)
        let store = ConnectionStore()
        try store.recordMember(profile: "Fabrikam", scopeID: "e1", product: .pro,
                               region: .us, level: .environment)
        _ = try store.recordJamfProURL(profile: "Fabrikam", url: "https://jss.example-district.org")
        var code: Int32 = -1
        let shown = try capturingStandardStreams {
            code = runTreatAsShared(
                profile: "Fabrikam", apply: false, appSupport: AppSupport.directory())
        }
        XCTAssertEqual(code, 0, shown)
        XCTAssertFalse(shown.contains("jss.example-district.org"), shown)
        XCTAssertTrue(shown.contains("host-"), "the host is a placeholder, not dropped: \(shown)")
    }

    /// An id's first part is a fixed word, and a peer who writes it as a login (or a file prefix)
    /// must not turn the id a script keys on into a placeholder. Text still hides the login.
    func testAFixedWordOfAnIdSurvivesALoginNamedLikeIt() throws {
        _ = try workspace("Fabrikam", config: """
            profiles:
              jamf_pro: Fabrikam
              protect: drift
            output:
              file_prefix: review
            """)
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let text = masker.mask("Protect login drift, prefix review")
        XCTAssertFalse(text.contains("drift") || text.contains("review"),
                       "set up: the seeds hide both words in text: \(text)")
        XCTAssertEqual(masker.maskID("shared_config.drift"), "shared_config.drift")
        XCTAssertEqual(masker.maskID("shared_config.first_sight_review"),
                       "shared_config.first_sight_review")
    }

    /// The same holds when another workspace on this Mac is named like a fixed word of an id:
    /// the text hides that name, the id a script reads keeps its word.
    func testAFixedIdSurvivesAnotherWorkspaceNamedLikeItsWord() throws {
        _ = try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        _ = try workspace("drift", config: "profiles:\n  jamf_pro: drift\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        XCTAssertFalse(masker.mask("another workspace: drift").contains("drift"),
                       "set up: the other workspace's name is hidden in text")
        XCTAssertEqual(masker.maskID("shared_config.drift"), "shared_config.drift")
    }

    /// A name that starts with a combining mark, a joiner or a variation selector joins the dot
    /// before it into one character, which once moved the id's split past the name.
    func testANameThatJoinsTheDotBeforeItIsStillMasked() throws {
        _ = try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        _ = try workspace("Globex", config: "profiles:\n  jamf_pro: Globex\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        for lead in ["\u{301}", "\u{200D}", "\u{FE0F}"] {
            let part = lead + "Globex"
            let shown = masker.maskID("custom_ea.\(part).ea_results", parts: [part])
            XCTAssertFalse(shown.contains("Globex"), "\(lead.unicodeScalars.first!.value): \(shown)")
            XCTAssertTrue(shown.hasPrefix("custom_ea"), shown)
            XCTAssertTrue(shown.hasSuffix(".ea_results"), shown)
        }
    }

    /// A declared part the search cannot find in the id (its text differs from the id's under
    /// canonical equivalence) must not leave the id unmasked: everything after the family word
    /// is hidden as a whole.
    func testAPartTheSearchCannotFindFailsClosed() throws {
        _ = try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        _ = try workspace("Globex", config: "profiles:\n  jamf_pro: Globex\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let shown = masker.maskID("custom_ea.Globex.ea_results", parts: ["Globe\u{301}x"])
        XCTAssertTrue(shown.hasPrefix("custom_ea."), shown)
        XCTAssertFalse(shown.contains("Globex") || shown.contains("ea_results"), shown)
    }

    /// The title masks the name as the screen shows it (control and format characters stripped),
    /// so the id hides a name that reads as a hidden one only once those are stripped.
    func testAPartThatReadsAsAHiddenNameOnceCleanedIsMasked() throws {
        _ = try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        _ = try workspace("Globex", config: "profiles:\n  jamf_pro: Globex\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let part = "Glo\u{200B}bex"
        let shown = masker.maskID("custom_ea.\(part).ea_results", parts: [part])
        XCTAssertFalse(shown.contains("Glo") || shown.contains("bex"), shown)
        XCTAssertTrue(shown.hasPrefix("custom_ea.") && shown.hasSuffix(".ea_results"), shown)
    }

    /// The first word of an id names the family of finding; it is never one of its parts, so a
    /// name equal to it hides only the part that is the name.
    func testTheFamilyWordOfAnIdIsNotAPart() throws {
        _ = try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        _ = try workspace("compliance", config: "profiles:\n  jamf_pro: compliance\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let shown = masker.maskID("compliance.baseline.compliance", parts: ["compliance"])
        XCTAssertTrue(shown.hasPrefix("compliance.baseline."), shown)
        XCTAssertFalse(shown.hasSuffix(".compliance"), shown)
    }

    /// A row built from a name in a file declares it (`DoctorRow.idParts`): the document masks that
    /// part, once for each time it declares it, and keeps the fixed words around it, whichever
    /// other workspace is named like one.
    func testTheDocumentMasksOnlyTheNameARowDeclaresInItsId() throws {
        _ = try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        _ = try workspace("drift", config: "profiles:\n  jamf_pro: drift\n")
        let rows = [
            DoctorRow(id: "shared_config.drift", severity: .warn, title: "t", detail: "d", hint: nil),
            DoctorRow(id: "custom_ea.drift.ea_results", idParts: ["drift"], severity: .warn,
                      title: "t", detail: "d", hint: nil),
            DoctorRow(id: "custom_ea.drift.true_value.drift", idParts: ["drift", "drift"],
                      severity: .warn,
                      title: "t", detail: "d", hint: nil),
        ]
        let text = try CheckJSON.document(
            profile: "Fabrikam", report: DoctorReport(rows: rows),
            masker: CheckMasker.prepared(for: "Fabrikam"))
        let parsed = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let ids = try XCTUnwrap(parsed["findings"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        XCTAssertEqual(ids.first, "shared_config.drift")
        XCTAssertEqual(ids.count, 3)
        for id in ids.dropFirst() {
            XCTAssertTrue(id.hasPrefix("custom_ea.workspace-"), id)
            XCTAssertFalse(id.contains("drift"), id)
        }
        XCTAssertTrue(ids[1].hasSuffix(".ea_results"), ids[1])
        XCTAssertTrue(ids[2].contains(".true_value."), ids[2])
    }

    /// The `profile` field is the typed name run through the mask as every text line shows it, so
    /// a name that reads as an address is not printed raw beside text that hides it.
    func testTheProfileFieldOfTheJSONDocumentIsMasked() throws {
        let masker = CheckMasker.prepared(for: "alice@example.com")
        let json = try CheckJSON.document(
            profile: "alice@example.com", report: DoctorReport(rows: []), masker: masker)
        XCTAssertFalse(json.contains("example.com"), json)
        let plain = try CheckJSON.document(
            profile: "Fabrikam", report: DoctorReport(rows: []),
            masker: CheckMasker.prepared(for: "Fabrikam"))
        XCTAssertTrue(plain.contains("\"profile\" : \"Fabrikam\""), plain)
    }

    /// The refusal prints a typed name cleaned of its line break, so the workspace of the same
    /// name is the profile's own and stays readable in what the refusal quotes.
    func testTheRefusalKeepsTheCleanedFormOfATypedNameReadable() throws {
        _ = try workspace("Acme", config: "profiles:\n  jamf_pro: Acme\n")
        let refusal = try XCTUnwrap(CheckMasker.maskedRefusal(for: "Acme\n"))
        XCTAssertTrue(refusal.contains("Acme"), refusal)
    }

    // MARK: - a command the output suggests

    /// A config.yaml that is a link cannot be read, so `treat-as-shared` points at `check`; the
    /// name goes in as one shell word, as the app's own screens write it.
    func testASuggestedCheckCommandQuotesAProfileNameThatNeedsIt() throws {
        let folder = try workspace("My Org", config: "profiles:\n  jamf_pro: My Org\n")
        let elsewhere = folder.deletingLastPathComponent().appendingPathComponent("elsewhere.yaml")
        let config = folder.appendingPathComponent("config.yaml")
        try FileManager.default.moveItem(at: config, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: elsewhere)
        var code: Int32 = -1
        let shown = try capturingStandardStreams {
            code = runTreatAsShared(
                profile: "My Org", apply: false, appSupport: AppSupport.directory())
        }
        XCTAssertEqual(code, 1, shown)
        XCTAssertTrue(shown.contains("check --profile 'My Org'"), shown)
    }

    // MARK: - a name that was typed

    /// A path pasted where a name goes holds the home folder's user name; the refusal that
    /// `check` prints for it goes through the mask the other lines do.
    func testTheRefusalOfATypedNameIsMaskedLikeACheckLine() {
        let refusal = CheckMasker.maskedRefusal(for: "/Users/jdoe.admin/Documents/acme\u{7}")
        XCTAssertNotNil(refusal)
        XCTAssertTrue(refusal?.contains("invalid profile") == true, refusal ?? "")
        XCTAssertFalse(refusal?.contains("jdoe") == true, refusal ?? "")
        XCTAssertNil(CheckMasker.maskedRefusal(for: "acme"))
    }

    // MARK: - a finding's id is read by a script

    /// The id's escape is the one a reader can undo: a backslash is written twice, so a name that
    /// holds the text `\u001b` and a name that holds the control character it stands for come out
    /// different. (The mask in front of it is not injective: two names that differ only in case
    /// share a placeholder.)
    func testAControlCharacterAndTheTextThatLooksLikeItsEscapeStayApart() {
        let masker = CheckMasker()
        let control = masker.maskID("ea.Name\u{1B}[2J", parts: ["Name\u{1B}[2J"])
        let literal = masker.maskID(#"ea.Name\u001b[2J"#, parts: [#"Name\u001b[2J"#])
        // The exact text, so an escape that returned its input would fail here.
        XCTAssertEqual(control, #"ea.Name\u001b[2J"#)
        XCTAssertEqual(literal, #"ea.Name\\u001b[2J"#)
        XCTAssertEqual(unescaped(control), "ea.Name\u{1B}[2J")
        XCTAssertEqual(unescaped(literal), #"ea.Name\u001b[2J"#)
    }

    func testTheEscapeCoversAnIdsFirstPartToo() {
        let masker = CheckMasker()
        XCTAssertEqual(masker.maskID("shared\u{202E}config.x"), #"shared\u202econfig.x"#)
        XCTAssertEqual(masker.maskID(#"shared\u202econfig.x"#), #"shared\\u202econfig.x"#)
        XCTAssertEqual(masker.maskID(#"a\b.x"#), #"a\\b.x"#)
        XCTAssertEqual(masker.maskID(#"a\\b.x"#), #"a\\\\b.x"#)
    }

    func testTheDocumentKeepsTwoDifferentIdsDifferentAfterTheJSONParse() throws {
        let rows = [
            DoctorRow(id: "ea.Name\u{1B}[2J", idParts: ["Name\u{1B}[2J"], severity: .warn,
                      title: "t", detail: "d", hint: nil),
            DoctorRow(id: #"ea.Name\u001b[2J"#, idParts: [#"Name\u001b[2J"#], severity: .warn,
                      title: "t", detail: "d", hint: nil),
        ]
        let text = try CheckJSON.document(
            profile: "acme", report: DoctorReport(rows: rows), masker: CheckMasker())
        let parsed = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let ids = try XCTUnwrap(parsed["findings"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 2, "\(ids)")
        XCTAssertFalse(text.contains("\u{1B}"), "no raw control character reaches the document")
    }

    /// Undoes the id's escape: `\\` is a backslash, `\uXXXX` is a UTF-16 unit.
    private func unescaped(_ text: String) -> String {
        var out = ""
        var units: [UInt16] = []
        func flush() {
            if !units.isEmpty { out += String(decoding: units, as: UTF16.self) }
            units = []
        }
        var rest = Substring(text)
        while let first = rest.first {
            if rest.hasPrefix("\\\\") {
                flush()
                out.append("\\")
                rest = rest.dropFirst(2)
            } else if rest.hasPrefix("\\u"), rest.count >= 6,
                      let unit = UInt16(rest.dropFirst(2).prefix(4), radix: 16) {
                units.append(unit)
                rest = rest.dropFirst(6)
            } else {
                flush()
                out.append(first)
                rest = rest.dropFirst()
            }
        }
        flush()
        return out
    }
}
