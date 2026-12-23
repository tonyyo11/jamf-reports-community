import Foundation

/// What this Mac remembers about its missing-backup cards for one workspace: the local day it
/// last looked, and the newest backup kept when it last sent one. A stale spell ends only when a
/// newer backup is kept, so a changed schedule, a workspace that could not be read for a day or a
/// deleted backup sends nothing again. Per Mac, like the schedules the card speaks for.
struct StaleBackupMark: Equatable, Sendable {
    /// Empty before the first look.
    var lookedOn = ""
    /// Seconds since 1970 of the newest backup kept at the last card, 0 for none kept; nil when no
    /// card was sent.
    var sentFor: Int?

    /// The mark after a look on `day`. `found` is nil for a workspace that is not stale, else the
    /// newest backup it keeps.
    func looked(on day: String, now: Date, found: Date??) -> StaleBackupMark {
        // A card sent while this Mac's clock was ahead must not mute the ones after it is right.
        // Left out of the comparison only: the clock now may be the one that is wrong.
        let limit = Int(now.timeIntervalSince1970) + 86_400
        let sentFor = sentFor.flatMap { $0 <= limit ? $0 : nil }
        var after = StaleBackupMark(lookedOn: day, sentFor: self.sentFor)
        if let found {
            let newest = found.map { Int($0.timeIntervalSince1970) } ?? 0
            if sentFor.map({ newest > $0 }) ?? true { after.sentFor = newest }
        }
        return after
    }

    var text: String { "\(lookedOn) \(sentFor.map(String.init) ?? "-")" }

    init(lookedOn: String = "", sentFor: Int? = nil) {
        self.lookedOn = lookedOn
        self.sentFor = sentFor
    }

    init?(text: String) {
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, SummaryJSONParser.dateFormatter.date(from: String(parts[0])) != nil,
              parts[1] == "-" || Int(parts[1]) != nil else { return nil }
        self.init(lookedOn: String(parts[0]), sentFor: Int(parts[1]))
    }

    /// The mark's file. Both failures say so in one line and send nothing: a card repeated every
    /// day is worse than a missed one, which Needs attention still shows.
    struct File: Sendable {
        let url: URL

        init(url folder: URL) { url = folder.appendingPathComponent("mark") }

        /// An empty mark when there is no file; nil when there is one that cannot be read.
        func readable() -> StaleBackupMark? {
            guard AtomicInstall.isEntry(url) else { return StaleBackupMark() }
            if let mark = BoundedFile.stateText(url).flatMap(StaleBackupMark.init(text:)) {
                return mark
            }
            warn("cannot be read")
            return nil
        }

        func write(_ mark: StaleBackupMark) -> Bool {
            do {
                try AutomationStateFile.write(Data(mark.text.utf8), to: url)
                return true
            } catch {
                warn("cannot be written (\(error.englishDescription))")
                return false
            }
        }

        private func warn(_ reason: String) {
            let message = "[warn] the missing-backup mark \(reason); no card is sent for it"
            fputs(message + "\n", stderr)
            AppLogger.webhook.warning("\(message, privacy: .private)")
        }
    }
}
