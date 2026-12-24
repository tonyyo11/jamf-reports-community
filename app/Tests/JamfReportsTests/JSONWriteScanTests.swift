import Foundation
import XCTest
@testable import JamfReports

/// `JSONSerialization.data(withJSONObject:)` ends the process on a number JSON cannot hold, and
/// `jsonObject(with:)` reads one from a file (`-1e999`), so a file someone else wrote could stop
/// every run that rewrites it. The app writes through `checkedData`, which writes `null` for it.
final class JSONWriteScanTests: XCTestCase {
    func testTheAppWritesJSONOnlyThroughTheCheckedCall() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        var checked = 0
        for file in files where file.lastPathComponent != "JSONCoercion.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            checked += text.matches(of: /JSONSerialization\s*\.checkedData\(/).count
            XCTAssertNil(
                text.firstMatch(of: /JSONSerialization\s*\.(data|writeJSONObject)\(/),
                file.lastPathComponent)
        }
        XCTAssertGreaterThan(checked, 50)
    }

    func testANumberJSONCannotHoldIsWrittenAsNull() throws {
        func written(_ object: Any) throws -> String {
            String(decoding: try JSONSerialization.checkedData(
                withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        }
        XCTAssertEqual(
            try written(["a": [["b": -Double.infinity, "c": 3]], "d": Double.nan, "e": "x"]),
            #"{"a":[{"b":null,"c":3}],"d":null,"e":"x"}"#)
        // The system's reader refuses `1e999` and takes this one.
        if let read = try? JSONSerialization.jsonObject(with: Data(#"{"a":-1e999}"#.utf8)) {
            XCTAssertEqual(try written(read), #"{"a":null}"#)
        }
        XCTAssertThrowsError(try written(["a": Date()]), "no JSON at all")
        XCTAssertThrowsError(try written("a"), "no document")
        let good: [String: Any] = ["b": [1, 2.5, NSNull(), true], "a": "x"]
        XCTAssertEqual(
            try JSONSerialization.checkedData(withJSONObject: good, options: [.sortedKeys]),
            Data(#"{"a":"x","b":[1,2.5,null,true]}"#.utf8))
    }
}
