import CryptoKit
import Foundation

/// An actionable warning a run logged that an admin has to fix (2.11). Informational warnings
/// stay in the log only. The raw value is persisted in status files: never rename a case.
enum AttentionCode: String, Codable, Sendable, CaseIterable {
    case webhookRejected
    case schoolZeroDevices
    case eaSnapshotUnreadable
    case fleetDriftLargeChange
    case protectBackupSkipped
    case protectBackupPartial
    case lostModeStripFailed
    case jamfCLIProfileMissing
    case proBackupChoiceNeeded
    case siteLimitedLogin
    case snapshotTooLarge
    case snapshotNotRead
    case snapshotReadInPart
    case runLogNotWritten
    case sharedConfigPinUnreadable
    case backupStale
    case backupTimeUnread
    case backupsFolderUnread
    case environmentCannotRun

    /// The screen where the fix, or the run that saw it, is.
    enum Destination: Sendable, Equatable {
        case automation, backups, runHistory, configDoctor
    }

    var destination: Destination {
        switch self {
        case .webhookRejected, .jamfCLIProfileMissing, .backupTimeUnread: .automation
        case .protectBackupSkipped, .protectBackupPartial, .proBackupChoiceNeeded, .backupStale,
             .backupsFolderUnread:
            .backups
        case .schoolZeroDevices, .eaSnapshotUnreadable, .fleetDriftLargeChange,
             .lostModeStripFailed, .siteLimitedLogin, .snapshotTooLarge, .snapshotNotRead,
             .snapshotReadInPart, .runLogNotWritten, .sharedConfigPinUnreadable: .runHistory
        case .environmentCannotRun: .configDoctor
        }
    }
}

/// What one run did about a code: saw it again, or ran the check and it passed.
enum AttentionChange: Sendable, Equatable {
    case raised(String)
    case cleared
}

/// One open attention item, as the `attention` array of a status file holds it.
struct AttentionItem: Codable, Sendable, Equatable {
    let code: AttentionCode
    /// Short, redacted: no device data, URLs or secrets (`sanitized`).
    var message: String
    var firstSeen: Date
    var lastSeen: Date
    var count: Int
    let profile: String
    /// The Run History log name of the run that last saw it, when that run kept one.
    var runLog: String?
    /// Every name a message that lists several holds, since the message is cut at
    /// `maxMessageLength`. Absent on an item that lists none, or that an earlier build wrote.
    var kinds: [String]?
    /// What an item worked out at each refresh is about (`AttentionDismissals.key`): a dismissal
    /// holds for that alone. Nil on a logged item, which has a first sighting. Never stored.
    var dismissKey: String?

    enum CodingKeys: String, CodingKey {
        case code, message, count, profile, kinds
        case firstSeen = "first_seen"
        case lastSeen = "last_seen"
        case runLog = "run_log"
    }

    static let maxMessageLength = 160

    /// `text` about the workspace `name`, cut in the name: the sentence around it says what to do.
    static func message(naming name: String, _ text: (String) -> String) -> String {
        let room = maxMessageLength - text("").count
        let shown = name.count <= room ? name : String(name.prefix(max(room - 1, 0))) + "…"
        return String(text(shown).prefix(maxMessageLength))
    }
    /// The most sightings counted. Status files sit in a folder a peer can write, so a stored
    /// count is held to this range and adding one never overflows.
    static let maxCount = 1_000_000

    /// `count` held to 1...`maxCount`.
    func clampingCount() -> AttentionItem {
        var item = self
        item.count = min(max(count, 1), Self.maxCount)
        return item
    }

    /// Stored or handed on in place of text when a name to hide went unread. English, as what is
    /// stored is; `LShown` translates it on screen.
    static var withheldText: String { withheldTexts[LogRedactor.tooManyWorkspaces ? 1 : 0] }

    /// Every sentence `withheldText` can read. A stored line keeps the one true when written.
    static var withheldTexts: [String] {
        [LK("Not shown: something that lists names to hide could not be read."),
         LK("Not shown: more than 200 workspaces, too many to hide every name.")]
    }

    /// What the app stores in words of its own (`AttentionLog.raise(_:fixed:)`). A workspace can be
    /// named after a word in one. `AttentionFixedMessageScanTests` checks that none is missing.
    static let fixedMessages: Set<String> = Set(withheldTexts).union([
        ProBackup.unreadableChoiceMessage, SharedConfigPin.pinUnreadableItem,
        "jamf-cli has no profile for this workspace, so scheduled runs skip it",
        "Jamf School returned 0 devices",
        "Mobile device list not saved: lost-mode text not removed",
        "This run could not write its run log.",
        "Protect not backed up: config.yaml does not decode",
    ])

    /// Redacted as Run History's shared text is, any URL removed and the length capped. Other
    /// Macs read what is stored, so none of `text` is kept when a name to hide went unread.
    static func sanitized(_ text: String, profile: String) -> String {
        let (clean, listed) = LogRedactor.noticingGaps { cleaned(text, profile: profile) }
        return listed ? clean : withheldText
    }

    /// An address, from the first letter of its scheme on.
    static let address = RedactionScan.compiled(
        #"(?<![A-Za-z0-9+.-])([0-9+.-]*)[A-Za-z][A-Za-z0-9+.-]*://[\S]+"#)

    /// `sanitized` for a message read back. What had to be held back was when it was written; done
    /// again here, a name that cannot be read now would hide the app's own fixed messages.
    static func cleaned(_ text: String, profile: String) -> String {
        guard !fixedMessages.contains(text) else { return text }
        let flat = RedactionScan.replacing(
            address, in: LogRedactor.redactedForSharing(text, profile: profile),
            withTemplate: "$1<url>")
            .replacingOccurrences(of: #"\p{Cc}"#, with: " ", options: .regularExpression)
        return String(flat.prefix(maxMessageLength))
    }

    /// `open` with one run's `changes` applied: a code seen again keeps its first sighting and
    /// counts up, a cleared code is removed. Items of other profiles are left as they are.
    static func merging(
        _ open: [AttentionItem], _ changes: [AttentionCode: AttentionChange],
        kinds: [AttentionCode: [String]] = [:], profile: String, runLog: String?, now: Date
    ) -> [AttentionItem] {
        var items = open
        for (code, change) in changes.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            let index = items.firstIndex { $0.code == code && $0.profile == profile }
            switch (change, index) {
            case (.cleared, let index?):
                items.remove(at: index)
            case (.cleared, nil):
                break
            case (.raised(let message), let index?):
                items[index].message = message
                items[index].lastSeen = now
                items[index].count = min(max(items[index].count, 0), Self.maxCount - 1) + 1
                items[index].runLog = runLog
                items[index].kinds = kinds[code]
            case (.raised(let message), nil):
                items.append(AttentionItem(
                    code: code, message: message, firstSeen: now, lastSeen: now, count: 1,
                    profile: profile, runLog: runLog, kinds: kinds[code]))
            }
        }
        return items
    }

    /// Newest sighting first: the banner's button follows the first. One worked out at this
    /// refresh was seen now, so it stands before any logged date, one still to come too.
    static func ordered(_ items: [AttentionItem]) -> [AttentionItem] {
        let logged = items.filter { !AttentionDismissals.workedOut.contains($0.code) }
        let now = items.filter { AttentionDismissals.workedOut.contains($0.code) }
        return [now, logged].flatMap { part in
            part.sorted { ($0.lastSeen, $1.code.rawValue) > ($1.lastSeen, $0.code.rawValue) }
        }
    }
}

/// Items the admin dismissed on this Mac, each until it clears and opens again (a new
/// `firstSeen`, or another `dismissKey`); a repeat of the same open item stays hidden. Per Mac in
/// UserDefaults, never in the workspace.
enum AttentionDismissals {
    static let key = "dismissedAttentionItems"

    static func isDismissed(
        _ item: AttentionItem, in defaults: UserDefaults = AppSupport.defaults
    ) -> Bool {
        let stored = defaults.dictionary(forKey: key)?[id(item)]
        if let about = item.dismissKey { return stored as? String == about }
        return stored as? Double == item.firstSeen.timeIntervalSince1970
    }

    static func dismiss(_ items: [AttentionItem], in defaults: UserDefaults = AppSupport.defaults) {
        var stored = defaults.dictionary(forKey: key) ?? [:]
        for item in items {
            stored[id(item)] = item.dismissKey ?? item.firstSeen.timeIntervalSince1970
        }
        defaults.set(stored, forKey: key)
    }

    /// The items worked out at each refresh, which no run logs and no status file holds.
    static let workedOut: [AttentionCode] = [
        .environmentCannotRun, .backupTimeUnread, .backupsFolderUnread, .backupStale,
    ]

    /// Forgets the dismissal of every such item that `open`, all there are for `profiles`, no
    /// longer holds: when it comes back, it is a new one.
    static func forgetCleared(
        _ open: [AttentionItem], profiles: [String], in defaults: UserDefaults = AppSupport.defaults
    ) {
        guard var stored = defaults.dictionary(forKey: key) else { return }
        let still = Set(open.map(id))
        let cleared = profiles.flatMap { profile in
            workedOut.map { id(profile, $0) }
        }.filter { stored[$0] != nil && !still.contains($0) }
        guard !cleared.isEmpty else { return }
        for id in cleared { stored[id] = nil }
        defaults.set(stored, forKey: key)
    }

    static func forget(
        _ code: AttentionCode, profile: String, in defaults: UserDefaults = AppSupport.defaults
    ) {
        guard var stored = defaults.dictionary(forKey: key),
              stored.removeValue(forKey: id(profile, code)) != nil else { return }
        defaults.set(stored, forKey: key)
    }

    /// One fixed-size text for `parts`, which can be another Mac's.
    static func key(of parts: [String?]) -> String {
        SHA256.hash(data: Data(String(describing: parts).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func id(_ item: AttentionItem) -> String { id(item.profile, item.code) }

    private static func id(_ profile: String, _ code: AttentionCode) -> String {
        "\(profile)|\(code.rawValue)"
    }
}
