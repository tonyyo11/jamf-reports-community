import XCTest
@testable import JamfReports

/// `Data.nullAsEmptyList` turns a file holding only `null` into `[]` and leaves every other byte
/// sequence alone, so a typed list decode reads jamf-cli's empty list and nothing else new.
/// A command can print `null` for an empty list (captured for Jamf School's devices list); Jamf
/// Pro's computer list printed `[]`, so each command is its own case.
final class NullAsEmptyListTests: XCTestCase {

    private func read(_ text: String) -> String {
        String(decoding: Data(text.utf8).nullAsEmptyList, as: UTF8.self)
    }

    func testNullBecomesAnEmptyList() {
        XCTAssertEqual(read("null"), "[]")
    }

    func testNullWithSurroundingJSONWhitespaceBecomesAnEmptyList() {
        XCTAssertEqual(read("null\n"), "[]")
        XCTAssertEqual(read(" \t\r\nnull \n\n"), "[]")
    }

    func testAnEmptyListAndOtherListsAreUnchanged() {
        for text in ["[]", "[ ]", #"[{"a":1}]"#, "[null]", "[0]"] {
            XCTAssertEqual(read(text), text)
        }
    }

    /// An object, text, a partly written file and a word that only starts with `null` are
    /// not an empty list; they reach the decoder as they are and fail there as before.
    func testNothingThatIsNotJustNullIsChanged() {
        for text in ["", "   ", "{}", "nul", "nulll", "nullx", "null null", "null,", "\"null\"",
                     "NULL", #"{"a":null}"#, "nu", "[null", "garbage"] {
            XCTAssertEqual(read(text), text, text)
        }
    }

    /// The decode a reader makes: a `null` file is no rows, a truncated one still fails.
    func testTheTypedDecodeReadsNullAsNoRows() throws {
        struct Row: Decodable { let id: Int }
        let decode = { (text: String) in
            try JSONDecoder().decode([Row].self, from: Data(text.utf8).nullAsEmptyList)
        }
        XCTAssertEqual(try decode("null").count, 0)
        XCTAssertEqual(try decode(#"[{"id":1}]"#).count, 1)
        XCTAssertThrowsError(try decode("nul"))
        XCTAssertThrowsError(try JSONDecoder().decode([Row].self, from: Data("null".utf8)),
                             "without the helper a null file is undecodable")
    }

    /// A slice keeps its own indices; the helper reads it by position, not from zero.
    func testASliceOfLargerDataIsReadByItsOwnBytes() {
        let whole = Data("xxnull\nyy".utf8)
        XCTAssertEqual(whole[2..<6].nullAsEmptyList, Data("[]".utf8))
        XCTAssertEqual(whole[2..<7].nullAsEmptyList, Data("[]".utf8))
        XCTAssertEqual(whole[2..<8].nullAsEmptyList, whole[2..<8])
    }
}
