import XCTest
@testable import JamfReports

/// The Timeline's wording (change log step 11): each sentence, both plural forms, the stale rule
/// label, the reversal dates and the 60-line cap.
final class TimelineTextTests: XCTestCase {
    private let key = "udid:a"
    private let source = DeviceSource.jamfProComputer

    private func day(_ d: String, prior: String? = nil, by: WrittenBy = .collect,
                     rule: String? = nil) -> ChangeLogLine {
        .day(DayLine(d: d, s: source, st: prior == nil ? .baseline : .compared, by: by,
                     file: "f", prior: prior, rule: rule))
    }

    private func change(_ d: String, _ fact: ChangeFact, _ a: String, _ b: String,
                        key: String? = nil) -> ChangeLogLine {
        .change(ChangeLine(d: d, s: source, k: key ?? self.key, f: fact, a: a, b: b))
    }

    func testEveryFactHasAWordedChange() {
        XCTAssertEqual(TimelineText.change(.name, a: "Lab-12", b: "Lab-12-old", platform: "macOS"),
                       "Renamed from \"Lab-12\" to \"Lab-12-old\"")
        XCTAssertEqual(TimelineText.change(.os, a: "26.6", b: "26.7", platform: "macOS"),
                       "macOS 26.6 → 26.7")
        XCTAssertEqual(TimelineText.change(.fileVault, a: "on", b: "off", platform: "macOS"),
                       "FileVault turned off")
        XCTAssertEqual(TimelineText.change(.fileVault, a: "off", b: "on", platform: "macOS"),
                       "FileVault turned on")
        XCTAssertEqual(TimelineText.change(.stale, a: "fresh", b: "stale", platform: "macOS"),
                       "Went stale")
        XCTAssertEqual(TimelineText.change(.stale, a: "stale", b: "fresh", platform: "macOS"),
                       "Checking in again")
        XCTAssertEqual(TimelineText.change(.managed, a: "off", b: "on", platform: "iOS"),
                       "Now managed")
        XCTAssertEqual(TimelineText.change(.supervised, a: "on", b: "off", platform: "iOS"),
                       "No longer supervised")
        XCTAssertEqual(TimelineText.change(.sip, a: "on", b: "off", platform: "macOS"),
                       "\(DeviceFact.sip.title) turned off")
        for fact in ChangeFact.allCases {
            XCTAssertFalse(TimelineText.change(fact, a: "a", b: "b", platform: "macOS").isEmpty)
        }
    }

    func testPluralFormsAreWholeSentences() {
        XCTAssertEqual(TimelineText.showAll(1), "Show all 1 change")
        XCTAssertEqual(TimelineText.showAll(84), "Show all 84 changes")
        XCTAssertEqual(TimelineText.rollout(461, source: .jamfProComputer), "one of 461 Macs that day")
        XCTAssertEqual(TimelineText.rollout(25, source: .jamfSchool), "one of 25 devices that day")
        XCTAssertEqual(TimelineText.noCollect(from: "2026-04-02", to: "2026-04-02"),
                       "No collect on \(TimelineText.day("2026-04-02"))")
        XCTAssertTrue(TimelineText.noCollect(from: "2026-04-02", to: "2026-04-04")
            .hasPrefix("No collect from"))
    }

    func testTheRuleLabelShowsOnlyWhenItDiffersAndMobileNamesDaysOnly() throws {
        let today = StaleRule(days: 30)
        let then = StaleRule(days: 14)
        let key = RecordedStaleRule(then).key
        XCTAssertNil(TimelineText.ruleLabel(RecordedStaleRule(today).key, today: today, source: source))
        XCTAssertNil(TimelineText.ruleLabel(nil, today: today, source: source))
        let mac = try XCTUnwrap(TimelineText.ruleLabel(key, today: today, source: .jamfProComputer))
        XCTAssertTrue(mac.hasPrefix("rule then: 14 days since "), mac)
        XCTAssertEqual(TimelineText.ruleLabel(key, today: today, source: .jamfProMobile),
                       "rule then: 14 days")
        XCTAssertEqual(
            TimelineText.ruleLabel(RecordedStaleRule(StaleRule(days: 1)).key, today: today,
                                   source: .jamfSchool), "rule then: 1 day")
    }

    func testTheHeaderSaysHowFarBackTheLogSees() {
        XCTAssertEqual(TimelineText.historyFrom(TimelineResult()),
                       "No history yet. It starts after the next collect.")
        var result = TimelineResult(historyFrom: "2026-11-02")
        XCTAssertEqual(TimelineText.historyFrom(result),
                       "History from \(TimelineText.day("2026-11-02"))")
        result.rebuiltBefore = "2026-12-11"
        XCTAssertTrue(TimelineText.historyFrom(result).contains("rebuilt from kept snapshots"))
        let progress = BuildProgress(done: 12, total: 51)
        XCTAssertTrue(TimelineText.building(progress, scheduled: true)
            .hasPrefix("Building history from kept snapshots: 12 of 51 days done."))
        XCTAssertEqual(TimelineText.building(progress, scheduled: false),
                       "Earlier days appear once this workspace runs on a schedule.")
        XCTAssertEqual(TimelineText.building(progress, scheduled: nil),
                       "Building history from kept snapshots: 12 of 51 days done.",
                       "no claim about a schedule that could not be read")
        XCTAssertEqual(TimelineText.unreadMonth("2026-11").hasPrefix("History for "), true)
    }

    func testEveryNotComparedReasonHasItsOwnSentence() {
        let reasons = ["too_large", "identifiersDiffer", "noCompliance", "legacyLayout",
                       "lightList", "undecodable"]
        let sentences = Set(reasons.map { TimelineText.notCompared(why: $0) })
        XCTAssertEqual(sentences.count, reasons.count)
        XCTAssertEqual(TimelineText.notCompared(why: "read_error"),
                       TimelineText.notCompared(why: "undecodable"))
    }

    func testAReversalIsDatedInTheNoteAndNeverListed() {
        let lines: [ChangeLogLine] = [
            day("2026-12-02"), day("2026-12-03", prior: "2026-12-02"),
            day("2026-12-04", prior: "2026-12-03"),
            change("2026-12-03", .fileVault, "on", "off"),
            change("2026-12-04", .fileVault, "off", "on"),
        ]
        let result = ChangeLogTimeline.timeline(
            lines: lines, key: key, source: source, limit: nil, historyFrom: "2026-12-02",
            keptDays: nil, complete: true)
        XCTAssertEqual(result.reversals[.fileVault], ["2026-12-03"])
        XCTAssertFalse(result.days.flatMap(\.items).contains {
            if case .change(.fileVault, _, _, _, _) = $0 { true } else { false }
        })
        let note = TimelineText.reversalNote(.fileVault, days: ["2026-12-03"])
        XCTAssertTrue(note.contains(DeviceFact.fileVault.title))
        XCTAssertTrue(note.contains(TimelineText.shortDay("2026-12-03")), note)
    }

    func testTheCapStopsAtSixtyChangesAndShowAllNamesTheTotal() {
        var lines: [ChangeLogLine] = []
        var prior: String?
        for index in 1...84 {
            let d = String(format: "2026-%02d-%02d", 1 + (index - 1) / 28, 1 + (index - 1) % 28)
            lines.append(day(d, prior: prior))
            lines.append(change(d, .os, "\(index)", "\(index + 1)"))
            prior = d
        }
        let capped = ChangeLogTimeline.timeline(
            lines: lines, key: key, source: source, limit: TimelineText.lineCap,
            historyFrom: "2026-01-01", keptDays: nil, complete: true)
        XCTAssertEqual(capped.shown, 60)
        XCTAssertEqual(capped.total, 85, "84 changes and the first recorded day")
        XCTAssertEqual(TimelineText.showAll(capped.total), "Show all 85 changes")
        let all = ChangeLogTimeline.timeline(
            lines: lines, key: key, source: source, limit: nil, historyFrom: "2026-01-01",
            keptDays: nil, complete: true)
        XCTAssertEqual(all.shown, 85)
    }

    func testNowDiffersOnlyWhereTheLastLoggedValueIsNotWhatNowReads() {
        var device = FleetDevice(key: key, source: source, platform: .macOS, sourceID: "1",
                                 collected: DemoData.referenceDate)
        device.readings[.fileVault] = .value(FleetDevice.on)
        device.name = "Lab-12"
        let latest: [ChangeFact: String] = [.fileVault: FleetDevice.off, .name: "Lab-12"]
        let notes = TimelineText.nowDiffers(latest, device: device)
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].hasPrefix("\(DeviceFact.fileVault.title) reads on now;"), notes[0])
        XCTAssertTrue(TimelineText.nowDiffers([.fileVault: FleetDevice.on], device: device).isEmpty)
        XCTAssertTrue(TimelineText.nowDiffers([:], device: device).isEmpty,
                      "with no logged change there is nothing to compare")
    }
}
