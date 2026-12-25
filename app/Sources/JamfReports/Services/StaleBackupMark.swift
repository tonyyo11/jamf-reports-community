import Foundation

/// What this Mac remembers about its missing-backup cards for one workspace: the local day it
/// last looked, and the newest backup kept when it last sent one. A stale spell ends only when a
/// newer backup is kept, so a changed schedule, a workspace that could not be read for a day or an
/// older backup deleted sends nothing again. Per Mac, like the schedules the card speaks for.
struct StaleBackupMark: Equatable, Sendable {
    /// Empty before the first look.
    var lookedOn = ""
    /// Seconds since 1970 of the newest backup kept at the last card, 0 for none kept; nil when
    /// no card was sent.
    var sentFor: Int?
    /// What a card was sent for and is not put right. Beside `sentFor`, and more than one: a
    /// folder that comes and goes repeats neither the card for a missing backup nor for a time.
    var standing: Set<Standing> = []

    /// What keeps every backup from being made, whatever is kept.
    enum Standing: String, CaseIterable {
        case timeUnread = "time"
        case folderUnread = "folder"

        init?(_ code: AttentionCode) {
            switch code {
            case .backupTimeUnread: self = .timeUnread
            case .backupsFolderUnread: self = .folderUnread
            default: return nil
            }
        }
    }

    /// Whether a workspace whose newest backup is `newest` (nil for none kept) has not had its card.
    func isNews(_ newest: Date?, now: Date) -> Bool {
        // A card sent while this Mac's clock was ahead must not mute the ones after it is right.
        // Left out of the comparison only: the clock now may be the one that is wrong.
        guard let sentFor, sentFor <= Int(now.timeIntervalSince1970) + 86_400 else { return true }
        return Self.seconds(newest) > sentFor
    }

    /// A newer backup ends the spell, and is written down: deleted later, it leaves the workspace
    /// with the one a card was sent for, and that is a new spell.
    mutating func noteHealthy(_ newest: Date) {
        if let sentFor, Self.seconds(newest) > sentFor { self.sentFor = nil }
    }

    mutating func noteSent(_ newest: Date?) { sentFor = Self.seconds(newest) }

    private static func seconds(_ newest: Date?) -> Int {
        newest.map { Int($0.timeIntervalSince1970) } ?? 0
    }

    var text: String {
        ([lookedOn, sentFor.map(String.init) ?? "-"]
            + Standing.allCases.filter(standing.contains).map(\.rawValue)).joined(separator: " ")
    }

    init(lookedOn: String = "", sentFor: Int? = nil, standing: Set<Standing> = []) {
        self.lookedOn = lookedOn
        self.sentFor = sentFor
        self.standing = standing
    }

    init?(text: String) {
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        let standing = parts.dropFirst(2).compactMap { Standing(rawValue: String($0)) }
        guard parts.count == standing.count + 2,
              SummaryJSONParser.dateFormatter.date(from: String(parts[0])) != nil,
              parts[1] == "-" || Int(parts[1]) != nil else { return nil }
        self.init(
            lookedOn: String(parts[0]), sentFor: Int(parts[1]), standing: Set(standing))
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

        @discardableResult
        func write(
            _ mark: StaleBackupMark, orElse effect: String = "no card is sent for it"
        ) -> Bool {
            do {
                try AutomationStateFile.write(Data(mark.text.utf8), to: url)
                return true
            } catch {
                warn("cannot be written (\(error.englishDescription))", effect)
                return false
            }
        }

        private func warn(_ reason: String, _ effect: String = "no card is sent for it") {
            let message = "[warn] the missing-backup mark \(reason); \(effect)"
            fputs(message + "\n", stderr)
            AppLogger.webhook.warning("\(message, privacy: .private)")
        }
    }
}
