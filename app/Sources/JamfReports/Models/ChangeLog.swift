import Foundation

/// What the per-Mac change log records about a device. The raw value is what is stored, in
/// English, never localized; a value this build does not know skips its line on read.
enum ChangeFact: String, Codable, Sendable, CaseIterable {
    case seen, name, os, user, department, building, site, location, managed, supervised
    case fileVault, sip, firewall, gatekeeper, bootstrapToken
    case passcode, dataProtection, activationLock, jailbreak
    case stale
}

enum DayState: String, Codable, Sendable { case compared, baseline, notCompared }

enum WrittenBy: String, Codable, Sendable { case collect, build }

/// One source's day: whether it was compared and with what. `why` is stored as written, so a
/// reason a later build adds survives a round trip here.
struct DayLine: Codable, Sendable, Equatable {
    var d: String
    var s: DeviceSource
    var st: DayState
    var why: String?
    var by: WrittenBy
    var file: String
    var cfile: String?
    var prior: String?
    var n: Int?
    var rep: Int?
    var joined: Int?
    var left: Int?
    var rekeyed: Int?
    var large: Bool?
    var fvSkipped: Int?
    var lookupUnread: Int?
    var rule: String?
}

struct ChangeLine: Codable, Sendable, Equatable {
    var d: String
    var s: DeviceSource
    var k: String
    var f: ChangeFact
    var a: String
    var b: String
}

/// The key is in this day's snapshot and was not in the prior compared one.
struct SeenLine: Codable, Sendable, Equatable {
    var d: String
    var s: DeviceSource
    var k: String
}

/// What the stale rule reads of one device on one day, kept so the day can be judged under any
/// rule: the Mac's dates, a mobile device's last seen, a School device's last check-in.
enum DayStaleInputs: Sendable, Equatable {
    case mac(StaleInputs, binaryMissing: Bool)
    case mobile(lastSeen: Date?)
    case school(lastCheckin: Date?)
}

/// One source's day, compact and in memory only. A key left out of `devices` (repeated, or built
/// from a row position or a name) is in `repeatedKeys`; `rep` on the day line is its count.
struct DayFacts: Sendable {
    var source: DeviceSource
    /// `yyyy-MM-dd`, the local day of the filename stamp.
    var day: String
    /// The snapshot file name, never a path; a mobile day's inventory-details file when it has one.
    var file: String
    /// The merged `device-compliance` file (Macs) or the list file (mobile).
    var complianceFile: String?
    /// Distinct keys per kind (`udid`, `serial`, `id`), repeated ones included.
    var keyKinds: [String: Int]
    var repeatedKeys: Set<String>
    /// Only the values the device reported: a missing fact is absent, never empty.
    var devices: [String: [ChangeFact: String]]
    /// The non-empty server ID of each key, for the pair rule.
    var serverIDs: [String: String]
    var staleInputs: [String: DayStaleInputs]
    var snapshotDate: Date
    /// Lookup files the day's names come from that could not be read.
    var lookupUnread: Int
}

/// The files a source's day is read from. A Mac day: `computers` and the `device-compliance`
/// file paired with it. A mobile day: the inventory-details file when there is one, else the
/// list file, and the list file as `complianceFile` when both exist. A School day: the one file.
struct DayFiles: Sendable, Equatable {
    var file: URL
    var complianceFile: URL?
}

/// The same-day lookup files a day's names come from, each nil when the day has none
/// (`ChangeLogFacts` picks them).
struct DayInputs: Sendable, Equatable {
    var departments: URL?
    var buildings: URL?
    var sites: URL?
    var schoolLocations: URL?
    var schoolDepDevices: URL?
}

/// Why a day cannot be compared. `why` is the stored string of the day line;
/// `ComputerChanges.UnreadableReason` keeps its three cases, the rest live here.
enum NotComparedWhy: Error, Sendable, Equatable {
    case noCompliance
    case legacyLayout(file: String)
    case lightList
    case unreadable(SnapshotReadFailure)

    var why: String {
        switch self {
        case .noCompliance: "noCompliance"
        case .legacyLayout: "legacyLayout"
        case .lightList: "lightList"
        case .unreadable(let failure): failure.reason.rawValue
        }
    }
}

/// One line of a month file: a JSON object with sorted keys and a `t` that names its case.
enum ChangeLogLine: Sendable, Equatable {
    case day(DayLine)
    case change(ChangeLine)
    case seen(SeenLine)

    private enum Tag: String { case day, chg, seen }

    private struct Head: Decodable { let t: String }

    private struct Tagged<Body: Encodable>: Encodable {
        let t: String
        let body: Body

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: TagKey.self)
            try container.encode(t, forKey: .t)
            try body.encode(to: encoder)
        }

        private enum TagKey: String, CodingKey { case t }
    }

    /// Nil for a line that is not JSON, is cut short, has a `t` or `f` this build does not
    /// know, or lacks a field: one bad line costs that line only.
    init?(jsonLine: Data) {
        let decoder = JSONDecoder()
        guard let head = try? decoder.decode(Head.self, from: jsonLine),
              let tag = Tag(rawValue: head.t) else { return nil }
        func body<T: Decodable>(_ type: T.Type) -> T? { try? decoder.decode(type, from: jsonLine) }
        switch tag {
        case .day: guard let v = body(DayLine.self) else { return nil }
            self = .day(v)
        case .chg: guard let v = body(ChangeLine.self) else { return nil }
            self = .change(v)
        case .seen: guard let v = body(SeenLine.self) else { return nil }
            self = .seen(v)
        }
    }

    /// The line without its newline.
    func jsonLine() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            switch self {
            case .day(let v): return try encoder.encode(Tagged(t: Tag.day.rawValue, body: v))
            case .change(let v): return try encoder.encode(Tagged(t: Tag.chg.rawValue, body: v))
            case .seen(let v): return try encoder.encode(Tagged(t: Tag.seen.rawValue, body: v))
            }
        } catch {
            // Every field is a string, an integer or a boolean, so this cannot happen.
            preconditionFailure("Encoding a change log line failed: \(error)")
        }
    }

    /// A month file's lines, and how many non-blank lines were skipped.
    static func decode(file data: Data) -> (lines: [ChangeLogLine], skipped: Int) {
        var lines: [ChangeLogLine] = []
        var skipped = 0
        for piece in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
            if let line = ChangeLogLine(jsonLine: Data(piece)) {
                lines.append(line)
            } else {
                skipped += 1
            }
        }
        return (lines, skipped)
    }

    /// `yyyy-MM-dd` in the local zone under the POSIX locale, the form of every `d`.
    static func dayString(_ date: Date) -> String {
        date.formatted(Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current,
            calendar: Calendar(identifier: .gregorian)))
    }
}
