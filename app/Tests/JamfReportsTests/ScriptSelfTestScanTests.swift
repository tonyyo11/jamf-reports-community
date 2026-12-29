import XCTest

/// Each script self-test under `app/scripts` has one case that must fail, switched on with
/// `--known-bad`, so that a self-test which passes without running its checks can be caught.
/// This reads the files and runs none of them.
final class ScriptSelfTestScanTests: XCTestCase {
    private static let scripts = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts", isDirectory: true)

    /// The case's line, at the start of the line so that a comment does not count.
    private static let knownBadLine =
        #"(?m)^\[\[ "\$\{1:-\}" == --known-bad \]\] && (expect|check) "known bad case "#

    func testEverySelfTestHasACaseThatMustFail() throws {
        let tests = try FileManager.default.contentsOfDirectory(atPath: Self.scripts.path)
            .filter { $0.hasPrefix("test-") && $0.hasSuffix(".zsh") }
            .sorted()
        XCTAssertFalse(tests.isEmpty, "no test-*.zsh in \(Self.scripts.path)")
        for name in tests {
            let file = Self.scripts.appendingPathComponent(name)
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertNotNil(
                text.range(of: Self.knownBadLine, options: .regularExpression),
                "\(name) has no case that must fail. After its last check and before its "
                    + "summary, add one line that fails through the script's own helper:\n"
                    + #"[[ "${1:-}" == --known-bad ]] && "#
                    + #"expect "known bad case (--known-bad)" 0 1"#)
        }
    }
}
