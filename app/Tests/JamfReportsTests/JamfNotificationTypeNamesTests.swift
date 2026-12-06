import XCTest
@testable import JamfReports

/// Plain names for Jamf Pro notification types: the card and the report use them, the workbook
/// keeps the code, and a type Jamf does not list reads as its code.
final class JamfNotificationTypeNamesTests: XCTestCase {

    func testAKnownTypeHasAPlainNameAndAnUnknownOneKeepsItsCode() {
        let figure = ServerHealth.Notifications(
            types: ["BUILT_IN_CA_EXPIRING", "BUILT_IN_CA_EXPIRING", "CAN_ENABLE_PASSWORD_RESET_CLOUD_ENVIRONMENT"])
        XCTAssertEqual(figure.types.map(\.name),
                       ["BUILT_IN_CA_EXPIRING", "CAN_ENABLE_PASSWORD_RESET_CLOUD_ENVIRONMENT"])
        XCTAssertEqual(figure.types[0].label, "Built-in CA expiring")
        XCTAssertTrue(figure.types[0].hasPlainName)
        XCTAssertEqual(figure.types[1].label, "CAN_ENABLE_PASSWORD_RESET_CLOUD_ENVIRONMENT")
        XCTAssertFalse(figure.types[1].hasPlainName)
    }

    func testTheCardAndTheReportSentenceUseThePlainName() {
        let figure = ServerHealth.Notifications(types: ["DEP_INSTANCE_EXPIRED", "SOMETHING_NEW"])
        XCTAssertEqual(
            ServerHealth.notificationsText(figure),
            "2 (Automated Device Enrollment token expired: 1, SOMETHING_NEW: 1)")
        XCTAssertEqual(
            HtmlReport.notificationsSentence(figure),
            "Jamf Pro has 2 notifications for this login: "
                + "Automated Device Enrollment token expired (1), SOMETHING_NEW (1).")
    }

    func testAMissingTypeStaysTheUnknownLabel() {
        let figure = ServerHealth.Notifications(types: [nil])
        XCTAssertEqual(figure.types[0].label, figure.types[0].name)
        XCTAssertFalse(figure.types[0].hasPlainName)
    }

    func testEveryPlainNameIsNonEmptyAndNotJustTheCode() {
        for code in ["APNS_CERT_REVOKED", "PUSH_PROXY_CERT_EXPIRED", "PATCH_EXTENTION_ATTRIBUTE",
                     "PSSO_EXTERNAL_URL_UNAVAILABLE", "EXCEEDED_LICENSE_COUNT"] {
            let name = JamfNotificationTypeNames.plain(code)
            XCTAssertNotNil(name, code)
            XCTAssertNotEqual(name, code)
            XCTAssertFalse(name?.contains("_") ?? true, code)
        }
    }
}
