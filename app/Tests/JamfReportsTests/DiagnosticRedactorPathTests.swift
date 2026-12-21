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

    func testAHomeOutsideUsersIsHidden() {
        let redactor = DiagnosticRedactor(home: "/var/homes/jdoe")

        let text = redactor.redactText("kept at /var/homes/jdoe/Jamf-Reports/acme")

        XCTAssertFalse(text.contains("jdoe"), text)
        XCTAssertTrue(text.contains("kept at ~/Jamf-Reports/acme"), text)
    }
}
