import Foundation

// MARK: - Portable seam model (ungated — compiles on every OS/toolchain)

/// One prioritized finding in a fleet insight. Plain `Sendable` value type so
/// the card and the stub generator construct/render it on every OS version.
struct InsightBullet: Sendable, Equatable {
    enum Severity: String, Sendable, Equatable, CaseIterable {
        case info, warning, critical
    }

    var text: String
    var severity: Severity
}

/// Portable insight result. NEVER carries `@Generable` — it must compile and be
/// constructible outside the macOS-27 gate (`StubInsightGenerator` builds it
/// directly, `AIInsightCard` renders it). The gated `@Generable` companion in
/// this file maps INTO this type before the value crosses the seam.
struct FleetInsight: Sendable, Equatable {
    var headline: String
    var bullets: [InsightBullet]

    /// The insight with its last bullet cut back to its last complete sentence, or dropped when
    /// it has none. A model that runs out of room stops mid-sentence without an error, and the
    /// half sentence would read as a finished finding. Earlier bullets are left alone: the
    /// model moved on from them.
    func endingOnSentence() -> FleetInsight {
        guard let last = bullets.last else { return self }
        var kept = bullets
        if let text = Self.completeSentences(of: last.text) {
            kept[kept.count - 1].text = text
        } else {
            kept.removeLast()
        }
        return FleetInsight(headline: headline, bullets: kept)
    }

    /// `text` up to its last full stop, question mark or exclamation mark that ends a
    /// sentence (a "." inside "98.5%" does not), closing quotes and brackets included.
    static func completeSentences(of text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let end = trimmed.matches(of: #/[.!?]["')\]”’]*(?=\s|$)/#).last?.range.upperBound
        return end.map { String(trimmed[..<$0]) }
    }
}

// MARK: - Pure input builder (ungated)

/// What a screen hands the generator: a header, the screen's focus and its
/// aggregate facts. A label can carry a name typed in config.yaml (a security agent
/// or a compliance benchmark), never a device, user, host or EA name.
struct FleetInsightInput: Sendable, Equatable {
    let title: String
    let focus: String
    let facts: [Fact]
    let notes: [String]
    /// The workspace's `display.percent_decimals`, so the model's figures match the screen's.
    var percentFormat: PercentFormat = .standard

    /// This input with the figures printed as `format` prints them.
    func formatted(_ format: PercentFormat) -> FleetInsightInput {
        var copy = self
        copy.percentFormat = format
        return copy
    }

    enum Value: Sendable, Equatable {
        case percent(Double)
        case count(Int)
        case number(Double)
        case text(String)
    }

    /// Which way is good: a nonzero change is called "better" or "worse" from it.
    /// A neutral fact prints its value only.
    enum Polarity: Sendable, Equatable {
        case higherIsBetter, lowerIsBetter, neutral
    }

    /// `label` is a state phrase. A higher-is-better share leads with its gap and the gap's
    /// change, "<label>: <complement> on M% of devices (down 2 pp vs prior, better); the other
    /// N% are fine" ("not met for M%" with no complement); a lower-is-better one, whose label
    /// is the gap, reads "<label> on N% of devices; <complement> on M%".
    /// `complement` is used only for `.percent` with non-neutral polarity; a `prior` of
    /// another `Value` case prints no change.
    struct Fact: Sendable, Equatable {
        let label: String
        let value: Value
        let prior: Value?
        let polarity: Polarity
        /// The other side of a device share ("not enabled"); nil when the
        /// remainder is not a device state, as for an average.
        var complement: String? = nil
    }

    /// The title, the focus, one line per fact, then the notes. A change reads "up" or
    /// "down" with its size, in percentage points for shares, whole numbers for counts and
    /// one decimal for numbers, then "better" or "worse" when it has a good direction.
    ///
    /// `maxApproxTokens` bounds the size at `charsPerToken` characters per token;
    /// the generator sizes it from the live model's room and tokenizer. An over-budget
    /// context is cut on a line boundary so a partial fact is never emitted.
    func promptContext(maxApproxTokens: Int = 1_500) -> String {
        let lines = [clean(title), "Focus: \(clean(focus))"]
            + facts.map { $0.line(format: percentFormat) } + notes.map(clean)
        return Self.budget(lines, maxApproxTokens: maxApproxTokens)
    }

    /// Latin text runs three to four characters per token; the low end keeps the
    /// heuristic from undercounting hex placeholders, paths and exit codes.
    static let charsPerToken = 3

    /// The most characters any one field (title, focus, label, text value, note) sends.
    static let fieldLimit = 200

    /// Sent by a builder whose facts have no earlier value, since the on-device model
    /// otherwise reads a single snapshot as a trend.
    static let noEarlierDataNote = "No figure here has an earlier value to compare with, so "
        + "describe the current state only: do not say anything improved, declined, regressed "
        + "or is trending."

    /// The session instructions for every insight card. Severity follows the verdict a line
    /// carries ("better", "worse"), never the direction of a number: fewer stale devices is a
    /// downward trend and an improvement.
    static let instructions = """
    You are a Mac fleet-operations analyst. Given a set of already-collected
    fleet metrics, produce a concise plain-language insight for an IT admin.
    Lead with a one-sentence headline on overall fleet health, then 1 to 6
    prioritized findings, no more than the lines support, each one or two
    short, complete sentences ending in a full stop. Base every statement
    only on the provided numbers; never invent metrics, targets or
    thresholds: no line gives a target, so never say a figure is above or
    below one. Name only metrics that appear in the provided lines, and
    never mention device age, hardware age or warranty: none is provided.
    A line that says "on N% of devices" or "not met for N%" gives the share
    in the state named just before it, a change in brackets after it is that
    share's change, and "the other M% are fine" gives the rest; any other
    percentage means what its label says. Say which direction
    is good using the line's own wording; never restate a percentage as its
    opposite.
    A line gives a change only as "up", "down" or "unchanged vs prior", and
    "better" or "worse" after it is the verdict: take it as written. A change
    with no verdict has no good or bad direction, and a line with no change
    gives none. Call something a regression or a decline only where its line
    says "worse", and an improvement only where it says "better"; otherwise
    describe the current figure alone.
    Use severity "critical" for a failing security control or a security
    figure marked "worse", "warning" for other gaps and every change marked
    "worse", and "info" for everything else, including every change marked
    "better" or "unchanged" and every figure with no good direction.
    Name macOS releases as the lines do. A higher macOS number is a newer
    release; "oldest" and "newest" describe this fleet only, and no line says
    which releases Apple still supports.
    """

    /// T-23: a summary's `date` is free text on synced storage and could carry
    /// prompt-injection text. Round-trip through the strict formatter so only a
    /// real `yyyy-MM-dd` value is ever emitted.
    static func safeDate(_ raw: String) -> String {
        guard let parsed = SummaryJSONParser.dateFormatter.date(from: raw) else {
            return "unknown date"
        }
        return SummaryJSONParser.dateFormatter.string(from: parsed)
    }

    /// Truncate the context to `maxApproxTokens` on a line boundary, dropping whole
    /// trailing lines so no partial fact is emitted.
    static func budget(_ lines: [String], maxApproxTokens: Int) -> String {
        let maxChars = max(0, maxApproxTokens) * charsPerToken
        var kept: [String] = []
        var used = 0
        for line in lines {
            let cost = line.count + 1  // +1 for the joining newline
            if used + cost > maxChars, !kept.isEmpty { break }
            kept.append(line)
            used += cost
        }
        return kept.joined(separator: "\n")
    }
}

// MARK: - Fleet digest

extension FleetInsightInput {
    /// The Overview's input: the newest daily summary, with changes against
    /// `previous`. Absent metrics are left out, never sent as 0.
    static func fleet(current: DailySummary, previous: DailySummary?) -> FleetInsightInput {
        func share(_ label: String, _ key: KeyPath<DailySummary, Double?>,
                   _ complement: String? = nil, comparable: Bool = true) -> Fact? {
            current[keyPath: key].map {
                Fact(label: label, value: .percent($0),
                     prior: comparable ? previous?[keyPath: key].map(Value.percent) : nil,
                     polarity: .higherIsBetter, complement: complement)
            }
        }
        func count(_ label: String, _ key: KeyPath<DailySummary, Int?>,
                   comparable: Bool = true) -> Fact? {
            current[keyPath: key].map {
                Fact(label: label, value: .count($0),
                     prior: comparable ? previous?[keyPath: key].map(Value.count) : nil,
                     polarity: .lowerIsBetter)
            }
        }
        // Whether the two days counted the devices a figure counts, by the one table that says
        // which devices that is.
        func sameDevices(_ metric: TrendSeries.Metric) -> Bool {
            DailySummary.scopeComparable(metric.scopeReach, current, previous)
        }
        let proxy = current.complianceIsProxy == true ? " [proxy metric]" : ""
        // A day that left every mobile device out kept 0 of them, which the model would read as
        // a fleet with none: the stand-in fact says so, as its value and never as a prior.
        // Worked out here to keep the literal below within the type checker's reach.
        let allMobileOut = current.mobileMeasuredEmpty
        let mobilePrior = sameDevices(.mobileManaged) && !allMobileOut
            && previous?.mobileMeasuredEmpty != true ? previous?.mobileDeviceCount : nil
        let candidates: [Fact?] = [
            // The Mac count only: a fleet with no Macs has no Mac fact, and its mobile count
            // stands in so the digest is never empty (the `mobile` facts below, when it has them).
            // A fleet whose Macs were all left out has Macs, so it says that instead.
            current.totalDevices > 0
                ? Fact(label: "Macs", value: .count(current.totalDevices),
                       prior: nil, polarity: .neutral)
                : EnvironmentComposition.hasMacs(current)
                ? Fact(label: "Macs counted (every Mac is unmanaged and was left out)",
                       value: .count(0), prior: nil, polarity: .neutral)
                : current.mobile != nil ? nil : current.mobileDeviceCount.map {
                    Fact(label: "Mobile devices (no Macs in this fleet)",
                         value: allMobileOut
                             ? Value.text("every mobile device is unmanaged and was left out")
                             : Value.count($0),
                         prior: mobilePrior.map(Value.count),
                         polarity: .neutral)
                },
            share("FileVault encrypted", \.fileVaultPct, "not encrypted",
                  comparable: sameDevices(.fileVault)),
            // osCurrentPct counts a Mac on a major the feed does not list as not current.
            share("OS current", \.osCurrentPct, "not on the newest release of its "
                  + "macOS version, or version not listed",
                  comparable: sameDevices(.osCurrent)),
            // A figure on the other basis (`patchPctBasis`) is no prior for this one.
            share("Patch compliance", \.patchPct,
                  comparable: previous?.patchPctBasis == current.patchPctBasis),
            // "SIP" alone reads as the VoIP protocol to the on-device model.
            share("System Integrity Protection (SIP) enabled", \.sipPct, "not enabled",
                  comparable: sameDevices(.sip)),
            share("Firewall enabled", \.firewallPct, "not enabled",
                  comparable: sameDevices(.firewall)),
            share("Gatekeeper enabled", \.gatekeeperPct, "not enabled",
                  comparable: sameDevices(.gatekeeper)),
            // The proxy and a benchmark's result, or two score definitions, do not compare.
            // "Compliance" alone merged with "Patch compliance" in the model's wording.
            share("Compliance benchmark" + proxy, \.compliancePct,
                  comparable: previous?.complianceIsProxy == current.complianceIsProxy),
            current.securityScore.map {
                Fact(label: "Security score", value: .number($0),
                     prior: previous?.securityScoreBasis == current.securityScoreBasis
                        && sameDevices(.securityScore)
                        ? previous?.securityScore.map(Value.number) : nil,
                     polarity: .higherIsBetter)
            },
            count("Stale devices (no recent check-in)", \.staleCount,
                  comparable: sameDevices(.stale)),
            count(SecurityFleetCounts.p0PromptLabel, \.actionItemsP0),
            count(SecurityFleetCounts.p1PromptLabel, \.actionItemsP1),
            count("P2 action items", \.actionItemsP2),
        ]
        let facts = candidates.compactMap { $0 }
            + mobileFacts(current: current, previous: previous)
        var notes = previous.map { ["Prior period for deltas: \(safeDate($0.date))."] } ?? []
        if let note = current.mobile.flatMap(mobileNote) { notes.append(note) }
        if let note = current.scopeNote { notes.append(note.englishText) }
        if !facts.contains(where: { $0.prior != nil }) { notes.append(noEarlierDataNote) }
        return FleetInsightInput(
            title: "Fleet snapshot for \(safeDate(current.date))",
            focus: "overall fleet health, the largest gaps, and what changed since the "
                + "prior period.",
            facts: facts,
            notes: notes
        )
    }
}

// MARK: - Mobile digest

extension FleetInsightInput {
    /// The mobile devices' facts (mobile spec 3.1): the figures the Overview's Mobile Devices
    /// section shows, from `DailySummary.mobile`, so a fleet with no mobile devices gets none.
    /// A figure no device reports is left out, never sent as 0, and `mobileNote` says how many
    /// devices each share counts.
    fileprivate static func mobileFacts(current: DailySummary, previous: DailySummary?) -> [Fact] {
        guard let mobile = current.mobile else { return [] }
        // Counted over other devices on the two days: no prior, as for a changed basis.
        let before = DailySummary.scopeComparable(
            TrendSeries.Metric.mobileManaged.scopeReach, current, previous) ? previous?.mobile : nil
        let osComparable = MobileSummary.osCurrentComparable(mobile, before)
        func share(
            _ label: String, _ key: KeyPath<MobileSummary, MobileSummary.Share?>, _ rest: String
        ) -> Fact? {
            guard let now = mobile[keyPath: key], let pct = now.pct else { return nil }
            let comparable = key != \.osCurrent || osComparable
            return Fact(label: label, value: .percent(pct),
                        prior: comparable ? before?[keyPath: key]?.pct.map(Value.percent) : nil,
                        polarity: .higherIsBetter, complement: rest)
        }
        func count(_ label: String, _ key: KeyPath<MobileSummary, Int?>) -> Fact? {
            mobile[keyPath: key].map {
                Fact(label: label, value: .count($0),
                     prior: before?[keyPath: key].map(Value.count), polarity: .lowerIsBetter)
            }
        }
        let managedLabel = EnvironmentComposition.hasMacs(current)
            ? "Managed mobile devices" : "Managed mobile devices (no Macs in this fleet)"
        // Built over the kept devices, the unmanaged count would read 0: the note says how many
        // were left out, and the figure is not sent.
        let mobileScoped = current.scopeBasis(TrendSeries.Metric.mobileManaged.scopeReach)
            == RecordedFleetScope.unmanagedOut
        return [
            Fact(label: managedLabel, value: .count(mobile.managed),
                 prior: before.map { Value.count($0.managed) }, polarity: .neutral),
            share("Mobile supervised (of managed)", \.supervised, "not supervised"),
            share("Mobile passcode compliant", \.passcode, "not passcode compliant"),
            share("Mobile OS current", \.osCurrent,
                  "behind the newest release of their OS version"),
            count("Stale mobile devices (no recent inventory update)", \.stale),
            count("Jailbroken mobile devices", \.jailbroken),
            mobileScoped ? nil : Fact(
                label: "Unmanaged mobile devices", value: .count(mobile.unmanaged),
                prior: before.map { Value.count($0.unmanaged) }, polarity: .lowerIsBetter),
            count("Mobile devices with software update errors", \.updateErrors),
        ].compactMap { $0 }
    }

    /// What each mobile share is over: it counts the devices that report the field, so "of N"
    /// keeps a small denominator from reading as the fleet.
    fileprivate static func mobileNote(_ mobile: MobileSummary) -> String? {
        let counted = [
            ("supervised, over managed devices", mobile.supervised),
            ("passcode", mobile.passcode), ("OS current", mobile.osCurrent),
        ].compactMap { name, share in share.map { "\(name) \($0.of)" } }
        return counted.isEmpty ? nil
            : "Mobile shares count only the mobile devices that report each field: "
                + counted.joined(separator: ", ") + "."
    }
}

// MARK: - Rendering

extension FleetInsightInput.Value {
    func text(format: PercentFormat) -> String {
        switch self {
        case .percent(let value): return format.text(value)
        case .count(let value): return "\(value)"
        // Every `.number` fact is a 0-100 score, printed as its percentage figure is.
        case .number(let value): return format.numberText(value)
        case .text(let value): return value
        }
    }
}


/// One line of at most `fieldLimit` characters, so a field can neither start a
/// prompt line of its own nor crowd out the facts.
private func clean(_ field: String) -> String {
    let flat = field.replacing(#/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]+/#, with: " ")
    return String(flat.trimmingCharacters(in: .whitespaces).prefix(FleetInsightInput.fieldLimit))
}

extension FleetInsightInput.Fact {
    /// A share with a complement states both sides, gap first, so the model never has to
    /// invert "SIP enabled: 1.0%" itself. A neutral fact prints its value only.
    func line(format: PercentFormat) -> String {
        let label = clean(self.label), shown = clean(value.text(format: format))
        let line = "- \(label): \(shown)"
        guard polarity != .neutral else { return line }
        guard case .percent(let share) = value else {
            return change(format: format).map { line + " (\($0))" } ?? line
        }
        let complement = complement.map(clean)
        // Rounded once, so a share and its remainder always add up to 100%.
        let rest = FleetInsightInput.Value.percent(max(0, 100 - format.rounded(share)))
            .text(format: format)
        // A complement with its own comma would otherwise run into "on".
        let on = complement?.contains(",") == true ? ", on" : " on"
        if polarity == .higherIsBetter {
            // The gap leads, with its own change: the on-device model words the first figure
            // of a line as the problem ("25% of devices have SIP disabled" for 25% on) and
            // reads the change as that figure's. A share with no named other side gets the
            // same shape: "70.0% (…, worse)" came back as "70% of devices are out of date".
            let moved = change(format: format, ofGap: true).map { " (\($0))" } ?? ""
            let gap = complement.map { "\($0)\(on) \(rest) of devices" } ?? "not met for \(rest)"
            return "- \(label): \(gap)\(moved); the other \(shown) are fine"
        }
        let both = complement.map { "- \(label) on \(shown) of devices; \($0)\(on) \(rest)" }
        return change(format: format).map { (both ?? line) + " (\($0))" } ?? both ?? line
    }

    /// The change from `prior` as the model reads it: its direction in words, its size, then
    /// the verdict when the fact has a good direction. It is taken between the rounded
    /// figures the line prints, so "91.2% (up 0.1 pp)" can never occur. `ofGap` gives the
    /// direction of the remainder, which moves the other way; the verdict is the same.
    private func change(format: PercentFormat, ofGap: Bool = false) -> String? {
        let delta: Double, size: String
        switch (value, prior) {
        case (.percent(let now), .percent(let then)?):
            delta = format.roundedChange(format.rounded(now) - format.rounded(then))
            size = format.points(abs(delta))
        case (.number(let now), .number(let then)?):
            delta = format.roundedChange(format.rounded(now) - format.rounded(then))
            size = format.changeNumberText(abs(delta))
        case (.count(let now), .count(let then)?):
            delta = Double(now - then)
            size = "\(abs(now - then))"
        default:
            return nil
        }
        guard delta != 0 else { return "unchanged vs prior" }
        let moved = "\((delta > 0) != ofGap ? "up" : "down") \(size) vs prior"
        guard polarity != .neutral else { return moved }
        let better = (delta > 0) == (polarity == .higherIsBetter)
        return "\(moved), \(better ? "better" : "worse")"
    }
}

// MARK: - Gated @Generable companion

#if canImport(FoundationModels) && compiler(>=6.4)   // 6.4 ships with Xcode 27 only
import FoundationModels

@available(macOS 27, *)
extension FleetIntelligence {
    /// Structured-output companion for guided generation. `@Generable`/`@Guide` are
    /// macOS 26+; they sit inside the macOS 27 gate with the rest of the layer. Maps 1:1 to
    /// the portable `FleetInsight`; never referenced outside this gate.
    @Generable
    struct GeneratedFleetInsight {
        @Guide(description: "One sentence, plain-language summary of overall fleet health.")
        var headline: String
        // At least one, not three: a fixed minimum made the model hunt for findings the lines
        // did not hold until the context window filled.
        @Guide(description: "Prioritized findings, each with a severity.", .count(1...6))
        var bullets: [GeneratedBullet]
    }

    @Generable
    struct GeneratedBullet {
        @Guide(description: "A single concrete, actionable finding in plain language: one or two "
               + "short sentences under 40 words, ending in a full stop.")
        var text: String
        var severity: GeneratedSeverity
    }

    /// An enum, so the model can only emit one of the three; there is no text to parse.
    @Generable
    enum GeneratedSeverity {
        case info, warning, critical

        var portable: InsightBullet.Severity {
            switch self {
            case .info: return .info
            case .warning: return .warning
            case .critical: return .critical
            }
        }
    }

    /// Map the guided-generation value into the portable seam model.
    static func map(_ generated: GeneratedFleetInsight) -> FleetInsight {
        FleetInsight(
            headline: generated.headline,
            bullets: generated.bullets.map {
                InsightBullet(text: $0.text, severity: $0.severity.portable)
            }
        )
    }
}
#endif
