import Foundation
import XCTest
@testable import JamfReports

/// The second round of `check` masking, driven the way `CheckRunMaskingTests` is: a real
/// workspaces folder, a mask prepared for it, and the text a row prints. Each test is red on the
/// code before the round and green after it, except the guards that say so: the old-pattern
/// comparison and the lines that hold the readable words of a run.
final class CheckMaskRoundTwoTests: XCTestCase {

    private var workspacesRoot: URL?

    private func workspace(_ name: String, config: String) throws {
        let workspaces: URL
        if let existing = workspacesRoot {
            workspaces = existing
        } else {
            let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("JRC-CheckMask2-\(UUID().uuidString)", isDirectory: true)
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
    }

    // MARK: - a workspaces folder that cannot be listed

    /// What `body` writes to `descriptor` (1 stdout, 2 stderr).
    private func written(to descriptor: Int32, _ body: () throws -> Void) throws -> String {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-CheckMask2-out-\(UUID().uuidString)")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
        defer { try? FileManager.default.removeItem(at: file) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        fflush(nil)
        let saved = dup(descriptor)
        dup2(handle.fileDescriptor, descriptor)
        defer {
            fflush(nil)
            dup2(saved, descriptor)
            close(saved)
        }
        try body()
        return try String(contentsOf: file, encoding: .utf8)
    }

    /// `check` prints the run's names masked, so when a workspaces folder cannot be listed it
    /// says that another workspace's name may show, as Copy and the bundle do.
    func testEveryCheckPathSaysWhenAWorkspacesFolderIsNotListed() throws {
        try XCTSkipIf(getuid() == 0, "mode 0 does not stop root")
        // A file prefix that is a word of the note: the note is this app's own text, so no
        // config value masks a part of it.
        try workspace("Fabrikam", config: """
            profiles:
              jamf_pro: Fabrikam
            output:
              file_prefix: hidden
            """)
        let root = try XCTUnwrap(workspacesRoot)
        let support = root.deletingLastPathComponent().appendingPathComponent("support")
        let runs: [(String, () -> Void)] = [
            ("check", { _ = runCheck(profile: "Fabrikam") }),
            ("school-check", { _ = runSchoolCheck(profile: "Fabrikam") }),
            ("treat-as-shared", {
                _ = runTreatAsShared(profile: "Fabrikam", apply: false, appSupport: support)
            }),
        ]
        for (command, run) in runs {
            let shown = try written(to: STDOUT_FILENO, run)
            XCTAssertFalse(shown.contains("may not be hidden"), "\(command): \(shown)")
        }
        XCTAssertNil(try checkJSON().document["notes"])
        // Readable by path, not listable.
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o300], ofItemAtPath: root.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        for (command, run) in runs {
            let shown = try written(to: STDOUT_FILENO, run)
            XCTAssertTrue(shown.contains("may not be hidden"), "\(command): \(shown)")
        }
        let refusal = try XCTUnwrap(CheckMasker.maskedRefusal(for: "acme\n"))
        XCTAssertTrue(refusal.contains("may not be hidden"), refusal)
        // `check --json` says it on stderr, and in the document: a redirected one is what is kept.
        let json = try checkJSON()
        XCTAssertTrue(json.errors.contains("may not be hidden"), json.errors)
        let notes = try XCTUnwrap(json.document["notes"] as? [String])
        XCTAssertTrue(notes.contains { $0.contains("may not be hidden") }, "\(notes)")
    }

    /// What `check --json` writes for `Fabrikam`: the document, and what went to stderr.
    private func checkJSON() throws -> (document: [String: Any], errors: String) {
        let pipe = Pipe()
        let errors = try written(to: STDERR_FILENO) {
            try CheckJSON.write(
                profile: "Fabrikam", report: DoctorReport(rows: []),
                masker: CheckMasker.prepared(for: "Fabrikam"), to: pipe.fileHandleForWriting)
        }
        try pipe.fileHandleForWriting.close()
        let data = try XCTUnwrap(try pipe.fileHandleForReading.readToEnd())
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (try XCTUnwrap(object), errors)
    }

    // MARK: - a conflict copy names the Mac that lost the race

    /// The pattern before this round, kept here so the new one can be held to it on the same
    /// inputs: a rewrite that stopped matching a name the old one found would hide less.
    private func previousOwner(_ file: String) -> String? {
        file.range(
            of: #"(?<=\()[^()]+?(?=['\u2019]s conflicted copy)"#, options: .regularExpression)
            .map { String(file[$0]) }
    }

    private let conflictFiles = [
        "summary (Fabrikam Mac\u{2019}s conflicted copy 2026-08-20).json",
        "computers (Bob's iMac's conflicted copy 2026-08-21).json",
        "summary_2026-08-20 (1) (Contoso Studio's conflicted copy 2026-08-20).json",
        "a (b) (c's conflicted copy).json",
        "config copy.yaml", "extra 4.json", "x (1).json",
    ]

    func testTheOwnerPatternFindsEveryNameThePreviousOneFound() {
        var found = 0
        for file in conflictFiles {
            guard let before = previousOwner(file) else { continue }
            found += 1
            XCTAssertEqual(ConfigDoctorService.conflictCopyOwners(file).first, before, file)
        }
        XCTAssertEqual(found, 4, "set up: the previous pattern matched four of the seven")
    }

    func testAMacNameWithParenthesesOrCapitalsIsFoundToo() {
        let named = [
            "summary (Avas-Studio (2)'s conflicted copy 2026-08-20).json": "Avas-Studio (2)",
            "summary (Avas-Studio (Conflicted Copy)'s conflicted copy 2026-08-20).json":
                "Avas-Studio (Conflicted Copy)",
            "computers (Ava\u{2019}s MacBook\u{2019}s Conflicted Copy 2026-08-21).json":
                "Ava\u{2019}s MacBook",
        ]
        for (file, name) in named {
            XCTAssertEqual(ConfigDoctorService.conflictCopyOwners(file), [name], file)
        }
    }

    func testACheckLineHidesAConflictCopysMacName() {
        let file = "summary (Avas-Studio (2)'s conflicted copy 2026-08-20).json"
        let owners = ConfigDoctorService.conflictCopyOwners(file)
        let shown = CheckMasker().mask("Files such as \(file).", names: owners)
        XCTAssertFalse(shown.contains("Avas-Studio"), shown)
        XCTAssertTrue(shown.contains("summary"), "the rest of the line stays: \(shown)")
    }

    /// A copy that conflicted again holds one marker for each Mac.
    func testACopyThatConflictedTwiceNamesBothMacs() {
        let file = "f (Ava's MBP's conflicted copy 2026-08-20) "
            + "(Bob's iMac's conflicted copy 2026-08-21).json"
        XCTAssertEqual(ConfigDoctorService.conflictCopyOwners(file), ["Ava's MBP", "Bob's iMac"])
    }

    // MARK: - a plist label embeds a profile name

    func testALegacyPlistLabelsProfileIsHiddenWhenNoSeedNamesIt() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let prefix = LaunchAgentWriter.labelPrefix
        let shown = masker.mask(
            "\(prefix).acme.nightly.plist is still in ~/Library/LaunchAgents: the old label")
        XCTAssertFalse(shown.contains("acme"), shown)
        XCTAssertTrue(shown.contains("\(prefix)."), shown)
        XCTAssertTrue(masker.mask("\(prefix).tick.plist").contains("\(prefix).tick.plist"),
                      "a label with no profile part stays")
    }

    // MARK: - logins and ids the bundle seeds

    func testALoginShorterThanTheNameSeedIsHiddenWhereALineNamesIt() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n  protect: np1\n")
        let shown = CheckMasker.prepared(for: "Fabrikam")
            .mask("'np1' is not in jamf-cli's profiles, so Jamf Protect fails on every run.")
        XCTAssertFalse(shown.contains("np1"), shown)
        XCTAssertTrue(shown.contains("Jamf Protect"), shown)
    }

    func testALoginSpelledLikeALogWordIsHiddenOnlyWhereALineNamesIt() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n  protect: backup\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        XCTAssertFalse(masker.mask("'backup' is not in jamf-cli's profiles").contains("backup"))
        XCTAssertTrue(masker.mask("the backup folder is full").contains("backup"))
    }

    func testALegacyJamfCLIProfileNamingAnotherLoginIsHidden() throws {
        try workspace("Fabrikam", config: "jamf_cli:\n  profile: northwind\n")
        let shown = CheckMasker.prepared(for: "Fabrikam").mask(
            "config.yaml sets jamf_cli.profile to 'northwind' but this workspace is 'Fabrikam'.")
        XCTAssertFalse(shown.localizedCaseInsensitiveContains("northwind"), shown)
        XCTAssertTrue(shown.contains("Fabrikam"), shown)
    }

    /// The same login with a name a name seed leaves alone (under four characters, or a word a
    /// log is full of): hidden where a line names it as a login, as the product logins are.
    func testAShortOrLogWordLoginThatConfigNamesAsTheMDMIsHiddenWhereNamed() throws {
        for login in ["np1", "prod"] {
            try workspace("Fabrikam", config: "jamf_cli:\n  profile: \(login)\n")
            let masker = CheckMasker.prepared(for: "Fabrikam")
            let named = masker.mask(
                "config.yaml sets jamf_cli.profile to '\(login)' but this workspace is 'Fabrikam'.")
            XCTAssertFalse(named.contains("'\(login)'"), named)
            XCTAssertTrue(masker.mask("the \(login) folder is full").contains(login),
                          "\(login) is left where no line names it as a login")
        }
        try workspace("Globex", config: "profiles:\n  jamf_pro: np2\n")
        let block = CheckMasker.prepared(for: "Globex").mask("Jamf Pro profile: np2")
        XCTAssertFalse(block.contains("np2"), block)
    }

    /// Under `treat-as-shared` the logins are listed for a person to review, so no rule hides one.
    func testTheLoginRulesAreSkippedWhenConfigValuesAreShown() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n  protect: np1\n")
        let masker = CheckMasker()
        masker.prepare(profile: "Fabrikam", showingConfigValues: true)
        XCTAssertTrue(masker.mask("'np1' is not in jamf-cli's profiles").contains("'np1'"))
    }

    /// What `check` reads when nothing is injected: the connections a run recorded.
    func testTheRecordedScopeIDsOfTheRunsProfileAreHiddenByDefault() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        try ConnectionStore().recordMember(
            profile: "Fabrikam", scopeID: "t8f2c01d9b4e", product: .pro, region: .us,
            level: .environment)
        let shown = CheckMasker.prepared(for: "Fabrikam")
            .mask("Environment 't8f2c01d9b4e' not found")
        XCTAssertFalse(shown.contains("t8f2c01d9b4e"), shown)
        XCTAssertTrue(shown.hasPrefix("Environment "), shown)
        XCTAssertTrue(shown.contains("not found"), shown)
    }

    func testTheScopeIDsOfTheRunsProfileAreHidden() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        let masker = CheckMasker()
        masker.prepare(profile: "Fabrikam", scopeIDs: { _ in ["t8f2c01d9b4e"] })
        let shown = masker.mask("Environment 't8f2c01d9b4e' not found")
        XCTAssertFalse(shown.contains("t8f2c01d9b4e"), shown)
        XCTAssertTrue(shown.contains("not found"), shown)
    }

    // MARK: - a linked workspace reads the folder it links to

    private func link(_ name: String, to target: String) throws {
        let workspaces = try XCTUnwrap(workspacesRoot)
        try FileManager.default.createSymbolicLink(
            at: workspaces.appendingPathComponent(name),
            withDestinationURL: workspaces.appendingPathComponent(target))
    }

    /// `emea` is a link to `global`'s folder, so a row of its run holds what `global` saved:
    /// its server, the environment it recorded and the logins its last Source timing named.
    func testALinkedWorkspaceHidesWhatTheWorkspaceItLinksToSaved() throws {
        try workspace("global", config: "profiles:\n  jamf_pro: global\n  protect: np1\n")
        try workspace("apac", config: "profiles:\n  jamf_pro: apac\n")
        try link("emea", to: "global")
        XCTAssertEqual(LogRedactor.workspacesSharingFolder(with: "emea"), ["emea", "global"])
        let masker = CheckMasker()
        masker.prepare(
            profile: "emea",
            serverHosts: { $0 == "global" ? ["reports.example.org"] : [] },
            configNames: { $0 == "global" ? ["acme-protect"] : [] },
            scopeIDs: { $0 == "global" ? ["t8f2c01d9b4e"] : [] })
        let shown = masker.mask(
            "Cannot reach reports.example.org for environment t8f2c01d9b4e (acme-protect); "
                + "'np1' is not in jamf-cli's profiles")
        // `'np1'` is a guard, not part of the red: the link makes `emea/config.yaml` read the
        // same file as `global`'s, so its login was seeded before.
        for secret in ["reports.example.org", "t8f2c01d9b4e", "acme-protect", "'np1'"] {
            XCTAssertFalse(shown.contains(secret), "\(secret) in: \(shown)")
        }
        // A workspace that does not share the folder is none of this run's business.
        masker.prepare(
            profile: "emea",
            serverHosts: { $0 == "apac" ? ["tokyo.example.net"] : [] })
        XCTAssertTrue(masker.mask("tokyo.example.net").contains("tokyo.example.net"))
    }

    /// `treat-as-shared` lists the values config.yaml holds, but a linked workspace's name is
    /// still the name of another workspace, short as it is.
    func testALinkedWorkspacesShortNameStaysHiddenWhereConfigValuesAreShown() throws {
        try workspace("eu", config: "profiles:\n  jamf_pro: eu\n")
        try link("emea", to: "eu")
        for showing in [false, true] {
            let masker = CheckMasker()
            masker.prepare(profile: "emea", showingConfigValues: showing)
            let shown = masker.mask("Run history for workspace eu is read through emea")
            XCTAssertFalse(shown.contains("eu "), "showingConfigValues \(showing): \(shown)")
            XCTAssertTrue(shown.contains("emea"), shown)
        }
    }

    // MARK: - a name that is part of what the run says anyway

    func testAPrefixThatIsAWordOfTheRunsOwnNameLeavesTheNameWhole() throws {
        try workspace(
            "contoso_prod",
            config: "profiles:\n  jamf_pro: contoso_prod\noutput:\n  file_prefix: contoso\n")
        let masker = CheckMasker.prepared(for: "contoso_prod")
        XCTAssertEqual(masker.mask("workspace contoso_prod"), "workspace contoso_prod")
        let json = try CheckJSON.document(
            profile: "contoso_prod", report: DoctorReport(rows: []), masker: masker)
        XCTAssertTrue(json.contains("\"profile\" : \"contoso_prod\""), json)
    }

    func testALoginNamedLikeAProductLeavesTheProductReadable() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n  protect: protect\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let line = "Jamf Protect reads profiles.protect"
        XCTAssertEqual(masker.mask(line), line)
        XCTAssertFalse(masker.mask("'protect' is not in jamf-cli's profiles").contains("'protect'"),
                       "set up: the login is still hidden where a line names it")
    }

    /// A workspace named for two words, with a login that is one of them: the login rule must not
    /// cut the name the run is printing.
    func testALoginThatIsAWordOfTheRunsNameLeavesTheNameWhole() throws {
        try workspace(
            "Contoso Prod",
            config: "profiles:\n  jamf_pro: Contoso Prod\n  protect: Contoso\n")
        let masker = CheckMasker.prepared(for: "Contoso Prod")
        XCTAssertEqual(masker.mask("workspace Contoso Prod"), "workspace Contoso Prod")
    }

    /// A profile typed as a path is not a name of a workspace, so the words of the path are not
    /// words of one: the workspace they name still hides.
    func testAProfileTypedAsAPathLeavesNoWordOfItReadable() throws {
        try workspace("Globex", config: "profiles:\n  jamf_pro: Globex\n")
        let masker = CheckMasker.prepared(for: "/srv/someone/Globex")
        let shown = masker.mask("workspace Globex is listed")
        XCTAssertFalse(shown.contains("Globex"), shown)
        XCTAssertTrue(shown.hasPrefix("workspace "), shown)
        XCTAssertTrue(shown.hasSuffix(" is listed"), shown)
    }

    // MARK: - an id keeps its fixed words

    func testAPartInsideAFixedWordOfAnIdIsLeftAlone() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        try workspace("results", config: "profiles:\n  jamf_pro: results\n")
        let shown = CheckMasker.prepared(for: "Fabrikam")
            .maskID("custom_ea.results.ea_results", parts: ["results"])
        XCTAssertTrue(shown.hasPrefix("custom_ea.workspace-"), shown)
        XCTAssertTrue(shown.hasSuffix(".ea_results"), shown)
        XCTAssertEqual(shown.components(separatedBy: "workspace-").count, 2, shown)
    }

    /// A name that stands before the fixed words and again where it belongs is found at the
    /// second place: the fixed word is not the part.
    func testAPartThatAlsoSpellsAFixedWordIsFoundAtItsOwnSegment() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        try workspace("drift", config: "profiles:\n  jamf_pro: drift\n")
        let shown = CheckMasker.prepared(for: "Fabrikam")
            .maskID("accuracy.coverage_drift.drift", parts: ["drift"])
        XCTAssertTrue(shown.hasPrefix("accuracy.coverage_drift.workspace-"), shown)
    }

    /// The ids a reviewer named: a baseline and a workspace both called `base`, and an EA and a
    /// workspace both called `true`. Only the place the row put the name is masked. A guard: the
    /// code before this round already matched whole segments only.
    func testANameThatIsAlsoAWordOfTheIdIsMaskedOnlyWhereTheRowPutItIn() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        try workspace("base", config: "profiles:\n  jamf_pro: base\n")
        try workspace("true", config: "profiles:\n  jamf_pro: true\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let baseline = masker.maskID("compliance.baseline.base", parts: ["base"])
        XCTAssertTrue(baseline.hasPrefix("compliance.baseline.workspace-"), baseline)
        let boolean = masker.maskID("custom_ea.true.true_value", parts: ["true"])
        XCTAssertTrue(boolean.hasPrefix("custom_ea.workspace-"), boolean)
        XCTAssertTrue(boolean.hasSuffix(".true_value"), boolean)
    }

    /// A name spelled exactly like a fixed segment of its own id cannot be told from the fixed
    /// word by its text, whichever comes first, so the rest of the id is hidden: the first equal
    /// segment is not always the name (`compliance.baseline.<name>`).
    func testANameSpelledLikeAFixedSegmentOfItsIdHidesTheRest() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        for (id, name) in [("custom_ea.ea_results.ea_results", "ea_results"),
                           ("compliance.baseline.baseline", "baseline"),
                           ("accuracy.coverage_drift.coverage_drift", "coverage_drift")] {
            try workspace(name, config: "profiles:\n  jamf_pro: \(name)\n")
            let shown = CheckMasker.prepared(for: "Fabrikam").maskID(id, parts: [name])
            let family = id.prefix(through: id.firstIndex(of: ".") ?? id.startIndex)
            XCTAssertTrue(shown.hasPrefix(family), shown)
            XCTAssertFalse(shown.dropFirst(family.count).contains(name), shown)
        }
    }

    /// Two parts that meet at one place: the longer one is the name (`alpha.beta` over `alpha`),
    /// so each is masked whole and none of the longer one is left to read.
    func testTheLongerOfTwoPartsAtOnePlaceIsTheOneMasked() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        let names = ["alpha", "alpha.beta"]
        let shown = CheckMasker.prepared(for: "Fabrikam")
            .maskID("x.alpha.beta.alpha", parts: names, names: names)
        XCTAssertFalse(shown.contains("alpha") || shown.contains("beta"), shown)
        XCTAssertEqual(shown.components(separatedBy: "workspace-").count, 3, shown)
    }

    /// A part a row names twice is masked at both places. One it names once is masked at one, and
    /// the same text at a second place hides the rest of the id: it may be the name.
    func testAPartIsMaskedOncePerTimeARowDeclaresIt() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        try workspace("Globex", config: "profiles:\n  jamf_pro: Globex\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let twice = masker.maskID("a.Globex.Globex", parts: ["Globex", "Globex"])
        XCTAssertFalse(twice.contains("Globex"), twice)
        XCTAssertEqual(twice.components(separatedBy: "workspace-").count, 3, twice)
        let named = masker.maskID("a.Globex.Globex", parts: ["Globex"])
        XCTAssertFalse(named.contains("Globex"), named)
        let lower = masker.maskID("a.globex.globex", parts: ["globex"])
        XCTAssertFalse(lower.contains("globex"), "a part left in the id is hidden: \(lower)")
        // Text outside the declared parts that holds more than the fixed alphabet hides the id.
        let beside = masker.maskID("custom_ea.Acme.Globex", parts: ["Acme"])
        XCTAssertFalse(beside.contains("Globex"), beside)
    }

    /// A declared part found only inside a fixed word is not the name the id holds, so the rest
    /// of the id is hidden rather than printed.
    func testAPartTheIdDoesNotHoldAsASegmentHidesTheRest() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        let shown = CheckMasker.prepared(for: "Fabrikam")
            .maskID("custom_ea.results.ea_results", parts: ["res"])
        XCTAssertTrue(shown.hasPrefix("custom_ea."), shown)
        XCTAssertFalse(shown.contains("results"), shown)
    }

    func testAnIdOfARowThatDeclaresNoPartsIsHiddenWhenItHoldsOddCharacters() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        try workspace("Globex", config: "profiles:\n  jamf_pro: Globex\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let shown = masker.maskID("custom_ea.Globex.ea_results")
        XCTAssertTrue(shown.hasPrefix("custom_ea."), shown)
        XCTAssertFalse(shown.contains("Globex") || shown.contains("ea_results"), shown)
        for fixed in ["shared_config.first_sight_review", "automation.legacy_plist.2",
                      "config.value.thresholds.stale_device_days", "environment.profile_shared",
                      "config.value.custom_eas[0].warning_days",
                      "config.value.jamf_cli.collect_skip.optIn",
                      "config.value.thresholds.notList"] {
            XCTAssertEqual(masker.maskID(fixed), fixed)
        }
        for odd in ["custom_ea.Fab rikam.x", "custom_ea.a/b.x", "custom_ea.caf\u{E9}.x"] {
            XCTAssertNotEqual(masker.maskID(odd), odd, "\(odd) holds more than the fixed alphabet")
        }
    }
}
