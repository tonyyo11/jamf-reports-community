import Foundation
import XCTest
@testable import JamfReports

/// `ConfigLoader.keepAccountNamesSetting(text:)`: the raw `jamf_cli.keep_account_names` the
/// account-name pass reads. Only absent or false lets the pass run; a typed keep that the
/// reader skipped or lost must never read as absent (case matrix A1-A4).
final class KeepAccountNamesSettingTests: XCTestCase {

    private func setting(_ value: String) -> ConfigLoader.KeepAccountNamesSetting {
        ConfigLoader.keepAccountNamesSetting(text: "jamf_cli:\n  keep_account_names: \(value)\n")
    }

    func testAbsentAndFalseLetThePassRun() {
        XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(
            text: "jamf_cli:\n  profile: \"x\"\n"), .absent)
        XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(text: ""), .absent)
        for value in ["false", "\"false\"", "False", "'false'"] {
            XCTAssertEqual(setting(value), .notKept, value)
        }
    }

    func testTrueKeeps() {
        for value in ["true", "\"true\"", "TRUE"] { XCTAssertEqual(setting(value), .keep, value) }
    }

    func testAnyOtherValueIsNotABoolean() {
        for value in ["yes", "no", "on", "off", "1", "0", "[true]", "\"\"", "null", "maybe"] {
            XCTAssertEqual(setting(value), .notBoolean, value)
        }
        XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(
            text: "jamf_cli:\n  keep_account_names:\n    - true\n"), .notBoolean)
    }

    /// A line the reader skipped still names the key: it must not read as absent.
    func testATypedKeyInASkippedLineIsNotABoolean() {
        XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(
            text: "jamf_cli:\n  profile: \"x\"\n keep_account_names: true\n"), .notBoolean)
    }

    /// A second `jamf_cli:` block replaces the first, keep and all.
    func testASecondJamfCLIBlockIsNotABoolean() {
        XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(
            text: "jamf_cli:\n  keep_account_names: true\njamf_cli:\n  profile: \"x\"\n"),
            .notBoolean)
    }

    /// The key typed where the reader does not look (here at the top level) parses cleanly but
    /// is not read: still not absent.
    func testTheKeyOutsideJamfCLIIsNotABoolean() {
        XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(
            text: "keep_account_names: true\njamf_cli:\n  profile: \"x\"\n"), .notBoolean)
    }

    /// The decoder ignores another case or a hyphen, so the operator's keep would be lost:
    /// refused instead of read as absent.
    func testAnotherSpellingOfTheKeyIsNotABoolean() {
        for key in ["Keep_Account_Names", "keep-account-names", "KEEP-ACCOUNT-NAMES",
                    "keep_Account-names"] {
            XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(
                text: "jamf_cli:\n  \(key): true\n"), .notBoolean, key)
        }
        XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(
            text: "jamf_cli:\n  keep_account_names: false\n  Keep-Account-Names: true\n"),
            .notBoolean, "beside the exact key")
    }

    func testAnyParseNoteIsNotABoolean() {
        XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(
            text: "jamf_cli:\n  keep_account_names: false\nnotes: |\n  text\n"), .notBoolean)
    }

    /// A comment is not a typed value.
    func testACommentNamingTheKeyIsStillAbsent() {
        XCTAssertEqual(ConfigLoader.keepAccountNamesSetting(
            text: "# keep_account_names: true\njamf_cli:\n"
                + "  profile: \"x\"  # keep_account_names\n"),
            .absent)
    }
}
