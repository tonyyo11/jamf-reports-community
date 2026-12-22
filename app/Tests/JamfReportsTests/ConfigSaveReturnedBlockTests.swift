import XCTest
@testable import JamfReports

/// `ConfigService.saveBlock` hands back the block as the next base for a form's save. The
/// next save compares that base with the file's block, so what it returns has to be the block
/// the file now holds, decoded from the text just written, not the values the caller set: the
/// writer rewrites a value or key it cannot keep as typed (a line break in a value, a key that
/// needs quotes).
final class ConfigSaveReturnedBlockTests: XCTestCase {

    private let profile = "returned-block"

    private func workspaceRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReturnedBlock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func saved(
        _ entries: [YAMLCodec.YAMLEntry], over existing: String? = nil
    ) throws -> (root: URL, block: YAMLCodec.YAMLValue?) {
        let root = try workspaceRoot()
        let url = try ConfigService.configURL(for: profile, workspaceRoot: root)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let existing { try existing.write(to: url, atomically: true, encoding: .utf8) }
        let result = try ConfigService.saveBlock(
            key: "html", profile: profile, workspaceRoot: root
        ) { $0.set("html", value: .mapping(.init(entries: entries))) }
        return (root, result.block)
    }

    private func fileBlock(_ root: URL) throws -> YAMLCodec.YAMLValue? {
        let url = try ConfigService.configURL(for: profile, workspaceRoot: root)
        let text = try String(contentsOf: url, encoding: .utf8)
        return try YAMLCodec.decode(text).root.mapping?.value(for: "html")
    }

    func testTheReturnedBlockIsTheOneTheFileNowHolds() throws {
        let cases: [(String, [YAMLCodec.YAMLEntry])] = [
            ("a line break in a value", [.init(key: "title", value: .scalar(.string("a\u{0B}b")))]),
            ("a line feed in a value", [.init(key: "title", value: .scalar(.string("a\nb")))]),
            ("a CRLF in a value", [.init(key: "title", value: .scalar(.string("a\r\nb")))]),
            ("a key that needs quotes", [.init(key: "a: b", value: .scalar(.int(1)))]),
            ("a key with a line break", [.init(key: "a\nb", value: .scalar(.int(1)))]),
            ("a plain block", [.init(key: "title", value: .scalar(.string("Fleet")))]),
        ]
        for (name, entries) in cases {
            let (root, block) = try saved(entries)
            XCTAssertEqual(block, try fileBlock(root), name)
        }
    }

    /// The block sits among other keys and comments, and the document is spliced, not new.
    func testTheReturnedBlockMatchesTheFileWhenTheBlockSitsAmongOtherKeys() throws {
        let existing = "a: 1\n# kept\nhtml:\n  title: x\nb: 2\n"
        let (root, block) = try saved(
            [.init(key: "title", value: .scalar(.string("a\u{0B}b")))], over: existing)
        XCTAssertEqual(block, try fileBlock(root))
        let url = try ConfigService.configURL(for: profile, workspaceRoot: root)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("a: 1\n# kept\n"), text)
        XCTAssertTrue(text.hasSuffix("b: 2\n"), text)
    }

    /// The form's next save passes the returned block as its base: with a base the file's
    /// block does not equal, the save is refused as a change on disk.
    func testASecondSaveFromTheReturnedBlockIsNotRefused() throws {
        let (root, block) = try saved([.init(key: "title", value: .scalar(.string("a\u{0B}b")))])
        XCTAssertNoThrow(try ConfigService.saveBlock(
            key: "html", profile: profile, workspaceRoot: root,
            ifBlockUnchangedFrom: ConfigBlockBase(value: block)
        ) { $0.set("html", value: .mapping(.init(entries: [
            .init(key: "title", value: .scalar(.string("next"))),
        ]))) })
    }
}
