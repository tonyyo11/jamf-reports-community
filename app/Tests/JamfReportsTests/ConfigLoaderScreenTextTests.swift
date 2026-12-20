import XCTest
@testable import JamfReports

@MainActor
final class ConfigLoaderScreenTextTests: XCTestCase {
    /// A screen's text for a config.yaml that cannot be read never carries the file's path: the
    /// loader's own text for a file that is too large, not UTF-8 or not a regular file does.
    func testNoLoadErrorOtherThanADecodeFailureShowsThePath() {
        let url = URL(fileURLWithPath: "/private/sample-home/Jamf-Reports/w/config.yaml")
        let errors: [ConfigLoader.LoadError] = [
            .fileNotFound(url), .encodingError(url), .notRegularFile(url),
            .fileTooLarge(url, bytes: 9_000_000),
            .linked(url, hard: false), .linked(url, hard: true),
        ]
        for error in errors {
            let text = ConfigLoader.screenText(for: error)
            XCTAssertFalse(text.contains(url.path), "\(error): \(text)")
            XCTAssertFalse(text.contains("sample-home"), "\(error): \(text)")
        }
    }
}
