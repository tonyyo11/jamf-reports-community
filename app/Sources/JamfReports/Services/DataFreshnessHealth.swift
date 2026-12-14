import Foundation

/// One snapshot kind that is not keeping up with its tier cadence.
///
/// The twin of `AutomationHealthIssue`: that one asks "did the schedule fire?",
/// this one asks "did the data actually land?". A run can fire, exit 0, and
/// still leave a kind months stale — `ReportEngine.collect` warns and falls
/// back to cache on a per-kind failure, which never reaches the run's exit
/// code. Without this evaluator that degradation is only visible on whichever
/// screen happens to read that kind.
struct DataFreshnessIssue: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable {
        /// The kind's last success is far past its cadence (or it never landed).
        case stale
        /// The kind failed on consecutive collect attempts.
        case failing
    }

    var id: String { "\(kind.rawValue):\(snapshotKind)" }
    let snapshotKind: String
    let tier: CollectionTier
    let kind: Kind
    /// Last successful fetch, or nil when the kind has never landed.
    let lastSuccess: Date?
    /// Consecutive failed attempts recorded by `StateFileStore`.
    let consecutiveFailures: Int
    let lastFailure: Date?
    /// The newest failure's classified cause, when one was recorded.
    var cause: FailureCause? = nil

    /// Never attempted on this workspace: no success AND no failure recorded.
    /// A property rather than a `Kind` case because views switch over `kind`.
    var neverCollected: Bool { lastSuccess == nil && lastFailure == nil }

    /// Plain-language reason for the banner and the Automation health card.
    var summary: String {
        switch kind {
        case .failing:
            return consecutiveFailures == 1
                ? L("\(snapshotKind) has failed \(consecutiveFailures) collect attempt in a row")
                : L("\(snapshotKind) has failed \(consecutiveFailures) collect attempts in a row")
        case .stale:
            guard let lastSuccess else {
                return L("\(snapshotKind) has never been collected successfully")
            }
            let days = max(0, Int(Date().timeIntervalSince(lastSuccess) / 86_400))
            return L("\(snapshotKind) last landed \(days)d ago (expected every \(tier.cadenceLabel))")
        }
    }
}

/// Per-kind collection state read off disk, fed to the pure evaluator.
struct KindCollectionState: Sendable, Equatable {
    let kind: String
    let lastSuccess: Date?
    let consecutiveFailures: Int
    let lastFailure: Date?
    /// The newest failure's classified cause, when one was recorded.
    var cause: FailureCause? = nil
}

/// Pure evaluator for per-kind data freshness. No I/O — the caller reads
/// `StateFileStore` and passes the states in, same contract as
/// `AutomationHealth.evaluate`.
enum DataFreshnessHealth {

    /// How many cadence periods a kind may fall behind before it is called
    /// stale. One missed cycle is normal (a slow night, a cadence boundary);
    /// three consecutive misses is a pattern. Resolves to 36h / 6d / 21d for
    /// the refresh / inventory / scan tiers.
    static let staleCadenceMultiple: Double = 3

    /// Consecutive failures before a kind is called failing. One blip is a
    /// transient server hiccup — the in-run retry in `ReportEngine.collect`
    /// already absorbs those — so alerting on the first is noise.
    static let failingThreshold = 2

    /// The Protect snapshot kinds `protectCollect` writes. They are not in `CollectionTier`
    /// (planning and the refresh coordinator read that map), so freshness gives them the
    /// refresh tier here: `CollectRouter` runs Protect after a Pro refresh collect.
    static let protectKinds: [String] = ReportEngine.protectCommandMatrix(profile: "").map(\.kind)

    /// The Jamf Security Cloud kinds `securityCollect` writes; judged on the refresh tier's
    /// cadence like Protect's, since `CollectRouter` runs it after a refresh collect.
    static let securityCloudKinds: [String] = ReportEngine.securityCommandMatrix(profile: "")
        .map(\.kind)

    /// The Jamf School kinds `schoolCollect` records, less `school-blueprints` (it needs Platform
    /// fields, so a School profile without them is not failing). `planSchoolCollect` runs them
    /// at the refresh cadence.
    static let schoolKinds: [String] = ReportEngine.schoolCommandMatrix(profile: "").map(\.kind)
        .filter { $0 != ReportEngine.schoolBlueprintsKind }

    /// The tier whose cadence judges `kind` and whose collect remediates it.
    static func tier(forKind kind: String) -> CollectionTier? {
        CollectionTier.tier(forReport: kind)
            ?? ((protectKinds + securityCloudKinds + schoolKinds).contains(kind) ? .refresh : nil)
    }

    /// Evaluate one pass. `now` is injected for deterministic tests.
    ///
    /// A kind is reported at most once: `.failing` wins over `.stale`, because
    /// a repeatedly-failing kind is stale *for a known reason* and the operator
    /// should see the cause, not the symptom.
    ///
    /// `hasCollectedBefore` guards the never-collected case. On a fresh
    /// workspace every kind is nil and the honest answer is "nothing has run
    /// yet", not thirty alarms; once any kind has landed, a known kind that
    /// still has no success is a real gap (a field report's `update-device-failures`).
    static func evaluate(
        states: [KindCollectionState],
        hasCollectedBefore: Bool,
        now: Date = Date()
    ) -> [DataFreshnessIssue] {
        states.compactMap { state in
            guard let tier = tier(forKind: state.kind) else { return nil }

            if state.consecutiveFailures >= failingThreshold {
                return DataFreshnessIssue(
                    snapshotKind: state.kind, tier: tier, kind: .failing,
                    lastSuccess: state.lastSuccess,
                    consecutiveFailures: state.consecutiveFailures,
                    lastFailure: state.lastFailure, cause: state.cause
                )
            }

            guard let lastSuccess = state.lastSuccess else {
                guard hasCollectedBefore else { return nil }
                return DataFreshnessIssue(
                    snapshotKind: state.kind, tier: tier, kind: .stale,
                    lastSuccess: nil,
                    consecutiveFailures: state.consecutiveFailures,
                    lastFailure: state.lastFailure, cause: state.cause
                )
            }

            guard now.timeIntervalSince(lastSuccess) >= tier.staleAfter else { return nil }
            return DataFreshnessIssue(
                snapshotKind: state.kind, tier: tier, kind: .stale,
                lastSuccess: lastSuccess,
                consecutiveFailures: state.consecutiveFailures,
                lastFailure: state.lastFailure, cause: state.cause
            )
        }
        .sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind == .failing }
            return lhs.snapshotKind < rhs.snapshotKind
        }
    }

    /// Tiers that need a re-collect to clear `issues`. The remediation pass
    /// collects by tier because that is the only granularity
    /// `ReportEngine.collect` accepts.
    static func tiersToRemediate(_ issues: [DataFreshnessIssue]) -> Set<CollectionTier> {
        Set(issues.map(\.tier))
    }
}

extension CollectionTier {
    /// How old this tier's data may get before it reads as stale: three missed collects. The
    /// one rule behind the health banner, every screen's stale banner and freshness chips
    /// (`CacheSource.from(snapshotDate:kind:)`) and the Overview's heavy-tier prompt.
    var staleAfter: TimeInterval {
        Double(intervalSeconds) * DataFreshnessHealth.staleCadenceMultiple
    }

    /// Human cadence for issue copy ("every 12h"), derived from the one
    /// source of truth so a tier retune can never desync the message.
    var cadenceLabel: String {
        let hours = intervalSeconds / 3_600
        if hours >= 24 {
            let days = hours / 24
            return days == 1 ? L("1 day") : L("\(days) days")
        }
        return "\(hours)h"
    }
}
