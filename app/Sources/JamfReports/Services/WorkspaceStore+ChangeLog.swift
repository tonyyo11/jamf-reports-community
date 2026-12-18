import Foundation

/// A workspace's change log, read for the Timeline and the Changed filter off the main actor:
/// month files are read newest first and only as far as the question needs, and a month read
/// once is kept until the reader is dropped (a collect, a profile switch or the demo toggle).
actor ChangeLogReader {
    typealias Month = Result<(lines: [ChangeLogLine], skipped: Int), SnapshotReadFailure>

    /// Where the lines come from: the disk, or the demo's fixed set.
    struct Provider: Sendable {
        var months: @Sendable () -> Result<[String], SnapshotReadFailure>
        var lines: @Sendable (String) -> Month
        /// The kept snapshot days of a source; nil when they cannot be listed or are not known.
        var keptDays: @Sendable (DeviceSource) -> [String]?

        static func disk(dataDir: URL, workspace: String) -> Provider {
            let store = ChangeLogStore(dataDir: dataDir, workspace: workspace)
            return Provider(
                months: { store.months() }, lines: { store.lines(month: $0) },
                keptDays: { ChangeLogFacts.snapshotDays($0, in: dataDir) })
        }
    }

    private let provider: Provider
    private var cache: [String: Month] = [:]
    private var monthList: Result<[String], SnapshotReadFailure>?
    /// Month files read so far, the seam tests count through.
    private(set) var monthReads = 0

    init(provider: Provider) { self.provider = provider }

    private func months() -> Result<[String], SnapshotReadFailure> {
        if let monthList { return monthList }
        let found = provider.months()
        monthList = found
        return found
    }

    private func month(_ name: String) -> Month {
        if let cached = cache[name] { return cached }
        monthReads += 1
        let read = AppLogger.signpost("Change log month read") { provider.lines(name) }
        cache[name] = read
        return read
    }

    private func lines(of names: [String]) -> (lines: [ChangeLogLine], unread: [String]) {
        var lines: [ChangeLogLine] = []
        var unread: [String] = []
        for name in names {
            switch month(name) {
            case .success(let found): lines += found.lines
            case .failure: unread.append(name)
            }
        }
        return (lines, unread)
    }

    private func firstDay(in lines: [ChangeLogLine]) -> [DeviceSource: String] {
        var first: [DeviceSource: String] = [:]
        for case .day(let day) in lines where first[day.s].map({ day.d < $0 }) ?? true {
            first[day.s] = day.d
        }
        return first
    }

    /// The first day of the log, from its oldest month, and each source's newest compared day,
    /// from the newest month that has one.
    func summary() -> ChangeLogSummary {
        guard case .success(let names) = months(), let oldest = names.last else {
            return ChangeLogSummary()
        }
        var summary = ChangeLogSummary(firstDay: firstDay(in: lines(of: [oldest]).lines))
        for name in names {
            for case .day(let day) in lines(of: [name]).lines where day.st == .compared {
                if summary.newestDay[day.s].map({ day.d > $0 }) ?? true {
                    summary.newestDay[day.s] = day.d
                }
            }
            if !summary.newestDay.isEmpty { break }
        }
        return summary
    }

    /// One device's Timeline. With a `limit` the months are read newest first until the device
    /// has that many lines, plus one more month so a reversal across a month end still cancels;
    /// without one, every month. The source's first day always comes from the oldest month.
    func timeline(for key: String, source: DeviceSource, limit: Int?) -> TimelineResult {
        guard case .success(let names) = months(), !names.isEmpty else { return TimelineResult() }
        var read: [ChangeLogLine] = []
        var unread: [String] = []
        var done = 0
        var extra = 0
        for name in names {
            let part = lines(of: [name])
            read += part.lines
            unread += part.unread
            done += 1
            guard let limit else { continue }
            let probe = ChangeLogTimeline.timeline(
                lines: read, key: key, source: source, limit: nil, historyFrom: nil,
                keptDays: nil, complete: false)
            if probe.total >= limit { extra += 1 }
            if extra > 1 { break }
        }
        let complete = done == names.count
        let oldest = lines(of: [names[names.count - 1]]).lines
        let historyFrom = firstDay(in: oldest)[source]
        var result = ChangeLogTimeline.timeline(
            lines: read, key: key, source: source, limit: limit, historyFrom: historyFrom,
            keptDays: provider.keptDays(source).map(Set.init), complete: complete)
        result.unreadMonths = unread
        result.building = progress(source: source, names: names)
        return result
    }

    /// Days with a snapshot against days with a `day` line, for a source whose oldest recorded
    /// day is later than its oldest kept snapshot. Reads every month, so only an unfinished
    /// history pays for it.
    private func progress(source: DeviceSource, names: [String]) -> BuildProgress? {
        guard let kept = provider.keptDays(source), let oldestKept = kept.first else { return nil }
        let oldestMonth = lines(of: [names[names.count - 1]]).lines
        guard let first = firstDay(in: oldestMonth)[source], first > oldestKept else { return nil }
        var recorded = Set<String>()
        for case .day(let day) in lines(of: names).lines where day.s == source {
            recorded.insert(day.d)
        }
        let done = kept.filter(recorded.contains).count
        return done < kept.count ? BuildProgress(done: done, total: kept.count) : nil
    }

    /// The devices the Changed filter matches. Months are read newest first until one ends
    /// before the window starts, with one more for a reversal across the window's first day.
    func changed(window: ChangeWindow, fact: ChangeFact?) -> ChangeLogMatch {
        guard case .success(let names) = months(), !names.isEmpty else { return ChangeLogMatch() }
        let summary = summary()
        guard let earliest = summary.newestDay.values.compactMap({ window.start(endingOn: $0) })
            .min().flatMap({ ChangeLogDays.shift($0, by: -1) }) else { return ChangeLogMatch() }
        let needed = names.filter { $0 >= String(earliest.prefix(7)) }
        let read = lines(of: needed)
        var match = ChangeLogTimeline.match(
            lines: read.lines, window: window, fact: fact, firstDay: summary.firstDay)
        match.unreadable = !read.unread.isEmpty
        return match
    }

    /// Month files read by `summary`, `timeline` and `changed` so far, for a test.
    func reads() -> Int { monthReads }
}

extension WorkspaceStore {
    /// The reader for the open workspace, made on first use and dropped by `dropChangeLogReader`.
    /// Jamf Protect only workspaces have no devices and no log; demo mode reads the fixed set.
    func changeLogReader() -> ChangeLogReader? {
        let school = environmentProducts.isSchool
        if let reader = changeLogReaderCache,
           reader.key == ChangeLogReaderKey(profile: profile, demo: demoMode, school: school) {
            return reader.reader
        }
        let key = ChangeLogReaderKey(profile: profile, demo: demoMode, school: school)
        let provider: ChangeLogReader.Provider
        if demoMode {
            provider = DemoData.changeLogProvider(school: school)
        } else {
            guard !environmentProducts.isProtectOnly,
                  let dataDir = WorkspacePaths.dataDirOrLog(for: profile, category: .report)
            else { return nil }
            provider = .disk(dataDir: dataDir, workspace: profile)
        }
        let reader = ChangeLogReader(provider: provider)
        changeLogReaderCache = (key, reader)
        return reader
    }

    /// A collect, a profile switch and the demo toggle each drop the read months.
    func dropChangeLogReader() { changeLogReaderCache = nil }

    /// The Changed filter's resolver, set on the device store.
    func resolveChangeLog(_ window: ChangeWindow, _ fact: ChangeFact?) async -> ChangeLogMatch {
        guard let reader = changeLogReader() else { return ChangeLogMatch() }
        return await reader.changed(window: window, fact: fact)
    }
}

struct ChangeLogReaderKey: Equatable {
    var profile: String
    var demo: Bool
    var school: Bool
}
