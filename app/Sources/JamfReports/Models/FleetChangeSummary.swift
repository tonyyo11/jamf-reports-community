import Foundation

/// What changed since the newest earlier-day snapshot, stored in the daily summary (wave B2).
/// Each part is decoded on its own, so one malformed part costs that part only.
struct FleetChangeSummary: Codable, Sendable, Equatable {
    var computers: ComputerChanges?
    var benchmarks: BenchmarkChanges?
    var patch: PatchChanges?

    private enum CodingKeys: String, CodingKey { case computers, benchmarks, patch }

    init(
        computers: ComputerChanges? = nil, benchmarks: BenchmarkChanges? = nil,
        patch: PatchChanges? = nil
    ) {
        self.computers = computers
        self.benchmarks = benchmarks
        self.patch = patch
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        computers = try? container.decodeIfPresent(ComputerChanges.self, forKey: .computers)
        benchmarks = try? container.decodeIfPresent(BenchmarkChanges.self, forKey: .benchmarks)
        patch = try? container.decodeIfPresent(PatchChanges.self, forKey: .patch)
    }

    var isEmpty: Bool { computers == nil && benchmarks == nil && patch == nil }

    /// Each part this summary measured replaces the older one; one it did not keeps it.
    func filling(from older: FleetChangeSummary?) -> FleetChangeSummary {
        FleetChangeSummary(
            computers: computers ?? older?.computers,
            benchmarks: benchmarks ?? older?.benchmarks,
            patch: patch ?? older?.patch)
    }

    /// Without the Mac part, for a day whose Macs were counted over other devices (a change of
    /// scope, or every Mac left out); compliance rules and patch policies are not Macs. Nil when
    /// no part is left.
    var withoutComputers: FleetChangeSummary? {
        let rest = FleetChangeSummary(benchmarks: benchmarks, patch: patch)
        return rest.isEmpty ? nil : rest
    }

    /// Drops a part whose numbers cannot be true (a hand edit, a peer's bad write); nil when
    /// no part is left.
    func validated() -> FleetChangeSummary? {
        let result = FleetChangeSummary(
            computers: computers.flatMap { $0.isValid ? $0 : nil },
            benchmarks: benchmarks.flatMap { $0.isValid ? $0 : nil },
            patch: patch.flatMap { $0.isValid ? $0 : nil })
        return result.isEmpty ? nil : result
    }

    static func inRange(_ counts: [Int?]) -> Bool {
        counts.allSatisfy { ($0 ?? 0) >= 0 && ($0 ?? 0) <= SummaryJSONParser.maxSummaryNumber }
    }

    /// The day (`yyyy-MM-dd`) a snapshot stamp (`yyyyMMdd'T'HHmmss`) names, read from its text:
    /// the stamp is a local wall-clock time with no zone, and parsing it would drop a time
    /// inside an hour the reader's zone skips. Nil when the text is not a stamp of a real day.
    static func day(ofStamp stamp: String?) -> String? {
        let bytes = Array((stamp ?? "").utf8)
        guard bytes.count == 15, bytes[8] == UInt8(ascii: "T"),
              bytes.enumerated().allSatisfy({ $0.offset == 8 || (48...57).contains($0.element) })
        else { return nil }
        let digits = String(decoding: bytes[0..<8], as: UTF8.self)
        let day = "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(2))-\(digits.suffix(2))"
        return ComputerChanges.isDay(day) ? day : nil
    }
}

/// The Mac half: `SnapshotFleetDrift` between this run's `computers` snapshot and the newest
/// earlier-day one. A nil count was not measured, never 0.
struct ComputerChanges: Codable, Sendable, Equatable {
    /// Why a snapshot could not be read. A value this build does not know (a later build's)
    /// reads as `readError`, so the part still decodes.
    enum UnreadableReason: String, Codable, Sendable {
        case tooLarge = "too_large", undecodable, readError = "read_error"

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Self(rawValue: raw) ?? .readError
        }
    }

    var currentStamp: String?
    var baselineStamp: String?
    var currentCount: Int?
    var priorCount: Int?
    var staleDays: Int?
    var staleBasis: [String]?
    /// `SecurityControlPolicy.fileVaultFingerprint` when the counts were taken.
    var fileVaultRule: String?
    var baselineUnreadable: Bool?
    var baselineUnreadableReason: UnreadableReason?
    var largeChangePercent: Int?
    var joined: Int?
    var left: Int?
    /// Macs that turned unmanaged since the baseline, and Macs counted again: moved by the
    /// scope, neither enrolled nor removed. Nil with the switch off.
    var leftScope: Int?
    var enteredScope: Int?
    var osChanged: Int?
    var becameStale: Int?
    var noLongerStale: Int?
    var fileVaultOff: Int?
    var fileVaultStoppedReporting: Int?
    var unidentified: Int?
    var ambiguous: Int?
    /// `RecordedFleetScope.unmanagedOut` when the counts left out the Macs marked unmanaged;
    /// nil for the whole fleet. The list behind a count is rebuilt under the same scope.
    var scope: String?
    /// Days (`yyyy-MM-dd`) whose Macs the scope placed by the `computers` rows alone, for want of
    /// a readable device-compliance file; nil when none. At most the two days compared, and
    /// read only with a `scope` and as one of those two stamps' days.
    var unkeyedDays: [String]?

    private enum CodingKeys: String, CodingKey {
        case scope
        case currentStamp = "current_stamp", baselineStamp = "baseline_stamp"
        case currentCount = "current_count", priorCount = "prior_count"
        case staleDays = "stale_days", staleBasis = "stale_basis"
        case fileVaultRule = "filevault_rule", baselineUnreadable = "baseline_unreadable"
        case baselineUnreadableReason = "baseline_unreadable_reason"
        case largeChangePercent = "large_change_percent"
        case joined, left, osChanged = "os_changed", becameStale = "became_stale"
        case leftScope = "left_scope", enteredScope = "entered_scope"
        case noLongerStale = "no_longer_stale", fileVaultOff = "filevault_off"
        case fileVaultStoppedReporting = "filevault_stopped_reporting"
        case unidentified, ambiguous
        case unkeyedDays = "unkeyed_days"
    }

    /// A day as the summary writes it: ASCII `yyyy-MM-dd` that is a real date. The digest prints
    /// these into a webhook card and a summary can come from a peer, so the formatter alone
    /// (which reads line breaks, bidi controls and other scripts' digits as a day) is not enough.
    static func isDay(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        let shaped = bytes.count == 10 && bytes.enumerated().allSatisfy { index, byte in
            index == 4 || index == 7 ? byte == UInt8(ascii: "-") : (48...57).contains(byte)
        }
        let format = SummaryJSONParser.dateFormatter
        guard shaped, let date = format.date(from: text) else { return false }
        return format.string(from: date) == text
    }

    /// A day claimed as placed by the computers list alone is one of the two days this summary
    /// compares, under a scope; an empty list claims no day.
    private var unkeyedDaysAreOwn: Bool {
        guard let unkeyedDays, !unkeyedDays.isEmpty else { return true }
        let own = [currentStamp, baselineStamp].compactMap { FleetChangeSummary.day(ofStamp: $0) }
        return scope != nil && unkeyedDays.count <= 2
            && unkeyedDays.allSatisfy { Self.isDay($0) && own.contains($0) }
    }

    private var changeCounts: [Int?] {
        [joined, left, leftScope, enteredScope, osChanged, becameStale, noLongerStale, fileVaultOff,
         fileVaultStoppedReporting, unidentified, ambiguous]
    }

    /// An unreadable baseline carries no counts; otherwise joined and left need both totals
    /// and cannot exceed the larger; no count is negative or past `maxSummaryNumber`.
    var isValid: Bool {
        let all = changeCounts + [currentCount, priorCount, staleDays, largeChangePercent]
        guard FleetChangeSummary.inRange(all) else { return false }
        guard unkeyedDaysAreOwn else { return false }
        if baselineUnreadable == true { return changeCounts.allSatisfy { $0 == nil } }
        guard joined != nil || left != nil else { return true }
        guard let currentCount, let priorCount else { return false }
        let bound = max(currentCount, priorCount)
        return (joined ?? 0) <= bound && (left ?? 0) <= bound
    }
}

/// Compliance Benchmark rules that went from passing everywhere to failing somewhere.
struct BenchmarkChanges: Codable, Sendable, Equatable {
    var currentStamp: String?
    var baselineStamp: String?
    var newlyFailing: Int?
    var notCompared: Int?
    /// A `compliance-rules` file of the pair is there but could not be read: no counts.
    var baselineUnreadable: Bool?
    var baselineUnreadableReason: ComputerChanges.UnreadableReason?

    private enum CodingKeys: String, CodingKey {
        case currentStamp = "current_stamp", baselineStamp = "baseline_stamp"
        case newlyFailing = "newly_failing", notCompared = "not_compared"
        case baselineUnreadable = "baseline_unreadable"
        case baselineUnreadableReason = "baseline_unreadable_reason"
    }

    var isValid: Bool {
        guard FleetChangeSummary.inRange([newlyFailing, notCompared]) else { return false }
        return baselineUnreadable != true || (newlyFailing == nil && notCompared == nil)
    }
}

/// Patch policy failures between two scans. `stopped_failing` is a pair jamf-cli no longer
/// lists as failed, which is not the same as fixed (see `PatchFailureDrift`).
struct PatchChanges: Codable, Sendable, Equatable {
    var currentStamp: String?
    var baselineStamp: String?
    var startedFailing: Int?
    var stoppedFailing: Int?
    var leftOut: Int?
    var notInComputers: Int?
    /// The stamp of the `computers` file the dropped pairs were checked against, so the
    /// Devices list can rebuild the same lists.
    var computersStamp: String?
    /// A scan of the pair, or the computers file, is there but could not be read: no counts.
    var baselineUnreadable: Bool?
    var baselineUnreadableReason: ComputerChanges.UnreadableReason?

    private enum CodingKeys: String, CodingKey {
        case currentStamp = "current_stamp", baselineStamp = "baseline_stamp"
        case computersStamp = "computers_stamp"
        case startedFailing = "started_failing", stoppedFailing = "stopped_failing"
        case leftOut = "left_out", notInComputers = "not_in_computers"
        case baselineUnreadable = "baseline_unreadable"
        case baselineUnreadableReason = "baseline_unreadable_reason"
    }

    var isValid: Bool {
        let counts = [startedFailing, stoppedFailing, leftOut, notInComputers]
        guard FleetChangeSummary.inRange(counts) else { return false }
        return baselineUnreadable != true || counts.allSatisfy { $0 == nil }
    }
}
