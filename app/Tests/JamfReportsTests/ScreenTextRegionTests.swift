import XCTest
@testable import JamfReports

/// Case, order and matching on text the GUI shows follow the language's rules, and a value from
/// jamf-cli is matched the same way on every Mac.
@MainActor
final class ScreenTextRegionTests: XCTestCase {

    // MARK: - Category label

    private func finding(_ category: String) -> AuditFinding {
        AuditFinding(name: "n", affected: 1, category: category, recommendation: "r",
                     severity: "WARNING")
    }

    func testTheCategoryCapitalizesOnlyItsFirstLetter() {
        XCTAssertEqual(finding("security").shownCategory, "Security")
        XCTAssertEqual(finding("device hygiene").shownCategory, "Device hygiene",
                       "a translation of several words is not title-cased word by word")
        XCTAssertEqual(finding("").shownCategory, "")
    }

    func testTheCategorySortReadsWhatTheColumnShows() {
        let sorted = AuditView.findingSortValue(finding("device hygiene"), "category")
        XCTAssertEqual(sorted, .text("Device hygiene"))
    }

    // MARK: - Order

    private func blueprint(_ name: String, _ index: Int) -> DDMBlueprintService.Snapshot.Blueprint {
        .init(name: name, state: "DEPLOYED", scope: 1, steps: 1, succeeded: 0, failed: 0,
              pending: 0, rowIndex: index)
    }

    func testBlueprintNamesSortAsPeopleReadThem() {
        let names = ["Mac 10", "mac 2", "Émile", "Zed", "Eve", "Mac 1"]
        let sorted = DDMBlueprintView.sortedBlueprints(
            names.enumerated().map { blueprint($1, $0) })
        XCTAssertEqual(sorted.map(\.name), ["Émile", "Eve", "Mac 1", "mac 2", "Mac 10", "Zed"],
                       "numbers by value, an accent beside its letter, case ignored")
    }

    func testDeclarationSourcesSortAsPeopleReadThem() {
        func row(_ source: String, _ index: Int) -> DDMBlueprintService.Snapshot.Declaration {
            .init(source: source, type: "t", declarations: 1, devices: 1, successful: 1,
                  unsuccessful: 0, rowIndex: index)
        }
        let sorted = DDMBlueprintView.sortedDeclarations(
            ["Source 10", "Source 2", "Évora"].enumerated().map { row($1, $0) })
        XCTAssertEqual(sorted.map(\.source), ["Évora", "Source 2", "Source 10"])
    }

    // MARK: - Search

    func testSearchIgnoresAccentsAndCase() {
        let reports = [
            Report(name: "report_Zürich_2026-09-29_120000.xlsx", size: "1 MB", date: "d",
                   source: "Café export", sheets: 1, devices: 1),
            Report(name: "report_other_2026-09-29_120000.xlsx", size: "1 MB", date: "d",
                   source: "Weekly", sheets: 1, devices: 1),
        ]
        func hits(_ text: String) -> Int {
            ReportsView.filteredReports(
                reports: reports, searchText: text, profileFilter: []).count
        }
        XCTAssertEqual(hits("cafe"), 1, "an unaccented search finds the accented source")
        XCTAssertEqual(hits("ZURICH"), 1)
        XCTAssertEqual(hits("weekly"), 1)
        XCTAssertEqual(hits("missing"), 0)
    }

    // MARK: - A value matched the same way on every Mac

    func testAValueMatchesWithoutTheMacsRegion() {
        XCTAssertTrue("VISION_PRO".containsValue("vision"))
        XCTAssertTrue("TITLE".containsValue("title"))
        XCTAssertTrue("iPad Pro".containsValue("IPAD"))
        XCTAssertFalse("iPhone".containsValue("iPad"))
        XCTAssertFalse("anything".containsValue(""), "an empty needle holds nothing")
    }

    /// The class this removes: a matcher that takes the locale reads "I" as dotless in Turkish.
    func testTheLocaleAwareFormFailsWhereTheValueFormDoesNot() {
        let turkish = Locale(identifier: "tr_TR")
        XCTAssertNil(
            "VISION_PRO".range(of: "vision", options: [.caseInsensitive], locale: turkish))
        XCTAssertTrue("VISION_PRO".containsValue("vision"))
    }

    /// A configured connected value met in the data: the four i's count as one, so the match a
    /// Turkish Mac had in 2.12 holds, and holds on every other Mac too.
    func testAConnectedValueMatchesBothTurkishFormsOfI() {
        func connected(_ value: String, _ expected: String) -> Bool? {
            RiskScoringService.SecurityAgentCheck(value: value, connectedValue: expected)
                .isConnected
        }
        XCTAssertEqual(connected("BAĞLI", "bağlı"), true)
        XCTAssertEqual(connected("bağlı", "BAĞLI"), true)
        XCTAssertEqual(connected("Bağlı", "bağlı"), true)
        XCTAssertEqual(connected("AKT\u{130}F", "aktif"), true)
        XCTAssertEqual(connected("RUNNING", "running"), true)
        XCTAssertEqual(connected("Stopped", "Running"), false)
        XCTAssertEqual(connected("Disconnected", "Connected"), false)
        XCTAssertEqual(connected("UN\u{130}NSTALLED", "Installed"), false)
        XCTAssertEqual(connected("\u{130}NACT\u{130}VE", "Active"), false)
        // An expected value that is itself the negative one, typed with the dotted capital.
        XCTAssertEqual(connected("Uninstalled", "UN\u{130}NSTALLED"), true)
    }

    /// A control's on and off words, met in the data: the four i's count as one.
    func testASecurityPolicyWordMatchesBothTurkishFormsOfI() {
        let policy = SecurityControlPolicy(
            onValues: [.firewall: ["AÇIK", "etkin"]], offValues: [.firewall: ["KAPALI"]])
        XCTAssertEqual(policy.reading("Açık", for: .firewall), true)
        XCTAssertEqual(policy.reading("ETK\u{130}N", for: .firewall), true)
        XCTAssertEqual(policy.reading("kapalı", for: .firewall), false)
        // The same with the Turkish forms on the typed side, and in the built-in words.
        let typed = SecurityControlPolicy(onValues: [.sip: ["açık", "AKT\u{130}F"]])
        XCTAssertEqual(typed.reading("AÇIK", for: .sip), true)
        XCTAssertEqual(typed.reading("aktif", for: .sip), true)
        XCTAssertEqual(SecurityControlPolicy.reading("D\u{130}SABLED"), false)
    }

    func testFormFactorDoesNotDependOnTheRegion() {
        XCTAssertEqual(MobileFleetService.classifyFormFactor(
            model: nil, modelIdentifier: nil, deviceType: "VISION_PRO"), .visionPro)
        XCTAssertEqual(MobileFleetService.classifyFormFactor(
            model: "IPAD AIR", modelIdentifier: nil, deviceType: nil), .iPad)
        XCTAssertTrue(MobileSummary.isJailbroken(status: "Jailbroken"))
        XCTAssertFalse(MobileSummary.isJailbroken(status: "NONE"))
    }

    // MARK: - Reverted-change guards

    func testTheAuditSearchIgnoresAccentsAndCaseAndReadsTheCategory() {
        let findings = [finding("security"), finding("Café")]
        XCTAssertEqual(AuditView.matching(findings, query: "cafe").count, 1)
        XCTAssertEqual(AuditView.matching(findings, query: "SECUR").count, 1)
        XCTAssertEqual(AuditView.matching(findings, query: "").count, 2)
        XCTAssertEqual(AuditView.matching(findings, query: "zzz").count, 0)
        XCTAssertEqual(AuditView.matching(findings, query: "n").count, 2, "the label alone matches")
    }

    func testTheCategoryUppercasesInTheAppsLanguageNotTheMacsRegion() {
        // Turkish upper-cases "i" to a dotted capital; an English app on a Turkish Mac must not.
        XCTAssertEqual(finding("inventory").shownCategory, "Inventory")
        XCTAssertEqual(AuditFinding.capitalizedFirst("inventory", in: Locale(identifier: "tr")),
                       "\u{130}nventory", "the language decides, so the app passes its own")
        XCTAssertEqual(AuditFinding.capitalizedFirst("inventory", in: Locale(identifier: "en")),
                       "Inventory")
    }

    private func policyRow(_ id: String, _ name: String?) -> DeploymentHealth.Row {
        DeploymentHealth.Row(
            source: .patchPolicy, id: id, name: name, enabled: true, failed: nil, inScope: nil,
            assignedElsewhere: nil, deployedVersion: nil, latestVersion: nil,
            updateBehavior: nil, completed: nil, deferred: nil, pending: nil,
            targetVersion: nil, softwareTitle: nil, targetPackage: .noPackage)
    }

    /// Numbers by value, an accent beside its letter, a missing name first, the id on a tie.
    func testCannotPatchOrdersNamesAsPeopleReadThem() {
        let rows = [policyRow("3", "Mac 10"), policyRow("2", "Mac 2"), policyRow("9", nil),
                    policyRow("5", "\u{C9}mile"), policyRow("7", "Eve"), policyRow("6", "Eve")]
        XCTAssertEqual(DeploymentHealth.cannotPatch(rows).map(\.id),
                       ["9", "5", "6", "7", "2", "3"])
    }
}

/// A value from jamf-cli or a config is matched without the Mac's region.
final class LocaleAwareContainsScanTests: XCTestCase {
    func testNoNonViewCodeMatchesAValueWithTheMacsRegion() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        var found: [String] = []
        for folder in ["Models", "Services", "Engine"] {
            let files = try XCTUnwrap(FileManager.default.enumerator(
                at: sources.appendingPathComponent(folder), includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
            for url in files {
                for line in try String(contentsOf: url, encoding: .utf8)
                    .components(separatedBy: "\n")
                where line.contains("localizedCaseInsensitiveContains(")
                    && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    found.append("\(url.lastPathComponent): \(line)")
                }
            }
        }
        XCTAssertEqual(found, [], "use String.containsValue for a value from outside the app")
    }
}
