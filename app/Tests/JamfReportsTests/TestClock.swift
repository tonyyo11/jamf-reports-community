import Foundation
@testable import JamfReports

extension Date {
    /// 2026-06-15 12:00 local: mid-day and mid-month, so a test that stamps a local day never
    /// depends on when it runs. Hand it to the code under test through its `now`/`day` seam.
    static let testNoon: Date = {
        var parts = DateComponents()
        parts.year = 2026
        parts.month = 6
        parts.day = 15
        parts.hour = 12
        return Calendar.current.date(from: parts) ?? Date(timeIntervalSince1970: 1_781_539_200)
    }()
}

/// A daily schedule that fires at 10:00 local, two hours before `Date.testNoon`, and has never
/// run: overdue from about 11:00, the dead-man switch's one-hour grace.
func dailyScheduleFiringAtTen(profile: String) -> Schedule {
    Schedule(
        name: "Daily", profile: profile, schedule: "Daily 10:00",
        cadence: "custom", mode: .snapshotOnly, next: "—", last: "—", lastStatus: .ok,
        artifacts: [], enabled: true,
        launchAgentLabel: "\(LaunchAgentWriter.labelPrefix).\(profile).daily")
}

extension Date {
    /// `days` calendar days before this date, as `Calendar.dateComponents([.day])` and a local
    /// day count them: `-days * 86_400` is a day short just after clocks go back. Whole seconds,
    /// so a formatter that rounds milliseconds up cannot put the stamp after the boundary.
    func calendarDays(ago days: Int) -> Date {
        let date = Calendar.current.date(byAdding: .day, value: -days, to: self) ?? self
        return Date(timeIntervalSinceReferenceDate:
            date.timeIntervalSinceReferenceDate.rounded(.down))
    }

    /// A `now` for a health pass that must read `dailyScheduleFiringAtTen` as overdue, whatever
    /// the real time of day: noon, three calendar days after `real`. The workspace the schedule
    /// belongs to was created at `real`, so `now` has to be a later day; `real + 3 * 86_400`
    /// kept the time of day, and from 10:00 to 11:00 (UTC on a CI runner) it sat inside the
    /// fire's one-hour grace and the schedule read as on time.
    static func overdueTestNow(after real: Date = Date()) -> Date {
        let later = Calendar.current.date(byAdding: .day, value: 3, to: real)
            ?? real.addingTimeInterval(3 * 86_400)
        return Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: later) ?? later
    }

    /// Past the window in which `tickLockHeldRecently` still reads a released lock as busy.
    static var testNoonAfterTheLockWindow: Date {
        testNoon.addingTimeInterval(TickLock.wakeInterval + 61)
    }
}
