import Foundation

/// What an Overview's collecting line says: one lead, a schedule fault that is never hidden,
/// trailing facts and the actions on offer. Pure: every input is passed in, the clock included.
struct CollectingStatus: Equatable, Sendable {
    /// In the order they are tried; the first that applies leads.
    enum Lead: Equatable, Sendable {
        case folderNotUsed
        case collectingNow
        case neverCollected
        case scheduleFault
        case dataOld(days: Int)
        case noSchedule
        case onSchedule
    }

    enum Action: Equatable, Sendable {
        case collectNow
        case openAutomation
    }

    struct Inputs: Sendable {
        /// A collect in flight for this workspace here, or the background lock held.
        var collecting = false
        /// nil until the Overview's health has loaded.
        var cacheSource: CacheSource?
        /// nil until schedule health has been evaluated for this workspace.
        var issues: [AutomationHealthIssue]?
        /// nil until schedule health has been evaluated for this workspace, and after it while
        /// the schedule list cannot be read: then no "on schedule" or "No schedule set" is said.
        var scheduleCovered: Bool?
        var summaryWrittenAt: Date?
        /// `DailySummary.collectionSources` of the newest day.
        var sources: [String: String]?
        var nextDue: Date?
        var peerText: String?
        /// False when the Automation screen is hidden.
        var canOpenAutomation = true
        var demo = false
        /// Why `jamf_cli.data_dir` is not used, in the screens' words.
        var folderNotUsed: String?
        var now: Date
    }

    let lead: Lead
    let leadText: String
    /// The schedule fault as a second sentence, when another lead is in front of it.
    let fault: String?
    let facts: [String]
    let actions: [Action]
    /// The schedules at fault and why, with no clock text.
    var faultKeys: [String] = []

    /// What a change of the line is announced for: the lead and what is at fault. The times in
    /// the text move by themselves, so the text is not watched.
    var changeKey: [String] { ["\(lead)"] + faultKeys }

    var announcement: String {
        ([leadText] + [fault].compactMap { $0 }).joined(separator: ". ")
    }

    /// Warn only where something is wrong; a workspace collected by hand is not.
    var isWarning: Bool {
        if fault != nil { return true }
        switch lead {
        case .folderNotUsed, .scheduleFault, .dataOld: return true
        case .collectingNow, .neverCollected, .noSchedule, .onSchedule: return false
        }
    }

    /// The whole line as one sentence, for VoiceOver.
    var sentence: String {
        ([leadText] + [fault].compactMap { $0 } + facts).joined(separator: ". ")
    }

    /// nil while a positive claim ("on schedule", "no schedule set") would rest on an input
    /// that has not been read yet or could not be. A collect in flight is known at once; so are
    /// the leads that do not rest on the schedule list (never collected, a fault, data old).
    static func build(_ inputs: Inputs) -> CollectingStatus? {
        if inputs.demo {
            return CollectingStatus(
                lead: .onSchedule, leadText: leadText(.onSchedule), fault: nil,
                facts: facts(inputs, tickerOff: false), actions: [])
        }
        // A linked-folder note is neither a late run nor a failed one.
        let issues = (inputs.issues ?? []).filter { $0.kind != .warning }
        let faultText = issues.isEmpty ? nil : scheduleFaultText(issues, now: inputs.now)
        let faultKeys = issues.map {
            [$0.label, $0.kind.rawValue, $0.reason ?? "", $0.lastRunCause?.rawValue ?? "",
             $0.lastRunExitCode.map(String.init) ?? ""].joined(separator: "|")
        }.sorted()
        // A collect would refuse the same folder, so none is offered and no date is claimed.
        if let why = inputs.folderNotUsed {
            return CollectingStatus(
                lead: .folderNotUsed, leadText: why, fault: faultText, facts: [],
                actions: actions(.folderNotUsed, hasFault: faultText != nil)
                    .filter { $0 != .openAutomation || inputs.canOpenAutomation },
                faultKeys: [why] + faultKeys)
        }
        let lead: Lead
        if inputs.collecting {
            lead = .collectingNow
        } else {
            guard let cache = inputs.cacheSource, inputs.issues != nil,
                  let settled = settledLead(
                      cache: cache, hasFault: faultText != nil, covered: inputs.scheduleCovered,
                      now: inputs.now)
            else { return nil }
            lead = settled
        }
        let leads = lead == .scheduleFault
        return CollectingStatus(
            lead: lead,
            leadText: leads ? (faultText ?? "") : leadText(lead),
            fault: leads ? nil : (lead == .collectingNow || lead == .neverCollected ? faultText : nil),
            facts: facts(
                inputs,
                tickerOff: issues.contains {
                    $0.kind == .tickerDisabled || $0.kind == .tickerSilent
                }),
            actions: actions(lead, hasFault: faultText != nil)
                .filter { $0 != .openAutomation || inputs.canOpenAutomation },
            faultKeys: faultKeys)
    }

    private static func settledLead(
        cache: CacheSource, hasFault: Bool, covered: Bool?, now: Date
    ) -> Lead? {
        if cache == .neverFetchedLive { return .neverCollected }
        if hasFault { return .scheduleFault }
        if case .stale(let date) = cache {
            return .dataOld(days: max(1, Int(now.timeIntervalSince(date) / 86_400)))
        }
        guard let covered else { return nil }
        return covered ? .onSchedule : .noSchedule
    }

    private static func actions(_ lead: Lead, hasFault: Bool) -> [Action] {
        switch lead {
        case .folderNotUsed: hasFault ? [.openAutomation] : []
        case .collectingNow: hasFault ? [.openAutomation] : []
        case .neverCollected: hasFault ? [.collectNow, .openAutomation] : [.collectNow]
        case .scheduleFault: [.openAutomation, .collectNow]
        case .dataOld: [.collectNow]
        case .noSchedule: [.openAutomation]
        case .onSchedule: []
        }
    }

    static func leadText(_ lead: Lead) -> String {
        switch lead {
        case .collectingNow: L("Collecting now")
        case .neverCollected: L("No data collected yet")
        case .folderNotUsed, .scheduleFault: ""
        case .dataOld(let days): days == 1 ? L("Data is \(days) day old") : L("Data is \(days) days old")
        case .noSchedule: L("No schedule set")
        case .onSchedule: L("Collecting on schedule")
        }
    }

    /// Each fact is shown whenever it is known, whatever the lead. "Next due" is left out while
    /// background running is off: nothing is due on a schedule that cannot fire. The figures'
    /// day is not a fact: every host draws the issues block, whose heading names it.
    private static func facts(_ inputs: Inputs, tickerOff: Bool) -> [String] {
        var facts: [String] = []
        if let written = inputs.summaryWrittenAt {
            facts.append(L("last collect \(relative(written, now: inputs.now))"))
        }
        if let note = ProvenanceBadge.degradedNote(inputs.sources) { facts.append(note) }
        if let next = inputs.nextDue, next > inputs.now, !tickerOff {
            facts.append(L("next due at or after \(FileDisplay.date(next))"))
        }
        if let peer = inputs.peerText { facts.append(peer) }
        return facts
    }

    /// Every caller passes a past event; a time after `now` is a clock read taken before the
    /// event was written (a summary saved after the line's inputs), so it reads as now.
    static func relative(_ date: Date, now: Date) -> String {
        Localization.relative(min(date, now), to: now)
    }

    /// One summary of overdue and failing scheduled runs (the 2.6 dead-man switch wording).
    /// Background running off outranks every schedule; overdue outranks failing.
    static func scheduleFaultText(_ issues: [AutomationHealthIssue], now: Date) -> String {
        if let off = issues.first(where: { $0.kind == .tickerDisabled }) {
            return off.ticker == .notRegistered
                ? off.rowDetail
                : L("Automation is off — \(ProductName.display) is not allowed to run in the background. Open Automation to fix it.")
        }
        if let silent = issues.first(where: \.reportsSilentItem) {
            return silent.rowDetail
        }
        let overdue = issues.filter { $0.kind == .overdue }
        let failing = issues.filter { $0.kind == .failing }
        if let first = overdue.first {
            let when = first.expectedFire.map { relative($0, now: now) } ?? L("on schedule")
            let last = first.lastRunFinishedAt.map { relative($0, now: now) } ?? L("never")
            let more = overdue.count > 1 ? L(" (+\(overdue.count - 1) more)") : ""
            if first.isMulti {
                // The all-profiles managed agent: labelled fleet-wide so it is not read as
                // this workspace's own backup or collect.
                return L("Managed automation (all profiles) — \(WorkspaceStore.fleetWideDisplayName(first.displayName)) should have run \(when); last success \(last)\(more).")
            }
            return L("Scheduled run overdue — \(first.displayName) should have run \(when); last success \(last)\(more).")
        }
        let more = failing.count > 1 ? L(" (+\(failing.count - 1) more)") : ""
        guard let firstFailing = failing.first else {
            return L("A scheduled run failed on its last run\(more) — check Automation.")
        }
        let name: String
        if firstFailing.isMulti {
            name = L("Managed automation (all profiles) — \(WorkspaceStore.fleetWideDisplayName(firstFailing.displayName))")
        } else {
            name = firstFailing.displayName
        }
        let last = firstFailing.lastRunFinishedAt.map { relative($0, now: now) } ?? L("never")
        // Name the cause when the run recorded one, so the line says why, not only "failed".
        if let reason = firstFailing.reason {
            // An unreadable time's reason says what still runs; a lead would contradict it.
            return firstFailing.unreadableTime
                ? "\(name)\(more): \(reason)"
                : L("\(name) can't run\(more). \(reason)")
        }
        if let cause = firstFailing.failureCauseText(operation: L("Last run")) {
            return L("\(name) failed \(last)\(more). \(cause)")
        }
        return L("\(name) failed on its last run \(last)\(more) — check Automation.")
    }
}
