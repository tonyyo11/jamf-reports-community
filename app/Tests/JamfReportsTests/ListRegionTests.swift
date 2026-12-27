import XCTest
@testable import JamfReports

/// A list inside a sentence is joined by the language's rules: its separator, its last "or" or
/// "and". English keeps the text a report prints too.
final class ListRegionTests: XCTestCase {
    private let items = ["check-in", "inventory update", "contact"]

    func testEnglishKeepsItsHandBuiltList() {
        let en = Locale(identifier: "en")
        XCTAssertEqual(StaleRule.orList(items, locale: en),
                       "check-in, inventory update or contact")
        XCTAssertEqual(StaleRule.andList(items, locale: en),
                       "check-in, inventory update and contact")
        XCTAssertEqual(StaleRule.orList(["a", "b"], locale: en), "a or b")
        XCTAssertEqual(StaleRule.orList(["a"], locale: en), "a")
        XCTAssertEqual(StaleRule.orList([], locale: en), "")
    }

    /// A scheduled or command-line run never switches to the app's language, so its lists follow
    /// the English table it reads, whatever language the bundle would pick.
    func testTheLanguageLocaleFollowsTheTableInUse() {
        let english = Localization.languageLocale(table: Localization.englishTable, preferred: "fr")
        XCTAssertEqual(english.identifier, "en")
        let app = Localization.languageLocale(table: "Localizable", preferred: "fr")
        XCTAssertEqual(app.identifier, "fr")
    }

    /// A list that "+2 more" or a dash follows takes the catalog's separator, so it follows the
    /// language of the sentence around it and never adds an "and".
    func testANarrowListTakesTheCatalogsSeparator() {
        XCTAssertEqual(Localization.joinedNarrow(["a", "b", "c"]), "a, b, c")
        XCTAssertEqual(Localization.joinedNarrow([]), "")
        Localization.$isPseudo.withValue(true) {
            XCTAssertEqual(Localization.joinedNarrow(["a", "b"]), "a\u{27E6}, \u{27E7}b")
        }
    }

    func testTheSeparatorIsAPlainOneInEveryLanguage() throws {
        let entry = try XCTUnwrap(LocalizationCatalogTests.translatable.first { $0.key == ", " })
        for language in LocalizationCatalogTests.languages {
            XCTAssertEqual(entry.units[language]?.map(\.value),
                           [language == "ja" ? "、" : ", "], language)
        }
    }

    func testTheReviewedScreenListsUseTheLanguagesSeparator() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        for file in ["Views/GenerateSheet.swift", "Views/ConfigScoringTab.swift",
                     "Theme/GlobalHealthBanner.swift", "Services/TrendStore.swift"] {
            let text = try String(
                contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            XCTAssertFalse(text.contains(#"joined(separator: ", ")"#), file)
            XCTAssertFalse(text.contains(".list(type: .and, width: .narrow"), file)
        }
        // These two English outputs read the same either way, so the source says it.
        let audit = try String(
            contentsOf: sources.appendingPathComponent("Views/AuditView.swift"), encoding: .utf8)
        XCTAssertTrue(audit.contains("joinedNarrow(plan.released"))
        let localization = try String(
            contentsOf: sources.appendingPathComponent("Services/Localization.swift"),
            encoding: .utf8)
        XCTAssertTrue(localization.contains("languageLocale(table: activeTable,"))
    }

    func testOtherLanguagesUseTheirOwnSeparatorAndLastWord() {
        XCTAssertEqual(StaleRule.orList(items, locale: Locale(identifier: "de")),
                       "check-in, inventory update oder contact")
        XCTAssertEqual(StaleRule.andList(items, locale: Locale(identifier: "de")),
                       "check-in, inventory update und contact")
        // Japanese punctuation around the last word differs between macOS releases.
        let japanese = StaleRule.orList(items, locale: Locale(identifier: "ja"))
        XCTAssertTrue(japanese.hasPrefix("check-in、inventory update"), japanese)
        XCTAssertTrue(japanese.contains("または"), japanese)
        XCTAssertEqual(StaleRule.orList(items, locale: Locale(identifier: "fr")),
                       "check-in, inventory update ou contact")
    }

    func testJoinedFollowsTheGivenLocale() {
        XCTAssertEqual(Localization.joined(items, locale: Locale(identifier: "en")),
                       "check-in, inventory update, and contact")
        XCTAssertEqual(Localization.joined(items, locale: Locale(identifier: "ja")),
                       "check-in、inventory update、contact")
        XCTAssertEqual(Localization.joinedOr(items, locale: Locale(identifier: "es")),
                       "check-in, inventory update o contact")
    }

    /// A report prints `basisPhrase`; it must not follow the app's language or the Mac's region.
    func testTheReportsStaleBasisStaysEnglish() {
        let rule = StaleRule(days: 30, basis: [.checkIn, .inventory, .contact])
        XCTAssertEqual(Localization.english { rule.basisPhrase },
                       "check-in, inventory update or contact")
    }
}
