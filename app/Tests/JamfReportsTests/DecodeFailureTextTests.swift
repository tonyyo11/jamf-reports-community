import XCTest
@testable import JamfReports

/// The key path of a decode failure names a map key the file's author typed, so it is cleaned
/// where it is built: every screen, write refusal and run record that shows it gets the same
/// text (`ConfigSchema.displayText`, as for any file text shown).
final class DecodeFailureTextTests: XCTestCase {
    private struct Key: CodingKey {
        let stringValue: String
        let intValue: Int?
        init(_ text: String) { stringValue = text; intValue = nil }
        init?(stringValue: String) { self.init(stringValue) }
        init?(intValue: Int) { return nil }
    }

    private static let hostile = "esc\u{1B}[2J\nINJECT\u{202E}"

    private func mismatch(_ keys: [String]) -> DecodingError {
        .typeMismatch(
            String.self, .init(codingPath: keys.map(Key.init), debugDescription: ""))
    }

    func testAKeyTheFileNamesIsShownWithoutControlOrFormatCharacters() throws {
        let detail = try XCTUnwrap(
            ConfigLoader.describeDecodingFailure(mismatch(["custom_eas", Self.hostile, "name"])))
        XCTAssertEqual(detail, "custom_eas.esc[2JINJECT.name: value has the wrong type")
    }

    func testALongKeyIsCapped() throws {
        let detail = try XCTUnwrap(ConfigLoader.describeDecodingFailure(
            mismatch(["custom_eas", String(repeating: "k", count: 500)])))
        XCTAssertLessThan(detail.count, 120, detail)
    }

    /// What the write refusal and the Config screen show goes through the same detail.
    func testTheScreenTextOfADecodeErrorIsCleanToo() {
        let error = ConfigLoader.LoadError.decodeError("config.yaml", mismatch([Self.hostile]))
        for text in [ConfigLoader.screenText(for: error),
                     SecurityPolicyConfigWriter.WriteError.configUnreadable(
                         ConfigLoader.screenText(for: error)).errorDescription ?? ""] {
            XCTAssertFalse(text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x202E },
                           text)
            XCTAssertTrue(text.contains("INJECT"), text)
        }
    }

    func testARealKeyPathStaysWhole() throws {
        let detail = try XCTUnwrap(ConfigLoader.describeDecodingFailure(
            DecodingError.keyNotFound(
                Key("name"), .init(codingPath: [Key("compliance"), Key("baselines")],
                                   debugDescription: ""))))
        XCTAssertEqual(detail, "compliance.baselines: missing 'name'")
    }
}
