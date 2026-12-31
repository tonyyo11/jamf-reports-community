import Foundation
import Synchronization

extension ReportEngine {

    /// The shared-workspace claim's operation while the operator's pass runs.
    static let reduceClaimOperation = "reduce-account-names"

    /// One operator pass in flight: its counts so far and the Stop request. The pass runs off the
    /// main actor; the Config Doctor row reads this on a timer.
    final class AccountNameReduceRun: Sendable {
        let profile: String
        private let state = Mutex<(record: AccountNameReduceRecord?, stop: Bool)>((nil, false))

        init(profile: String) { self.profile = profile }

        var record: AccountNameReduceRecord? { state.withLock { $0.record } }
        var stopRequested: Bool { state.withLock { $0.stop } }
        func requestStop() { state.withLock { $0.stop = true } }
        fileprivate func report(_ record: AccountNameReduceRecord) {
            state.withLock { $0.record = record }
        }
    }

    enum OperatorReduceOutcome: Equatable, Sendable {
        /// The pass ran; `complete` says whether it finished.
        case ran(AccountNameReduceRecord)
        /// The pass would refuse (`accountNameReduceRefusal`); nothing changed, no claim taken.
        case refused(AccountNameReduceRefusal)
        /// The hold does not hold the tick lock (it could not be written, or was given up).
        case lockNotHeld
        /// Another Mac holds the shared-workspace claim; nothing changed.
        case peerClaim(host: String)
    }

    struct OperatorReduceDependencies: Sendable {
        var hold: @Sendable (
            _ body: @Sendable () async throws -> OperatorReduceOutcome
        ) async throws -> OperatorReduceOutcome
        /// Takes the shared-workspace claim; `.blocked` names the peer.
        var acquireClaim: @Sendable (_ profile: String) -> SharedWorkspace.ClaimDecision
        /// Holds the taken claim: renewed on its own timer, `onLost` once it is no longer this
        /// Mac's (never recreated), released by `end()`.
        var holdClaim: @Sendable (
            _ profile: String, _ every: TimeInterval, _ onLost: @escaping @Sendable () -> Void
        ) -> SharedWorkspace.ClaimHold
        var claimRenewal: TimeInterval = WorkspaceMergeExecutor.claimRenewal
        var walk: SnapshotRewriteWalk.Dependencies = .live
        var appSupport: URL

        /// `holdingTickLock(purpose: .reduce)` and the claim as the merge takes it, held through
        /// `SharedWorkspace.ClaimHold` as a collect's is.
        static var live: OperatorReduceDependencies {
            OperatorReduceDependencies(
                hold: { body in try await CLIBridge.holdingTickLock(purpose: .reduce, body) },
                acquireClaim: {
                    SharedWorkspace.acquire(
                        profile: $0, operation: reduceClaimOperation,
                        ttl: WorkspaceMergeExecutor.claimTTL)
                },
                holdClaim: { profile, every, onLost in
                    SharedWorkspace.ClaimHold(
                        profile: profile, operation: reduceClaimOperation, holds: true,
                        ttl: WorkspaceMergeExecutor.claimTTL, every: every, onLost: onLost)
                },
                appSupport: AppSupport.directory())
        }
    }

    private final class ClaimLost: Sendable {
        let value = Mutex(false)
    }

    /// The Config Doctor action (W9 PR 8, R1): one `reduceAccountNames(mode: .operator)` pass a
    /// person confirmed, for a workspace other Macs may read. In order: the tick lock under
    /// `HoldPurpose.reduce` (refused like a collect while another hold or a tick runs); nothing
    /// more without it (`lockNotHeld`) or when the pass would refuse (`refused`, the reason
    /// from `accountNameReduceRefusal`); the shared-workspace claim (`reduceClaimOperation`, the
    /// merge's TTL), refused while another Mac holds a live one, then held through
    /// `ClaimHold`; this Mac's own record, started (`ownAccountNameRecord`, Application Support,
    /// since a peer can plant one in the workspace); the pass, with no budget, stopping before
    /// the next file on Stop. Its `stillHolds` is false once the hold gave up the lock or the
    /// claim's renewal found it no longer this Mac's, so nothing more is written to the
    /// workspace then. Last, the own record is updated and the claim released.
    static func reduceAccountNamesForOperator(
        workspace: WorkspaceID, confirmedMerged: Set<String>?, run: AccountNameReduceRun,
        deps: OperatorReduceDependencies = .live,
        onLine: @escaping @Sendable (CLIBridge.LogLine) -> Void
    ) async throws -> OperatorReduceOutcome {
        try await deps.hold {
            guard TickLock.bodyHoldsLock else { return .lockNotHeld }
            // A refused pass takes no claim.
            if let refusal = accountNameReduceRefusal(workspace: workspace, mode: .operator) {
                return .refused(refusal)
            }
            let profile = workspace.name
            if case .blocked(let peer) = deps.acquireClaim(profile) {
                return .peerClaim(host: peer.host.display)
            }
            let lost = ClaimLost()
            let claim = deps.holdClaim(profile, deps.claimRenewal) {
                lost.value.withLock { $0 = true }
            }
            defer { claim.end() }
            let start = Date()
            let own = ownAccountNameRecordURL(workspace: profile, appSupport: deps.appSupport)
            // Started before the first file, so a crash mid-pass leaves it incomplete.
            writeOwnAccountNameRecord(AccountNameReduceRecord(startedAt: start), to: own)
            let record = reduceAccountNames(
                workspace: workspace, mode: .operator, appSupport: deps.appSupport, now: start,
                shouldStop: { run.stopRequested },
                stillHolds: { TickLock.bodyHoldsLock && !lost.value.withLock { $0 } },
                walkDependencies: deps.walk, confirmedMerged: confirmedMerged,
                progress: { run.report($0) },
                onLine: onLine)
            guard let record else {
                return accountNameReduceRefusal(workspace: workspace, mode: .operator)
                    .map(OperatorReduceOutcome.refused) ?? .lockNotHeld
            }
            run.report(record)
            writeOwnAccountNameRecord(record, to: own)
            return .ran(record)
        }
    }

    private static let ownRecordCoder: (encoder: JSONEncoder, decoder: JSONDecoder) = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (encoder, decoder)
    }()

    /// `<appSupport>/account-names-<workspace>.json`: per Mac, never in the workspace.
    static func ownAccountNameRecordURL(workspace: String, appSupport: URL) -> URL {
        appSupport.appendingPathComponent(
            "account-names-\(ProfileName.pathComponent(workspace)).json")
    }

    private static func writeOwnAccountNameRecord(_ record: AccountNameReduceRecord, to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try AtomicInstall.write(ownRecordCoder.encoder.encode(record), to: url, mode: 0o600)
        } catch {
            let reason = error.englishDescription
            AppLogger.collect.warning(
                "account names: this Mac's record not written: \(reason, privacy: .private)")
        }
    }

    /// The record of this Mac's last operator pass on `workspace`, nil when none.
    static func ownAccountNameRecord(
        workspace: String, appSupport: URL = AppSupport.directory()
    ) -> AccountNameReduceRecord? {
        BoundedFile.stateData(ownAccountNameRecordURL(workspace: workspace, appSupport: appSupport))
            .flatMap { try? ownRecordCoder.decoder.decode(AccountNameReduceRecord.self, from: $0) }
    }

    /// On shared storage a peer can write the workspace's record: it counts as complete only
    /// when this Mac's own record is complete and started in the same second, and which folders
    /// were covered (`seen`) and how many wait are taken from this Mac's record.
    static func trustedAccountNameRecord(
        _ shared: AccountNameReduceRecord?, own: AccountNameReduceRecord?
    ) -> AccountNameReduceRecord? {
        guard var record = shared else { return nil }
        let sameRun = own.map {
            Int($0.startedAt.timeIntervalSince1970) == Int(record.startedAt.timeIntervalSince1970)
        } ?? false
        record.complete = record.complete && sameRun && own?.complete == true
            && (own?.version ?? 0) >= accountNameReducerVersion
        record.seen = own?.seen
        record.waiting = sameRun && own?.onlyWaits == true ? own?.waiting : nil
        return record
    }
}
