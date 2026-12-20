import Foundation

/// Which "Since last collect" count a Computers list was opened from (wave B2c).
enum ChangeKind: String, Sendable, CaseIterable, Codable {
    case joined, left, becameStale, noLongerStale, fileVaultOff, fileVaultStoppedReporting
    case osChanged, patchStarted, patchNoLongerListed

    var isPatch: Bool { self == .patchStarted || self == .patchNoLongerListed }

    /// The trend figure a count above 0 moves, and whether it moves it up; nil for a count
    /// with no good direction (enrolled, removed, macOS changed).
    private var moves: (metric: TrendSeries.Metric, up: Bool)? {
        switch self {
        case .becameStale: (.stale, true)
        case .noLongerStale: (.stale, false)
        case .fileVaultOff, .fileVaultStoppedReporting: (.fileVault, false)
        case .patchStarted: (.patch, false)
        case .patchNoLongerListed: (.patch, true)
        case .joined, .left, .osChanged: nil
        }
    }

    /// A count above 0 of this kind moves its figure the wrong way, by the figure's polarity.
    var worsens: Bool {
        guard let moves else { return false }
        return moves.metric.polarity == (moves.up ? .lowerIsBetter : .higherIsBetter)
    }

    var label: String {
        switch self {
        case .joined: L("Enrolled")
        case .left: L("Removed")
        case .becameStale: L("Went stale")
        case .noLongerStale: L("Checking in again")
        case .fileVaultOff: L("FileVault turned off")
        case .fileVaultStoppedReporting: L("FileVault stopped reporting")
        case .osChanged: L("macOS version changed")
        case .patchStarted: L("Patch policy failures started")
        case .patchNoLongerListed: L("Patch policy failures no longer listed")
        }
    }

    /// The banner's title: one whole string per kind, so a translation can order it freely.
    func title(since day: String) -> String {
        switch self {
        case .joined: L("Enrolled since \(day)")
        case .left: L("Removed since \(day)")
        case .becameStale: L("Went stale since \(day)")
        case .noLongerStale: L("Checking in again since \(day)")
        case .fileVaultOff: L("FileVault turned off since \(day)")
        case .fileVaultStoppedReporting: L("FileVault stopped reporting since \(day)")
        case .osChanged: L("macOS version changed since \(day)")
        case .patchStarted: L("Started failing a patch policy since \(day)")
        case .patchNoLongerListed: L("No longer listed as failed since \(day)")
        }
    }

    func count(in part: ComputerChanges) -> Int? {
        switch self {
        case .joined: part.joined
        case .left: part.left
        case .becameStale: part.becameStale
        case .noLongerStale: part.noLongerStale
        case .fileVaultOff: part.fileVaultOff
        case .fileVaultStoppedReporting: part.fileVaultStoppedReporting
        case .osChanged: part.osChanged
        case .patchStarted, .patchNoLongerListed: nil
        }
    }

    func count(in part: PatchChanges) -> Int? {
        switch self {
        case .patchStarted: part.startedFailing
        case .patchNoLongerListed: part.stoppedFailing
        default: nil
        }
    }
}

/// The two snapshots behind one count, and the rule the count was taken under, so the
/// Devices list can rebuild the same list. Travels inside a `DeviceQuery` link.
struct ChangeFilter: Sendable, Hashable, Codable {
    var kind: ChangeKind
    var currentStamp: String
    var baselineStamp: String
    /// The `computers` file a patch count's dropped pairs were checked against.
    var computersStamp: String?
    var fileVaultRule: String?
    var staleDays: Int?
    var staleBasis: [String]?
    /// The scope the count was taken under (`ComputerChanges.scope`); nil is the whole fleet.
    var scope: String?

    /// Nil for a count of 0 or not measured, an unreadable baseline, or a stamp that is not a
    /// snapshot stamp (it names a file, so it is never trusted as a path).
    static func from(_ part: ComputerChanges, kind: ChangeKind) -> ChangeFilter? {
        guard !kind.isPatch, part.baselineUnreadable != true,
              let count = kind.count(in: part), count > 0,
              let current = validStamp(part.currentStamp),
              let baseline = validStamp(part.baselineStamp) else { return nil }
        return ChangeFilter(
            kind: kind, currentStamp: current, baselineStamp: baseline,
            fileVaultRule: part.fileVaultRule, staleDays: part.staleDays,
            staleBasis: part.staleBasis, scope: part.scope)
    }

    /// Nil also without a `computers_stamp`, which summaries before B2c lack.
    static func from(_ part: PatchChanges, kind: ChangeKind) -> ChangeFilter? {
        guard kind.isPatch, let count = kind.count(in: part), count > 0,
              let current = validStamp(part.currentStamp),
              let baseline = validStamp(part.baselineStamp),
              let computers = validStamp(part.computersStamp) else { return nil }
        return ChangeFilter(
            kind: kind, currentStamp: current, baselineStamp: baseline,
            computersStamp: computers)
    }

    private static func validStamp(_ stamp: String?) -> String? {
        guard let stamp, PatchReleaseDateService.stampDate(stamp) != nil else { return nil }
        return stamp
    }

    var baselineDate: Date? { PatchReleaseDateService.stampDate(baselineStamp) }

    /// This filter with another kind of the same pair; the cache holds every kind of a pair.
    func with(kind: ChangeKind) -> ChangeFilter {
        var copy = self
        copy.kind = kind
        return copy
    }

    var json: String? {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) }
    }

    init?(json: String) {
        guard let decoded = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)),
              Self.validStamp(decoded.currentStamp) != nil,
              Self.validStamp(decoded.baselineStamp) != nil,
              decoded.computersStamp.map({ Self.validStamp($0) != nil }) ?? !decoded.kind.isPatch
        else { return nil }
        self = decoded
    }

    init(
        kind: ChangeKind, currentStamp: String, baselineStamp: String,
        computersStamp: String? = nil, fileVaultRule: String? = nil, staleDays: Int? = nil,
        staleBasis: [String]? = nil, scope: String? = nil
    ) {
        self.kind = kind
        self.currentStamp = currentStamp
        self.baselineStamp = baselineStamp
        self.computersStamp = computersStamp
        self.fileVaultRule = fileVaultRule
        self.staleDays = staleDays
        self.staleBasis = staleBasis
        self.scope = scope
    }
}

/// A Mac a change list names: by Jamf ID, then serial, never by name.
struct MacKey: Sendable, Hashable {
    var jamfID: String?
    var serial: String?
}

struct ChangeFilterResult: Sendable, Equatable {
    enum Outcome: Sendable, Equatable {
        case macs([MacKey])
        case left([ComputerDates])
        case fileGone
        case unreadable(ComputerChanges.UnreadableReason)
        /// `jamf_cli.data_dir` is refused on this Mac, so nothing was read.
        case refused
        case cancelled
    }

    var outcome: Outcome
    /// The rule this kind depends on differs from the one the count was taken under.
    var ruleChanged: Bool = false
    /// Patch kinds: the policy failures behind the Macs, which is what the stored count holds.
    var failures: Int?
    /// Set when the folder is on shared storage and a file was missing: not cached.
    var mayChange = false
    /// Days (`yyyy-MM-dd`) whose Macs the scope placed by the `computers` rows alone, as the
    /// count was taken. Empty with the switch off.
    var unkeyedDays: [String] = []

    /// An outcome a retry cannot change. An undecodable read also covers a read error or a
    /// refused link, which can clear, so it is not.
    var isStable: Bool {
        switch outcome {
        case .macs, .left, .fileGone, .unreadable(.tooLarge): true
        case .unreadable(.undecodable), .unreadable(.readError), .refused, .cancelled: false
        }
    }
}

/// Finds the records a change list names, with `ComputerDateIndex`'s rules: an identifier two
/// keys share finds neither, and a serial never matches a record whose Jamf ID differs.
struct ChangeMatch: Sendable {
    private let index: ComputerDateIndex
    private let keyCount: Int

    init(_ keys: [MacKey]) {
        let unique = Array(Set(keys))
        index = ComputerDateIndex(unique.map { ComputerDates(jamfID: $0.jamfID, serial: $0.serial) })
        keyCount = unique.count
    }

    func contains(_ record: DeviceInventoryRecord) -> Bool {
        index.match(jamfID: record.jamfID, serial: record.serial) != nil
    }

    /// The keys no record matched: Macs from that comparison missing from today's list.
    func unmatchedCount(in records: [DeviceInventoryRecord]) -> Int {
        var matched = Set<ComputerDates>()
        for record in records {
            if let key = index.match(jamfID: record.jamfID, serial: record.serial) {
                matched.insert(key)
            }
        }
        return keyCount - matched.count
    }
}
