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
            "The text of a modal alert shown the moment it is set (`showWriteError`).",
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
        "AuditView.swift:exportError":
            "The text of a modal alert shown the moment it is set (`showExportError`).",
        "RunsView.swift:exportError":
            "The text of a modal alert shown the moment it is set (`showExportError`).",
        "RunsView.swift:explainError":
            "An AI explanation of the selected run; `selectRun` clears it and `reload()` runs on "
            + "every profile change.",
        "SchedulesView.swift:lastRunMessage":
            "Names the schedule that ran and its exit code; the list shows every workspace's "
            + "schedules (`profileFilter`).",
        "SourcesView.swift:resolutionError":
            "Recomputed by `sourceChanged()` on every profile change, and cleared there.",
        "CSVEAWalkthroughSheet.swift:adoptError":
            "A sheet over one walkthrough; closing it drops the message.",
        "CSVEAWalkthroughSheet.swift:loadWarning":
            "A sheet over one walkthrough; closing it drops the message.",
        "ExistingCLISetupView.swift:existingRootMessage":
            "Set-up for the workspaces folder, before any workspace is chosen.",
        "SettingsView.swift:cliInstallMessage":
            "About this Mac's command-line tool, not a workspace.",
        "SettingsView.swift:workspaceRootMessage":
            "About the folder every workspace lives in, not one workspace.",
    ]

    func testNoCardKeepsASaveFailureAsABareString() throws {
        let state = try NSRegularExpression(
            pattern: #"@State\s+(?:private\s+)?var\s+(\w+)\s*:\s*String\?"#)
        let named = try NSRegularExpression(
            pattern: #"^(?:\w*(?:[Ss]ave|[Ww]rite|[Aa]ttach)\w*"#
                + #"|\w*(?:Failure|Error|Message|Result|Note|Warning|Refusal)|errorText|note)$"#)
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

    // MARK: A stored note is read for its profile

    /// A view that reads `n.line` or `n.message` of a stored failure, or tests it with
    /// `if let`, draws it on whichever workspace is live: the view reads `line(for:)`.
    static func readsStoredNoteRaw(_ name: String, in text: String) -> Bool {
        let n = NSRegularExpression.escapedPattern(for: name)
        let raw = #"\b"# + n + #"[?!]?\.(?:line|message)\b(?!\()"#
        let bare = #"Text\(\s*"# + n + #"\s*\)|if let \w+ = "# + n + #"\s*\{"#
        return text.range(of: raw + "|" + bare, options: .regularExpression) != nil
    }

    func testTheScanRecognisesAViewThatReadsAStoredNoteRaw() {
        for raw in [
            "Text(errorNote.line)", "Text(errorNote?.line ?? \"\")", "Text(errorNote!.message)",
            "if let n = errorNote { Text(n.line) }", "Text(errorNote)",
        ] {
            XCTAssertTrue(Self.readsStoredNoteRaw("errorNote", in: raw), raw)
        }
        for fine in [
            "if let line = errorNote?.line(for: workspace.profile) {",
            "if errorNote?.profile == profile { errorNote = nil }",
            "failure: $errorNote", "errorNote = ProfileSaveNote(profile: p, line: l)",
        ] {
            XCTAssertFalse(Self.readsStoredNoteRaw("errorNote", in: fine), fine)
        }
    }

    func testNoViewReadsAStoredNoteWithoutItsProfile() throws {
        let state = try NSRegularExpression(
            pattern: #"@State\s+(?:private\s+)?var\s+(\w+)\s*:\s*(?:\w+\.)?"#
                + #"(?:ProfileSaveNote|SaveFailure)\?"#)
        var texts: [String: String] = [:]
        var names: [String: Set<String>] = [:]
        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: Self.views, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8).split(
                separator: "\n", omittingEmptySubsequences: false
            ).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            texts[url.lastPathComponent] = text
            let all = NSRange(location: 0, length: text.utf16.count)
            for match in state.matches(in: text, range: all) {
                names[url.lastPathComponent, default: []]
                    .insert((text as NSString).substring(with: match.range(at: 1)))
            }
        }
        XCTAssertGreaterThanOrEqual(names.values.reduce(0) { $0 + $1.count }, 10)
        var raw: [String] = []
        for (file, held) in names {
            for name in held where Self.readsStoredNoteRaw(name, in: texts[file] ?? "") {
                raw.append("\(file):\(name)")
            }
        }
        XCTAssertEqual(
            raw.sorted(), [], "draw a stored note through `line(for: workspace.profile)`")
    }

    // MARK: Work that ends after a switch

    /// An export, a test send and a diagnostic bundle end after the person may have switched:
    /// each stores its result for the workspace captured when it started, not for the live one.
    /// A card or sheet is not rebuilt for a switch, so a bare string would show on the new one.
    func testAResultThatEndsLaterIsStoredForTheWorkspaceCapturedAtStart() throws {
        let stored: [(file: String, note: String, capture: String)] = [
            ("DeviceListView+Filters.swift", "exportError", "let profile = workspace.profile"),
            ("NotificationsCard.swift", "notifyTestResult", "let profile = profile"),
            ("SettingsView.swift", "diagnosticBundleMessage", "let profile = workspace.profile"),
        ]
        for (file, note, capture) in stored {
            let text = try view(file)
            // In the function that stores the note: after its `func`, before its first `await`.
            let first = try XCTUnwrap(text.range(of: note + " = ProfileSaveNote("))
            let start = try XCTUnwrap(
                text.range(of: "func ", options: .backwards, range: text.startIndex..<first.lowerBound))
            let wait = try XCTUnwrap(
                text.range(of: "await ", range: start.upperBound..<text.endIndex))
            XCTAssertNotNil(
                text.range(of: capture, range: start.upperBound..<wait.lowerBound),
                "\(file) captures the profile before it waits")
            let live = text.range(
                of: note + #"\s*=\s*ProfileSaveNote\(\s*profile:\s*+(?!profile\b)"#,
                options: .regularExpression)
            XCTAssertNil(live, "\(file): \(note) is stored for the profile captured at start")
            XCTAssertNotNil(
                text.range(of: note + #"\s*=\s*ProfileSaveNote\("#, options: .regularExpression),
                "\(file): \(note) is stored as a ProfileSaveNote")
        }
        let devices = try view("DeviceListView.swift")
        XCTAssertTrue(devices.contains("exportError?.line(for: workspace.profile)"))
        let settings = try view("SettingsView.swift")
        XCTAssertTrue(settings.contains("diagnosticBundleMessage?.line(for: workspace.profile)"))
        let card = try view("NotificationsCard.swift")
        XCTAssertTrue(card.contains("notifyTestResult?.line(for: profile)"))
    }

    // MARK: What the `left` list rests on

    private func view(_ file: String) throws -> String {
        try String(contentsOf: Self.views.appendingPathComponent(file), encoding: .utf8)
    }

    /// The cards listed above rest on being rebuilt for each workspace.
    func testTheCardsLeftAsBareStringsAreRebuiltForEachWorkspace() throws {
        let sources = try view("SourcesView.swift")
        XCTAssertTrue(sources.contains(".id(card.workspace)"))
        XCTAssertTrue(sources.contains("ConnectionCard().id(workspace.profile)"))
    }

    /// A backup run, diff or delete ends after the person may have switched: each stores its
    /// failure for the workspace captured when it started, not for the live one, and the log
    /// card describes only the run that was started for the live workspace.
    func testBackupsViewStoresAndDrawsPerWorkspace() throws {
        let text = try view("BackupsView.swift")
        let live = text.range(
            of: #"ProfileSaveNote\(\s*profile:\s*+(?!profile\b)"#, options: .regularExpression)
        XCTAssertNil(live, "a failure that ends later is stored for the profile captured at start")
        XCTAssertTrue(text.contains("runIsHere && (isRunningBackup"))
        XCTAssertTrue(text.contains("if runIsHere, let backupReading {"))
        XCTAssertTrue(text.contains("runProfile = profile"))
    }
}
