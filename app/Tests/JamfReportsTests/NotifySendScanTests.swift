import XCTest

/// A webhook send takes a config that `SharedConfigPin.effectiveNotify` (or `notifyTargets`,
/// which calls it) has held to this Mac's pin. The card's test send once passed the form's raw
/// URL; a `config:` argument not on this list is a send that skips the pin.
final class NotifySendScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// The names a held config goes by at its send sites.
    private static let held: Set<String> = ["notify", "target.notify", "batch.notify"]

    func testEveryWebhookSendTakesAConfigHeldToThePin() throws {
        let call = try NSRegularExpression(
            pattern: #"WebhookNotifier\.(?:send|sendFailed|sendAlert)\(\s*config:\s*([\w.]+)"#)
        var sites = 0
        var strays: [String] = []
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.sources, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let all = NSRange(location: 0, length: text.utf16.count)
            for match in call.matches(in: text, range: all) {
                sites += 1
                let argument = (text as NSString).substring(with: match.range(at: 1))
                if !Self.held.contains(argument) {
                    strays.append("\(url.lastPathComponent): \(argument)")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(sites, 7, "the scan found the send sites")
        XCTAssertEqual(strays, [], "a send that skips SharedConfigPin.effectiveNotify")
    }
}
