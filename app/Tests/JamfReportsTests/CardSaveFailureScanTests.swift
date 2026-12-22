import XCTest

/// A card that keeps a failed save in `@State` as a bare string draws it on whichever workspace
/// is live after a switch, since no card is rebuilt for one. A failure belongs to the profile it
/// was made for (`ProfileSaveNote`, or `SecurityPolicyCard.SaveFailure`, which carries one).
/// A `String?` named like a save, write or attach status, or a card's `errorText`, `actionError`
/// or `note`, is a finding unless it is listed here with the reason it cannot outlive its
/// workspace.
final class CardSaveFailureScanTests: XCTestCase {
    private static let views = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)

    /// Bare-string statuses left, `file:name`, each with why.
    private static let left: [String: String] = [
        "ConnectionRenameSheet.swift:saveError":
            "A sheet over one connection; closing it drops the message.",
        "PresentView+Steps.swift:saveError":
            "A PNG export of one chart, not a config save; the chart is its own view.",
        "SchedulesView.swift:writeError":
            "The text of an alert the person dismisses; it names the schedule.",
        "SettingsView.swift:aiSaveMessage":
            "`loadAIConfig` clears it, and runs on every profile or demo change.",
        "AddSheet.swift:errorText": "A sheet over one add flow; closing it drops the message.",
        "PeriodReportSheet.swift:errorText":
            "A sheet over one report; closing it drops the message.",
        "EnvironmentCard.swift:actionError":
            "SourcesView builds the card with `.id(card.workspace)`, so a switch rebuilds it.",
        "EnvironmentCard.swift:backupNote":
            "SourcesView builds the card with `.id(card.workspace)`, so a switch rebuilds it.",
        "ConnectionCard.swift:actionError":
            "SourcesView builds the card with `.id(workspace.profile)`, so a switch rebuilds it.",
    ]

    func testNoCardKeepsASaveFailureAsABareString() throws {
        let state = try NSRegularExpression(
            pattern: #"@State\s+(?:private\s+)?var\s+(\w+)\s*:\s*String\?"#)
        let named = try NSRegularExpression(
            pattern: #"^(?:\w*(?:[Ss]ave|[Ww]rite|[Aa]ttach)\w*(?:Failure|Error|Message)"#
                + #"|errorMessage|errorText|actionError|note|backupNote)$"#)
        var found: Set<String> = []
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.views, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let all = NSRange(location: 0, length: text.utf16.count)
            for match in state.matches(in: text, range: all) {
                let name = (text as NSString).substring(with: match.range(at: 1))
                let range = NSRange(location: 0, length: name.utf16.count)
                if named.firstMatch(in: name, range: range) != nil {
                    found.insert("\(url.lastPathComponent):\(name)")
                }
            }
        }
        XCTAssertEqual(
            found.subtracting(Self.left.keys).sorted(), [],
            "a failed save kept as a bare string follows the person to another workspace: "
                + "hold it as a ProfileSaveNote and draw `line(for: workspace.profile)`")
        XCTAssertEqual(
            Set(Self.left.keys).subtracting(found).sorted(), [],
            "listed but no longer declared: remove it from `left`")
    }
}
