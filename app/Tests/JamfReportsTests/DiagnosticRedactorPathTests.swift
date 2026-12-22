import XCTest
@testable import JamfReports

/// A shared log, a bundle and `check` output print folder paths, and a cloud folder's name often
/// holds the organisation.
final class DiagnosticRedactorPathTests: XCTestCase {
    func testACloudFolderNameKeepsItsProviderAndLosesTheRest() {
        let text = DiagnosticRedactor().redactText(
            "data_dir: /Users/jdoe/Library/CloudStorage/OneDrive-Contoso Inc/Jamf/data\n"
                + "also /Users/jdoe/OneDrive - Contoso/Jamf and "
                + "/Users/jdoe/Library/CloudStorage/OneDrive-SharedLibraries-Contoso/Jamf")

        XCTAssertFalse(text.contains("Contoso"), text)
        XCTAssertFalse(text.contains("jdoe"), text)
        XCTAssertTrue(text.contains("/Library/CloudStorage/OneDrive-org-"), text)
        XCTAssertTrue(text.contains("/Jamf/data"), text)
    }

    func testTheWordsAfterACloudFolderNameStay() {
        let text = DiagnosticRedactor().redactText(
            "OneDrive-Contoso is offline, retrying: /Users/jdoe/Library/CloudStorage/OneDrive-Contoso"
                + " is offline\nalso /Users/jdoe/OneDrive - Contoso Corp East/Jamf")

        XCTAssertTrue(text.contains(" is offline\n"), text)
        XCTAssertFalse(text.contains("Corp East"), text)
        XCTAssertFalse(text.contains("CloudStorage/OneDrive-Contoso"), text)
    }

    func testAHomePathWithSomethingInFrontIsNotThisHome() {
        let text = DiagnosticRedactor(home: "/home/jane").redactText("/mnt/x/home/jane/y")

        XCTAssertEqual(text, "/mnt/x/home/jane/y")
    }

    func testAHomeOutsideUsersIsHidden() {
        let redactor = DiagnosticRedactor(home: "/var/homes/jdoe")

        let text = redactor.redactText("kept at /var/homes/jdoe/Jamf-Reports/acme")

        XCTAssertFalse(text.contains("jdoe"), text)
        XCTAssertTrue(text.contains("kept at ~/Jamf-Reports/acme"), text)
    }

    /// A seeded organisation name in a sync folder goes whole, whatever words it holds.
    func testASeededNameInASyncFolderIsRemovedWhole() {
        let redactor = DiagnosticRedactor()
        redactor.seedWorkspaceNames(["Université de la Ville"])

        let text = redactor.redactText(
            "/Users/jdoe/Library/CloudStorage/OneDrive-Université de la Ville/Jamf-Reports")

        XCTAssertFalse(text.contains("de la Ville"), text)
        XCTAssertFalse(text.contains("Universit"), text)
        XCTAssertTrue(text.hasSuffix("/Jamf-Reports"), text)
    }
}
