import XCTest
@testable import JamfReports

/// A cadence on screen is a sentence in the app's language with the time in the Mac's region;
/// the stored cadence string the launch-agent writer parses stays byte for byte as it was.
@MainActor
final class ScheduleCadenceTextTests: XCTestCase {

    private func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    private func form(
        _ type: ScheduleFormState.CadenceType, weekday: Int = 1, monthDay: Int = 1,
        hour: Int = 14, minute: Int = 5
    ) -> ScheduleFormState {
        var form = ScheduleFormState(defaultProfile: "p")
        form.name = "n"
        form.cadenceType = type
        form.weekday = weekday
        form.monthDay = monthDay
        form.scheduledTime = Calendar.current.date(
            from: DateComponents(hour: hour, minute: minute)) ?? Date()
        return form
    }

    func testTheTimeFollowsTheRegion() {
        func shown(_ id: String) -> String {
            plain(ScheduleCadenceText.time(hour: 14, minute: 5, locale: Locale(identifier: id)))
        }
        XCTAssertEqual(shown("en_GB"), "14:05")
        XCTAssertEqual(shown("en_US"), "2:05 PM")
        XCTAssertEqual(shown("de_DE"), "14:05")
    }

    func testEveryCadenceIsOneSentenceWithTheRegionsTime() {
        let gb = Locale(identifier: "en_GB"), us = Locale(identifier: "en_US")
        XCTAssertEqual(ScheduleCadenceText.shown("Daily 14:05", locale: gb), "Daily at 14:05")
        XCTAssertEqual(plain(ScheduleCadenceText.shown("Daily 14:05", locale: us)), "Daily at 2:05 PM")
        XCTAssertEqual(ScheduleCadenceText.shown("Weekdays 06:00", locale: gb), "Every weekday at 6:00")
        XCTAssertEqual(ScheduleCadenceText.shown("Mon 14:05", locale: gb), "Every Monday at 14:05")
        XCTAssertEqual(ScheduleCadenceText.shown("Sun 06:00", locale: gb), "Every Sunday at 6:00")
        XCTAssertEqual(
            ScheduleCadenceText.shown("Day 5 14:05", locale: gb), "Day 5 of each month at 14:05")
        XCTAssertEqual(
            ScheduleCadenceText.shown("1st 06:00", locale: gb), "Day 1 of each month at 6:00",
            "no ordinal suffix is built in code")
        XCTAssertEqual(
            ScheduleCadenceText.shown("21th 06:00", locale: gb), "Day 21 of each month at 6:00")
    }

    /// The screen shows the sentence, so a search for a word in it finds the row; the stored
    /// text still matches, and accents and case do not count.
    func testSearchReadsTheStoredAndTheShownCadence() {
        var state = form(.weekly, weekday: 1)
        state.name = "Relevé hebdo"
        state.mode = .jamfCLIFull
        let schedule = state.toSchedule()
        for query in ["monday", "Mon 14", "releve", "workbook", schedule.mode.rawValue.uppercased()] {
            XCTAssertTrue(SchedulesView.matches(schedule, query), query)
        }
        XCTAssertFalse(SchedulesView.matches(schedule, "tuesday"))
    }

    func testSearchAndTheNextUpLineNameTheWorkspaceAndTheShownCadence() throws {
        var state = form(.weekly, weekday: 1)
        state.profile = "fleet-east"
        let schedule = state.toSchedule()
        XCTAssertTrue(SchedulesView.matches(schedule, "fleet-east"))
        let line = String(SchedulesView.nextUpLine(schedule).characters)
        XCTAssertTrue(line.hasPrefix(ScheduleCadenceText.shown(schedule.schedule)), line)
        XCTAssertTrue(line.hasSuffix("fleet-east"), line)
        let view = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/SchedulesView.swift"),
            encoding: .utf8)
        XCTAssertTrue(view.contains("Text(ScheduleCadenceText.shown(s.schedule))"),
                      "the table cell shows the sentence, not the stored text")
    }

    func testTheWeekdayFollowsTheAppsLanguage() {
        let shown = ScheduleCadenceText.shown(
            "Mon 14:05", locale: Locale(identifier: "en_GB"), language: Locale(identifier: "de"))
        XCTAssertEqual(shown, "Every Montag at 14:05")
    }

    /// A cadence the writer cannot read is shown as it was written, not dropped or invented.
    func testAnUnreadableCadenceIsShownAsItWas() {
        // The scheduler cannot run "5× weekly …" either, so it must not read like one that runs.
        for text in ["manual", "Disabled", "", "Fortnightly 06:00", "Daily 25:00",
                     "5× weekly · Mon 08:00", "2× weekly · Day 1 06:00"] {
            XCTAssertEqual(ScheduleCadenceText.shown(text), text)
        }
    }

    /// The preview reads the string the form will store, so what it says is what runs.
    func testThePreviewSaysWhatTheFormStores() {
        let gb = Locale(identifier: "en_GB")
        let days = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        for weekday in 0..<7 {
            let stored = form(.weekly, weekday: weekday).scheduleString
            XCTAssertEqual(
                ScheduleCadenceText.shown(stored, locale: gb), "Every \(days[weekday]) at 14:05")
        }
        for day in 1...28 {
            let stored = form(.monthly, monthDay: day).scheduleString
            XCTAssertEqual(
                ScheduleCadenceText.shown(stored, locale: gb), "Day \(day) of each month at 14:05")
        }
        XCTAssertEqual(
            ScheduleCadenceText.shown(form(.daily).scheduleString, locale: gb), "Daily at 14:05")
        XCTAssertEqual(
            ScheduleCadenceText.shown(form(.weekdays).scheduleString, locale: gb),
            "Every weekday at 14:05")
    }

    func testThePreviewLineIsTheSentence() {
        XCTAssertEqual(
            form(.daily).cadencePreview(locale: Locale(identifier: "en_GB")),
            "Cadence preview: Daily at 14:05")
    }

    /// The stored cadence is the launch-agent writer's input and the CLI's output: pinned.
    func testTheStoredCadenceIsByteForByteWhatItWas() {
        XCTAssertEqual(form(.daily).toSchedule().schedule, "Daily 14:05")
        XCTAssertEqual(form(.weekdays).toSchedule().schedule, "Weekdays 14:05")
        XCTAssertEqual(form(.weekly, weekday: 0).toSchedule().schedule, "Sun 14:05")
        XCTAssertEqual(form(.weekly, weekday: 6).toSchedule().schedule, "Sat 14:05")
        XCTAssertEqual(form(.monthly, monthDay: 1).toSchedule().schedule, "1st 14:05")
        XCTAssertEqual(form(.monthly, monthDay: 2).toSchedule().schedule, "2nd 14:05")
        XCTAssertEqual(form(.monthly, monthDay: 3).toSchedule().schedule, "3rd 14:05")
        XCTAssertEqual(form(.monthly, monthDay: 11).toSchedule().schedule, "11th 14:05")
        XCTAssertEqual(form(.monthly, monthDay: 21).toSchedule().schedule, "21th 14:05")
        XCTAssertEqual(form(.daily, hour: 6, minute: 0).toSchedule().schedule, "Daily 06:00")
    }

    func testTheCountdownFollowsTheLanguage() {
        let span = 2 * 86_400 + 3 * 3_600 + 5 * 60 + 40
        XCTAssertEqual(ScheduleCadenceText.remaining(seconds: span, locale: Locale(identifier: "en")), "2d 3h 5m")
        XCTAssertEqual(ScheduleCadenceText.remaining(seconds: span, locale: Locale(identifier: "de")), "2d 3h 5min")
        XCTAssertEqual(ScheduleCadenceText.remaining(seconds: span, locale: Locale(identifier: "ja")), "2日3時間5分")
        XCTAssertEqual(ScheduleCadenceText.remaining(seconds: 3 * 3_600 + 5 * 60, locale: Locale(identifier: "en")), "3h 5m")
        XCTAssertEqual(ScheduleCadenceText.remaining(seconds: 59, locale: Locale(identifier: "en")), "0m")
    }
}
