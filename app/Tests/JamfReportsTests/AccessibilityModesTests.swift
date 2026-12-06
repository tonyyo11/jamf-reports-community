import XCTest
import SwiftUI
@testable import JamfReports

/// The system accessibility settings the app follows, each through the seam its views read:
/// Differentiate Without Color (`StatusMark`, `Pill`), Increase Contrast (`Pill`'s fill),
/// Reduce Transparency (`GlassSurfaceKind`), Larger Text (`Theme.Fonts`) and the menu
/// shortcuts (`AppShortcut`). SwiftUI's accessibility environment values cannot be set
/// from a test, so each rule is a pure function the view calls and the test drives.
@MainActor
final class AccessibilityModesTests: XCTestCase {

    private let tones: [Pill.Tone] = [.muted, .gold, .teal, .warn, .danger]

    // MARK: - Differentiate Without Color

    func testNoShapeStandsInForColorUnlessTheSettingIsOn() {
        for tone in tones {
            XCTAssertNil(StatusMark.glyph(for: tone, differentiateWithoutColor: false), "\(tone)")
        }
    }

    func testEachStatusToneGetsItsOwnShapeWhenTheSettingIsOn() {
        let glyphs = [Pill.Tone.teal, .warn, .danger].map {
            StatusMark.glyph(for: $0, differentiateWithoutColor: true)
        }
        XCTAssertFalse(glyphs.contains { $0 == nil }, "ok, warning and error need a shape")
        XCTAssertEqual(Set(glyphs.compactMap { $0 }).count, 3, "the three shapes differ")
        XCTAssertNil(StatusMark.glyph(for: .muted, differentiateWithoutColor: true))
        XCTAssertNil(StatusMark.glyph(for: .gold, differentiateWithoutColor: true))
    }

    func testEveryStatusToneHasAWordAndANeutralOneHasNone() {
        XCTAssertEqual(StatusMark.word(for: .teal), "OK")
        XCTAssertEqual(StatusMark.word(for: .warn), "Warning")
        XCTAssertEqual(StatusMark.word(for: .danger), "Error")
        XCTAssertNil(StatusMark.word(for: .muted))
    }

    func testAnInsightBulletSaysItsSeverityNotOnlyShowsIt() {
        let severities = InsightBullet.Severity.allCases
        let words = severities.map { AIInsightCard.statusWord(for: $0) }
        XCTAssertEqual(Set(words).count, severities.count, "one word per severity: \(words)")
        // Warning and critical carry a shape under the setting; info is the neutral case.
        for severity in [InsightBullet.Severity.warning, .critical] {
            let tone = AIInsightCard.statusTone(for: severity)
            XCTAssertNotNil(StatusMark.glyph(for: tone, differentiateWithoutColor: true))
        }
    }

    // MARK: - Increase Contrast

    func testEveryPillFillIsStrongerUnderIncreaseContrast() {
        for tone in tones {
            let standard = Pill.backgroundOpacity(tone: tone, contrast: .standard)
            let increased = Pill.backgroundOpacity(tone: tone, contrast: .increased)
            XCTAssertGreaterThan(increased, standard, "\(tone)")
            XCTAssertLessThanOrEqual(increased, 1)
        }
    }

    // MARK: - Reduce Transparency

    func testReduceTransparencyBeatsNativeGlassOnEveryMacOS() {
        for native in [true, false] {
            XCTAssertEqual(
                GlassSurfaceKind.resolve(reduceTransparency: true, nativeGlassAvailable: native),
                .solid)
        }
        XCTAssertEqual(
            GlassSurfaceKind.resolve(reduceTransparency: false, nativeGlassAvailable: true), .native)
        XCTAssertEqual(
            GlassSurfaceKind.resolve(reduceTransparency: false, nativeGlassAvailable: false),
            .material)
    }

    // MARK: - Larger Text

    func testMonoTextFollowsTheTextStyleClosestToItsSize() {
        let expected: [(CGFloat, Font.TextStyle)] = [
            (10, .caption2), (11, .caption), (12, .callout), (13, .body), (16, .title3),
            (18, .title2), (22, .title), (32, .largeTitle),
        ]
        for (size, style) in expected {
            XCTAssertEqual(Theme.Fonts.monoTextStyle(for: size), style, "\(size) pt")
        }
    }

    // MARK: - Keyboard shortcuts

    func testNoTwoMenuShortcutsShareAKey() {
        let all = AppShortcut.allCases.map(\.shortcut) + AppShortcut.profileSwitchers
        XCTAssertEqual(Set(all).count, all.count, "a shortcut is used twice")
        XCTAssertEqual(AppShortcut.profileSwitchers.count, 9)
    }

    func testEveryShortcutUsesCommandAloneSoItCannotShadowATypedCharacter() {
        for shortcut in AppShortcut.allCases.map(\.shortcut) + AppShortcut.profileSwitchers {
            XCTAssertEqual(shortcut.modifiers, .command)
        }
    }

    func testEachNavigationShortcutPostsItsOwnNotification() {
        let expected: [AppShortcut: Notification.Name] = [
            .cycleSidebar: .cycleSidebar, .previousTab: .navigateToPreviousTab,
            .nextTab: .navigateToNextTab, .refresh: .refreshActiveTab, .find: .focusSearch,
        ]
        for (shortcut, name) in expected {
            var received = 0
            let token = NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: nil) { _ in received += 1 }
            shortcut.post()
            NotificationCenter.default.removeObserver(token)
            XCTAssertEqual(received, 1, "\(shortcut) did not post \(name.rawValue)")
        }
        XCTAssertNil(AppShortcut.demoMode.notification)
    }

    func testTheMenuShortcutsAreTheOnesTheNotesList() {
        XCTAssertEqual(AppShortcut.previousTab.shortcut.key, "[")
        XCTAssertEqual(AppShortcut.nextTab.shortcut.key, "]")
        XCTAssertEqual(AppShortcut.refresh.shortcut.key, "r")
    }
}
