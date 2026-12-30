import Foundation

/// A date Jamf Pro keeps for a Mac that `thresholds.stale_basis` can count.
enum StaleBasis: String, CaseIterable, Sendable {
    /// Last Check-in: the Jamf binary checking in (`general.lastCheckIn`).
    case checkIn = "check_in"
    /// Last Inventory Update: the Jamf binary submitting inventory (`general.reportDate`).
    case inventory
    /// Last Contact (Jamf Pro 11.30): any contact, including MDM and declarative device
    /// management (`general.lastContact`).
    case contact

    static let `default`: [StaleBasis] = [.checkIn]

    /// The word as config.yaml spells it, read ignoring case; `-` and spaces read as `_`.
    static func parse(_ word: String) -> StaleBasis? {
        let key = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        return StaleBasis(rawValue: key)
    }

    /// The date's name on screens and in reports.
    var label: String {
        switch self {
        case .checkIn: L("Last check-in")
        case .inventory: L("Last inventory update")
        case .contact: L("Last contact")
        }
    }

    /// What the date measures, after "since" or "no".
    fileprivate var noun: String {
        switch self {
        case .checkIn: L("check-in")
        case .inventory: L("inventory update")
        case .contact: L("contact")
        }
    }

    /// `noun` as a table heading.
    fileprivate var headingNoun: String {
        switch self {
        case .checkIn: L("Check-in")
        case .inventory: L("Inventory Update")
        case .contact: L("Contact")
        }
    }

    /// The verb phrase for a Mac that is current on this date.
    fileprivate var currentPhrase: String {
        switch self {
        case .checkIn: L("checked in")
        case .inventory: L("inventoried")
        case .contact: L("in contact")
        }
    }
}

/// An age band of `StaleRule`, at one, three and six times its day count.
enum StaleBand: String, CaseIterable, Codable, Sendable {
    case recent, stale, older, oldest
}

/// How old the oldest counted date of a Mac is.
enum StaleAge: Comparable, Sendable, Hashable {
    case days(Int)
    /// A date the source carries for every Mac and this one lacks: it never checked in or
    /// never inventoried, so it is older than any number of days.
    case never

    static func < (lhs: StaleAge, rhs: StaleAge) -> Bool {
        switch (lhs, rhs) {
        case let (.days(a), .days(b)): a < b
        case (.days, .never): true
        case (.never, _): false
        }
    }

    /// The day count; nil for `never`.
    var days: Int? {
        if case .days(let count) = self { return count }
        return nil
    }
}

/// What a source knows about the dates of one Mac. A date the source does not carry is nil.
struct StaleInputs: Sendable, Equatable {
    /// The source's own count of days since the check-in, when it gives one
    /// (`days_since_contact`). It wins over `checkIn`, so a snapshot's count stays the count.
    var checkInDays: Int?
    var checkIn: Date?
    var inventory: Date?
    var contact: Date?
    /// True when the source records a check-in and an inventory date for every Mac it lists
    /// (the `computers` snapshot, a CSV with those columns): a Mac without one never had it,
    /// which counts as older than any number of days. A source that does not carry the date
    /// leaves it out of the rule instead.
    var carriesDates = false
    /// The source's own stale flag (jamf-cli's `stale`), used only when no counted date is known.
    var flag = false
}

/// `thresholds.stale_device_days` and `thresholds.stale_basis`: the one definition of a stale
/// Mac, used by the daily summary, the Overview, Devices, Offline Outreach, the workbook, the
/// CSV sheets, the HTML report and the score's `checked_in` factor.
///
/// A Mac's stale age is the largest age, in whole days, among the listed dates it has; it is
/// stale when that age is more than `days`, so a Mac at exactly `days` is not. A Mac with none
/// of the listed dates falls back to its source's own flag.
struct StaleRule: Sendable, Equatable {
    /// The longest threshold the app uses, ten years. The bands below multiply `days` by up to
    /// 6, so every typed value is held to this many days either way; a negative stays one that
    /// no Mac is active under.
    static let maxDays = 3650

    private(set) var days: Int
    /// In `StaleBasis.allCases` order, never empty, each date once.
    private(set) var basis: [StaleBasis]

    static func bounded(_ days: Int) -> Int { min(max(days, -maxDays), maxDays) }

    init(days: Int, basis: [StaleBasis] = StaleBasis.default) {
        self.days = Self.bounded(days)
        let kept = StaleBasis.allCases.filter(basis.contains)
        self.basis = kept.isEmpty ? StaleBasis.default : kept
    }

    var usesDefaultBasis: Bool { basis == StaleBasis.default }

    /// True when a count needs dates the device-compliance rows do not carry.
    var needsComputers: Bool { basis.contains(.inventory) || basis.contains(.contact) }

    func with(days: Int) -> StaleRule { StaleRule(days: days, basis: basis) }

    // MARK: - The rule

    /// Whole days from `date` to `now`, rounded down, so the count matches jamf-cli's
    /// `days_since_contact`. Negative for a date in the future.
    static func wholeDays(from date: Date, to now: Date) -> Int {
        Int((now.timeIntervalSince(date) / 86_400).rounded(.down))
    }

    /// The oldest listed date's age on `judging`'s day; nil when the source knows none of them.
    func age(of inputs: StaleInputs, judging: JudgingDate) -> StaleAge? {
        var ages: [StaleAge] = []
        for date in basis {
            switch date {
            case .checkIn:
                if let days = inputs.checkInDays {
                    ages.append(.days(days))
                } else if let checkIn = inputs.checkIn {
                    ages.append(.days(judging.wholeDays(since: checkIn)))
                } else if inputs.carriesDates {
                    ages.append(.never)
                }
            case .inventory:
                if let inventory = inputs.inventory {
                    ages.append(.days(judging.wholeDays(since: inventory)))
                } else if inputs.carriesDates {
                    ages.append(.never)
                }
            case .contact:
                // A Mac without a Last Contact has had none since Jamf Pro began recording it
                // (or runs a Jamf Pro before 11.30): unknown, not old.
                if let contact = inputs.contact {
                    ages.append(.days(judging.wholeDays(since: contact)))
                }
            }
        }
        return ages.max()
    }

    func isStale(_ inputs: StaleInputs, judging: JudgingDate) -> Bool {
        guard let age = age(of: inputs, judging: judging) else { return inputs.flag }
        return age > .days(days)
    }

    /// The Mac verdict the Devices list and the change log both give: a Mac whose Jamf binary is
    /// missing is never stale, it has its own state.
    func isStale(_ inputs: StaleInputs, binaryMissing: Bool, judging: JudgingDate) -> Bool {
        !binaryMissing && isStale(inputs, judging: judging)
    }

    /// Whether an age is a day count from 0 through `days`: a Mac at exactly `days` is. No counted
    /// date, `never` and a date in the future (a negative count) are not, and they are not stale
    /// either, which is why "active" is its own verdict and not "not stale".
    func isActive(_ age: StaleAge?) -> Bool {
        guard case .days(let count)? = age else { return false }
        return count >= 0 && count <= days
    }

    /// The Mac verdict the Overview card, Trends, the workbook, the score's `checked_in` factor
    /// and the Devices link share: in contact within `days`, and not a Mac whose Jamf binary is
    /// missing, whose recent date is not a check-in.
    func isActive(
        _ inputs: StaleInputs, binaryMissing: Bool, judging: JudgingDate
    ) -> Bool {
        !binaryMissing && isActive(age(of: inputs, judging: judging))
    }

    /// The rule a count can apply: this one, or check-in alone when it reads dates only
    /// `computers` has and there is no `computers` snapshot. The summary's ages, the workbook and
    /// the score's `checked_in` factor all judge under it, so they agree where the snapshot is
    /// missing.
    func applied(computers: ComputerDateIndex?) -> StaleRule {
        needsComputers && computers == nil ? StaleRule(days: days, basis: [.checkIn]) : self
    }

    // MARK: - Age bands

    /// The band of a day count: recent up to 1x `days`, stale over 1x up to 3x, older over 3x
    /// up to 6x, oldest over 6x (Offline Outreach's tiers and the list's age filter).
    func band(forDays age: Int) -> StaleBand {
        if age <= days { return .recent }
        if age <= 3 * days { return .stale }
        if age <= 6 * days { return .older }
        return .oldest
    }

    /// `.never` is the oldest band; nil (no date to judge) has none.
    func band(for age: StaleAge?) -> StaleBand? {
        switch age {
        case nil: nil
        case .never?: .oldest
        case .days(let count)?: band(forDays: count)
        }
    }

    /// The band's day range: over `over`, up to `upTo` (nil: no upper end).
    func bounds(of band: StaleBand) -> (over: Int, upTo: Int?) {
        switch band {
        case .recent: (-1, days)  // 0 through days: a future date's negative age is outside it
        case .stale: (days, 3 * days)
        case .older: (3 * days, 6 * days)
        case .oldest: (6 * days, nil)
        }
    }

    // MARK: - Words

    /// The counted dates after "since": "check-in", "check-in or inventory update",
    /// "check-in, inventory update or contact".
    var basisPhrase: String {
        Self.orList(basis.map(\.noun))
    }

    /// One whole phrase per count for one and two items, so a translation orders the words
    /// itself. Three or more in a language other than English go through the list formatter, which
    /// knows that language's separator and last "or"; English keeps "A, B or C", the text a report
    /// prints too.
    static func orList(_ items: [String], locale: Locale? = nil) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return L("\(items[0]) or \(items[1])")
        default:
            guard Localization.speaksEnglish(locale) else {
                return Localization.joinedOr(items, locale: locale)
            }
            return L("\(items.dropLast().joined(separator: ", ")) or \(items[items.count - 1])")
        }
    }

    static func andList(_ items: [String], locale: Locale? = nil) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return L("\(items[0]) and \(items[1])")
        default:
            guard Localization.speaksEnglish(locale) else {
                return Localization.joined(items, locale: locale)
            }
            return L("\(items.dropLast().joined(separator: ", ")) and \(items[items.count - 1])")
        }
    }

    /// `basisPhrase` as a table heading: "Check-in", "Check-in or Inventory Update".
    var basisHeading: String {
        Self.orList(basis.map(\.headingNoun))
    }

    /// The score factor's name: "Checked in within 30 days", "Checked in and inventoried
    /// within 30 days". `shortUnit` writes "30d" for a tile's sub-line.
    func checkedInLabel(shortUnit: Bool = false) -> String {
        let phrases = basis.map(\.currentPhrase)
        let joined = Self.andList(phrases)
        let sentence = joined.prefix(1).uppercased() + joined.dropFirst()
        return shortUnit ? L("\(sentence) within \(days)d") : L("\(sentence) within \(days) days")
    }
}
