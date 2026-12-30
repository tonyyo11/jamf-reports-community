import CryptoKit
import Foundation
import Synchronization

// MARK: - Webhook fact assembly (detail-mode reduction + egress redaction)
//
// These three fact builders are top-level (not namespaced) so both the
// scheduled-run senders below and `WebhookNotifierTests` can call them
// directly. Moving them changes no behavior — the payloads are byte-identical
// to the pre-extraction HeadlessRun.swift versions.

/// Facts for a success/partial digest. `full` mode is byte-identical to the
/// pre-2.6 payload (Profile/Run/Status, plus "Sheets failed" and "Report" when
/// present). `minimal` keeps ONLY Profile/Run/Status — the report filename
/// embeds the profile + timestamp and the sheet-failure count is dropped so the
/// minimal digest is a doorbell, not a data channel.
func successFacts(
    detail: NotifyConfig.Detail,
    profile: String,
    mode: Schedule.RunMode,
    artifact: String?,
    sheetFailures: Int,
    products: String? = nil,
    scope: String? = nil,
    changes: FleetChangeSummary? = nil,
    proBackup: String? = nil,
    unreadSources: [UnreadSource] = [],
    csvFolderMissing: Bool = false,
    partial: Bool = false,
    sourcesNotCollected: Int = 0
) -> [WebhookNotifier.Fact] {
    let statusValue = partial || sheetFailures > 0 || !unreadSources.isEmpty
        ? "Partial" : "Success"
    var facts: [WebhookNotifier.Fact] = [
        .init(label: "Profile", value: profile),
        .init(label: "Run", value: mode.displayTitle),
        .init(label: "Status", value: statusValue),
    ]
    // A status, not data: a refused folder every day would otherwise read as a success.
    if csvFolderMissing { facts.append(.init(label: "CSV folder", value: "Not written")) }
    // A status too: what a stopped run did not collect.
    if sourcesNotCollected > 0 {
        facts.append(.init(label: "Sources not collected", value: "\(sourcesNotCollected)"))
    }
    guard detail == .full else { return facts }
    if sheetFailures > 0 {
        facts.append(.init(label: "Sheets failed", value: "\(sheetFailures)"))
    }
    if !unreadSources.isEmpty {
        facts.append(.init(
            label: "Sources not read",
            value: unreadSources.map(\.logName).joined(separator: ", ")))
    }
    let given: [(label: String, value: String?)] = [
        ("Report", artifact), ("Products", products), ("Jamf Pro backup", proBackup),
        ("Scope", scope)
    ]
    facts += given.compactMap { fact in
        fact.value.map { WebhookNotifier.Fact(label: fact.label, value: $0) }
    }
    if let changes, let text = ScheduledRunSignals.changesText(changes) {
        facts.append(.init(label: "Changes", value: text))
    }
    return facts
}

/// Facts for a failure digest. `full` mode scrubs the error text through the
/// strictest egress pipeline (credential patterns + full-PII incl. hostnames, and
/// the profile's tenant and environment IDs) before it enters a fact. `minimal`
/// drops the error fact entirely, leaving Profile/Run/Status: Failed with no free text.
func failureFacts(
    detail: NotifyConfig.Detail,
    profile: String,
    mode: Schedule.RunMode,
    errorDescription: String,
    status: String = "Failed",
    scopeIDs: (String) -> [String] = { DiagnosticBundleService.scopeIDs(profile: $0) },
    onHeld: () -> Void = {}
) -> [WebhookNotifier.Fact] {
    var facts: [WebhookNotifier.Fact] = [
        .init(label: "Profile", value: profile),
        .init(label: "Run", value: mode.displayTitle),
        .init(label: "Status", value: status),
    ]
    guard detail == .full else { return facts }
    let (scrubbed, listed) = LogRedactor.noticingGaps {
        LogRedactor.redactedForSharing(errorDescription, profile: profile, scopeIDs: scopeIDs)
    }
    // Sent with no one to tell, so an error whose names could not all be hidden stays here.
    if !listed { onHeld() }
    facts.append(.init(
        label: "Error",
        value: listed ? scrubbed
            : "Not sent: \(LogRedactor.gapCause), so names in the error could not be hidden."))
    return facts
}

/// Facts for a metric-alert digest. `full` mode lists each tripped rule
/// (metric label → message). `minimal` collapses to a single count fact with no
/// metric names, values, thresholds, or dates.
func alertFacts(
    detail: NotifyConfig.Detail,
    profile: String,
    hits: [MetricAlertHit],
    scope: String? = nil
) -> [WebhookNotifier.Fact] {
    guard detail == .full else {
        // A credential is named by neither kind nor ID in minimal detail.
        let rules = hits.filter { $0.credentialKey == nil }
        let credentials = Set(hits.compactMap(\.credentialState))
        let word = rules.count == 1 ? "rule" : "rules"
        var facts: [WebhookNotifier.Fact] = [.init(label: "Profile", value: profile)]
        if !rules.isEmpty || credentials.isEmpty {
            facts.append(.init(label: "Alerts", value: "\(rules.count) \(word) tripped"))
        }
        if credentials.contains("hit") {
            facts.append(.init(label: "Server credential", value: "A server credential is expiring"))
        }
        if credentials.contains("expired") {
            facts.append(.init(label: "Server credential", value: "A server credential has expired"))
        }
        return facts
    }
    var facts: [WebhookNotifier.Fact] = [.init(label: "Profile", value: profile)]
    facts.append(contentsOf: hits.map { .init(label: $0.metricLabel, value: $0.message) })
    if let scope { facts.append(.init(label: "Scope", value: scope)) }
    return facts
}

/// Facts for the daily heartbeat card. `full` adds the newest daily summary's date, so the
/// receiver can see data is current as well as the Mac alive; `minimal` is Profile and Status
/// only. Never a device count or name. `products` names products, never profiles. `proBackup`
/// is `ProBackup.cardValue`: a held Jamf Pro backup, in fixed words. `handBuiltUnreadable` is
/// a wake that could not read `schedules.json`: it ran the managed schedules and skipped the
/// hand-built ones, which the card says rather than reporting the Mac well.
func heartbeatFacts(
    detail: NotifyConfig.Detail, profile: String, newestSummaryDay: String?,
    products: String? = nil, proBackup: String? = nil, handBuiltUnreadable: Bool = false
) -> [WebhookNotifier.Fact] {
    var facts: [WebhookNotifier.Fact] = [
        .init(label: "Profile", value: profile),
        .init(label: "Status", value: handBuiltUnreadable
            ? "Background item ran; hand-built schedules did not (schedules.json cannot be read)"
            : "Background item ran"),
    ]
    if detail == .full {
        facts.append(.init(label: "Newest summary", value: newestSummaryDay ?? "none"))
        if let products { facts.append(.init(label: "Products", value: products)) }
        if let proBackup { facts.append(.init(label: "Jamf Pro backup", value: proBackup)) }
    }
    return facts
}

/// What a headless run prints to stdout for `line`, or nil when the line stays in the run
/// log only (info lines unless `verbose`). Redacted like the log, since a scheduler may
/// capture stdout somewhere less protected.
func scheduledRunEcho(_ line: CLIBridge.LogLine, verbose: Bool) -> String? {
    guard verbose || line.level != .info else { return nil }
    return LogRedactor.redact(line.text)
}

// MARK: - Scheduled-run trust signals (webhook digests + metric alerts)

/// Reusable trust machinery shared by the headless `--scheduled-run` path
/// (`App/HeadlessRun.swift`) and the included `junco` CLI (`CLI/ReportCommands`).
///
/// Extracted verbatim from HeadlessRun.swift so a self-scheduled CLI `collect`/
/// `generate` surfaces the same signals a scheduled run does. Every member is
/// best-effort: a webhook or summary-load failure logs a warning and never
/// throws into (or changes the exit code of) the run.
///
/// Scheduled-run-only context — the fleet dead-man overdue digest and its
/// per-profile notify resolution — deliberately stays in HeadlessRun.swift; it has no
/// meaning for a single CLI invocation.
enum ScheduledRunSignals {

    /// Today's change part for the digest: the stored day dated today (a generate-only run
    /// repeats the morning's part, which is still today's news).
    static func digestChanges(summaries: [DailySummary], today: String) -> FleetChangeSummary? {
        dayDated(today, in: summaries)?.current.changes
    }

    /// The stored day dated `today` and the days up to it, nil when none is. `summaries` ascend
    /// by date. A day dated after `today` has not happened: it is neither this run's figures
    /// nor a prior for them, and it does not hide the day that is today.
    static func dayDated(
        _ today: String, in summaries: [DailySummary]
    ) -> (current: DailySummary, history: [DailySummary])? {
        guard let index = summaries.lastIndex(where: { $0.date == today }) else { return nil }
        return (summaries[index], Array(summaries[...index]))
    }

    /// The run-log line for a stored day dated after `today`, nil when there is none: a clock
    /// that ran ahead on the machine that wrote it, or a file put there, left out of the alerts
    /// and the digest, so it is not found by their silence. `consumer` is the one leaving it out.
    /// `beyondLimit` is the newest day the reader dropped as dated past the 26 h limit
    /// (`TrendStore.readSummariesNoting`), which is no longer among `summaries`.
    static func laterDayNote(
        in summaries: [DailySummary], today: String, by consumer: String,
        beyondLimit: String? = nil
    ) -> String? {
        let date = [summaries.last?.date, beyondLimit].compactMap { $0 }.max()
        guard let date, date > today else { return nil }
        return "[warn] a stored summary is dated \(date), after today (\(today)); "
            + "\(consumer) leaves it out"
    }

    private static func reportLaterDay(
        in summaries: [DailySummary], today: String, by consumer: String,
        beyondLimit: String?, recorder: ScheduledRunRecorder?
    ) {
        guard let note = laterDayNote(
            in: summaries, today: today, by: consumer, beyondLimit: beyondLimit
        ) else { return }
        AppLogger.webhook.warning("\(note, privacy: .private)")
        recorder?.record(note)
    }

    /// The digest's English `Changes` text: counts only, never a device. Parts (Macs, patch,
    /// benchmark rules) are joined with "; " so one part's "not measured" never reads as
    /// another's; the Mac part ends with the sentence naming the days the computers list alone
    /// placed, set after its counts with the same "; ". "No changes" only when every Mac count
    /// was measured and is 0 and nothing else changed ("No Mac changes" when another part
    /// follows); a zero patch or benchmark count is left out. Nil with no part, or only
    /// all-zero patch and benchmark parts.
    static func changesText(_ changes: FleetChangeSummary) -> String? {
        func count(_ value: Int, _ one: String, _ many: String) -> String {
            value == 1 ? "1 \(one)" : "\(value) \(many)"
        }
        var others: [String] = []
        if let patch = changes.patch {
            if patch.baselineUnreadable == true {
                others.append("patch policy failures not measured")
            } else {
                var shown: [String] = []
                if let started = patch.startedFailing, started > 0 {
                    shown.append(count(started, "patch policy failure started",
                                       "patch policy failures started"))
                }
                if let stopped = patch.stoppedFailing, stopped > 0 {
                    shown.append(count(stopped, "patch policy failure no longer listed",
                                       "patch policy failures no longer listed"))
                }
                if !shown.isEmpty { others.append(shown.joined(separator: ", ")) }
            }
        }
        if let benchmarks = changes.benchmarks {
            if benchmarks.baselineUnreadable == true {
                others.append("benchmark rules not measured")
            } else if let newly = benchmarks.newlyFailing, newly > 0 {
                others.append(count(newly, "benchmark rule newly failing",
                                    "benchmark rules newly failing"))
            }
        }
        var parts: [String] = []
        if let computers = changes.computers {
            parts.append(macClause(computers, alone: others.isEmpty))
        }
        parts += others
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    /// The Mac counts, with the counts not measured named last, then the days the computers
    /// list alone placed (`SnapshotFleetDrift.rowsAloneNoteEnglish`) after a semicolon.
    private static func macClause(_ computers: ComputerChanges, alone: Bool) -> String {
        var counts: [(Int?, String)] = [
            (computers.joined, "enrolled"), (computers.left, "removed"),
            (computers.becameStale, "went stale"), (computers.noLongerStale, "came back"),
            (computers.fileVaultOff, "FileVault off"),
            (computers.fileVaultStoppedReporting, "FileVault not reported"),
            (computers.osChanged, "macOS changed"),
        ]
        // Under the unmanaged scope a Mac that turned unmanaged left the counted fleet without
        // being removed, and one counted again returned without being enrolled.
        if computers.scope != nil {
            counts.insert((computers.leftScope, "left scope"), at: 2)
            counts.insert((computers.enteredScope, "back in scope"), at: 3)
        }
        if computers.baselineUnreadable == true || counts.allSatisfy({ $0.0 == nil }) {
            return "Mac changes not measured"
        }
        let shown = counts.compactMap { value, label in
            value.flatMap { $0 > 0 ? "\($0) \(label)" : nil }
        }
        let missing = counts.filter { $0.0 == nil }.map(\.1)
        var clause = shown
        if shown.isEmpty && missing.isEmpty { clause = [alone ? "No changes" : "No Mac changes"] }
        if !missing.isEmpty { clause.append("Mac counts not measured: " + missing.joined(separator: ", ")) }
        let counted = clause.joined(separator: ", ")
        guard let days = computers.unkeyedDays,
              let note = SnapshotFleetDrift.rowsAloneNoteEnglish(days: days) else { return counted }
        return counted + "; " + note
    }

    /// Post the opt-in scheduled-run webhook digest. No-op unless `config.notify`
    /// is enabled with a usable https URL. Best-effort — never affects the run.
    ///
    /// `sheetFailures` > 0 sets Status to "Partial" and appends a "Sheets failed"
    /// fact so degraded runs are not misreported as successes; `unreadSources` (a report
    /// written without them) does the same with a "Sources not read" fact. `recorder`
    /// receives a `[warn]` line when the post fails, making the failure visible
    /// in Run History rather than only in `~/Library/Logs`.
    static func notifyScheduledRun(
        config: ReportConfig?,
        profile: String,
        mode: Schedule.RunMode,
        artifact: String?,
        sheetFailures: Int = 0,
        unreadSources: [UnreadSource] = [],
        csvFolderMissing: Bool = false,
        partial: Bool,
        sourcesNotCollected: Int = 0,
        recorder: ScheduledRunRecorder?,
        now: Date = Date()
    ) async {
        guard let notify = SharedConfigPin.effectiveNotify(config?.notify, profile: profile),
              notify.isUsable else { return }
        var changes: FleetChangeSummary?
        if notify.resolvedDetail == .full {
            let read = TrendStore.readSummariesNoting(profile: profile, now: now)
            let summaries = read.days
            let today = SummaryJSONParser.dateFormatter.string(from: now)
            reportLaterDay(
                in: summaries, today: today, by: "the success digest",
                beyondLimit: read.later, recorder: recorder)
            changes = digestChanges(summaries: summaries, today: today)
        }
        let facts = successFacts(
            detail: notify.resolvedDetail, profile: profile, mode: mode,
            artifact: artifact, sheetFailures: sheetFailures,
            products: EnvironmentProducts.webhookValue(workspace: profile),
            scope: SiteScope.persisted(profile: profile).summary,
            changes: changes,
            proBackup: notify.resolvedDetail == .full ? ProBackup.cardValue(profile: profile) : nil,
            unreadSources: unreadSources, csvFolderMissing: csvFolderMissing, partial: partial,
            sourcesNotCollected: sourcesNotCollected
        )
        let failure = WebhookNotifier.DeliveryFailure()
        let sent = await WebhookNotifier.send(
            config: notify, title: "Scheduled run finished — \(profile)", facts: facts,
            tone: partial || sheetFailures > 0 || !unreadSources.isEmpty ? .warning : .good,
            organization: WebhookNotifier.organization(from: config), failure: failure
        )
        if !sent {
            let message = "[warn] webhook notification failed for '\(profile)': "
                + (failure.reason ?? "unknown")
            fputs(message + "\n", stderr)
            recorder?.record(message)
        }
        noteWebhook(sent ? .sent : .failed, failure: failure)
    }

    /// The failure card's line for a backup that is tried once more (`BackupRetry`).
    static let triedAgainFact = "It is tried once more today, after an hour, if this Mac is on. "
        + "Run History shows how that went."

    /// Post a failure webhook digest for a run that failed before or while generating a
    /// report. The error text is the only free-text egress channel — a network
    /// `errorDescription` can embed the Jamf server hostname — so in `full` mode
    /// it is scrubbed through the strictest pipeline (`LogRedactor` credential
    /// patterns + `DiagnosticRedactor` full-PII pass) before it enters a fact.
    /// `minimal` mode drops the error fact entirely. Best-effort — never throws.
    /// `fallbackNotify` is the `notify:` block read alone, for a run with no decoded config.
    ///
    /// With hourly retries a persistent failure would post every hour, so a `scheduleKey`
    /// (schedule label + profile) allows one card per local day for the same failure
    /// (`failureFingerprint`); a different failure posts, and a failed send stamps nothing so
    /// the next pass retries. The stamp lives in `stateRoot` (this Mac's Application Support),
    /// never in the workspace, which a refused run must leave untouched.
    static func notifyScheduledRunFailure(
        config: ReportConfig?,
        profile: String,
        mode: Schedule.RunMode,
        errorDescription: String,
        recorder: ScheduledRunRecorder?,
        fallbackNotify: NotifyConfig? = nil,
        scheduleKey: String,
        isTriedAgain: Bool = false,
        cardDay: Date? = nil,
        missing: CLIBridge.MissingPart? = nil,
        stateRoot: URL = failureCards,
        now: Date = Date()
    ) async {
        guard let notify = SharedConfigPin.effectiveNotify(
                config?.notify ?? fallbackNotify, profile: profile),
              notify.isUsable else { return }
        var held = false
        let isKept = missing?.keptFolder == true
        // "Next" is not part of the fingerprint below: the retry's own failure is the same one.
        let facts = failureFacts(
            detail: notify.resolvedDetail, profile: profile, mode: mode,
            errorDescription: errorDescription, status: isKept ? "Part missing" : "Failed",
            onHeld: { held = true }
        ) + (isTriedAgain ? [.init(label: "Next", value: triedAgainFact)] : [])
        let folder = stateRoot.appendingPathComponent(
            ProfileName.labelComponent(scheduleKey), isDirectory: true)
        // The run's day when the caller gives it: a backup can fail hours after it started, and a
        // retry that ends past midnight is still the day before's failure.
        let day = SummaryJSONParser.dateFormatter.string(from: cardDay ?? now)
        let failure = WebhookNotifier.DeliveryFailure()
        // A held card has a marker of its own, so it does not stand for the card that carries
        // the error; once that one has gone, there is nothing left to hold.
        let fingerprint = failureFingerprint(errorDescription)
        // Told once, so the short card does not stand for the one that gives the reason.
        let key = missing?.isStanding == true
            ? "\(notify.resolvedDetail)-\(fingerprint)" : "\(day)-\(fingerprint)"
        let whole = DayMarker(name: "failure-card")
        if held, whole.isStamped(key, in: folder) { return }
        let marker = held ? DayMarker(name: "failure-card-held") : whole
        let outcome = await marker.sendOnce(
            day: key, in: [folder], now: now,
            onLine: { fputs($0 + "\n", stderr) }
        ) {
            await WebhookNotifier.sendFailed(
                config: notify,
                title: (isKept ? "Backup is missing a part" : "Scheduled run failed")
                    + " — \(profile)", facts: facts,
                organization: WebhookNotifier.organization(from: config), failure: failure)
        }
        if outcome == .failed {
            let message = "[warn] failure webhook notification failed for '\(profile)': "
                + (failure.reason ?? "unknown")
            fputs(message + "\n", stderr)
            recorder?.record(message)
            AppLogger.webhook.error("\(message, privacy: .private)")
        }
        if held, outcome == .sent {
            let message = "[warn] failure card for '\(profile)' sent without the error text: "
                + LogRedactor.gapCause
            fputs(message + "\n", stderr)
            recorder?.record(message)
            AppLogger.webhook.warning("\(message, privacy: .private)")
        }
        noteWebhook(outcome, failure: failure)
    }

    static var failureCards: URL {
        AppSupport.directory().appendingPathComponent("failure-cards", isDirectory: true)
    }

    /// The text of a failed backup's card, which is the only one that run sends: with the part it
    /// lacks besides.
    static func failureText(_ detail: String, missing: CLIBridge.MissingPart?) -> String {
        guard let reason = missing?.reason else { return detail }
        return detail + (detail.hasSuffix(".") ? " " : ". ")
            + reason.prefix(1).uppercased() + reason.dropFirst()
    }

    /// The folder of the stamp of a standing reason, one for the workspace.
    private static func standingKey(_ profile: String) -> String { "backup-part.\(profile)" }

    /// A backup that holds nothing back gives the stamp back, so the same reason is told again if
    /// it returns. For each backup, however it was started and however it ended.
    static func giveBackPartStamp(
        after hasNoHeldPart: Bool, profile: String, stateRoot: URL = failureCards
    ) {
        guard hasNoHeldPart else { return }
        let folder = stateRoot.appendingPathComponent(
            ProfileName.labelComponent(standingKey(profile)), isDirectory: true)
        for name in ["failure-card", "failure-card-held"] {
            DayMarker(name: name).clear(in: folder)
        }
    }

    /// The card for a backup that did not fail and lacks a part. A standing reason is told once
    /// for the workspace, whichever schedule or command meets it: its stamp is the reason, with no
    /// day, and a run without that reason gives it back. Call for every backup that did not fail.
    static func notifyMissingPart(
        _ missing: CLIBridge.MissingPart?, config: ReportConfig?, profile: String,
        fallbackNotify: NotifyConfig?, scheduleKey: String, cardDay: Date? = nil,
        stateRoot: URL = failureCards, now: Date = Date()
    ) async {
        let isStanding = missing?.isStanding == true
        giveBackPartStamp(after: !isStanding, profile: profile, stateRoot: stateRoot)
        guard let missing else { return }
        await notifyScheduledRunFailure(
            config: config, profile: profile, mode: .backup, errorDescription: missing.reason,
            recorder: nil, fallbackNotify: fallbackNotify,
            scheduleKey: isStanding ? standingKey(profile) : scheduleKey, cardDay: cardDay,
            missing: missing, stateRoot: stateRoot, now: now)
    }

    /// Says in the run's log that a card about its failure is not sent, when config.yaml names a
    /// usable webhook that `SharedConfigPin.effectiveNotify` holds. Called before the record is
    /// closed: the card itself is tried after that.
    static func noteHeldCard(
        _ notify: NotifyConfig?, profile: String, recorder: ScheduledRunRecorder?
    ) {
        guard let notify, notify.isUsable,
              SharedConfigPin.effectiveNotify(notify, profile: profile) == nil else { return }
        logHeldCard(about: "this", profile: profile, recorder: recorder)
    }

    private static func logHeldCard(
        about subject: String, profile: String, recorder: ScheduledRunRecorder?
    ) {
        let message = "[warn] no card about \(subject) is sent for '\(profile)': this Mac has not "
            + "confirmed the webhook in config.yaml, or cannot check it (Config Doctor)"
        fputs(message + "\n", stderr)
        recorder?.record(message)
        AppLogger.webhook.warning("\(message, privacy: .private)")
    }

    /// Eight hex characters naming a failure: digit runs (durations, counts, ports) are
    /// flattened so the same failure with a different number is still the same failure.
    /// shortcut: one stamp per schedule holds the latest failure only, so A, B, A posts A twice.
    static func failureFingerprint(_ reason: String) -> String {
        let flattened = LogRedactor.redact(reason)
            .replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression)
        return SHA256.hash(data: Data(flattened.utf8)).prefix(4)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// Post the opt-in daily heartbeat card for each profile in `profiles` whose `notify:` is
    /// usable with `heartbeat: true`, once per local day, after the tick's due schedules ran.
    /// The receiver alerts on its absence, so a Mac or background item that stops is noticed.
    /// The stamp lives in `stateRoot` (this Mac's Application Support), never in the workspace,
    /// and is written only after a confirmed send. Tick-only: no GUI path calls this.
    /// Best-effort — never throws.
    static func notifyHeartbeats(
        profiles: [String],
        excluding excluded: Set<String> = [],
        stateRoot: URL = AppSupport.directory()
            .appendingPathComponent("heartbeats", isDirectory: true),
        now: Date = Date(),
        handBuiltUnreadable: Bool = false
    ) async {
        let day = SummaryJSONParser.dateFormatter.string(from: now)
        let targets = notifyTargets(in: profiles.filter { !excluded.contains($0) }) { _ in false }
        let marker = DayMarker(name: "heartbeat")
        for target in targets where target.notify.sendsHeartbeat {
            guard let id = WorkspaceID(target.profile) else { continue }
            let folder = stateRoot.appendingPathComponent(id.pathComponent, isDirectory: true)
            // Every wake gets here; skip before building anything once today's card is out.
            guard !marker.isStamped(day, in: folder) else { continue }
            let facts = heartbeatFacts(
                detail: target.notify.resolvedDetail, profile: target.profile,
                newestSummaryDay: SummaryJSONParser.newestSummaryDay(profile: target.profile),
                products: EnvironmentProducts.webhookValue(workspace: target.profile),
                proBackup: target.notify.resolvedDetail == .full
                    ? ProBackup.cardValue(profile: target.profile) : nil,
                handBuiltUnreadable: handBuiltUnreadable)
            let failure = WebhookNotifier.DeliveryFailure()
            let outcome = await AttentionLog.recording(profile: target.profile) {
                let outcome = await marker.sendOnce(
                    day: day, in: [folder], now: now, onLine: { fputs($0 + "\n", stderr) }
                ) {
                    await WebhookNotifier.send(
                        config: target.notify,
                        title: "Daily heartbeat — \(target.profile)",
                        facts: facts,
                        organization: WebhookNotifier.organization(profile: target.profile),
                        failure: failure)
                }
                noteWebhook(outcome, failure: failure)
                return outcome
            }
            if outcome == .failed {
                let message = "[warn] heartbeat notification failed for '\(target.profile)': "
                    + (failure.reason ?? "unknown")
                fputs(message + "\n", stderr)
                AppLogger.webhook.error("\(message, privacy: .private)")
            }
        }
    }

    /// One card for each workspace whose scheduled Jamf Pro backup stopped arriving
    /// (`BackupFreshness`), since the Needs attention item is seen only with the app open. One for
    /// each stale spell, not one a day (`StaleBackupMark`). Built, redacted and sent as the
    /// failure card is, and in English like every card. Called by the background item under the
    /// tick lock, which is the only sender.
    static func notifyStaleBackups(
        profiles: [String],
        excluding excluded: Set<String> = [],
        stateRoot: URL = AppSupport.directory()
            .appendingPathComponent("stale-backups", isDirectory: true),
        now: Date = Date(),
        check: (String, Date) -> BackupFreshness.Look
    ) async {
        let today = SummaryJSONParser.dateFormatter.string(from: now)
        var held: [String] = []
        let targets = notifyTargets(
            in: profiles.filter { !excluded.contains($0) }, sentToday: { _ in false },
            onHeld: { held.append($0) })
        // A held webhook has no target to send to, only a line in the log.
        let all: [(profile: String, notify: NotifyConfig?)] =
            targets.map { ($0.profile, $0.notify) } + held.map { ($0, nil) }
        for target in all {
            guard let id = WorkspaceID(target.profile) else { continue }
            let file = StaleBackupMark.File(
                url: stateRoot.appendingPathComponent(id.pathComponent, isDirectory: true))
            guard let before = file.readable(), before.lookedOn != today else { continue }
            let look = check(target.profile, now)
            // Not looked at for today: where each day's first wake is the run itself, every look
            // would fall inside this wait and the card would never go out.
            if case .tooEarly = look { continue }
            var mark = before
            mark.lookedOn = today
            if case .healthy(let newest) = look { mark.noteHealthy(newest) }
            // The folder is looked at first, then the schedule's time: what comes after one of
            // them says that it reads.
            switch look {
            case .readable, .healthy: mark.standing = []
            case .stale(let item, _) where item.code == .backupStale: mark.standing = []
            case .stale(let item, _) where item.code == .backupTimeUnread:
                mark.standing.remove(.folderUnread)
            default: break
            }
            // The day goes on disk before the send: a mark that cannot be kept would let every
            // later wake send again. What was sent goes in after it, so a card that did not go, or
            // a run that ended in between, is tried again tomorrow and never lost.
            guard file.write(mark), case .stale(let item, let newest) = look else { continue }
            let standing = StaleBackupMark.Standing(item.code)
            guard standing.map({ !mark.standing.contains($0) }) ?? mark.isNews(newest, now: now)
            else { continue }
            guard let notify = target.notify else {
                logHeldCard(about: "a missing backup", profile: target.profile, recorder: nil)
                continue
            }
            let (title, status) = switch standing {
            case .timeUnread: ("Backup schedule not running", "Schedule time unreadable")
            case .folderUnread: ("Backups folder cannot be read", "Backups folder unreadable")
            case nil: ("No recent backup", "Backup missing")
            }
            let failure = WebhookNotifier.DeliveryFailure()
            let sent = await AttentionLog.recording(profile: target.profile) {
                let sent = await WebhookNotifier.sendFailed(
                    config: notify,
                    title: "\(title) — \(target.profile)",
                    facts: failureFacts(
                        detail: notify.resolvedDetail, profile: target.profile,
                        mode: .backup, errorDescription: item.message,
                        status: status),
                    organization: WebhookNotifier.organization(profile: target.profile),
                    failure: failure)
                noteWebhook(sent ? .sent : .failed, failure: failure)
                return sent
            }
            guard !sent else {
                if let standing { mark.standing.insert(standing) } else { mark.noteSent(newest) }
                file.write(mark, orElse: "the card that was sent may be sent again tomorrow")
                continue
            }
            // Tried again tomorrow, not at the next wake: a webhook that took the card and
            // answered too late would get it every five minutes, and each try reads the folder.
            let message = "[warn] missing-backup notification failed for "
                + "'\(target.profile)': " + (failure.reason ?? "unknown")
            fputs(message + "\n", stderr)
            AppLogger.webhook.error("\(message, privacy: .private)")
        }
    }

    /// A confirmed send closes `webhookRejected`; a failed one opens it, naming the HTTP status
    /// or the network error, never the URL.
    static func noteWebhook(
        _ outcome: DayMarker.SendOutcome, failure: WebhookNotifier.DeliveryFailure
    ) {
        switch outcome {
        case .sent: AttentionLog.clear(.webhookRejected)
        case .failed:
            AttentionLog.raise(
                .webhookRejected, "webhook rejected (\(failure.reason ?? "unknown"))")
        case .skipped: break
        }
    }

    /// Record any config problem serious enough to make the data unreliable.
    ///
    /// A scheduled run happily collects against broken column mappings or a
    /// baseline pointing at an EA nobody collects — it exits 0 and Run History
    /// shows a clean run, so the config rots invisibly for weeks. This puts the
    /// Config Doctor's failures where automation can see them: the run log, and
    /// therefore Run History. It does NOT reach the webhook digest — nothing
    /// here posts, and the digest's facts are assembled by the callers above
    /// without consulting the doctor.
    ///
    /// Only `.fail` rows surface. Warnings are for a human reading the Config
    /// screen; putting them here would make every run look broken and train
    /// the operator to ignore the signal.
    ///
    /// Best-effort, and deliberately after the data is written: a doctor that
    /// throws must never cost a collect that already succeeded.
    @discardableResult
    static func recordConfigHealth(
        profile: String,
        recorder: ScheduledRunRecorder?,
        report: DoctorReport? = nil
    ) -> Int {
        // Only `.fail` rows are kept, and the jamf-cli probes are `.warn`: a scheduled run
        // under the tick lock asks jamf-cli for nothing it would throw away.
        let report = report ?? ConfigDoctorService.run(profile: profile, includeProbes: false)
        let failures = report.rows.filter { $0.severity == .fail }
        guard !failures.isEmpty else { return 0 }

        let headline = "[warn] \(failures.count) config check(s) failing — data may be "
            + "unreliable until fixed"
        AppLogger.collect.warning("\(headline, privacy: .private)")
        print(headline)
        recorder?.record(headline)
        for row in failures {
            let line = "[warn] \(CLIRun.rowText(row.title)): \(CLIRun.rowText(row.detail))"
            print(line)
            recorder?.record(line)
            if let hint = row.hint {
                let fix = "        fix: \(CLIRun.rowText(hint))"
                print(fix)
                recorder?.record(fix)
            }
        }
        return failures.count
    }

    /// Evaluate metric-threshold alert rules against the fresh summary a collect
    /// just wrote and post ONE attention card if any rule trips (2.6 "trust trio"
    /// #1). Gated on `alerts.isEnabled` AND a usable `notify:` webhook — alerts
    /// reuse the notify webhook and add no URL of their own. Only call after a
    /// run that COLLECTED (snapshot-only, full); jamf-cli-only
    /// generates from cache and produces no fresh summary.
    ///
    /// Best-effort: a summary-load or send failure logs a warning and never
    /// throws into the run, mirroring `notifyScheduledRun`.
    static func notifyMetricAlerts(
        config: ReportConfig?,
        profile: String,
        workspace: URL,
        recorder: ScheduledRunRecorder?,
        now: Date = Date()
    ) async {
        guard let config, let alerts = config.alerts, alerts.isEnabled else { return }
        let rules = alerts.resolvedRules
        // Surface rules dropped by resolvedRules (unknown metric/operator,
        // invalid threshold) BEFORE the webhook guard — one config problem must
        // not mask the other.
        reportDroppedAlertRules(
            configured: alerts.rules ?? [], resolved: rules, recorder: recorder
        )
        // Alerts on but no usable webhook = total silence. Warn loudly (Console +
        // Run History) so a misconfigured URL isn't discovered only by absence.
        guard let configured = config.notify, configured.isUsable else {
            let message = "[warn] alerts enabled but no usable notify webhook — alerts cannot be delivered"
            AppLogger.webhook.warning("\(message, privacy: .private)")
            recorder?.record(message)
            return
        }
        guard !rules.isEmpty else { return }
        let read = TrendStore.readSummariesNoting(profile: profile, now: now)
        let summaries = read.days
        let today = SummaryJSONParser.dateFormatter.string(from: now)
        // Before the empty guard: a folder whose only day was dropped as too late is not silence.
        reportLaterDay(
            in: summaries, today: today, by: "alert evaluation",
            beyondLimit: read.later, recorder: recorder)
        guard let newest = summaries.last else { return }
        // Only evaluate a summary this run actually wrote today. A day that
        // produced no fresh summary (e.g. no source landed) leaves an older
        // newest-summary that would be carded as if it were today's — skip it.
        guard let day = dayDated(today, in: summaries) else {
            AppLogger.event(.webhook, .notice,
                "metric alerts skipped — newest summary \(newest.date) is not today (\(today))")
            recorder?.record("[info] metric alerts not evaluated: the newest summary is dated "
                + "\(newest.date), not today (\(today))")
            return
        }
        let current = day.current
        for line in waitingRuleLines(rules: rules, current: current) { recorder?.record(line) }
        let hits = evaluateHits(
            rules: rules, current: current, history: day.history, format: config.percentFormat)
        let credentialHits = MetricAlertEvaluator.evaluateCredentials(
            rules: rules, current: current, now: now)
        guard !hits.isEmpty || !credentialHits.isEmpty else { return }
        // Dedup per-day per-rule: a second same-day run (managed freshness + scan)
        // doesn't re-card, but a rule that trips for the first time later today does.
        let ledger = MetricAlertLedger(workspace: workspace)
        let newKeys = Set(ledger.pendingKeys(
            day: today, keys: hits.map(MetricAlertEvaluator.dedupKey(for:))
        ))
        let newHits = hits.filter { newKeys.contains(MetricAlertEvaluator.dedupKey(for: $0)) }
        // A credential is announced once per (rule, credential, expiry, state), not once a day.
        let newCredentialHits = ledger.pendingCredentialHits(credentialHits)
        guard !newHits.isEmpty || !newCredentialHits.isEmpty else { return }
        guard let notify = SharedConfigPin.effectiveNotify(configured, profile: profile) else {
            return logHeldCard(about: "a metric alert", profile: profile, recorder: recorder)
        }
        let facts = alertFacts(
            detail: notify.resolvedDetail, profile: profile, hits: newHits + newCredentialHits,
            scope: SiteScope.persisted(profile: profile).summary)
        let failure = WebhookNotifier.DeliveryFailure()
        let sent = await WebhookNotifier.sendAlert(
            config: notify, title: "Metric alert — \(profile)", facts: facts,
            organization: WebhookNotifier.organization(from: config),
            failure: failure
        )
        noteWebhook(sent ? .sent : .failed, failure: failure)
        guard sent else {
            let message = "[warn] metric-alert webhook failed for '\(profile)': "
                + (failure.reason ?? "unknown")
            fputs(message + "\n", stderr)
            recorder?.record(message)
            return
        }
        // Claim the day only after a confirmed send, so a transient webhook
        // failure retries on the next run instead of silencing the rule.
        ledger.record(day: today, keys: Array(newKeys))
        ledger.recordCredentials(newCredentialHits, now: now)
    }

    /// Whether a run that collected may evaluate metric alerts: the scheduled full run, the
    /// scheduled snapshot-only run and the included CLI's `collect` all ask this. Not
    /// jamf-cli-only (it generates from cache, so its summary is not just produced), not a
    /// stand-down, and not a run whose summary write failed with nothing written before, since
    /// the file left on disk is then an earlier run's. A write that fails after this run wrote
    /// one (early, the collect's, generate's rebuild) leaves this run's own file, so its alerts
    /// run; so does an environment overlay that rewrote the file with this run's fields, which
    /// prints no `[ok] wrote` line (`rewroteSummaryWithEnvironment`). A run that kept the day's earlier summary writes nothing and
    /// fails nothing, and evaluates as before: the ledger sends each rule once a day and retries
    /// a send that failed. The success card keeps the stricter `producedFreshSnapshot`, since
    /// it names a file this run wrote cleanly.
    static func evaluatesAlertsAfterRun(
        mode: Schedule.RunMode, honesty: CollectHonestyWatcher
    ) -> Bool {
        mode != .jamfCLIOnly && !honesty.stoodDown
            && (honesty.wroteSummary || honesty.rewroteSummaryWithEnvironment
                || !honesty.summaryWriteFailed)
    }

    /// The run-log line for a run that held its alert rules because it did not write the day's
    /// summary; nil where there are no rules to hold, so a workspace without alerts reads no note.
    static func alertsHeldLine(config: ReportConfig?) -> String? {
        guard let alerts = config?.alerts, alerts.isEnabled, !alerts.resolvedRules.isEmpty
        else { return nil }
        return "[info] metric alerts not evaluated: this run did not write today's summary "
            + "(see the line above)"
    }

    /// One `[info]` line per rule whose figure the day kept from an earlier run. Such a rule
    /// waits for a run that measures it (`MetricAlertEvaluator`), and Run History says
    /// which, so a rule that has not fired is told from one that has not been judged.
    static func waitingRuleLines(rules: [AlertRule], current: DailySummary) -> [String] {
        var seen = Set<AlertMetric>()
        return rules.compactMap { rule in
            guard let metric = rule.resolvedMetric, metric.isCarried(in: current),
                  seen.insert(metric).inserted else { return nil }
            return "[info] alert rule for \(metric.rawValue) is waiting: its figure was kept from "
                + "an earlier run today and no run has measured it since."
        }
    }

    /// Pure hit computation: group the resolved rules by lookback and, for a drop rule, by the
    /// metric it judges, pick a strict prior per group, and evaluate. A prior is chosen per
    /// metric: one prior for a lookback would be the newest day carrying either of two drop
    /// metrics, and a day carrying only one of them would leave the other's rule nothing to
    /// measure against, so no alert fires. Sorted by dedup key so the card's fact order is stable
    /// (Dictionary grouping order is nondeterministic). `history` is the full ascending-sorted
    /// summary list including `current`.
    static func evaluateHits(
        rules: [AlertRule],
        current: DailySummary,
        history: [DailySummary],
        format: PercentFormat = .standard
    ) -> [MetricAlertHit] {
        let candidates = Array(history.dropLast())  // everything older than `current`
        // Only drops_more_than consumes a prior, so below/above rules share one group per
        // lookback and ignore it.
        struct PriorKey: Hashable {
            let lookbackDays: Int
            let dropMetric: AlertMetric?
        }
        var hits: [MetricAlertHit] = []
        for (key, group) in Dictionary(grouping: rules, by: {
            PriorKey(
                lookbackDays: $0.resolvedLookbackDays,
                dropMetric: $0.resolvedComparison == .dropsMoreThan ? $0.resolvedMetric : nil)
        }) {
            let prior = strictPrior(
                candidates: candidates, current: current,
                metrics: key.dropMetric.map { [$0] } ?? [], lookbackDays: key.lookbackDays
            )
            hits.append(contentsOf:
                MetricAlertEvaluator.evaluate(
                    rules: group, current: current, prior: prior, format: format))
        }
        hits.sort { MetricAlertEvaluator.dedupKey(for: $0) < MetricAlertEvaluator.dedupKey(for: $1) }
        return hits
    }

    /// Strict prior for a `drops_more_than` group. The prior must be at least
    /// `lookbackDays` older than `current` (never younger — a 7-day rule must not
    /// fire on a 1-day wobble). Among the age-eligible candidates, prefer the
    /// newest that actually CARRIES one of the group's drop metrics, so the drop
    /// is measured against a summary that had the value; fall back to the plain
    /// newest age-eligible summary when none carries one (never fall forward).
    /// `candidates` is the ascending-sorted history excluding `current`.
    static func strictPrior(
        candidates: [DailySummary],
        current: DailySummary,
        metrics: Set<AlertMetric>,
        lookbackDays: Int
    ) -> DailySummary? {
        let cutoff = current.parsedDate.addingTimeInterval(-Double(lookbackDays) * 86_400)
        let eligible = candidates.filter { $0.parsedDate <= cutoff }
        guard let newestEligible = eligible.last else { return nil }
        guard !metrics.isEmpty else { return newestEligible }
        return eligible.last { summary in
            metrics.contains { $0.value(in: summary) != nil }
        } ?? newestEligible
    }

    /// Log a warning + `[warn]` recorder line (so it lands in Run History, not
    /// only `~/Library/Logs`) for every configured alert rule that `resolvedRules`
    /// drops — a rule with an unknown metric/operator or an invalid threshold.
    /// Names the offending metric/when strings (config keys, not PII). No-op when
    /// none were dropped. `AlertRule` is `Equatable`, so "dropped" = configured
    /// minus resolved.
    private static func reportDroppedAlertRules(
        configured: [AlertRule],
        resolved: [AlertRule],
        recorder: ScheduledRunRecorder?
    ) {
        guard configured.count != resolved.count else { return }
        for rule in configured where !resolved.contains(rule) {
            let metricStr = rule.metric ?? "(none)"
            let whenStr = rule.when ?? "(none)"
            let cause = rule.lookbackIsAccepted
                ? "unknown metric/operator or invalid threshold"
                : "lookback_days \(rule.resolvedLookbackDays) "
                    + "outside 1 to \(AlertRule.maxLookbackDays)"
            let message = "[warn] alert rule ignored — metric='\(metricStr)' when='\(whenStr)': "
                + cause
            AppLogger.webhook.warning("\(message, privacy: .private)")
            recorder?.record(message)
        }
    }
}

/// The "[partial] N sheet failure(s)…" marker text kept byte-identical to the
/// scheduled path's (HeadlessRun.swift), so `RunHistoryService.isPartialRun`'s
/// `contains("[partial]")` scan recognizes a partially-failed CLI `generate`
/// the same way it does a scheduled one.
func partialRunMarker(sheetFailures: Int) -> String {
    "[partial] \(sheetFailures) \(sheetFailureMarkerSuffix)"
}

/// Shared with `CollectHonestyWatcher`, which must not read a report's sheet failures as
/// data that did not land.
let sheetFailureMarkerSuffix = "sheet failure(s) — see lines above"

/// Ends the `[partial]` line a device scan logs when its snapshot landed with a few devices
/// missing, inside the failure budget. `CollectHonestyWatcher` skips it: the kind did land,
/// and a same-day retry cannot rescan, since the scan's cadence floor makes it not due.
let deviceScanGapsMarkerSuffix = "devices did not respond"

/// Ends the `[partial]` line a device scan logs for a kind it did not write, stopped or over
/// its failure budget. `CollectHonestyWatcher` reads the kind from that line.
let deviceScanNotWrittenMarkerSuffix = "— not written"

/// Watches a run's log lines for the two engine markers that mean a run exiting
/// 0 did NOT do what "success" implies: it stood down for another machine
/// (nothing was collected at all), or it could not write the day's summary
/// (Trends did not move).
///
/// This exists because `CollectRouter.run` returns `Void`: `ReportEngine.collect`'s
/// `CollectDisposition` stops at the router, which uses it only to decide whether
/// Protect follows, so the facts have to travel out on the log stream the caller
/// is already reading. A locked box
/// rather than a captured `var` because `onLine` is `@Sendable` and the engine
/// calls it from its process-reader queues.
final class CollectHonestyWatcher: Sendable {
    private struct Flags {
        var standDown = false
        /// The stand-down was for a peer's recent collect, not its live claim.
        var freshnessStandDown = false
        var summaryFailed = false
        var partial = false
        /// Sources the `[partial]` lines named as not landed.
        var unlanded: Set<String> = []
        /// A `[partial]` line that names no source, so no failure record can explain it.
        var unexplainedPartial = false
        /// A `[partial]` line for a failure a retry repeats and no failure record can explain.
        var permanentPartial = false
        /// The run stopped before its sources were done (`ReportEngine.stoppedEarlyMarker`).
        var stoppedEarly = false
        /// This run wrote the day's summary (`summaryWrittenMarker`, or early).
        var summaryWritten = false
        /// The environment overlay rewrote a summary already on disk, with this run's fields. Not
        /// `summaryWritten`: that is the run writing the day's summary, which `advancedTrends` reads.
        var overlayRewrote = false
        /// The summary was not written because no source at all landed (`noSourceLandedReason`).
        var noSourceLanded = false
        /// A Jamf Pro kind (or a Platform kind that runs as the Jamf Pro profile) was skipped as
        /// not due: recent proof the server and the login work.
        var sawNotDue = false
        /// A Platform-only kind was skipped as not due.
        var sawPlatformNotDue = false
        /// The log named a profile of its own for the Platform kinds
        /// (`ReportEngine.platformRunsAsPlanPrefix`).
        var platformRunsApart = false
        /// A not-due skip proved the Jamf Pro login: a Platform kind's skip proves only its own
        /// profile when that is another one, as the engine's verdict counts it (`judgedNotDue`).
        var provesJamfPro: Bool { sawNotDue || (sawPlatformNotDue && !platformRunsApart) }
    }
    private let flags = Mutex(Flags())

    init() {}

    /// Feed one log line. Cheap enough to call on every line of a collect.
    func observe(_ line: String) {
        if line.hasPrefix(ReportEngine.platformRunsAsPlanPrefix) {
            flags.withLock { $0.platformRunsApart = true }
            return
        }
        if line.hasPrefix("[skip] "),
           line.contains(": \(ReportEngine.CollectSkipReason.notDueDetailPrefix)") {
            let kind = String(line.dropFirst("[skip] ".count).prefix { $0 != ":" })
            // Protect and Security Cloud log in as themselves: no proof of the Jamf Pro login.
            if ReportEngine.addOnKinds.contains(kind) { return }
            let platform = ReportEngine.platformOnlyKinds.contains(kind)
            flags.withLock {
                if platform { $0.sawPlatformNotDue = true } else { $0.sawNotDue = true }
            }
            return
        }
        if line.hasPrefix(ReportEngine.summaryWrittenMarker)
            || line == ReportEngine.earlySummaryWrittenLine {
            flags.withLock { $0.summaryWritten = true }
            return
        }
        if line.hasPrefix("[info] "), line.contains(ReportEngine.environmentFieldsAddedInfix) {
            flags.withLock { $0.overlayRewrote = true }
            return
        }
        if line.hasPrefix(ReportEngine.stoppedEarlyMarker) {
            flags.withLock { $0.stoppedEarly = true }
            return
        }
        if line.hasPrefix(ReportEngine.standDownMarker) {
            // A peer's live claim may end before the same-day retry; "collected recently" won't.
            let liveClaim = line.hasSuffix(ReportEngine.liveClaimStandDownSuffix)
            flags.withLock {
                $0.standDown = true
                if liveClaim { $0.partial = true; $0.unexplainedPartial = true } else {
                    $0.freshnessStandDown = true
                }
            }
            return
        }
        guard line.hasPrefix("[partial]"),
              !line.hasSuffix(sheetFailureMarkerSuffix),
              !line.hasSuffix(deviceScanGapsMarkerSuffix) else { return }
        let summary = line.hasPrefix(ReportEngine.summaryNotWrittenMarker)
        let kinds = Self.unlandedKinds(in: line)
        let protectThrew = line.hasPrefix(ReportEngine.protectCollectFailedMarker)
            || line.hasPrefix(ReportEngine.securityCollectFailedMarker)
        // Follows from the sources line before it, which names them.
        let noSourceLanded = [ReportEngine.noSourceLandedReason,
                              ReportEngine.noJamfProSourceLandedReason].contains {
            line.hasPrefix("\(ReportEngine.summaryNotWrittenMarker) \($0)")
        }
        // Only every source failing: Platform kinds that landed brought something back.
        let nothing = line.hasPrefix(
            "\(ReportEngine.summaryNotWrittenMarker) \(ReportEngine.noSourceLandedReason)")
        flags.withLock {
            $0.partial = true
            if summary { $0.summaryFailed = true }
            if nothing { $0.noSourceLanded = true }
            if let kinds { $0.unlanded.formUnion(kinds) } else if protectThrew {
                $0.permanentPartial = true
            } else if !noSourceLanded {
                $0.unexplainedPartial = true
            }
        }
    }

    /// The kinds a `[partial]` line says did not land: the collect's sources line, or a device
    /// scan kind that was not written (`deviceScanNotWrittenMarkerSuffix`). Nil for any other
    /// line.
    static func unlandedKinds(in line: String) -> [String]? {
        if let marker = line.range(of: ReportEngine.unlandedSourcesMarker) {
            let list = line[marker.upperBound...].components(separatedBy: " — ")[0]
            return list.components(separatedBy: ", ").filter { !$0.isEmpty }
        }
        let prefix = "[partial] "
        guard line.hasPrefix(prefix), line.hasSuffix(" \(deviceScanNotWrittenMarkerSuffix)"),
              let colon = line.firstIndex(of: ":") else { return nil }
        return [String(line[line.index(line.startIndex, offsetBy: prefix.count)..<colon])]
    }

    /// No source landed and no kind was skipped as not due, the same veto `isCollectDead`
    /// applies: the run failed though it exits 0. A not-due skip of a kind that ran as the Jamf
    /// Pro login leaves it partial; a Platform kind's skip does only when it runs as that login.
    var nothingLanded: Bool { flags.withLock { $0.noSourceLanded && !$0.provesJamfPro } }

    /// The run's outcome from what this watcher saw (`RunOutcome.decide`).
    func outcome(
        exitCode: Int32, sheetFailures: Int = 0, reportIncomplete: Bool = false, skipped: Bool
    ) -> RunOutcome {
        RunOutcome.decide(
            exitCode: exitCode, sheetFailures: sheetFailures,
            incomplete: incomplete || reportIncomplete,
            nothingLanded: nothingLanded, skipped: skipped)
    }

    /// The outcome of a run: its collect's `exitCode` and, when its report rendered after it,
    /// the sheets that failed to write (a run that wrote none passes none). A stand-down skips
    /// the collect and keeps the row skipped, but sheets that failed to write are this run's: a
    /// skip never hides them.
    ///
    /// `reportIncomplete` is a report written without a source it could not read: partial, but
    /// no sheet failed.
    func reportOutcome(
        exitCode: Int32 = 0, sheetFailures: Int = 0, reportIncomplete: Bool = false
    ) -> RunOutcome {
        outcome(exitCode: exitCode, sheetFailures: sheetFailures,
                reportIncomplete: reportIncomplete,
                skipped: stoodDown && sheetFailures == 0 && !reportIncomplete)
    }

    /// The run deferred to another machine — no snapshot, no summary, nothing
    /// to announce. Still a successful outcome, just not a productive one.
    var stoodDown: Bool { flags.withLock { $0.standDown } }

    /// The summary write failed, so the trend chart did not advance.
    var summaryWriteFailed: Bool { flags.withLock { $0.summaryFailed } }

    /// This run wrote the day's summary at some point (the early one, the collect's, or generate's
    /// rebuild), whatever a later write did: the file on disk is then this run's.
    var wroteSummary: Bool { flags.withLock { $0.summaryWritten } }

    /// The overlay rewrote the day's summary with this run's fields after the collect's own write
    /// failed or did not happen: the file on disk is then this run's work, not an earlier run's.
    var rewroteSummaryWithEnvironment: Bool { flags.withLock { $0.overlayRewrote } }

    /// A source or the summary did not land, or the run stood down for a peer's live claim. A
    /// stand-down because a peer collected recently, a report's sheet failures and a device
    /// scan that landed with gaps are not missing data a retry would fetch, and never set it. Whether a same-day retry is worth it is `retryCouldHelp`.
    var incomplete: Bool { flags.withLock { $0.partial } }

    /// `incomplete` for the background item's same-day retry: false when the `[partial]`
    /// lines only name sources whose last failure a retry would repeat. Run History still
    /// reads such a run as Partial from its log.
    func retryCouldHelp(lastFailureRepeats: (String) -> Bool) -> Bool {
        let (partial, unexplained, permanent, kinds) = flags.withLock {
            ($0.partial, $0.unexplainedPartial, $0.permanentPartial, $0.unlanded)
        }
        guard partial else { return false }
        if unexplained { return true }
        if kinds.isEmpty { return !permanent }
        return !kinds.allSatisfy(lastFailureRepeats)
    }

    /// The rule self-remediation uses (`WorkspaceStore.lastFailureRepeatsOnRetry`), read from
    /// `profile`'s state files, except that exit 3 still retries (#226 5a). Like it, a source
    /// that timed out twice in a row is left to the next day's run: retrying it holds the lock
    /// for its whole limit each time, which on a large fleet is most of the day.
    ///
    /// A stand-down because a peer collected recently is also worth a retry while `profile` has
    /// no summary for today: if that peer is off, a later wake finds its data older than the
    /// window and collects.
    func retryCouldHelp(profile: String, now: Date = Date(), countingStop: Bool = true) -> Bool {
        // Not Partial, but sources were left for the next run: the background item's retry is
        // that run. `countingStop` false asks only about failures (the tick's continuation
        // picks up a stop).
        if countingStop, flags.withLock({ $0.stoppedEarly }) { return true }
        if flags.withLock({ $0.freshnessStandDown }),
           !SummaryJSONParser.hasSummary(profile: profile, on: now) { return true }
        guard let stateDir = try? WorkspacePaths.stateDir(for: profile) else { return incomplete }
        let store = StateFileStore(directory: stateDir)
        return retryCouldHelp {
            WorkspaceStore.lastFailureRepeatsOnRetry(
                $0, in: store, countingUnauthorized: false, countingRepeatedTimeouts: true)
        }
    }

    /// `retryCouldHelp(profile:)` for a run that exited `exitCode` after starting at `start`. A
    /// run that failed outright (a dead collect prints no `[partial]` line) is also worth a retry
    /// unless every source that failed since `start` failed in a way a retry repeats; one that
    /// recorded no failure (no workspace, a config that does not decode) still retries.
    func retryCouldHelp(
        profile: String, exitCode: Int32, since start: Date, countingStop: Bool = true
    ) -> Bool {
        if retryCouldHelp(profile: profile, countingStop: countingStop) { return true }
        guard exitCode != 0, let stateDir = try? WorkspacePaths.stateDir(for: profile) else {
            return exitCode != 0
        }
        let store = StateFileStore(directory: stateDir)
        let floor = Date(timeIntervalSince1970: start.timeIntervalSince1970.rounded(.down))
        let failed = ((try? FileManager.default.contentsOfDirectory(atPath: stateDir.path)) ?? [])
            .filter { $0.hasSuffix(".fail") }.map { String($0.dropLast(".fail".count)) }
            .filter { (store.failures(report: $0)?.last ?? .distantPast) >= floor }
        guard !failed.isEmpty else { return true }
        return !failed.allSatisfy {
            WorkspaceStore.lastFailureRepeatsOnRetry(
                $0, in: store, countingUnauthorized: false, countingRepeatedTimeouts: true)
        }
    }

    /// Whether the run may claim it refreshed the fleet's data. False for
    /// either marker: both mean today's summary is not this run's work.
    var producedFreshSnapshot: Bool { !stoodDown && !summaryWriteFailed }

    /// This run wrote the day's summary, so Trends moved. A run that kept the summary already
    /// there, or stopped before writing one, did not.
    var advancedTrends: Bool {
        producedFreshSnapshot && flags.withLock { $0.summaryWritten }
    }
}

// MARK: - Included-CLI run signals

/// Bundles the best-effort trust signals — a Run History recorder, the webhook
/// digest, and (for collect) metric alerts — for an included `junco`
/// CLI `collect`/`generate` run, so a self-scheduled CLI job surfaces the same
/// machinery a scheduled run does.
///
/// Everything here is best-effort: it writes to Run History files and posts webhooks, and
/// never changes stdout/stderr. `finishSuccess` returns the run's outcome, which the command
/// maps to its exit code (`CLIRun.exit(for:partial:failed:)`).
/// A `collect` run maps to a `snapshot-only` digest (it produces a fresh summary
/// and evaluates alerts); `generate` and `html` map to a `jamf-cli-only` digest (they
/// generate from cache and do NOT evaluate alerts — the same rule the
/// scheduled path applies to jamf-cli-only); `backup` maps to the `backup` digest.
struct CLIRunSignals: Sendable {
    enum Kind: Sendable { case collect, generate, html, backup }

    let profile: String
    let workspace: URL?
    let config: ReportConfig?
    let mode: Schedule.RunMode
    let kind: Kind
    let recorder: ScheduledRunRecorder?
    /// Watches the run's own log stream for the two markers that make a bare
    /// exit 0 a lie. `generate` never emits them, so it is simply always quiet.
    let honesty: CollectHonestyWatcher
    /// The config's `notify:` block read alone, for a config.yaml the full decode rejects, so
    /// a failure card still posts (`HeadlessRun.swift` does the same for a scheduled run).
    var fallbackNotify: NotifyConfig?
    /// The run's start: the day its metric alerts judge the newest summary against, so a
    /// collect that crosses midnight is still alerted on the day it dated its summary.
    var startedAt: Date = Date()

    /// True only for `collect` — `generate` does not collect, so it never
    /// evaluates alerts (mirrors the scheduled jamf-cli-only rule) — and for a collect
    /// unless its summary write failed with nothing of its own written, which leaves an
    /// earlier run's file on disk (`evaluatesAlertsAfterRun`, the scheduled runs' question).
    var evaluatesAlerts: Bool {
        Self.evaluatesAlerts(for: kind)
            && ScheduledRunSignals.evaluatesAlertsAfterRun(mode: mode, honesty: honesty)
    }

    /// Whether this run may post the success digest and evaluate alerts.
    var announcesSuccess: Bool { Self.announcesSuccess(for: kind, honesty: honesty) }

    static func evaluatesAlerts(for kind: Kind) -> Bool {
        switch kind {
        case .collect: return true
        case .generate, .html, .backup: return false
        }
    }

    /// The gate, per kind, mirroring what `HeadlessRun.swift` does for each mode.
    ///
    /// A `collect`'s entire product is the day's summary, so either marker
    /// suppresses the card: a stand-down collected nothing, and a failed summary
    /// write left Trends where it was (`HeadlessRun.swift:480`). A `generate` renders a
    /// real workbook whether or not the summary write that follows it succeeded
    /// — `ReportEngine.generate` emits the same marker — so only a stand-down
    /// suppresses it, matching the scheduled twin at `HeadlessRun.swift:547`/`:558`. An `html`
    /// run's file is its artifact. A `backup` announces only a complete one: Protect falling
    /// short beside a Jamf Pro backup is partial and gets no success card.
    static func announcesSuccess(for kind: Kind, honesty: CollectHonestyWatcher) -> Bool {
        switch kind {
        case .collect: return honesty.producedFreshSnapshot
        case .generate, .html: return !honesty.stoodDown
        case .backup: return !honesty.incomplete
        }
    }

    /// The digest run-mode label a CLI kind reports.
    static func mode(for kind: Kind) -> Schedule.RunMode {
        switch kind {
        case .collect: return .snapshotOnly
        case .generate, .html: return .jamfCLIOnly
        case .backup: return .backup
        }
    }

    /// The label's last component: `cli-collect`, `cli-generate`, `cli-html`, `cli-backup`.
    private static func slug(for kind: Kind) -> String {
        switch kind {
        case .collect: return "collect"
        case .generate: return "generate"
        case .html: return "html"
        case .backup: return "backup"
        }
    }

    /// A distinct, valid LaunchAgent-style label so CLI runs appear honestly in
    /// Run History (`<prefix>.<profile>.cli-collect` and so on) rather
    /// than being attributed to a scheduled agent.
    static func cliLabel(workspace: WorkspaceID, kind: Kind) -> String {
        "\(LaunchAgentWriter.labelPrefix).\(workspace.labelComponent).cli-\(slug(for: kind))"
    }

    /// Best-effort setup for an included-CLI run. Resolves the workspace, loads
    /// the profile config (reused if the caller already has it), and opens a Run
    /// History recorder. Never throws — a missing workspace/config or an
    /// un-openable recorder degrades to a run that still executes, just without
    /// the trust signals.
    static func begin(profile: String, kind: Kind, config: ReportConfig? = nil) -> CLIRunSignals {
        let id = WorkspaceID(profile)
        let workspace = id.map { WorkspacePaths.workspaceURL(for: $0) }
        let configURL = workspace?.appendingPathComponent("config.yaml")
        let resolvedConfig = config ?? configURL.flatMap {
            ConfigLoader.loadBestEffort(
                from: $0, defaultsEffect: "the run's webhook is read from the notify block alone")
        }
        let recorder = id.flatMap {
            ScheduledRunRecorder(
                workspace: WorkspacePaths.workspaceURL(for: $0),
                label: cliLabel(workspace: $0, kind: kind))
        }
        return CLIRunSignals(
            profile: profile, workspace: workspace, config: resolvedConfig,
            mode: mode(for: kind), kind: kind, recorder: recorder,
            honesty: CollectHonestyWatcher(),
            fallbackNotify: resolvedConfig == nil
                ? configURL.flatMap { NotifyConfigLoader.scoped(at: $0) } : nil
        )
    }

    /// Commit the run's Needs attention items into this run's status file, naming its log, as a
    /// scheduled run does; without a recorder they land in the app record. Call inside
    /// `AttentionLog.recording`.
    func bindAttention() {
        guard let recorder else { return }
        AttentionLog.current?.record(
            into: recorder.statusURL, runLog: recorder.logURL.lastPathComponent)
    }

    /// Wrap the CLI's own log-line router so every engine line is also recorded
    /// to Run History and watched for the honesty markers. The recorder and
    /// watcher sides are best-effort; `downstream` (the CLI's stdout/stderr
    /// routing) runs unchanged so stdout/exit behavior is preserved.
    func teeing(
        _ downstream: @escaping @Sendable (CLIBridge.LogLine) -> Void
    ) -> @Sendable (CLIBridge.LogLine) -> Void {
        let recorder = self.recorder
        let honesty = self.honesty
        return { line in
            honesty.observe(line.text)
            recorder?.record(line.text)
            downstream(line)
        }
    }

    /// Record the completion line, post the success digest, evaluate metric
    /// alerts (collect only), and close the run record with its outcome, which it returns for the
    /// command's exit code. A collect where nothing landed posts the failure card instead.
    @discardableResult
    func finishSuccess(
        artifact: URL? = nil, sheetFailures: Int = 0, unreadSources: [UnreadSource] = [],
        csvFolderMissing: Bool = false
    ) async -> RunOutcome {
        let outcome = honesty.reportOutcome(
            sheetFailures: sheetFailures,
            reportIncomplete: !unreadSources.isEmpty || csvFolderMissing)
        let verb = kind == .collect ? "collect" : kind == .backup ? "backup" : "report"
        if let artifact {
            recorder?.record("[ok] \(verb) complete: \(artifact.lastPathComponent)")
        } else if outcome != .failed {
            recorder?.record("[ok] \(verb) complete for \(profile)")
        }
        // A cron-driven run gets the same gate the scheduled path has: it must
        // not post a success card or alert on a summary it did not write. Per-kind, because a generate still produced a real workbook —
        // see `announcesSuccess(for:honesty:)`. The `[partial]` line already
        // reached Run History through `teeing`, so the pill is correct either way.
        if announcesSuccess, outcome != .failed {
            await ScheduledRunSignals.notifyScheduledRun(
                config: config, profile: profile, mode: mode,
                artifact: artifact?.lastPathComponent, sheetFailures: sheetFailures,
                unreadSources: unreadSources, csvFolderMissing: csvFolderMissing,
                partial: outcome == .partial, recorder: recorder, now: startedAt
            )
        }
        // The alert rules ask their own question, as the scheduled runs' do: a collect whose
        // later write failed left its own summary on disk, so the rules are judged on it.
        if Self.evaluatesAlerts(for: kind) {
            if evaluatesAlerts, let workspace {
                await ScheduledRunSignals.notifyMetricAlerts(
                    config: config, profile: profile, workspace: workspace, recorder: recorder,
                    now: startedAt
                )
            } else if !evaluatesAlerts,
                      let held = ScheduledRunSignals.alertsHeldLine(config: config) {
                recorder?.record(held)
            }
        }
        if outcome == .failed { noteHeldCard() }
        recorder?.finish(
            outcome: outcome, sheetFailures: sheetFailures,
            artifacts: artifact.map { [$0] } ?? [])
        if outcome == .failed {
            await ScheduledRunSignals.notifyScheduledRunFailure(
                config: config, profile: profile, mode: mode,
                errorDescription: ReportEngine.noSourceLandedReason, recorder: nil,
                fallbackNotify: fallbackNotify, scheduleKey: "cli.\(kind).\(profile)",
                cardDay: startedAt)
        }
        return outcome
    }

    private func noteHeldCard() {
        ScheduledRunSignals.noteHeldCard(
            config?.notify ?? fallbackNotify, profile: profile, recorder: recorder)
    }

    /// Record the error, close the run record at exit 1, and post the failure
    /// card. Best-effort; the failure card is posted after the recorder is
    /// finished (as the scheduled path does) so webhook latency never blocks the
    /// exit. Does not swallow the error — the caller still rethrows it.
    func finishFailure(_ error: Error) async {
        // A config.yaml that did not load is told by its reason: its own text names the file's
        // path, and peers can read the run record and the card goes off the Mac.
        let desc = ConfigLoader.unreadableText(for: error)
        // Redaction boundary: the local Run History log gets the raw error
        // (operator's own workspace, matching HeadlessRun.swift's scheduled path);
        // only the webhook egress below is LogRedactor/DiagnosticRedactor-
        // scrubbed, inside notifyScheduledRunFailure.
        recorder?.record("[error] \(desc)")
        noteHeldCard()
        recorder?.finish(
            outcome: .failed, exitCode: 1, failureCause: RunFailureCause(error: error))
        await ScheduledRunSignals.notifyScheduledRunFailure(
            config: config, profile: profile, mode: mode,
            errorDescription: desc, recorder: nil, fallbackNotify: fallbackNotify,
            scheduleKey: "cli.\(kind).\(profile)", cardDay: startedAt
        )
    }

    /// Close a `backup` run: the record line, the success card for a complete one, the failure
    /// card for a failed one, and the record's outcome, which it returns for the command's exit
    /// code. `code` is jamf-cli's own, passed through for a failure (`RunOutcome.backup`).
    func finishBackup(
        code: Int32, keptNothing: Bool, failureDetail: String?,
        missing: CLIBridge.MissingPart?, failureCause: RunFailureCause? = nil
    ) async -> RunOutcome {
        let outcome = RunOutcome.backup(
            code: code, keptNothing: keptNothing, incomplete: honesty.incomplete)
        let line: String
        switch outcome {
        case .failed:
            line = "[error] " + (failureDetail ?? "backup for '\(profile)' failed")
        case .partial:
            line = "[partial] backup for '\(profile)' is incomplete; the lines above say which "
                + "product's part is missing"
        case .skipped:
            line = "[ok] backup ran for '\(profile)' and kept nothing: no Jamf Pro part was "
                + "written and Jamf Protect left no objects"
        case .ok:
            line = "[ok] backup complete for \(profile)"
                + (missing == nil ? "" : ", without Jamf Protect")
        }
        recorder?.record(line)
        if outcome == .ok, missing == nil, announcesSuccess {
            await ScheduledRunSignals.notifyScheduledRun(
                config: config, profile: profile, mode: mode, artifact: nil, partial: false,
                recorder: recorder, now: startedAt)
        }
        if outcome == .failed || missing != nil { noteHeldCard() }
        recorder?.finish(outcome: outcome, exitCode: code, failureCause: failureCause)
        if outcome == .failed {
            ScheduledRunSignals.giveBackPartStamp(
                after: !keptNothing && missing?.isStanding != true, profile: profile)
            await ScheduledRunSignals.notifyScheduledRunFailure(
                config: config, profile: profile, mode: mode,
                errorDescription: ScheduledRunSignals.failureText(
                    failureDetail ?? line, missing: missing),
                recorder: nil, fallbackNotify: fallbackNotify,
                scheduleKey: "cli.\(kind).\(profile)", cardDay: startedAt)
        } else {
            await ScheduledRunSignals.notifyMissingPart(
                missing, config: config, profile: profile, fallbackNotify: fallbackNotify,
                scheduleKey: "cli.\(kind).\(profile)", cardDay: startedAt)
        }
        return outcome
    }
}
