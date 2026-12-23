import XCTest
@testable import JamfReports

final class CommandCatalogTests: XCTestCase {

    private func fixture() throws -> CommandCatalog {
        let url = TestFixtures.dir("jamf-cli/commands-1.40.0.json")
        return try CommandCatalog(data: Data(contentsOf: url))
    }

    func testDecodesTheCapturedCatalog() throws {
        let catalog = try fixture()
        XCTAssertEqual(catalog.count, 1817)
        XCTAssertEqual(
            catalog.flags(for: ["pro", "backup"]),
            ["--concurrency", "--download-packages", "--format", "--include-ids", "--output",
             "--resources"])
        XCTAssertEqual(catalog.privilegesListed(for: ["pro", "computer-inventory", "list"]),
                       ["Read Computers"])
        XCTAssertEqual(catalog.scopes(for: ["platform", "ai-policies", "list"]), ["environment"])
        XCTAssertEqual(catalog.product(for: ["protect", "overview"]), "protect")
        XCTAssertEqual(catalog.api(for: ["pro", "scripts", "list"]), "pro")
    }

    func testDestructiveAndPreviewRows() throws {
        let catalog = try fixture()
        XCTAssertEqual(catalog.isDestructive(path: ["pro", "accounts", "delete"]), true)
        XCTAssertEqual(catalog.isDestructive(path: ["pro", "backup"]), false)
        XCTAssertTrue(catalog.isPreview(path: ["platform", "ai-policies", "list"]))
        XCTAssertFalse(catalog.isPreview(path: ["pro", "backup"]))
    }

    func testMissingPathHasNoAnswer() throws {
        let catalog = try fixture()
        let missing = ["pro", "reprot", "security"]
        XCTAssertFalse(catalog.exists(path: missing))
        XCTAssertEqual(catalog.flags(for: missing), [])
        XCTAssertNil(catalog.privilegesListed(for: missing))
        XCTAssertNil(catalog.scopes(for: missing))
        XCTAssertNil(catalog.product(for: missing))
        XCTAssertNil(catalog.isDestructive(path: missing))
    }

    func testAliasReachesTheCanonicalRowOnlyWhenUnambiguous() throws {
        let catalog = try fixture()
        let alias = ["pro", "computers", "list"]
        XCTAssertTrue(catalog.exists(path: alias))
        XCTAssertFalse(catalog.isCanonical(path: alias))
        XCTAssertEqual(catalog.flags(for: alias),
                       catalog.flags(for: ["pro", "computer-inventory", "list"]))
        XCTAssertTrue(catalog.isCanonical(path: ["pro", "computer-inventory", "list"]))
    }

    func testReadsLeniently() throws {
        let json = """
        [{"command": "pro thing", "flags": "--a, --b", "destructive": "yes", "extra": 1},
         {"command": "pro other", "flags": ["--c"], "privileges": ["Read Things"]},
         {"flags": "--orphan"}, 7]
        """
        let catalog = try CommandCatalog(data: Data(json.utf8))
        XCTAssertEqual(catalog.count, 2)
        XCTAssertEqual(catalog.flags(for: ["pro", "thing"]), ["--a", "--b"])
        // A destructive flag that is not a boolean is unknown, never safe.
        XCTAssertNil(catalog.isDestructive(path: ["pro", "thing"]))
        XCTAssertNil(catalog.privilegesListed(for: ["pro", "thing"]))
        XCTAssertEqual(catalog.flags(for: ["pro", "other"]), ["--c"])
        XCTAssertEqual(catalog.privilegesListed(for: ["pro", "other"]), ["Read Things"])
        XCTAssertThrowsError(try CommandCatalog(data: Data("{}".utf8))) { error in
            guard case .notAnArray(let reason)? = error as? CommandCatalog.CatalogError else {
                return XCTFail("\(error)")
            }
            XCTAssertFalse(reason.isEmpty)
        }
    }

    func testReportAndClassicRowsListNoPrivileges() throws {
        let catalog = try fixture()
        XCTAssertNil(catalog.privilegesListed(for: ["pro", "report", "patch-status"]))
        XCTAssertNil(catalog.privilegesListed(for: ["pro", "classic-policies", "list"]))
        XCTAssertNotNil(catalog.privilegesListed(for: ["pro", "scripts", "list"]))
    }

    func testProPrivilegesNameWhatTheCatalogListsAndWhatItDoesNot() throws {
        let catalog = try fixture()
        let union = catalog.proPrivileges(forArguments: CommandCatalog.collectArguments())
        for expected in ["Read Computers", "Read Mobile Devices", "Read Scripts", "Read Sites"] {
            XCTAssertTrue(union.listed.contains(expected), expected)
        }
        // The Platform API's permission is not an API role privilege.
        XCTAssertFalse(union.listed.contains("compliance-benchmarks:read"))
        XCTAssertTrue(union.unlisted.contains("pro report patch-status"))
        XCTAssertTrue(union.unlisted.contains("pro classic-policies list"))
        XCTAssertEqual(union.missing, [], "a command the app runs is not in the catalog")
        let renamed = catalog.proPrivileges(forArguments: [(["pro", "reprot", "security"], 0)])
        XCTAssertEqual(renamed.missing, ["pro reprot security"])
    }

    /// The commands the catalog lists no privileges for and `supplementalPrivileges` does not
    /// cover on purpose (see its doc comment).
    private static let unmappedUnlisted: Set<String> = [
        "pro overview", "pro report compliance-devices", "pro report compliance-rules",
        "pro report ddm-status", "pro report blueprint-status",
        // The restricted-role capture read it with no privilege, so none is needed.
        "pro certificate-authority active",
        // Jamf filters notifications by the caller, so the catalog lists no privilege.
        "pro jamf-pro-notifications list",
        // The server's version: ConnectionCheck reads it at setup on every kind of login.
        "pro jamf-pro-version list",
    ]

    func testEverySupplementedCommandIsStillUnlistedAndEveryOtherUnlistedOneIsKnown() throws {
        let catalog = try fixture()
        let union = catalog.proPrivileges(
            forArguments: CommandCatalog.collectArguments()
                + CommandCatalog.usedWhenGrantedArguments())
        for path in CommandCatalog.supplementalPrivileges.keys {
            XCTAssertTrue(union.unlisted.contains(path), "\(path) now lists its own privileges")
        }
        XCTAssertEqual(
            Set(union.unlisted).subtracting(CommandCatalog.supplementalPrivileges.keys),
            Self.unmappedUnlisted)
    }

    func testCollectPrivilegesLabelEachNameBySource() throws {
        let privileges = try fixture().collectPrivileges()
        let source = Dictionary(uniqueKeysWithValues: privileges.map { ($0.name, $0.source) })
        XCTAssertEqual(privileges.count, source.count, "a name appears twice")
        XCTAssertEqual(source["Read Computers"], .jamfCLI)
        XCTAssertEqual(source["Read Scripts"], .jamfCLI)
        XCTAssertEqual(source["Read Policies"], .jamfReports)
        XCTAssertEqual(source["Read Smart Computer Groups"], .jamfCLI)
        XCTAssertEqual(source["Read Static Computer Groups"], .jamfReports)
        XCTAssertEqual(source["Read Managed Software Updates"], .jamfReports)
        XCTAssertEqual(source["Read iOS Configuration Profiles"], .jamfReports)
        XCTAssertEqual(source["Read Mobile Device Applications"], .jamfReports)
        // `pro patch-policies list` (wave C) lists it in jamf-cli's catalog.
        XCTAssertEqual(source["Read Patch Policies"], .jamfCLI)
        XCTAssertEqual(source["Read Mac Applications"], .jamfCLI)
        XCTAssertNil(source["compliance-benchmarks:read"])
        XCTAssertEqual(privileges.map(\.name), privileges.map(\.name).sorted())
    }

    /// The supplement is hand data from the wiki's by-report table; every name in it must still
    /// be written there.
    func testEverySupplementalNameAppearsInTheWikiPermissionsPage() throws {
        let wiki = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/wiki/13-Permissions-and-Access.md")
        let text = try String(contentsOf: wiki, encoding: .utf8)
        let names = Set(CommandCatalog.supplementalPrivileges.values.flatMap { $0 })
        XCTAssertFalse(names.isEmpty)
        for name in names.sorted() {
            XCTAssertTrue(text.contains(name), "\(name) is not on the wiki permissions page")
        }
    }

    func testBundledPrivilegesMatchTheCapturedCatalog() throws {
        XCTAssertEqual(CommandCatalog.bundledCollectPrivileges, try fixture().collectPrivileges())
    }

    func testMergeKeepsJamfCLIAsTheSourceOfANameBothHave() {
        let merged = CommandCatalog.Privilege.merged(
            listed: ["Read A"], supplemental: ["Read A", "Read B"])
        XCTAssertEqual(merged, [.init(name: "Read A", source: .jamfCLI),
                                .init(name: "Read B", source: .jamfReports)])
    }

    func testNoCatalogIsReadWithoutAJamfCLI() {
        XCTAssertNil(CommandCatalog.installed())
        XCTAssertNil(CommandCatalog.installed(locate: { nil }))
    }

    // MARK: - Opt-in admin hygiene

    func testTheSetupListLeavesOutTheOptInCommandsAndHoldsThemApart() throws {
        let catalog = try fixture()
        let collect = catalog.proPrivileges(forArguments: CommandCatalog.collectArguments())
        for name in ["Read Accounts", "Read API Integrations", "View Event Logs",
                     "View Local Admin Password"] {
            XCTAssertFalse(collect.listed.contains(name), "\(name) is optional, not required")
        }
        XCTAssertFalse(CommandCatalog.collectArguments().contains {
            $0.argv.contains("pending-rotations") || $0.argv.contains("accounts")
                || $0.argv.contains("api-integrations") || $0.argv.contains("action-logs")
        })
        let optional = catalog.optionalPrivileges()
        XCTAssertEqual(optional.map(\.name),
                       ["Read API Integrations", "Read Accounts", "View Event Logs",
                        "View Local Admin Password"])
        XCTAssertTrue(optional.allSatisfy { $0.source == .jamfCLI })
        XCTAssertEqual(CommandCatalog.bundledOptionalPrivileges, optional)
        XCTAssertEqual(CommandCatalog.optionalArguments().count, 4)
        XCTAssertEqual(
            catalog.proPrivileges(forArguments: CommandCatalog.optionalArguments()).missing, [],
            "the opt-in commands are in the catalog")
    }

    // MARK: - Used when granted

    func testTheSettingsPrivilegesAreUsedWhenGrantedNotRequired() throws {
        let catalog = try fixture()
        let required = Set(catalog.collectPrivileges().map(\.name))
        let granted = catalog.usedWhenGrantedPrivileges()
        XCTAssertEqual(granted.map(\.name), [
            "Read Computer Check-In", "Read Re-enrollment", "Read Restricted Software",
            "Read Retention Policy", "Read SSO Settings",
        ])
        XCTAssertEqual(granted.first { $0.name == "Read Restricted Software" }?.source,
                       .jamfReports, "the catalog lists none; the supplement names it")
        XCTAssertTrue(required.isDisjoint(with: granted.map(\.name)))
        XCTAssertEqual(CommandCatalog.bundledUsedWhenGrantedPrivileges, granted)
        XCTAssertEqual(
            catalog.proPrivileges(forArguments: CommandCatalog.usedWhenGrantedArguments()).missing,
            [], "the settings commands are in the catalog")
        XCTAssertEqual(catalog.privileges(forKind: "sso-settings"), ["Read SSO Settings"])
        XCTAssertFalse(CommandCatalog.collectArguments().contains {
            $0.argv.contains("sso-settings") || $0.argv.contains("log-flushing")
        })
    }


    /// Both safety-net sources need privileges a full collect already requires (`pro audit`
    /// reads prestages), so neither adds a name to the used-when-granted list.
    func testTheSafetyNetPrivilegesAreAlreadyRequired() throws {
        let catalog = try fixture()
        let required = Set(catalog.collectPrivileges().map(\.name))
        XCTAssertEqual(catalog.privileges(forKind: "computer-prestage-scope"),
                       ["Read Computer PreStage Enrollments"])
        XCTAssertEqual(catalog.privileges(forKind: "ade-devices"),
                       ["Read Device Enrollment Program Instances"])
        XCTAssertTrue(required.contains("Read Device Enrollment Program Instances"))
        XCTAssertTrue(required.contains("Read Computer PreStage Enrollments"))
        XCTAssertFalse(CommandCatalog.collectArguments().contains {
            $0.argv.contains("computer-prestages")
                || ($0.argv.contains("device-enrollments") && $0.argv.contains("devices"))
        })
    }

    // MARK: - Restricted software (the privilege seam)

    /// The catalog lists no privilege for the Classic restricted-software list, so the
    /// supplement names it, in every reader that applies the supplement, and in none of the
    /// full-collect text.
    func testTheRestrictedSoftwarePrivilegeIsUsedWhenGrantedNotRequired() throws {
        let catalog = try fixture()
        let name = "Read Restricted Software"
        XCTAssertNil(catalog.privilegesListed(for: ["pro", "classic-restricted-software", "list"]))
        XCTAssertEqual(catalog.privileges(forKind: ReportEngine.restrictedSoftwareKind), [name])
        XCTAssertTrue(catalog.usedWhenGrantedPrivileges().map(\.name).contains(name))
        XCTAssertFalse(catalog.collectPrivileges().map(\.name).contains(name))
        XCTAssertFalse(catalog.optionalPrivileges().map(\.name).contains(name))
        XCTAssertFalse(CommandCatalog.bundledCollectPrivileges.map(\.name).contains(name))
        XCTAssertTrue(CommandCatalog.bundledUsedWhenGrantedPrivileges.map(\.name).contains(name))
        XCTAssertFalse(CommandCatalog.collectArguments().contains {
            $0.argv.contains("classic-restricted-software")
        })
        XCTAssertTrue(CommandCatalog.usedWhenGrantedArguments().contains {
            $0.argv.contains("classic-restricted-software")
        })
    }

    /// A name a full collect already requires is listed once, under the collect text only.
    func testAUsedWhenGrantedNameACollectRequiresIsNotListedTwice() throws {
        let url = TestFixtures.dir("jamf-cli/commands-1.40.0.json")
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: url)) as? [[String: Any]])
        let index = try XCTUnwrap(
            rows.firstIndex { $0["command"] as? String == "pro scripts list" })
        rows[index]["privileges"] = ["Read Scripts", "Read Restricted Software"]
        let catalog = try CommandCatalog(data: JSONSerialization.data(withJSONObject: rows))
        let name = "Read Restricted Software"
        XCTAssertTrue(catalog.collectPrivileges().map(\.name).contains(name))
        XCTAssertFalse(catalog.usedWhenGrantedPrivileges().map(\.name).contains(name))
        let all = catalog.collectPrivileges() + catalog.usedWhenGrantedPrivileges()
        XCTAssertEqual(all.map(\.name).filter { $0 == name }.count, 1)
    }
}
