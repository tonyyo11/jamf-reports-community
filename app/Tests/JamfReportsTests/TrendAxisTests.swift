import XCTest
@testable import JamfReports

/// The Trends X axis: one label per tick, and no two ticks with the same label.
final class TrendAxisTests: XCTestCase {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// The format pinned to English and UTC so the labels do not follow the machine running
    /// the test.
    private func pinned(_ format: Date.FormatStyle) -> Date.FormatStyle {
        var pinned = format
        pinned.locale = Locale(identifier: "en_US")
        pinned.calendar = calendar
        pinned.timeZone = calendar.timeZone
        return pinned
    }

    /// The labels a month-stepped axis draws over the `weeks` ending at `end`: a tick on the
    /// first of every `count`th month inside the window.
    private func monthLabels(range: TrendRange, weeks: Int, endingOn end: Date) -> [String] {
        guard let step = TrendAxis.step(for: range), step.component == .month,
              let format = TrendAxis.dateFormat(for: range) else { return [] }
        let start = calendar.date(byAdding: .day, value: -7 * weeks, to: end)!
        var tick = calendar.date(
            from: calendar.dateComponents([.year, .month], from: start))!
        if tick < start { tick = calendar.date(byAdding: .month, value: 1, to: tick)! }
        let styled = pinned(format)
        var labels: [String] = []
        while tick <= end {
            labels.append(tick.formatted(styled))
            tick = calendar.date(byAdding: .month, value: step.count, to: tick)!
        }
        return labels
    }

    func testTheLongRangesStepByMonthAndTheShortOnesByDay() {
        XCTAssertEqual(TrendAxis.step(for: .w4)?.component, .day)
        XCTAssertEqual(TrendAxis.step(for: .w4)?.count, 7)
        XCTAssertEqual(TrendAxis.step(for: .w12)?.component, .day)
        XCTAssertEqual(TrendAxis.step(for: .w12)?.count, 14)
        XCTAssertEqual(TrendAxis.step(for: .w26)?.component, .month)
        XCTAssertEqual(TrendAxis.step(for: .w26)?.count, 1)
        XCTAssertEqual(TrendAxis.step(for: .w52)?.component, .month)
        XCTAssertEqual(TrendAxis.step(for: .w52)?.count, 2)
    }

    /// All leaves both to Charts: a fixed year-only label printed "2026" at every tick.
    func testAllLeavesTheStepAndTheLabelToCharts() {
        XCTAssertNil(TrendAxis.step(for: .all))
        XCTAssertNil(TrendAxis.dateFormat(for: .all))
    }

    /// The W26 axis of a field screenshot: 28-day steps from the window's start put
    /// two ticks in June.
    func testW26OverFiveMonthsLabelsEachMonthOnce() {
        XCTAssertEqual(
            monthLabels(range: .w26, weeks: 26, endingOn: date(2026, 10, 5)),
            ["May 2026", "Jun 2026", "Jul 2026", "Aug 2026", "Sep 2026", "Oct 2026"])
    }

    /// "Jun 26" reads as the 26th of June.
    func testMonthLabelsNameTheYearInFull() throws {
        for range in [TrendRange.w26, .w52] {
            let format = try XCTUnwrap(TrendAxis.dateFormat(for: range))
            XCTAssertEqual(date(2026, 6, 1).formatted(pinned(format)), "Jun 2026", "\(range)")
        }
    }

    func testNoTwoTicksShareALabelWhateverDayTheWindowEnds() {
        for (range, weeks) in [(TrendRange.w26, 26), (.w52, 52)] {
            for offset in 0..<420 {
                let end = calendar.date(byAdding: .day, value: offset, to: date(2025, 9, 1))!
                let labels = monthLabels(range: range, weeks: weeks, endingOn: end)
                XCTAssertEqual(Set(labels).count, labels.count, "\(range) ending \(end)")
                XCTAssertTrue((3...13).contains(labels.count), "\(range) ending \(end)")
            }
        }
    }

    func testDayLabelsNameTheMonthAndDay() throws {
        let format = try XCTUnwrap(TrendAxis.dateFormat(for: .w12))
        XCTAssertEqual(date(2026, 4, 1).formatted(pinned(format)), "Apr 1")
    }

    /// W26 ending a few days into December: the Dec 1 label would be centred past the plot's
    /// end and cut ("Dec 20…"), so it is left out; the months before it stay.
    func testATickTooCloseToTheEndIsDropped() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        func day(_ m: Int, _ d: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: m, day: d)) ?? .distantPast
        }
        let ticks = TrendAxis.ticks(
            in: day(6, 14)...day(12, 4), step: (.month, 1), calendar: calendar)
        XCTAssertEqual(ticks, [day(7, 1), day(8, 1), day(9, 1), day(10, 1), day(11, 1)])
        // Mid-month end: Dec 1 is far enough from the end to keep.
        XCTAssertEqual(TrendAxis.ticks(
            in: day(6, 14)...day(12, 20), step: (.month, 1), calendar: calendar).last, day(12, 1))
        // A day step starts on the first whole day.
        let weekly = TrendAxis.ticks(in: day(11, 15)...day(12, 13), step: (.day, 7),
                                     calendar: calendar)
        XCTAssertEqual(weekly.first, day(11, 22))
    }

    // MARK: labelledTicks

    private func labelled(_ range: TrendRange, _ from: Date, _ to: Date) -> [Date] {
        let domain = from...to
        let style = TrendAxis.labelStyle(for: range, in: domain)
        return TrendAxis.labelledTicks(
            in: domain, step: style.step, format: pinned(style.format), calendar: calendar)
    }

    private func names(_ dates: [Date], _ range: TrendRange, _ from: Date, _ to: Date) -> [String] {
        let format = pinned(TrendAxis.labelStyle(for: range, in: from...to).format)
        return dates.map { $0.formatted(format) }
    }

    /// The owner's screenshot: Mar 28 to Apr 25 labelled only Apr 4, 11 and 18.
    func testW4LabelsBothEndsAndTheInteriorWeeks() {
        let (a, b) = (date(2026, 3, 28), date(2026, 4, 25))
        let ticks = labelled(.w4, a, b)
        XCTAssertEqual(names(ticks, .w4, a, b), ["Mar 28", "Apr 4", "Apr 11", "Apr 18", "Apr 25"])
    }

    func testW12KeepsTheEndsAndDropsAnInteriorTickBesideAnEnd() {
        let (a, b) = (date(2026, 1, 25), date(2026, 4, 19))
        let ticks = labelled(.w12, a, b)
        XCTAssertEqual(ticks.first, a)
        XCTAssertEqual(ticks.last, b)
        // Apr 12 is 7 days (8%) from the end: it would run into "Apr 19".
        XCTAssertFalse(ticks.contains(date(2026, 4, 12)))
        XCTAssertEqual(Set(ticks).count, ticks.count)
    }

    func testW52LabelsEachEndAndNeverTwoDatesOnOneDay() {
        let (a, b) = (date(2025, 12, 5), date(2026, 12, 4))
        let ticks = labelled(.w52, a, b)
        XCTAssertEqual(ticks.first, a)
        XCTAssertEqual(ticks.last, b)
        // Two-month steps from Jan 1: Jan is 27 days (7%) from the start and Nov 1 is 33 days
        // (9%) from the end, so both would run into an end label and are left out.
        XCTAssertEqual(names(ticks, .w52, a, b),
                       ["Dec 2025", "Mar 2026", "May 2026", "Jul 2026", "Sep 2026", "Dec 2026"])
    }

    /// `.all` picks its own step from the span, so it labels the ends too.
    func testAllLabelsBothEndsWithAStepFromTheSpan() {
        let long = (a: date(2025, 3, 3), b: date(2026, 12, 4))
        let ticks = labelled(.all, long.a, long.b)
        XCTAssertEqual(ticks.first, long.a)
        XCTAssertEqual(ticks.last, long.b)
        XCTAssertTrue((4...8).contains(ticks.count), "\(ticks.count)")
        XCTAssertEqual(TrendAxis.labelStyle(for: .all, in: long.a...long.b).step.component, .month)
        let short = (a: date(2026, 11, 1), b: date(2026, 12, 4))
        XCTAssertEqual(TrendAxis.labelStyle(for: .all, in: short.a...short.b).step.component, .day)
        XCTAssertEqual(labelled(.all, short.a, short.b).first, short.a)
    }

    /// CodeRabbit on the 570 stack: 15% of a 26-week domain is 27 days, so Oct 1 is far enough
    /// from Oct 31 to be kept and then prints "Oct 2026" beside the end's own "Oct 2026".
    func testW26EndingOnAMonthsLastDayDoesNotLabelThatMonthTwice() {
        let (a, b) = (date(2026, 5, 2), date(2026, 10, 31))
        let ticks = labelled(.w26, a, b)
        let labels = names(ticks, .w26, a, b)
        XCTAssertEqual(labels,
                       ["May 2026", "Jun 2026", "Jul 2026", "Aug 2026", "Sep 2026", "Oct 2026"])
        XCTAssertEqual(Set(labels).count, labels.count)
        XCTAssertFalse(ticks.contains(date(2026, 10, 1)))
    }

    /// `.all` over about five months steps by month with the same 15% clearance.
    func testAllOverAboutFiveMonthsEndingOnAMonthsLastDayDoesNotLabelThatMonthTwice() {
        let (a, b) = (date(2026, 6, 3), date(2026, 10, 31))
        XCTAssertEqual(TrendAxis.labelStyle(for: .all, in: a...b).step.component, .month)
        let labels = names(labelled(.all, a, b), .all, a, b)
        XCTAssertEqual(Set(labels).count, labels.count, "\(labels)")
        XCTAssertEqual(labels.last, "Oct 2026")
    }

    /// A domain that starts on a month's last day cannot repeat its start's month either: May 1
    /// is a day from the start, so the clearance drops it, and no interior step can name the
    /// start's own month. The list is exact, so an empty result or a stray "May 2026" fails.
    /// (The end-label rule is pinned by the Oct 31 test above; a start cannot reach it.)
    func testW26StartingOnAMonthsLastDayDoesNotLabelThatMonthTwice() {
        let (a, b) = (date(2026, 4, 30), date(2026, 10, 28))
        let labels = names(labelled(.w26, a, b), .w26, a, b)
        // Oct 1 is 27 days from the end, just inside 15% of the 181-day domain (27.15 days).
        XCTAssertEqual(
            labels, ["Apr 2026", "Jun 2026", "Jul 2026", "Aug 2026", "Sep 2026", "Oct 2026"])
    }

    func testOneSnapshotIsOneLabel() {
        let d = date(2026, 4, 25)
        XCTAssertEqual(labelled(.w4, d, d), [d])
        XCTAssertEqual(labelled(.all, d, d), [d])
    }

    func testTwoSnapshotsAreTwoLabels() {
        let (a, b) = (date(2026, 4, 24), date(2026, 4, 25))
        XCTAssertEqual(labelled(.w4, a, b), [a, b])
        XCTAssertEqual(labelled(.all, a, b), [a, b])
    }

    /// A line's name at its last point is a zero-size point with a trailing annotation, and a
    /// value of 0 or 100 sits on the plot's edge, which clips. The Trends labels share one
    /// overflow rule (`TrendLineEndLabel.overflow`); this reads the Views sources so a new line-end
    /// label without it fails, the way Patch velocity's did until it was routed through it.
    func testEveryLineEndLabelFitsThePlot() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views", isDirectory: true)
        let marker = ".annotation(position: .trailing, alignment: .leading"
        var checked = 0
        for name in try FileManager.default.contentsOfDirectory(atPath: views.path)
        where name.hasSuffix(".swift") {
            let text = try String(
                contentsOf: views.appendingPathComponent(name), encoding: .utf8)
            var from = text.startIndex
            while let found = text.range(of: marker, range: from..<text.endIndex) {
                from = found.upperBound
                let before = text[..<found.lowerBound].suffix(160)
                guard before.contains(".symbolSize(0)") else { continue }
                checked += 1
                XCTAssertTrue(
                    text[found.lowerBound...].prefix(200).contains("overflowResolution:"),
                    "\(name): a line-end label with no overflow rule is cut at the plot's edge")
            }
        }
        XCTAssertEqual(checked, 2, "TrendLineEndLabel and Patch velocity's end labels")
    }
}
