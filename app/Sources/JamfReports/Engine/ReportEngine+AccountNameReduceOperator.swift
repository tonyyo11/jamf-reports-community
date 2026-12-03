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
        /// Nothing changed: names are kept, config.yaml does not decode, or the lock is not held.
        case notRun
        /// Another Mac holds the shared-workspace claim; nothing changed.
        case peerClaim(host: String)
    }

    struct OperatorReduceDependencies: Sendable {
        var hold: @Sendable (
            _ body: @Sendable () async throws -> OperatorReduceOutcome
        ) async throws -> OperatorReduceOutcome
        var acquireClaim: @Sendable (_ profile: String) -> SharedWorkspace.ClaimDecision
        var releaseClaim: @Sendable (_ profile: String) -> Void
        var claimRenewal: TimeInterval = WorkspaceMergeExecutor.claimRenewal
        var walk: SnapshotRewriteWalk.Dependencies = .live
        var appSupport: URL

        /// `holdingTickLock(purpose: .reduce)` and the claim as the merge takes it.
        static var live: OperatorReduceDependencies {
            OperatorReduceDependencies(
                hold: { body in try await CLIBridge.holdingTickLock(purpose: .reduce, body) },
                acquireClaim: {
                    SharedWorkspace.acquire(
                        profile: $0, operation: reduceClaimOperation,
                        ttl: WorkspaceMergeExecutor.claimTTL)
                },
                releaseClaim: { SharedWorkspace.release(profile: $0) },
                appSupport: AppSupport.directory())
        }
    }

    /// The Config Doctor action (W9 PR 8, R1): one `reduceAccountNames(mode: .operator)` pass a
    /// person confirmed, for a workspace other Macs may read. In order: the tick lock under
    /// `HoldPurpose.reduce` (refused like a collect while another hold or a tick runs); nothing
    /// more without it or when the pass would refuse (`accountNameReduceAllowed`); the
    /// shared-workspace claim (`reduceClaimOperation`, the merge's TTL), refused while another
    /// Mac holds a live one; this Mac's own record, started (`ownAccountNameRecord`, Application
    /// Support, since a peer can plant one in the workspace); the pass, with no budget, stopping
    /// before the next file on Stop, when the hold no longer holds the lock, or when a renewal
    /// (every `claimRenewal`, from progress) answers anything but `.acquire`; then the own record
    /// is updated and the claim released.
    static func reduceAccountNamesForOperator(
        workspace: WorkspaceID, run: AccountNameReduceRun,
        deps: OperatorReduceDependencies = .live,
        onLine: @escaping @Sendable (CLIBridge.LogLine) -> Void
    ) async throws -> OperatorReduceOutcome {
        try await deps.hold {
            // A refused pass (no lock, names kept, config.yaml unreadable) takes no claim.
            guard TickLock.bodyHoldsLock,
                  accountNameReduceAllowed(workspace: workspace, mode: .operator)
            else { return .notRun }
            let profile = workspace.name
            if case .blocked(let peer) = deps.acquireClaim(profile) {
                return .peerClaim(host: peer.host.display)
            }
            defer { deps.releaseClaim(profile) }
            let start = Date()
            let own = ownAccountNameRecordURL(workspace: profile, appSupport: deps.appSupport)
            // Started before the first file, so a crash mid-pass leaves it incomplete.
            writeOwnAccountNameRecord(AccountNameReduceRecord(startedAt: start), to: own)
            var renewed = start
            var lostClaim = false
            let record = reduceAccountNames(
                workspace: workspace, mode: .operator, now: start,
                shouldStop: { run.stopRequested || lostClaim },
                walkDependencies: deps.walk,
                progress: { record in
                    run.report(record)
                    guard Date().timeIntervalSince(renewed) >= deps.claimRenewal else { return }
                    renewed = Date()
                    // Anything but this Mac's own claim (it slept past the TTL): stop.
                    if deps.acquireClaim(profile) != .acquire { lostClaim = true }
                },
                onLine: onLine)
            guard let record else { return .notRun }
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
    /// when this Mac's own record is complete and started in the same second.
    static func trustedAccountNameRecord(
        _ shared: AccountNameReduceRecord?, own: AccountNameReduceRecord?
    ) -> AccountNameReduceRecord? {
        guard var record = shared else { return nil }
        let sameRun = own.map {
            Int($0.startedAt.timeIntervalSince1970) == Int(record.startedAt.timeIntervalSince1970)
        } ?? false
        record.complete = record.complete && sameRun && own?.complete == true
        return record
    }
}
