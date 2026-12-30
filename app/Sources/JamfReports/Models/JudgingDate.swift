import Foundation

/// The day device ages are counted to, and the run that asks. The caller holds the files, so it
/// gives their dates; neither date is read from the wall clock here.
struct JudgingDate: Sendable, Equatable {
    /// One file the ages could be counted from: its date, and whether it supplied devices.
    struct File: Sendable {
        let date: Date?
        let suppliesDevices: Bool
    }

    /// The day ages are counted to.
    let day: Date
    /// When the asking report or screen ran. A date after it is in the future.
    let run: Date
    /// False when a supplying file has no usable date, or none supplies: `day` is then `run`.
    let isDated: Bool

    /// The newest supplying file's day, never later than `run`; `run` when a supplying file has no
    /// usable date, or none supplies.
    init(_ files: [File], run: Date) {
        let supplying = files.filter(\.suppliesDevices)
        let dates = supplying.compactMap(\.date)
        isDated = !supplying.isEmpty && dates.count == supplying.count
        day = isDated ? min(dates.max() ?? run, run) : run
        self.run = run
    }

    /// Judged at `instant`, which the caller already holds, with no file to date.
    static func now(_ instant: Date) -> JudgingDate { .file(instant, run: instant) }

    /// One file's date, for a reader that holds one file's rows.
    static func file(_ date: Date?, run: Date) -> JudgingDate {
        JudgingDate([File(date: date, suppliesDevices: true)], run: run)
    }

    /// Whole days from `date` to `day`. A date after `day` but not after `run` is 0, since a file
    /// stamp carries no zone and can read early; a date after `run` is in the future, negative.
    func wholeDays(since date: Date) -> Int {
        date > day && date <= run ? 0 : StaleRule.wholeDays(from: date, to: day)
    }
}
