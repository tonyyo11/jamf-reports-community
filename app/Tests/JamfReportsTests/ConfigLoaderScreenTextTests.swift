import XCTest
@testable import JamfReports

@MainActor
final class ConfigLoaderScreenTextTests: XCTestCase {
    /// A screen's text for a config.yaml that cannot be read never carries the file's path: the
    /// loader's own text for a file that is too large, not UTF-8 or not a regular file does.
    func testNoLoadErrorOtherThanADecodeFailureShowsThePath() {
        let url = URL(fileURLWithPath: "/private/sample-home/Jamf-Reports/w/config.yaml")
        // The cause each sentence names: a branch that returned "" or the wrong cause fails here.
        let errors: [(ConfigLoader.LoadError, cause: String)] = [
            (.fileNotFound(url), "is missing"), (.encodingError(url), "is not UTF-8 text"),
            (.notRegularFile(url), "is not a regular file"),
            (.fileTooLarge(url, bytes: 9_000_000), "is larger than the app reads"),
            (.linked(url, hard: false), "is a link to another file"),
            (.linked(url, hard: true), "has another hard link"),
        ]
        for (error, cause) in errors {
            let text = ConfigLoader.screenText(for: error)
            XCTAssertTrue(text.hasPrefix("config.yaml \(cause)"), "\(error): \(text)")
            XCTAssertTrue(text.hasSuffix("."), "a repair follows the reason: \(text)")
            XCTAssertFalse(text.contains(url.path), "\(error): \(text)")
            XCTAssertFalse(text.contains("sample-home"), "\(error): \(text)")
        }
    }
}
