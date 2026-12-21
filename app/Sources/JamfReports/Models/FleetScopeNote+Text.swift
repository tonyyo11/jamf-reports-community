import Foundation

extension FleetScopeNote {
    /// The note a day's marker supports; nil for a day with no marker (the whole fleet). Macs
    /// are absent when the day counted none and could not scope any; mobile devices are
    /// uncounted when the day has some and no key, or a key with no readable count. `wholeFleet`
    /// names the figures of the surface that count every device whatever the switch says (see
    /// `proWholeFleetFigures`); the `security` shares join them when the day recorded them as
    /// whole fleet.
    init?(
        recorded: RecordedFleetScope?, hasMacs: Bool = true, hasMobile: Bool = false,
        wholeFleet: [String] = []
    ) {
        guard let recorded else { return nil }
        // A count is read under its population's key only: a key the writer never makes leaves
        // the population as one that was not counted.
        let macs = recorded.scopesMacs, mobile = recorded.scopesMobile
        self.init(
            macsLeftOut: macs ? recorded.macsLeftOut : nil,
            mobileLeftOut: mobile ? recorded.mobileLeftOut : nil,
            macsUnknown: macs ? recorded.macsUnknown : nil,
            mobileUnknown: mobile ? recorded.mobileUnknown : nil,
            unreadableSources: Set((macs ? recorded.unreadableSources ?? [] : []).compactMap(
                UnmanagedKeys.Source.init(rawValue:))),
            wholeFleetFigures: (recorded.securityWholeFleet ? [L("Security Posture")] : [])
                + wholeFleet,
            macsAbsent: !hasMacs && !macs,
            mobileUncounted: hasMobile && (!mobile || recorded.mobileLeftOut == nil),
            macsLeftOutNoBinary: macs ? recorded.macsLeftOutNoBinary : nil)
    }

    /// The note a run supports, with the Macs its join could not place, which the day's marker
    /// does not record. Every surface that builds its note from a run calls this.
    init?(run: SummaryScopeRun, hasMobile: Bool = false, wholeFleet: [String] = []) {
        self.init(
            recorded: run.recorded, hasMacs: run.wholeMacs > 0, hasMobile: hasMobile,
            wholeFleet: wholeFleet)
        unmatched = run.macsUnmatched
    }

    /// The notes for a screen whose figures come from `summary`: that day's note with the saved
    /// setting's disagreement with it (a flip before the next run), and beside it the
    /// unreadable note when config.yaml could not be read, which an archived note never
    /// replaces: the live figures follow the file, the day's note follows the run. `saved` is
    /// nil until the screen has read it, and then nothing is compared. Empty with the switch
    /// off on both sides.
    /// `reach` narrows both notes to one population (see `forMetric`); nil keeps every one.
    /// `keepsWholeFleetFigures` leaves the day's list of figures that count every device in
    /// (the security score mixes both kinds of input, so its note names them).
    static func forSummary(
        _ summary: DailySummary?, saved: FleetScope?, reach: ScopeReach? = nil,
        keepsWholeFleetFigures: Bool = false
    ) -> [FleetScopeNote] {
        var note = summary?.scopeNote
        if let saved, !saved.unreadable, let summary,
           let counted = leftUnmanagedOut(summary, reach: reach) {
            if saved.excludesUnmanaged != counted {
                // A day that counted the whole fleet has no note; only the change is said.
                if note == nil { note = FleetScopeNote(macsAbsent: true) }
                note?.switchedSinceRun = saved.excludesUnmanaged
            }
        }
        var unreadable = saved?.unreadableNote
        if let reach {
            note = note.map { $0.narrowed(to: reach, keepsWholeFleetFigures: keepsWholeFleetFigures) }
            if reach == .mobile, unreadable != nil {
                unreadable = FleetScopeNote(macsAbsent: true, mobileUncounted: true)
            }
        }
        return [note, unreadable].compactMap { $0 }
    }

    /// Whether a day's figures for `reach` (nil: the page's) left unmanaged devices out: false for
    /// a day with no marker, nil when the day could not say. A marker that confirms no exclusion
    /// (`confirmsExclusion`) is a run that could not read config.yaml, and a population with no
    /// key of its own could not be scoped: neither is evidence that devices were left out or that
    /// the setting changed since. For a `reach` it follows `scopeBasis`, so a figure the day
    /// counted whole is false here too.
    private static func leftUnmanagedOut(_ summary: DailySummary, reach: ScopeReach?) -> Bool? {
        guard let recorded = summary.fleetScope else { return false }
        guard let reach else { return recorded.confirmsExclusion ? true : nil }
        let basis = summary.scopeBasis(reach)
        if basis.isEmpty { return false }
        // A basis is a population's key, or two joined by "+". Only the key the writer makes
        // says devices were left out; `uncounted` and any other text (a peer's, or written by
        // hand) is a day that could not say.
        return basis.split(separator: "+").map(String.init)
            .contains(RecordedFleetScope.unmanagedOut) ? true : nil
    }

    /// The notes for one Trends metric: the page's, narrowed to the population the metric counts
    /// (`TrendSeries.Metric.scopeReach`), so a Mac figure says the Macs left out and a mobile
    /// figure the mobile devices. A figure that counts every device whatever the switch says (a
    /// product's own count, an aggregate, a security share the day could not recount) says that
    /// instead, and only while the switch is or was on.
    static func forMetric(
        _ metric: TrendSeries.Metric, label: String, summary: DailySummary?, saved: FleetScope?
    ) -> [FleetScopeNote] {
        guard metric.countsDevices else { return [] }
        let reach = metric.scopeReach
        let dayCountedWhole = reach == .security
            && summary?.fleetScope != nil && summary?.scopeBasis(reach) == ""
        if reach == .none || dayCountedWhole {
            let on = summary.flatMap { leftUnmanagedOut($0, reach: nil) } == true
                || saved?.excludesUnmanaged == true
            return on ? [wholeFleet([label])] : []
        }
        return forSummary(
            summary, saved: saved, reach: reach, keepsWholeFleetFigures: metric == .securityScore)
    }

    /// The note for one population: the Macs' or the mobile devices' sentences only, and none of
    /// the figure names the day's note lists for other screens.
    func narrowed(to reach: ScopeReach, keepsWholeFleetFigures: Bool = false) -> FleetScopeNote {
        var note = self
        if !keepsWholeFleetFigures { note.wholeFleetFigures = [] }
        switch reach {
        case .mobile:
            note.macsAbsent = true
            note.unmatched = nil
        case .macs, .security, .none:
            note.mobileLeftOut = nil
            note.mobileUnknown = nil
            note.mobileUncounted = false
        case .macsAndMobile:
            // A share over both populations says what it left out of each.
            break
        }
        return note
    }

    /// The note for a list of mobile devices the scope partitioned (the Audit's mobile
    /// findings): its left-out count, or that it could not be counted when no device reports a
    /// managed state or config.yaml could not be read, and that the Not managed finding counts the
    /// devices the scope left out (it is the finding about them). nil with the switch off.
    static func mobileList(leftOut: Int?, unknown: Int, scope: FleetScope) -> FleetScopeNote? {
        if scope.unreadable { return FleetScopeNote(macsAbsent: true, mobileUncounted: true) }
        guard scope.excludesUnmanaged else { return nil }
        return FleetScopeNote(
            mobileLeftOut: leftOut, mobileUnknown: unknown,
            wholeFleetFigures: [MobileFinding.unmanaged.name(staleDays: 0)], macsAbsent: true,
            mobileUncounted: leftOut == nil)
    }

    /// The note for a match share (Protect's, Security Cloud's) built over the kept devices on
    /// both sides, as the summary builds it: how many unmanaged Macs (and, unless `macsOnly`,
    /// mobile devices) the share and the counts beside it leave out. nil with the switch off.
    /// `wholeFleetFigure` names a share that is the store's own match, which counts every device
    /// whatever the scope: it is added as the whole-fleet caption. `rebuilt` is a share the screen
    /// rebuilt from the newest files (`readsNewestFiles`): every screen that rebuilds says so here.
    static func matchShare(
        devices: [FleetDevice], scope: FleetScope, macsOnly: Bool, wholeFleetFigure: String? = nil,
        rebuilt: Bool = false
    ) -> FleetScopeNote? {
        if scope.unreadable { return scope.unreadableNote }
        guard scope.excludesUnmanaged else { return nil }
        // A group where no device reports a managed state has nothing to leave out: its count
        // is uncounted, never 0 (as `mobileList`), and the devices are named as kept.
        func leftOut(_ belongs: (FleetDevice) -> Bool) -> (present: Bool, count: Int?, unknown: Int) {
            let members = devices.filter(belongs)
            func reads(_ device: FleetDevice) -> Bool {
                if case .value? = device.readings[.managed] { return true }
                return false
            }
            // A Mac the keys left out can have a blank reading: it is in `out` alone. With no keys
            // (`scopeKept` nil) every device with no readable value is unknown, as before.
            let unknown = members.filter { !reads($0) && ($0.scopeKept ?? true) }.count
            let told = members.contains { reads($0) || $0.scopeKept != nil }
            let out = told ? members.filter { !scope.keeps($0) }.count : nil
            return (!members.isEmpty, out, unknown)
        }
        let macs = leftOut { $0.platform == .macOS }
        let mobile = macsOnly ? (present: false, count: nil, unknown: 0)
            : leftOut { $0.platform != .macOS }
        return FleetScopeNote(
            macsLeftOut: macs.count, mobileLeftOut: mobile.present ? mobile.count : nil,
            macsUnknown: macs.present ? macs.unknown : nil,
            mobileUnknown: mobile.present ? mobile.unknown : nil,
            wholeFleetFigures: wholeFleetFigure.map { [$0] } ?? [], macsAbsent: !macs.present,
            mobileUncounted: mobile.present && mobile.count == nil, readsNewestFiles: rebuilt)
    }

    /// The Jamf Pro figures that count every device under the switch (spec table, class A):
    /// agent coverage, patch compliance, the compliance benchmark and P0 and P1 action items.
    /// A report names them as one list; a day names the ones it has (`DailySummary.scopeNote`).
    static func proWholeFleetFigures() -> [String] {
        [L("Agent coverage"), L("Patch compliance"), L("Compliance benchmark"), L("Action Items")]
    }

    /// The note with only the whole-fleet caption: for a screen whose figures ignore the
    /// scope, where "left out of these figures" would be false.
    static func wholeFleet(_ figures: [String]) -> FleetScopeNote {
        FleetScopeNote(wholeFleetFigures: figures, macsAbsent: true)
    }

    /// The note a screen draws whose figures all count every device whatever the switch says: it
    /// says so of the screen, without naming a figure, with the switch on; that the Macs could
    /// not be counted when config.yaml could not be read; nil otherwise. One decision for every
    /// such screen.
    static func wholeFleetScreen(scope: FleetScope) -> FleetScopeNote? {
        scope.excludesUnmanaged
            ? FleetScopeNote(macsAbsent: true, coversWholeScreen: true) : scope.unreadableNote
    }

    /// One whole sentence per fact, Macs first. A count that could not be read says so; a
    /// measured 0 is a 0. Plurals are two whole strings, never a suffix.
    var sentences: [String] {
        var lines: [String] = []
        if !macsAbsent { lines += macSentences }
        lines += mobileSentences
        if let other = unplatformedLeftOut, other > 0 {
            lines.append(other == 1
                ? L("\(other) unmanaged device of no known platform is left out of these figures.")
                : L("\(other) unmanaged devices of no known platform are left out of these figures."))
        }
        if coversWholeScreen {
            lines.append(L("This screen counts every device, unmanaged ones included."))
        } else if !wholeFleetFigures.isEmpty {
            // Beside a count of what was left out the names say which figures are the exception;
            // alone they say which figures these are.
            let names = Localization.joined(wholeFleetFigures)
            lines.append(lines.isEmpty
                ? L("These figures count every device, unmanaged ones included: \(names).")
                : L("Figures that count every device, unmanaged ones included: \(names)."))
        }
        if readsNewestFiles {
            lines.append(L("This match reads the newest collected files, whatever their age."))
        }
        switch switchedSinceRun {
        case true?:
            lines.append(L("Leave unmanaged devices out was turned on after this run, so its figures count every device until the next run."))
        case false?:
            lines.append(L("Leave unmanaged devices out was turned off after this run, so its figures leave unmanaged devices out until the next run."))
        case nil: break
        }
        return lines
    }

    var text: String { sentences.joined(separator: " ") }

    /// The same sentences in English, for a workbook, report, log or model prompt.
    var englishText: String { Localization.english { text } }

    private var macSentences: [String] {
        var lines: [String] = []
        if let macs = macsLeftOut {
            lines.append(macs == 1
                ? L("\(macs) unmanaged Mac is left out of these figures.")
                : L("\(macs) unmanaged Macs are left out of these figures."))
            if let noBinary = macsLeftOutNoBinary, noBinary > 0, macs > 0 {
                lines.append(noBinary == 1
                    ? L("\(noBinary) of them has no Jamf binary and stays under Outreach.")
                    : L("\(noBinary) of them have no Jamf binary and stay under Outreach."))
            }
        } else {
            lines.append(L("Unmanaged Macs could not be counted this run."))
        }
        if let unknown = macsUnknown, unknown > 0 {
            lines.append(unknown == 1
                ? L("\(unknown) Mac reports no managed state and is counted.")
                : L("\(unknown) Macs report no managed state and are counted."))
        }
        if let unmatched, unmatched > 0 {
            lines.append(unmatched == 1
                ? L("\(unmatched) Mac could not be matched by serial or Jamf ID and is counted.")
                : L("\(unmatched) Macs could not be matched by serial or Jamf ID and are counted."))
        }
        if unreadableSources.contains(.computers) {
            lines.append(L("Left-out Macs could not be fully counted: the computers inventory could not be read."))
        }
        if unreadableSources.contains(.compliance) {
            lines.append(L("Left-out Macs could not be fully counted: the device compliance list could not be read."))
        }
        return lines
    }

    private var mobileSentences: [String] {
        var lines: [String] = []
        if let mobile = mobileLeftOut {
            lines.append(mobile == 1
                ? L("\(mobile) unmanaged mobile device is left out of these figures.")
                : L("\(mobile) unmanaged mobile devices are left out of these figures."))
        } else if mobileUncounted {
            lines.append(L("Unmanaged mobile devices could not be counted this run."))
        }
        if let unknown = mobileUnknown, unknown > 0 {
            lines.append(unknown == 1
                ? L("\(unknown) mobile device reports no managed state and is counted.")
                : L("\(unknown) mobile devices report no managed state and are counted."))
        }
        return lines
    }

    /// The one headless log line: "unmanaged devices left out: Macs 4, mobile 2". A count that
    /// could not be read says so. Plain English by construction, never `L`.
    var logLine: String {
        func count(_ value: Int?, uncounted: Bool = true) -> String {
            value.map(String.init) ?? (uncounted ? "could not be counted" : "none")
        }
        var parts: [String] = []
        if !macsAbsent { parts.append("Macs \(count(macsLeftOut))") }
        if mobileLeftOut != nil || mobileUncounted { parts.append("mobile \(count(mobileLeftOut))") }
        var line = "unmanaged devices left out: " + parts.joined(separator: ", ")
        let kept = [("Macs", macsUnknown), ("mobile", mobileUnknown)]
            .compactMap { name, value in value.flatMap { $0 > 0 ? "\(name) \($0)" : nil } }
        if !kept.isEmpty { line += "; kept with no managed state: " + kept.joined(separator: ", ") }
        if let unmatched, unmatched > 0, !macsAbsent { line += "; kept unmatched: Macs \(unmatched)" }
        if let noBinary = macsLeftOutNoBinary, noBinary > 0, !macsAbsent {
            line += "; of the Macs, no Jamf binary: \(noBinary)"
        }
        if let other = unplatformedLeftOut, other > 0 { line += "; no known platform: \(other)" }
        let unread = unreadableSources.map(\.rawValue).sorted()
        if !unread.isEmpty { line += "; could not read: " + unread.joined(separator: ", ") }
        return line
    }
}

extension DailySummary {
    /// What this day's marker says it left out; nil for a day that counted the whole fleet.
    var scopeNote: FleetScopeNote? {
        var figures: [String] = []
        if crowdstrikePct != nil || securityAgentCoverage != nil { figures.append(L("Agent coverage")) }
        if patchPct != nil { figures.append(L("Patch compliance")) }
        if compliancePct != nil { figures.append(L("Compliance benchmark")) }
        if actionItemsP0 != nil || actionItemsP1 != nil { figures.append(L("Action Items")) }
        return FleetScopeNote(
            recorded: fleetScope, hasMacs: EnvironmentComposition.hasMacs(self),
            hasMobile: mobile != nil || (mobileDeviceCount ?? 0) > 0, wholeFleet: figures)
    }
}

extension TrendSeries.Metric {
    /// False for a figure that counts nothing about devices (server credentials, notifications,
    /// open alerts, installer titles, patch policies, ADE sync) or counts only the managed Macs
    /// the setting never leaves out (the four management shares): no scope note applies to it. No
    /// default, as `scopeReach` has none: a new figure must say, or it does not compile.
    var countsDevices: Bool {
        switch self {
        case .serverCredentialSoonestDays, .jamfProNotifications, .protectOpenAlerts,
             .appInstallersAtLevel, .patchPoliciesAtLevel, .adeSyncFailing,
             .mdmProfileNotExpired, .userApprovedMdm, .automatedEnrollment, .attested:
            false
        case .stability, .activeDevices, .stale, .managedDevices, .osCurrent, .protectMatched,
             .securityCloudMatched, .fileVault, .sip, .firewall, .gatekeeper, .securityScore,
             .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
             .mobileDataProtection, .mobileStale, .mobileJailbroken, .mobilePlatform,
             .compliance, .edrAgent, .agent, .patch, .mscpBandTrend, .protectComputers,
             .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected,
             .securityCloudDevices, .securityCloudHighRisk, .securityCloudMediumRisk, .lapsPending:
            true
        }
    }
}
