import XCTest
@testable import JamfReports

/// The places that read the opt-in set or name a kind in words, which a new opt-in kind must
/// reach (`ServerHealth.optInLabel`, `sourceName`, the privilege and the 1.40.0 catalog).
final class ActionLogsSiblingsTests: XCTestCase {

    private let kind = ServerHealth.actionLogsKind

    func testTheDataSourcesLineAndTheSentenceNameTheSource() {
        let label = ServerHealth.optInLabel(kind)
        XCTAssertNotNil(label, "a source with no line has nothing to say why it is off")
        XCTAssertTrue(label?.contains("View Event Logs") == true, "\(String(describing: label))")
        XCTAssertNotEqual(ServerHealth.sourceName(kind), kind)
    }

    // Row 27: catalog and privilege tests pass on the 1.40.0 fixture.
    func testTheCatalogListsTheCommandAndItsPrivilege() throws {
        let catalog = try CommandCatalog(
            data: Data(contentsOf: TestFixtures.dir("jamf-cli/commands-1.40.0.json")))
        XCTAssertEqual(catalog.privilegesListed(for: ["pro", "action-logs", "list"]),
                       ["View Event Logs"])
        XCTAssertEqual(catalog.privileges(forKind: kind), ["View Event Logs"])
        XCTAssertTrue(catalog.optionalPrivileges().map(\.name).contains("View Event Logs"))
        XCTAssertFalse(catalog.collectPrivileges().map(\.name).contains("View Event Logs"),
                       "optional, never required")
        XCTAssertEqual(CommandCatalog.bundledOptionalPrivileges, catalog.optionalPrivileges())
        XCTAssertEqual(
            catalog.proPrivileges(forArguments: CommandCatalog.optionalArguments()).missing, [])
    }

    // `--all` is a flag the command has; a renamed one would print help and read as a failed source.
    func testTheListFlagsAreInTheCatalog() throws {
        let catalog = try CommandCatalog(
            data: Data(contentsOf: TestFixtures.dir("jamf-cli/commands-1.40.0.json")))
        XCTAssertTrue(catalog.flags(for: ["pro", "action-logs", "list"]).contains("--all"))
    }
}
