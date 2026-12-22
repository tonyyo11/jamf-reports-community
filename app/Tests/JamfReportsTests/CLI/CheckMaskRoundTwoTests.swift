import Foundation
import XCTest
@testable import JamfReports

/// The second round of `check` masking, driven the way `CheckRunMaskingTests` is: a real
/// workspaces folder, a mask prepared for it, and the text a row prints. Each test below is red
/// on the code before the round and green after it.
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
            XCTAssertEqual(ConfigDoctorService.conflictCopyOwner(file), before, file)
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
            XCTAssertEqual(ConfigDoctorService.conflictCopyOwner(file), name, file)
        }
    }

    func testACheckLineHidesAConflictCopysMacName() {
        let file = "summary (Avas-Studio (2)'s conflicted copy 2026-08-20).json"
        let owner = ConfigDoctorService.conflictCopyOwner(file)
        let shown = CheckMasker().mask("Files such as \(file).", names: owner.map { [$0] } ?? [])
        XCTAssertFalse(shown.contains("Avas-Studio"), shown)
        XCTAssertTrue(shown.contains("summary"), "the rest of the line stays: \(shown)")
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

    func testTheScopeIDsOfTheRunsProfileAreHidden() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        let masker = CheckMasker()
        masker.prepare(profile: "Fabrikam", scopeIDs: { _ in ["t8f2c01d9b4e"] })
        let shown = masker.mask("Environment 't8f2c01d9b4e' not found")
        XCTAssertFalse(shown.contains("t8f2c01d9b4e"), shown)
        XCTAssertTrue(shown.contains("not found"), shown)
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

    func testAnIdOfARowThatDeclaresNoPartsIsHiddenWhenItHoldsOddCharacters() throws {
        try workspace("Fabrikam", config: "profiles:\n  jamf_pro: Fabrikam\n")
        try workspace("Globex", config: "profiles:\n  jamf_pro: Globex\n")
        let masker = CheckMasker.prepared(for: "Fabrikam")
        let shown = masker.maskID("custom_ea.Globex.ea_results")
        XCTAssertTrue(shown.hasPrefix("custom_ea."), shown)
        XCTAssertFalse(shown.contains("Globex") || shown.contains("ea_results"), shown)
        for fixed in ["shared_config.first_sight_review", "automation.legacy_plist.2",
                      "config.value.thresholds.stale_device_days", "environment.profile_shared"] {
            XCTAssertEqual(masker.maskID(fixed), fixed)
        }
    }
}
