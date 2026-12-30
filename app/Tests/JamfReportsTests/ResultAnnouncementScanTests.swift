import Foundation
import XCTest
@testable import JamfReports

/// A result or failure a screen shows away from the reader's focus is spoken (WCAG 4.1.3): the
/// block that shows it calls `.announces` or passes `announcement:`.
@MainActor
final class ResultAnnouncementScanTests: XCTestCase {

    private static let rule = "Pass `announcement:` for the result and use the kind that "
        + "matches it; where two can show together, post once."

    /// Shown in a block that does not say it itself.
    private static let saidElsewhere = [
        "ConnectionCredentialsSheet.swift error",  // errorBanner says it
        "CSVEAWalkthroughSheet.swift adoptError",  // the sheet says it
        "ReportsView.swift err",  // the failure toast says it
        "BackupsView.swift line",  // the page says it with the Pro and Protect banners
        "PresentView+Steps.swift saveError",  // beside the block
    ]

    func testEveryShownResultOrErrorIsAnnounced() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        let opening = try NSRegularExpression(pattern: #"if let (\w+)(?: = ([^{\n]*?))? ?\{"#)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: views.path))
        var shown = 0
        for case let path as String in walker where path.hasSuffix(".swift") {
            let text = try String(contentsOf: views.appendingPathComponent(path), encoding: .utf8)
            for match in opening.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let head = try XCTUnwrap(Range(match.range, in: text))
                let header = String(text[head])
                let name = try XCTUnwrap(Range(match.range(at: 1), in: text).map { text[$0] })
                guard header.contains("rror") || header.contains(".line(for:") else { continue }
                let block = Self.block(after: head.upperBound, in: text)
                // What shows nothing only acts on the value.
                guard ["Text(", "Banner", "Note", "Line(", "caption("]
                    .contains(where: block.contains) else { continue }
                shown += 1
                // `PartialReadBanner` announces itself.
                let said = block.contains("announc") || block.contains("artialReadBanner")
                    || Self.saidElsewhere.contains(
                        "\(URL(fileURLWithPath: path).lastPathComponent) \(name)")
                let line = text[..<head.lowerBound].components(separatedBy: "\n").count
                XCTAssertTrue(
                    said, "\(path):\(line): \(name) is shown and never announced. \(Self.rule)")
            }
        }
        XCTAssertGreaterThanOrEqual(shown, 30, "the scan no longer finds the result lines")
    }

    /// Warning and failure banners that do not say themselves: the file and a piece of the banner.
    private static let quietBanners = [
        "BackupsView.swift proChoiceSection",  // a question the page asks
        "BackupsView.swift Text(line)",  // the page says these three together, checked below
        "BackupsView.swift Text(note)",
        "BackupsView.swift Text(protect.protectSummary)",
        "GenerateSheet.swift Text(message)",  // its callers say it, checked below
        "OnboardingView.swift Text(text)",  // its caller says it, checked below
        "OtherCopyBanner.swift Text(warning)",  // where the app is installed: page content
        "OverviewView+Banners.swift clock.badge.exclamationmark",  // page content
    ]

    func testEveryWarningBannerSaysItself() throws {
        var found = 0
        var excused: Set<String> = []
        for (file, text) in try Self.sources() {
            var from = text.startIndex
            while let open = text.range(of: "InlineBanner(", range: from..<text.endIndex) {
                from = open.upperBound
                if text[..<open.lowerBound].hasSuffix("struct ") { continue }
                let banner = Self.call(at: open.upperBound, in: text)
                guard [".warn", ".danger", "tone: tone"]
                    .contains(where: banner.arguments.contains) else { continue }
                found += 1
                if banner.all.contains("announc") { continue }
                let quiet = Self.quietBanners.first { entry in
                    let parts = entry.split(separator: " ", maxSplits: 1).map(String.init)
                    return parts[0] == file && banner.all.contains(parts[1])
                }
                if let quiet { excused.insert(quiet) } else {
                    let line = text[..<open.lowerBound].components(separatedBy: "\n").count
                    XCTFail("\(file):\(line): VoiceOver is not told of this banner. \(Self.rule)")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(found, 30, "the scan no longer finds the banners")
        XCTAssertEqual(excused, Set(Self.quietBanners), "a quiet banner is gone")
    }

    private static let otherLines: [(String, String)] = [
        ("SchedulesView.swift", ".announces(lastRunMessage)"),
        ("OutreachView.swift", "announcing: recipients.confirmation"),
        ("OutreachView.swift", "copyToClipboard(text, announcing: announcing)"),
        ("ConfigView.swift", "joined(separator: \". \"), event: saveAttempts)"),
        ("ConfigView.swift", "saveAttempts += 1"),
        ("CollectingLine.swift", ".onChange(of: status.changeKey)"),
        ("CollectingLine.swift", "Announcement(status.announcement).post()"),
        ("ReauthenticateSheet.swift", "let spoken = Self.savedResult("),
        ("ReauthenticateSheet.swift", ".announces(spoken)"),
        ("ReauthenticateSheet.swift", "let saidByPill = savedThisAttempt\n"),
        ("ReauthenticateSheet.swift", "saved: savedThisAttempt,"),
        ("ReauthenticateSheet.swift", "savedThisAttempt = false\n        if isSchool"),
        ("ReauthenticateSheet.swift", "savedThisAttempt = true"),
        ("ReauthenticateSheet.swift", "announcement: saidByPill ? nil : error"),
        ("ReauthenticateSheet.swift", "announced: !saidByPill"),
        ("ConnectionCheckBanner.swift",
         "announcement: announced ? verdict.message(tenantLevel: tenantLevel) : nil"),
        ("DeviceListView.swift", "announcement: index == 0 ? spoken : nil"),
        ("DeviceListView.swift", "let spoken = (lines + prestage)"),
        ("DeviceListView.swift", "announcement: problemLines.isEmpty ? note : nil"),
        // The note is said only while its own banner is drawn, and never another workspace's.
        ("DeviceListView.swift",
         "!store.devices.isEmpty && computed?.inputs.noPrestageUnavailable == true"),
        ("DeviceListView.swift", "computed = nil\n"),
        ("FleetView+Mobile.swift", "announcement: index == 0 ? counts.unreadable.joined"),
        ("PatchView.swift",
         "announcement: note == notes.first ? PatchView.notesAnnouncement(snapshot)"),
        ("UpdatesView.swift",
         "announcement: note == notes.first ? UpdatesView.notesAnnouncement(snapshot)"),
        ("PatchView.swift", ".announces(Self.emptyAnnouncement(snapshot))"),
        ("OutreachView.swift", ".announced()"),
        ("OutreachView.swift", ".announced(!unread.isEmpty)"),
        ("PresentView.swift", ".announced()"),
        ("UpdatesView.swift", ".announces(announcement)"),
        ("UpdatesView.swift", "announcement: Self.unreadableSummaryAnnouncement(snapshot)"),
        ("SchoolPlatformFields.swift", "announcement: check.message"),
        ("ReauthenticateSheet.swift",
         "[L(\"CREDENTIALS SAVED\"), flow.schoolConfigNote]"),
        ("SettingsView.swift",
         "aiStatusLine(aiSaveMessage).announces(aiSaveMessage, event: aiSaveFailures)"),
        ("SettingsView.swift", "aiStatusLine(line).announces(line, event: aiSaveNote?.id)"),
        ("SettingsView.swift", "aiSaveFailures += 1"),
        ("SettingsView.swift", "workspaceRootChoices += 1\n        do {"),
        ("ConfigView.swift", "saveReport = report\n                saveAttempts += 1"),
        ("ConfigView.swift", "changedOnDisk = true\n                saveAttempts += 1"),
        ("SettingsView.swift", ".announces(msg, event: workspaceRootChoices)"),
        ("SettingsView.swift", "\\(profileName): \\(L(\"CONNECTED\"))"),
        ("SettingsView.swift", "Announcement(updates.statusText).post()"),
        ("SettingsView.swift", ".announces(msg)"),
        ("PlatformSlotConnectForm.swift", ".announces(text)"),
        ("BackupsView.swift", "Announcement(Self.diffAnnouncement("),
        ("BackupsView.swift", "if result.exitCode == 0 {\n                Accessibility"),
        ("BackupsView.swift", "isSyncedStorageSkip($0) ? nil : $0 }"),
        ("BackupsView.swift", "Self.bannerAnnouncement(old: old, new: new)"),
        ("BackupsView.swift", "running: isRunningBackup || isSettlingBackup)"),
        ("BackupsView.swift",
         "isSettlingBackup = true\n            isRunningBackup = false"),
        ("BackupsView.swift",
         "so the banners are said once, with the error.\n            isSettlingBackup = false"),
        ("ReauthenticateSheet.swift",
         "icon: \"checkmark\")\n                .announces(spoken)"),
        ("ReauthenticateSheet.swift",
         "icon: \"exclamationmark\")\n                .announces(spoken)"),
        ("ReauthenticateSheet.swift",
         "passed: flow.connectionValidated,\n            details: [\n"
         + "                flow.lastError,\n                flow.connectionCheck?.message("),
        ("OnboardingView.swift", "connectedAnnouncement(note: note)\n        ).post()"),
        ("CustomizeView.swift", "Announcement(L(\"Saved\")).post()"),
        ("ProductConnectSheetView.swift", "guard flow.protectConnected else { return }"),
        ("CustomizeView.swift", ".announces(err, event: saveError?.id)"),
        ("CustomizeView.swift", ".announces(line, event: saveNote?.id)"),
        ("NotificationsCard.swift", ".announces(line, event: notifySaveNote?.id)"),
        ("SettingsView.swift", ".announces(msg, event: diagnosticBundleMessage?.id)"),
        ("ConfigScoreFactorsCard.swift", ".announces(line, event: saveFailure?.id)"),
        ("ConfigScoreFactorsCard.swift", ".announces(line, event: saveNote?.id)"),
        ("ConfigScoringTab.swift", ".announces(line, event: saveFailure?.id)"),
        ("ConfigScoringTab.swift", ".announces(line, event: saveNote?.id)"),
        ("ProtectProductControl.swift", ".announces(line, event: errorText?.id)"),
        ("ProtectProductControl.swift", ".announces(line, event: note?.id)"),
        ("NotificationsCard.swift", ".announces(line, event: notifyTestResult?.id)"),
        ("NotificationsCard.swift", "profile: edit.profile, onScreen: workspace.profile"),
        ("NotificationsCard.swift", "Announcement(spoken).post()"),
        ("ConnectionRenameSheet.swift", ".announces(saveError, event: failedSaves)"),
        ("ConnectionRenameSheet.swift", "failedSaves += 1"),
        ("EnvironmentCard.swift", "comes back.\n        checks[profile] = nil"),
        ("EnvironmentCard.swift", ".announces(backupNote)"),
        ("DeviceListView+Filters.swift", "exportError = nil\n        Task {"),
        ("GenerateSheet.swift", ".announces(err, event: failedFolderPicks)"),
        ("GenerateSheet.swift", "failedFolderPicks += 1"),
        ("GenerateSheet.swift", ".announces(state.errorMessage == nil ? doneLine : nil)"),
        ("CSVEAWalkthroughSheet.swift", ".announces(adoptError, event: adoptAttempt)"),
        ("CSVEAWalkthroughSheet.swift", ".announces(confirmation, event: adoptAttempt)"),
        ("CSVEAWalkthroughSheet.swift",
         "confirmation = nil\n        adoptAttempt += 1"),
        ("OnboardingView.swift", "announceConnected(flow.protectConfigNote)"),
        ("OnboardingView.swift", "announceConnected(flow.schoolConfigNote)"),
        ("OnboardingView.swift", "exit == 0 ? L(\"Report generated successfully\") : nil"),
        ("ProductConnectSheetView.swift",
         "Self.connectedAnnouncement(note: flow.protectConfigNote)"),
        ("DevicePageView.swift", "Announcement(message).post()"),
        ("SourcesView.swift", "Announcement(Self.doctorAnnouncement(outcome)).post()"),
        ("SourceTimingCard.swift", ".announces(failure)"),
        ("ExistingCLISetupView.swift",
         ".onAppear { AccessibilityNotification.Announcement(spokenCompletion).post() }"),
        ("PeriodReportSheet.swift", ".announces(saved)"),
        ("RunsView.swift", ".announces(explanation.summary)"),
        ("CustomizeView.swift", "if saveNote?.id == noteBefore {"),
        ("ExistingCLISetupView.swift", ".announces(existingRootMessage)"),
        ("DevicePageView.swift", ".announces(failure)"),
        ("EnvironmentCard.swift", ".announces(verdict)"),
        ("GenerateSheet.swift", "errorBanner(err).announces(err)"),
        ("OnboardingView.swift",
         "OnboardingErrorBanner(text: error).announces(error, event: failedSteps)"),
        ("ConfigView.swift",
         "saveReport?.notes.isEmpty == false ? nil : L(\"Saved\"), event: saveAttempts)"),
        ("OnboardingView.swift",
         "Announcement(L(\"CREATED\")).post()"),
        ("OnboardingView.swift",
         "Announcement(L(\"PROFILE REGISTERED\")).post()"),
        ("CompliancePostureView.swift",
         "announcement: spoken\n"),
        ("CompliancePostureView.swift",
         "announcement: resultsNote == nil ? spoken : nil"),
        ("AuditView.swift",
         "also: failedRun)"),
        ("AuditView.swift",
         "announcement: auditNotRead ? nil : failedRun"),
        ("AuditView.swift",
         "announcement: [text, also].compactMap"),
        ("SchedulesView.swift",
         "announcement: spokenWarnings"),
        ("SchedulesView.swift",
         "? spokenWarnings : nil"),
        ("SchedulesView.swift",
         "+ unreadableTimes.map(\\.line)"),
    ]

    /// Results and failures that are not an `if let` of an error and not a warning banner.
    func testTheOtherResultLinesAreSaid() throws {
        let sources = Dictionary(try Self.sources(), uniquingKeysWith: { first, _ in first })
        for (file, needle) in Self.otherLines {
            XCTAssertTrue(
                sources[file]?.contains(needle) == true,
                "\(file): `\(needle)` is gone. \(Self.rule)")
        }
    }

    /// Calls outside a result line that a test of the callee alone would not miss.
    func testTheViewsAndActionsCallWhatTheTestsCheck() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        for (file, needle) in [
            ("App/ContentView.swift", "await store.expireToast(toast)"),
            // The event has to be part of what is watched, or a repeat is silent again.
            ("Theme/StaleDataBanner.swift",
             "onChange(of: Spoken(text: text, event: event), initial: true)"),
            ("Theme/StaleDataBanner.swift", "Announcement(text).post()"),
            ("Services/SystemActions.swift", "Announcement(announcing).post()"),
            ("Views/SecureSecretField.swift",
             "context.coordinator.sync(holdsSecret: holdsSecret, field: nsView)"),
        ] {
            let text = try String(contentsOf: app.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains(needle), "\(file): \(needle)")
        }
    }

    /// Each of the three refused steps counts, so none of them goes silent the second time.
    func testEveryRefusedOnboardingStepCounts() throws {
        let view = try XCTUnwrap(try Self.sources().first { $0.file == "OnboardingView.swift" })
        XCTAssertEqual(view.text.components(separatedBy: "failedSteps += 1").count - 1, 3)
    }

    func testTheBackupBannersAreSaidAsOneLine() {
        typealias Banners = BackupsView.Banners
        func said(_ old: Banners, _ new: Banners) -> String? {
            BackupsView.bannerAnnouncement(old: old, new: new)
        }
        let quiet = Banners(notes: "")
        let noted = Banners(notes: "Note.")
        let failed = Banners(errorID: UUID(), error: "Failed.", notes: "Note.")
        XCTAssertEqual(said(noted, noted), "Note.", "on appearing")
        XCTAssertNil(said(quiet, quiet))
        XCTAssertEqual(said(noted, failed), "Failed. Note.")
        XCTAssertNil(said(failed, noted), "a cleared error is not news")
        var again = failed
        again.errorID = UUID()
        XCTAssertEqual(said(failed, again), "Failed. Note.", "the same words, a new attempt")
        var running = noted
        running.running = true
        XCTAssertNil(said(failed, running))
        XCTAssertEqual(said(running, noted), "Note.", "a run that ends with the same notes")
        XCTAssertNil(said(running, quiet))

        // No notes: a run that ends with them says the line whatever the error did.
        let alone = Banners(errorID: UUID(), error: "Failed.", notes: "")
        var ran = alone
        ran.running = true
        XCTAssertEqual(said(ran, alone), "Failed.", "an error raised during a run")
        var hidden = failed
        hidden.error = nil
        XCTAssertEqual(said(hidden, failed), "Failed. Note.", "an error that shows again")
        XCTAssertNil(said(failed, hidden))

        let incomplete = BackupProductResult(state: .failed)
        XCTAssertEqual(
            BackupsView.problemNotes(proNote: "B.", protect: incomplete),
            "B. \(incomplete.protectSummary)")
        XCTAssertEqual(
            BackupsView.problemNotes(proNote: nil, protect: BackupProductResult(state: .ok)), "")
    }

    /// A switch of profile writes the edit left behind with the next profile on screen.
    func testARefusalForAnotherProfileNamesIt() {
        func said(onScreen: String) -> String {
            NotificationsCard.spokenRefusal("no.", profile: "a", onScreen: onScreen)
        }
        XCTAssertEqual(said(onScreen: "a"), "Couldn't save notification settings: no.")
        XCTAssertEqual(said(onScreen: "b"), "Couldn't save notification settings for a: no.")
    }

    func testTheDiffOutcomeThatIsSaid() {
        func said(_ parseFailed: Bool, _ noDifferences: Bool) -> String {
            BackupsView.diffAnnouncement(
                parseFailed: parseFailed, noDifferences: noDifferences, headline: "3 changes")
        }
        XCTAssertTrue(said(true, true).hasPrefix("Could not read this"))
        XCTAssertEqual(said(false, true), "No differences between these backups.")
        XCTAssertEqual(said(false, false), "3 changes")
    }

    func testAFinishedSetupSaysEachSelectedFailure() {
        XCTAssertEqual(
            ExistingCLISetupView.completionAnnouncement(
                "Done", names: ["a", "b"],
                statuses: ["a": .failed("refused"), "c": .failed("not selected")]),
            "Done. a: refused")
    }

    func testASavedAttemptIsSaidInOneAnnouncement() {
        func said(saved: Bool, checking: Bool, passed: Bool, _ details: [String?]) -> String? {
            ReauthenticateSheet.savedResult(
                saved: saved, checking: checking, passed: passed, details: details)
        }
        XCTAssertEqual(
            said(saved: true, checking: false, passed: false, ["Token rejected", nil]),
            "SAVED — VALIDATION FAILED, RETRY. Token rejected")
        XCTAssertEqual(
            said(saved: true, checking: false, passed: true, [nil, "Connected"]),
            "CREDENTIALS VERIFIED & SAVED. Connected")
        XCTAssertNil(said(saved: false, checking: false, passed: false, ["jamf-cli exited 1."]))
        XCTAssertNil(said(saved: true, checking: true, passed: false, []))
    }

    /// Two saves that end with the same words are two results, so the second is spoken.
    func testTwoNotesWithTheSameWordsAreDifferentResults() {
        let first = ProfileSaveNote(profile: "p", line: "could not")
        XCTAssertNotEqual(first.id, ProfileSaveNote(profile: "p", line: "could not").id)
    }

    func testTheSpokenConnectionLines() {
        XCTAssertEqual(ProductConnectSheetView.connectedAnnouncement(note: nil), "CONNECTED")
        XCTAssertEqual(
            ProductConnectSheetView.connectedAnnouncement(note: "Not recorded."),
            "CONNECTED. Not recorded.")
        XCTAssertEqual(SourcesView.doctorAnnouncement(.failed(reason: "Refused")), "Refused")
        let report = CLIDoctorReport()
        XCTAssertEqual(
            SourcesView.doctorAnnouncement(.report(report)),
            SourcesView.healthPill(report.health).label)
        XCTAssertFalse(SourcesView.doctorAnnouncement(.report(report)).isEmpty)
        XCTAssertTrue(
            SourcesView.doctorAnnouncement(.notInstalled).hasPrefix("jamf-cli is not installed"))
    }

    /// Two banners that post in one state cut each other off. So at most one banner in a file
    /// always speaks, and none that is drawn in a loop.
    func testNoBannersPostOverEachOther() throws {
        for (file, text) in try Self.sources() {
            for line in Self.bannersPostingOver(text) {
                XCTFail("\(file):\(line): this banner can post beside another. \(Self.rule)")
            }
        }
    }

    func testTheBannerScanSeesBannersPostingOver() {
        let loud = "InlineBanner(announcement: note) { Text(note) }\n"
        let quiet = "InlineBanner(announcement: first ? note : nil) { Text(note) }\n"
        XCTAssertEqual(Self.bannersPostingOver(loud + quiet), [])
        XCTAssertEqual(Self.bannersPostingOver(loud + loud), [2])
        XCTAssertEqual(Self.bannersPostingOver("ForEach(rows) { row in\n" + loud + "}"), [2])
        XCTAssertEqual(Self.bannersPostingOver("ForEach(rows) { row in\n" + quiet + "}"), [])
    }

    /// The lines of banners that can post beside another: each banner after the first whose
    /// `announcement:` has no `nil` branch, and each such banner inside a `ForEach`.
    private static func bannersPostingOver(_ text: String) -> [Int] {
        let loops = opens(of: "ForEach(", in: text).map { start in
            (start: start, length: call(at: start, in: text).all.count)
        }
        var speaking = 0
        return opens(of: "InlineBanner(", in: text).compactMap { start in
            guard alwaysSpeaks(call(at: start, in: text).arguments) else { return nil }
            speaking += 1
            let looped = loops.contains {
                $0.start < start && text.distance(from: $0.start, to: start) < $0.length
            }
            guard speaking > 1 || looped else { return nil }
            return text[..<start].components(separatedBy: "\n").count
        }
    }

    /// Whether a call passes `announcement:` with no `nil` branch.
    private static func alwaysSpeaks(_ arguments: String) -> Bool {
        guard let label = arguments.range(of: "announcement:") else { return false }
        var depth = 0
        let value = arguments[label.upperBound...].prefix { character in
            if "([{".contains(character) { depth += 1 }
            if ")]}".contains(character) { depth -= 1 }
            return depth > 0 || character != ","
        }
        return value.range(of: #"(^|[?:])\s*nil\b"#, options: .regularExpression) == nil
    }

    /// The index just inside the parenthesis of each call of `name`, which ends in "(".
    private static func opens(of name: String, in text: String) -> [String.Index] {
        var found: [String.Index] = []
        var from = text.startIndex
        while let open = text.range(of: name, range: from..<text.endIndex) {
            from = open.upperBound
            if !text[..<open.lowerBound].hasSuffix("struct ") { found.append(open.upperBound) }
        }
        return found
    }

    private static func sources() throws -> [(file: String, text: String)] {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: views.path))
        return try walker.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.map {
            (URL(fileURLWithPath: $0).lastPathComponent,
             try String(contentsOf: views.appendingPathComponent($0), encoding: .utf8))
        }
    }

    /// A banner call from just inside its parenthesis: its arguments, and those with the content
    /// closure and the modifiers that follow.
    private static func call(
        at start: String.Index, in text: String
    ) -> (arguments: String, all: String) {
        var index = start
        var depth = 1
        while index < text.endIndex, depth > 0 {
            if text[index] == "(" { depth += 1 }
            if text[index] == ")" { depth -= 1 }
            index = text.index(after: index)
        }
        let arguments = String(text[start..<index])
        if let brace = text[index...].firstIndex(where: { !$0.isWhitespace }), text[brace] == "{" {
            let content = block(after: text.index(after: brace), in: text)
            index = text.index(brace, offsetBy: content.count + 1)
        }
        // The lines after it that begin with a dot.
        let rest = text[index...].components(separatedBy: "\n")
        let modifiers = rest.dropFirst().prefix {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix(".")
        }
        return (arguments, String(text[start..<index]) + ([rest[0]] + modifiers).joined())
    }

    /// The text up to the brace that closes the one before `start`.
    private static func block(after start: String.Index, in text: String) -> String {
        var depth = 1
        var index = start
        while index < text.endIndex, depth > 0 {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" { depth -= 1 }
            index = text.index(after: index)
        }
        return String(text[start..<index])
    }
}
