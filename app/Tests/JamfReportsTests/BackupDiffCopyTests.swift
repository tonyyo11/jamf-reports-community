import XCTest
@testable import JamfReports

/// Copy of a backup diff takes the raw text with its credentials masked: the pasteboard can sync
/// to other devices.
final class BackupDiffCopyTests: XCTestCase {
    func testCopyingTheRawDiffMasksItsCredentials() throws {
        let raw = #"{"name": "x", "password": "s3cret-value"}"#

        let copied = BackupDiffModel.copyText(
            summary: false, groups: [], raw: raw, profile: nil)

        XCTAssertFalse(copied.text.contains("s3cret-value"), copied.text)
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(copied.text.utf8)) as? [String: String],
            copied.text)
        XCTAssertEqual(object, ["name": "x", "password": "<redacted>"])
    }
}
