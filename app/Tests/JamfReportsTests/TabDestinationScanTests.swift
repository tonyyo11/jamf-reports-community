import XCTest

/// A screen that names a tab, as somewhere to go or as where a reason is, asks which tabs are
/// shown. In 3.0 cards and steps kept offering a tab the user had hidden; two of them asked
/// about the workspace's products only.
///
/// A count must equal its listing. A new site takes the seam, not a new line here.
///
/// Not seen: a jump in a view that reads tab visibility anywhere, a condition chosen around a
/// listed call, a sentence worded another way or split inside the matched words, and a jump
/// through a helper named other than `navigate(to:)` or `open(.tab)`. The sentence walk skips
/// `CLI/` and `Engine/`: command line, report and run-log text.
final class TabDestinationScanTests: XCTestCase {
    static let fix = "Resolve the destination through TabVisibility "
        + "(workspace.tabVisibility(hiddenRaw:).isVisible(tab)); hide or replace the offer "
        + "when the tab is hidden."

    /// Calls that can name Config Doctor without having asked whether it is shown.
    private static let unaskedDoctor: [String: Int] = [
        // The Health Audit screen itself: Config Doctor is on it.
        "Views/AuditView.swift": 2,
        // On the branch that has just found Health Audit shown.
        "Views/SourcesView.swift": 1,
        // A School workspace has no Health Audit.
        "Models/GettingStartedChecklist.swift": 1,
        "Views/SchoolOverviewView.swift": 1,
        // Previews.
        "Theme/ReadFailureViews.swift": 1,
        "Views/CollectingLine.swift": 1,
        "Views/GettingStartedCard.swift": 2,
    ]

    /// Sentences that send the reader to Config Doctor.
    private static let doctorSentences: [String: Int] = [
        // Built in services, which cannot see hidden tabs: for 3.1.
        "Services/BackupFreshness.swift": 2,
        "Services/CollectSourcesPlanAssembly.swift": 1,
        "Services/ComplianceBenchmarksService.swift": 1,
        "Services/CompliancePostureService.swift": 1,
        "Services/ConfigDoctorService+Environment.swift": 1,
        "Services/DDMBlueprintService.swift": 1,
        "Services/ExtensionAttributeService.swift": 1,
        "Services/GroupInventoryService.swift": 1,
        "Services/OverviewLiveData.swift": 2,
        "Services/PolicyHealthService.swift": 1,
        "Services/ProtectDashboardService.swift": 1,
        "Services/SecurityPostureService.swift": 1,
        "Services/WorkspacePaths.swift": 3,
        // A shared setting is confirmed on Config Doctor and nowhere else.
        "Services/CollectSkipConfigWriter.swift": 1,
        "Services/ConfigDoctorService+SharedConfig.swift": 1,
        "Services/SecurityCloudPartModel.swift": 1,
        "Services/SharedConfigPin.swift": 9,
        // The refusal of Remove account names, a button Config Doctor alone has.
        "Services/WorkspaceStore.swift": 1,
        "Theme/GlobalHealthBanner.swift": 1,
        // Names it for each Mac that shares the workspace; what those hide is not known here.
        "Views/ConfigView.swift": 1,
        "Views/EnvironmentCard.swift": 1,
        // Run-log and command line output.
        "App/HeadlessRun.swift": 2,
        "Services/CollectRouter.swift": 1,
        "Services/ProBackup.swift": 1,
        "Services/ProfileService.swift": 1,
        "Services/ProtectBackup.swift": 2,
        "Services/RunFailureCause.swift": 1,
        "Services/ScheduledRunSignals.swift": 1,
        "Services/SnapshotRetentionService.swift": 1,
        // Views that do not ask yet: for 3.1.
        "Views/BackupsView.swift": 1,
        "Views/CompliancePostureView.swift": 1,
        "Views/DevicesChangeFilterBanner.swift": 1,
        // The Health Audit screen itself.
        "Views/AuditView.swift": 3,
        // `dataFolderNotUsedText`, which takes the answer, and two Confirm notes.
        "Views/SourcesView.swift": 4,
    ]

    /// Jumps in a view that never reads tab visibility. ContentView refuses a jump to a hidden
    /// tab with a toast, so none lands wrong, but the button still shows: for 3.1.
    private static let unaskedJumps: [String: Int] = [
        "Theme/ErrorStateView.swift": 1,
        "Views/AuditView.swift": 3,
        "Views/AutomationView.swift": 1,
        "Views/BackupsView.swift": 1,
        "Views/ComplianceBenchmarksView.swift": 3,
        "Views/CompliancePostureView.swift": 2,
        "Views/CustomizeGuideSheet.swift": 1,
        "Views/CustomizeView.swift": 2,
        "Views/DDMBlueprintView.swift": 1,
        "Views/ExtensionAttributesView.swift": 1,
        "Views/FleetView.swift": 2,
        "Views/GroupsView.swift": 4,
        "Views/OnboardingView.swift": 1,
        "Views/OverviewChangesCard.swift": 1,
        "Views/OverviewView+Detail.swift": 6,
        "Views/OverviewView+Sections.swift": 1,
        "Views/PolicyProfileView.swift": 1,
        "Views/ProtectView.swift": 3,
        "Views/ReportsView.swift": 1,
        "Views/SchedulesView.swift": 1,
        "Views/SchoolOverviewView.swift": 5,
        "Views/SecurityCloudPartView.swift": 1,
        "Views/SecurityPostureView.swift": 1,
        "Views/TrendsView+Header.swift": 2,
    ]

    /// `source` with each line's comment blanked, so a line number stays a line number.
    private static func code(_ source: String) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line)
            }
            .joined(separator: "\n")
    }

    /// The text from `start` to the `,` or `)` that ends it at depth 0; a `(` just before
    /// `start` counts as depth 0.
    private static func argument(of text: Substring, endingAtComma: Bool) -> Substring {
        var depth = 0
        for index in text.indices {
            switch text[index] {
            case "(": depth += 1
            case ")" where depth == 0: return text[..<index]
            case ")": depth -= 1
            case "," where depth == 0 && endingAtComma: return text[..<index]
            default: break
            }
        }
        return text
    }

    static func unaskedDoctorLines(in source: String) -> [Int] {
        let text = code(source)
        func line(_ index: String.Index) -> Int {
            text[..<index].filter { $0 == "\n" }.count + 1
        }
        var found: [Int] = []
        let call =
            #/dataFolderNotUsedText\(|(checklist\s*[:=]\s*|Checklist\s*)\.build\(|Self\.inputs\(/#
        for match in text.matches(of: call) {
            guard !text[..<match.range.lowerBound].hasSuffix("func ") else { continue }
            let arguments = argument(of: text[match.range.upperBound...], endingAtComma: false)
            if !arguments.contains("doctorAvailable:") {
                found.append(line(match.range.lowerBound))
            }
        }
        let bound = text.contains(#/let doctor = [^\n]*isVisible\(\.audit\)/#)
        for match in text.ranges(of: "doctorAvailable:") {
            let value = argument(of: text[match.upperBound...], endingAtComma: true)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let asked = value.hasPrefix("Bool") || value.contains("isVisible(.audit)")
                || (value == "doctor" && bound) || value == "doctorAvailable"
            if !asked { found.append(line(match.lowerBound)) }
        }
        return found.sorted()
    }

    static func doctorSentenceLines(in source: String) -> [Int] {
        let sentence = #/Config Doctor( row)? says why|\(Config Doctor\)/#
        let pointer = #/\b([Ii]n|[Ss]ee|[Oo]pen|[Oo]n) (the )?Config Doctor/#
        return Array(Set(
            lines(of: code(source), matching: sentence) + lines(of: code(source), matching: pointer)
        )).sorted()
    }

    static func unaskedJumpLines(in source: String) -> [Int] {
        let text = code(source)
        guard !text.contains("tabVisibility("), !text.contains("isVisible(."),
              !text.contains("navigationRefusal(") else { return [] }
        let posted = #/\.navigateToTab\b|ErrorStateView\.open\(|\bnavigate\(to:|\bopen\(\./#
        let remedy = #/\bremedy:(?!\s*(nil\b|Tab\?|remedy\b))/#
        return Array(Set(lines(of: text, matching: posted) + lines(of: text, matching: remedy)))
            .sorted()
    }

    private static func lines(of text: String, matching pattern: some RegexComponent) -> [Int] {
        text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            .filter { $0.element.firstMatch(of: pattern) != nil }
            .map { $0.offset + 1 }
    }

    private func check(
        _ lines: (String) -> [Int], equals listed: [String: Int], under folders: [String]
    ) throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root = app.appendingPathComponent("Sources/JamfReports", isDirectory: true)
        var found: [String: [Int]] = [:]
        var visited = 0
        for folder in folders {
            let files = try XCTUnwrap(FileManager.default.enumerator(
                at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                visited += 1
                let hits = lines(try String(contentsOf: url, encoding: .utf8))
                let name = folder + "/" + url.lastPathComponent
                if !hits.isEmpty { found[name] = hits }
            }
        }
        XCTAssertGreaterThan(visited, 40, "the walk visited too little")
        for file in Set(found.keys).union(listed.keys).sorted() {
            let hits = found[file] ?? []
            let allowed = listed[file, default: 0]
            guard hits.count != allowed else { continue }
            XCTFail("Sources/JamfReports/\(file), lines \(hits): \(hits.count) sites, "
                + "\(allowed) listed. \(Self.fix)")
        }
    }

    func testTheScanSeesEachForm() {
        XCTAssertEqual(Self.unaskedDoctorLines(in: "Text(dataFolderNotUsedText(why))"), [1])
        XCTAssertEqual(Self.unaskedDoctorLines(
            in: "let a = 1\nCard(doctorAvailable: workspace.hasHealthAudit)"), [2])
        XCTAssertEqual(Self.unaskedDoctorLines(
            in: "let doctor = workspace.isSchoolWorkspace\nCard(doctorAvailable: doctor)"), [2])
        XCTAssertEqual(Self.unaskedDoctorLines(in: """
            dataFolderNotUsedText(why, doctorAvailable: workspace.tabVisibility(hiddenRaw: raw)
                .isVisible(.audit))
            static func dataFolderNotUsedText(_ why: Why, doctorAvailable: Bool = true)
            """), [])
        let sentence = #"L("Not read; Config Doctor says why") // Config Doctor"#
        XCTAssertEqual(Self.doctorSentenceLines(in: sentence), [1])
        XCTAssertEqual(Self.unaskedJumpLines(in: "post(name: .navigateToTab)"), [1])
        XCTAssertEqual(Self.unaskedJumpLines(in: "Card(remedy: ok ? nil : .sources)"), [1])
        XCTAssertEqual(Self.unaskedJumpLines(in: "Card(remedy: failure.remedyTab)"), [1])
        XCTAssertEqual(Self.unaskedJumpLines(in: "navigate(to: .audit)"), [1])
        XCTAssertEqual(Self.unaskedJumpLines(in: "var remedy: Tab?\nCard(remedy: nil)"), [])
        XCTAssertEqual(Self.doctorSentenceLines(in: #"Text("Review it in Config Doctor.")"#), [1])
        XCTAssertEqual(Self.unaskedDoctorLines(in: "checklist = .build(connected: ok)"), [1])
        XCTAssertEqual(Self.unaskedDoctorLines(in: "Checklist.build(connected: ok)"), [1])
        XCTAssertEqual(Self.unaskedDoctorLines(in: "Self.inputs(collecting: ok)"), [1])
        XCTAssertEqual(Self.doctorSentenceLines(in: #"Text("Confirm on Config Doctor")"#), [1])
        XCTAssertEqual(Self.unaskedJumpLines(in: "ErrorStateView.open(tab)"), [1])
        XCTAssertEqual(
            Self.unaskedJumpLines(in: "isVisible(.audit)\npost(name: .navigateToTab)"), [])
    }

    func testEveryNamingOfConfigDoctorAsksWhetherItIsShown() throws {
        try check(
            Self.unaskedDoctorLines, equals: Self.unaskedDoctor,
            under: ["Views", "Theme", "App", "Models", "Services"])
        try check(
            Self.doctorSentenceLines, equals: Self.doctorSentences,
            under: ["Views", "Theme", "App", "Models", "Services"])
    }

    func testEveryJumpInAViewAsksWhetherTheTabIsShown() throws {
        try check(Self.unaskedJumpLines, equals: Self.unaskedJumps, under: ["Views", "Theme"])
    }
}
