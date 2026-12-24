import Foundation
import XCTest
@testable import JamfReports

/// A result or failure a screen shows away from the reader's focus is spoken (WCAG 4.1.3): the
/// block that shows it calls `.announces` or passes `announcement:`.
final class ResultAnnouncementScanTests: XCTestCase {

    /// Shown in a block that does not say it itself.
    private static let saidElsewhere = [
        "ConnectionCredentialsSheet.swift error",  // errorBanner says it
        "CSVEAWalkthroughSheet.swift adoptError",  // the sheet's onChange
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
                    || Self.saidElsewhere.contains("\(URL(fileURLWithPath: path).lastPathComponent) \(name)")
                XCTAssertTrue(said, "\(path): \(name) is shown and never announced")
            }
        }
        XCTAssertGreaterThanOrEqual(shown, 30, "the scan no longer finds the result lines")
    }

    /// Warning and failure banners that do not say themselves: the file and a piece of the banner.
    private static let quietBanners = [
        "BackupsView.swift proChoiceSection",  // a question the page asks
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
                    XCTFail("\(file):\(line): a warning banner that VoiceOver is not told of")
                }
            }
        }
        XCTAssertGreaterThanOrEqual(found, 30, "the scan no longer finds the banners")
        XCTAssertEqual(excused, Set(Self.quietBanners), "a quiet banner is gone")
    }

    /// Results and failures that are not an `if let` of an error and not a warning banner.
    func testTheOtherResultLinesAreSaid() throws {
        let expected: [(String, String)] = [
            ("SchedulesView.swift", ".announces(lastRunMessage)"),
            ("OutreachView.swift", "announcing: recipients.confirmation"),
            ("OutreachView.swift", "copyToClipboard(text, announcing: announcing)"),
            ("ConfigView.swift", ".announces(([notice.title] + notice.lines).joined(separator:"),
            ("CollectingLine.swift", ".onChange(of: status.changeKey)"),
            ("CollectingLine.swift", "Announcement(status.announcement).post()"),
            ("ReauthenticateSheet.swift", ".announces(Self.savedButFailed("),
            ("ReauthenticateSheet.swift", "saved: savedThisAttempt,"),
            ("ReauthenticateSheet.swift", "savedThisAttempt = false\n        if isSchool"),
            ("ReauthenticateSheet.swift", "savedThisAttempt = true"),
            ("ReauthenticateSheet.swift", "announcement: saidByPill ? nil : error"),
            ("ReauthenticateSheet.swift", "announced: !saidByPill"),
            ("ConnectionCheckBanner.swift",
             "announcement: announced ? verdict.message(tenantLevel: tenantLevel) : nil"),
            ("DeviceListView.swift", "announcement: index == 0 ? lines.joined"),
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
            ("ReauthenticateSheet.swift", ".announces(L(\"CREDENTIALS SAVED\"))"),
            ("ReauthenticateSheet.swift", ".announces(L(\"CREDENTIALS VERIFIED & SAVED\"))"),
            ("SettingsView.swift", "aiStatusLine(aiSaveMessage).announces(aiSaveMessage)"),
            ("SettingsView.swift", ".announces(msg)"),
            ("PlatformSlotConnectForm.swift", ".announces(text)"),
            ("ExistingCLISetupView.swift", ".announces(existingRootMessage)"),
            ("DevicePageView.swift", ".announces(failure)"),
            ("EnvironmentCard.swift", ".announces(verdict)"),
            ("GenerateSheet.swift", "errorBanner(err).announces(err)"),
            ("OnboardingView.swift", "OnboardingErrorBanner(text: error).announces(error)"),
        ]
        let sources = Dictionary(try Self.sources(), uniquingKeysWith: { first, _ in first })
        for (file, needle) in expected {
            XCTAssertTrue(sources[file]?.contains(needle) == true, "\(file): \(needle)")
        }
    }

    /// Calls outside a result line that a test of the callee alone would not miss.
    func testTheViewsAndActionsCallWhatTheTestsCheck() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        for (file, needle) in [
            ("App/ContentView.swift", "await store.expireToast(toast)"),
            ("Services/SystemActions.swift", "Announcement(announcing).post()"),
            ("Views/SecureSecretField.swift",
             "context.coordinator.sync(holdsSecret: holdsSecret, field: nsView)"),
        ] {
            let text = try String(contentsOf: app.appendingPathComponent(file), encoding: .utf8)
            XCTAssertTrue(text.contains(needle), "\(file): \(needle)")
        }
    }

    func testSavedButFailedSaysBothInOneAnnouncement() {
        func said(saved: Bool, checking: Bool, _ details: [String?]) -> String? {
            ReauthenticateSheet.savedButFailed(saved: saved, checking: checking, details: details)
        }
        XCTAssertEqual(
            said(saved: true, checking: false, ["Token rejected", nil]),
            "SAVED — VALIDATION FAILED, RETRY. Token rejected")
        XCTAssertEqual(
            said(saved: true, checking: false, [nil, nil]), "SAVED — VALIDATION FAILED, RETRY")
        XCTAssertNil(said(saved: false, checking: false, ["jamf-cli exited 1."]))
        XCTAssertNil(said(saved: true, checking: true, []))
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
