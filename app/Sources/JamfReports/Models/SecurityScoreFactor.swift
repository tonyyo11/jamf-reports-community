import Foundation

/// One input of the Security Score, as `security_policy.score_factors` lists it: what is
/// measured and how much it weighs. The score is Σ(weight × share) / Σ(weight) over the
/// factors that have data (`SecurityScoreCalculator`).
struct SecurityScoreFactor: Sendable, Hashable {
    enum Kind: String, CaseIterable, Sendable {
        case fileVault = "filevault", sip, firewall, gatekeeper
        case secureBoot = "secure_boot", bootstrapToken = "bootstrap_token"
        case osCurrent = "os_current", xprotectCurrent = "xprotect_current"
        case patchCompliance = "patch_compliance", checkedIn = "checked_in"
        case mscp, agent

        /// The control the security report counts for this kind.
        var control: SecurityControl? {
            switch self {
            case .fileVault: .fileVault
            case .sip: .sip
            case .firewall: .firewall
            case .gatekeeper: .gatekeeper
            default: nil
            }
        }

        /// Whether the factor's share needs the security snapshot: the four controls it counts,
        /// and the agent factor, whose denominator is that snapshot's Mac count (without it the
        /// share divides by the Macs that report the agent and reads higher than it is).
        var readsSecuritySnapshot: Bool { control != nil || self == .agent }

        /// Days a new release is allowed before a Mac counts as behind.
        var defaultGraceDays: Int? {
            switch self {
            case .osCurrent: 30
            case .xprotectCurrent: 14
            default: nil
            }
        }

        /// The kinds that name an agent or a baseline, of which a list can hold several.
        var takesTarget: Bool { self == .agent || self == .mscp }

        /// A rule gives each Mac a verdict (a boot policy the Mac may not support, a version the
        /// feed may lack, a check-in date that may not be usable), so a Mac left out may have
        /// reported fine. The screens say "could not be judged" for these and "did not report"
        /// for a control whose value the Mac itself gave or withheld.
        var judgesEachMac: Bool {
            switch self {
            case .secureBoot, .bootstrapToken, .osCurrent, .xprotectCurrent, .checkedIn: true
            default: false
            }
        }
    }

    let kind: Kind
    var weight: Double
    /// `os_current` and `xprotect_current` only; nil uses `Kind.defaultGraceDays`.
    var graceDays: Int?
    /// The agent (`agent`) or baseline (`mscp`) name, trimmed. Nil for the other kinds, and
    /// for an `mscp` factor that scores the first baseline.
    var target: String?

    init(_ kind: Kind, weight: Double, graceDays: Int? = nil, target: String? = nil) {
        self.kind = kind
        self.weight = weight
        self.graceDays = kind.defaultGraceDays == nil ? nil : graceDays
        let name = target?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.target = kind.takesTarget && name?.isEmpty == false ? name : nil
    }

    /// The kind, or `kind:<name>` for an agent or a named baseline.
    var id: String { target.map { "\(kind.rawValue):\($0)" } ?? kind.rawValue }

    /// One factor per key: names match case-insensitively, as `security_agents` names do.
    var key: String { id.lowercased() }

    var resolvedGraceDays: Int { graceDays ?? kind.defaultGraceDays ?? 0 }

    // MARK: Defaults

    static let defaultAgentWeight = 5.0
    static let defaultMSCPWeight = 10.0

    /// The native factors and their default weights, in the order the Scoring tab lists them.
    static let nativeDefaults: [SecurityScoreFactor] = [
        .init(.fileVault, weight: 15), .init(.sip, weight: 10), .init(.firewall, weight: 10),
        .init(.gatekeeper, weight: 5), .init(.secureBoot, weight: 5),
        .init(.bootstrapToken, weight: 5), .init(.osCurrent, weight: 15),
        .init(.xprotectCurrent, weight: 5), .init(.patchCompliance, weight: 10),
        .init(.checkedIn, weight: 5),
    ]

    /// What a workspace scores when `score_factors` is absent: every native factor, the first
    /// mSCP baseline when one is configured, and each named security agent.
    static func defaults(agents: [String], hasBaseline: Bool) -> [SecurityScoreFactor] {
        var factors = nativeDefaults
        if hasBaseline { factors.append(.init(.mscp, weight: defaultMSCPWeight)) }
        for name in agents {
            let factor = SecurityScoreFactor(.agent, weight: defaultAgentWeight, target: name)
            if factor.target != nil, !factors.contains(where: { $0.key == factor.key }) {
                factors.append(factor)
            }
        }
        return factors
    }

    // MARK: Labels

    /// The text for each mSCP baseline and agent name among `factors`, keyed by the factor's
    /// `id`, with names that read alike once cut told apart by " (2)", " (3)". The numbers come
    /// from `configured`, so a name carries the number here that it carries in the pickers and
    /// cards, whichever factors are listed; a name those lists lack is numbered after them.
    /// Baselines and agents are numbered apart, as their lists are. A screen that lists factors
    /// passes the result to `label`.
    static func targetLabels(
        _ factors: [SecurityScoreFactor], configured: ConfiguredNames
    ) -> [String: String] {
        let numbered = { (kind: Kind, listed: [String]) -> [(String, String)] in
            let named = factors.filter { $0.kind == kind }.compactMap(\.target)
            // A baseline is matched as an agent is, trimmed and in any case.
            return MetricLabelInputs.agentLabels(agentNames: listed + named)
                .map { (targetID(kind, $0.key), $0.value) }
        }
        return Dictionary(
            numbered(.mscp, configured.baselines) + numbered(.agent, configured.agents)
        ) { first, _ in first }
    }

    private static func targetID(_ kind: Kind, _ name: String) -> String {
        "\(kind.rawValue):\(name)"
    }

    /// The factor's name on screens and in reports. `staleDays` names the check-in window and
    /// `staleBasis` the dates it counts; `targetLabels` (see `targetLabels(_:)`) numbers a name
    /// that reads like another's, and a name it lacks is shown cut and cleaned.
    func label(
        staleDays: Int? = nil, staleBasis: [StaleBasis] = StaleBasis.default,
        targetLabels: [String: String] = [:]
    ) -> String {
        let shown: (String) -> String = {
            targetLabels[Self.targetID(kind, $0)] ?? ConfigSchema.displayText($0)
        }
        switch kind {
        case .fileVault: return L("FileVault")
        case .sip: return L("SIP")
        case .firewall: return L("Firewall")
        case .gatekeeper: return L("Gatekeeper")
        case .secureBoot: return L("Secure Boot at full security")
        case .bootstrapToken: return L("Bootstrap token escrowed")
        case .osCurrent: return L("macOS current (\(resolvedGraceDays)-day grace)")
        case .xprotectCurrent: return L("XProtect current (\(resolvedGraceDays)-day grace)")
        case .patchCompliance: return L("Patch compliance")
        case .checkedIn:
            return staleDays.map { StaleRule(days: $0, basis: staleBasis).checkedInLabel() }
                ?? L("Checked in recently")
        case .mscp: return target.map { L("mSCP: \(shown($0))") } ?? L("mSCP baseline")
        case .agent: return L("\(target.map(shown) ?? L("Agent")) connected")
        }
    }

    // MARK: Basis

    /// The summary's `securityScoreBasis` for the scored factors: `id=weight` each, in list
    /// order, so a changed weight is a changed definition. `,`, `=` and `%` in a name are
    /// percent-encoded. The checked-in factor's id carries `@2`: it left out the Macs with no
    /// usable date, a date in the future or no Jamf binary from then on, so a score from before
    /// is on another basis, once. Only the basis carries it: `id` and `key` name the factor.
    static func basis(_ factors: [SecurityScoreFactor]) -> String {
        factors.map {
            let word = $0.kind == .checkedIn ? "\($0.id)@2" : $0.id
            return "\(escaped(word))=\(weightText($0.weight))"
        }.joined(separator: ",")
    }

    /// `basis` with the `@<digits>` mark off each factor's kind word (a name after `:` is
    /// untouched), so two bases that differ only by a mark can be told from two that differ in
    /// their factors or weights.
    static func withoutDefinitionMarks(_ basis: String) -> String {
        basis.split(separator: ",", omittingEmptySubsequences: false).map { entry in
            let pieces = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let (word, target) = idParts(unescaped(String(pieces[0])))
            let id = target.map { "\(word):\($0)" } ?? word
            return ([escaped(id)] + pieces.dropFirst().map(String.init)).joined(separator: "=")
        }.joined(separator: ",")
    }

    /// Whether the recorded bases are more than one and differ only by a definition mark: the
    /// same factors at the same weights, counted two ways. A day with no recorded basis weighed
    /// other inputs (an earlier build's), so it is a different definition and never a mark.
    /// The Trends note, the group roll-up's note and the period report's note all ask this.
    static func differOnlyByMark(_ bases: [String?]) -> Bool {
        let recorded = bases.compactMap { $0 }
        guard recorded.count == bases.count, Set(recorded).count > 1 else { return false }
        return Set(recorded.map(withoutDefinitionMarks)).count == 1
    }

    /// An id as the basis writes it: the kind word without its `@<digits>` mark, and the name.
    /// Only the checked-in word carries a mark; any other `@` is part of what was written.
    private static func idParts(_ id: String) -> (word: String, target: String?) {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        var word = parts.first ?? ""
        if let mark = word.range(of: "@[0-9]+$", options: .regularExpression),
           word[..<mark.lowerBound] == Kind.checkedIn.rawValue {
            word.removeSubrange(mark)
        }
        return (word, parts.count > 1 ? parts[1] : nil)
    }

    /// The factor labels a basis names, in order: this format's ids, or an earlier build's
    /// metric names (`fileVault,sip,firewall,crowdstrike,mscp`), whose `crowdstrike` was the
    /// EDR agent. An unknown word is dropped.
    static func labels(
        inBasis basis: String, staleDays: Int? = nil, staleBasis: [StaleBasis] = StaleBasis.default,
        edrAgentName: String? = nil, configured: ConfiguredNames = ConfiguredNames()
    ) -> [String] {
        let ids = basis.split(separator: ",").map {
            unescaped(String($0.split(separator: "=").first ?? ""))
        }
        let factor = { (id: String) -> SecurityScoreFactor? in
            let (word, target) = idParts(id)
            return Kind(rawValue: word).map { SecurityScoreFactor($0, weight: 0, target: target) }
        }
        let targets = targetLabels(ids.compactMap(factor), configured: configured)
        return ids.compactMap { id in
            if id == "crowdstrike", let name = edrAgentName, !name.isEmpty {
                let shown = targets[targetID(.agent, name)] ?? ConfigSchema.displayText(name)
                return L("\(shown) connected")
            }
            if let label = legacyBasisLabels[id] { return label }
            return factor(id)?.label(
                staleDays: staleDays, staleBasis: staleBasis, targetLabels: targets)
        }
    }

    /// `configured` with the names `bases` hold after its own, for a sentence that shows more
    /// than one basis: numbered one basis at a time, a name reads "X (2)" in one and "X" in the
    /// next.
    static func configuredNames(
        _ configured: ConfiguredNames, adding bases: [String], edrAgentName: String?
    ) -> ConfiguredNames {
        var names = configured
        for entry in bases.flatMap({ $0.split(separator: ",") }) {
            let id = unescaped(String(entry.split(separator: "=").first ?? ""))
            let (word, target) = idParts(id)
            switch Kind(rawValue: word) {
            case .agent: names.agents += [target].compactMap { $0 }
            case .mscp: names.baselines += [target].compactMap { $0 }
            default: if id == "crowdstrike" { names.agents += [edrAgentName].compactMap { $0 } }
            }
        }
        return names
    }

    private static var legacyBasisLabels: [String: String] {
        [
            "fileVault": L("FileVault"), "crowdstrike": L("EDR agent"), "xprotect": L("XProtect"),
            "cve": L("CVE"), "secureBoot": L("Secure Boot"),
        ]
    }

    /// A weight as the basis and the report print it: six significant digits, the form every
    /// earlier release stored in `securityScoreBasis`, so a weight that did not change keeps the
    /// same basis across an upgrade. A text that has to read back as the same number is
    /// `exactWeightText`.
    static func weightText(_ weight: Double) -> String {
        weight == weight.rounded() ? String(Int(weight)) : String(format: "%g", weight)
    }

    /// A weight as the config file holds it: the shortest text that reads back as the same
    /// number, so the Scoring card's list and the file's list stay equal.
    static func exactWeightText(_ weight: Double) -> String {
        weight == weight.rounded() ? String(Int(weight)) : "\(weight)"
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: ",", with: "%2C")
            .replacingOccurrences(of: "=", with: "%3D")
    }

    private static func unescaped(_ text: String) -> String {
        text.replacingOccurrences(of: "%2C", with: ",")
            .replacingOccurrences(of: "%3D", with: "=")
            .replacingOccurrences(of: "%25", with: "%")
    }
}

/// What one factor measured: Macs that pass over Macs it could judge. For patch compliance
/// the units are device-title pairs.
struct SecurityScoreMeasure: Sendable, Equatable {
    let passing: Int
    let evaluated: Int
    /// The Macs the factor left out because they did not report it, of `macs`, the Macs it was
    /// asked of. Both 0 where the unit is not a Mac or nobody is left out (patch compliance;
    /// an agent, which counts a silent Mac as not connected).
    let notReported: Int
    let macs: Int

    init(passing: Int, evaluated: Int, notReported: Int = 0, macs: Int = 0) {
        self.passing = passing
        self.evaluated = evaluated
        self.notReported = notReported
        self.macs = macs
    }

    /// More than half the Macs did not report, so `share` is of the few that did: the one
    /// threshold the report's tiles and the app's control rows use.
    var mostlyUnreported: Bool {
        SecurityFleetCounts.mostlyUnreported(notReported: notReported, of: macs)
    }

    /// 0–100; nil when nothing could be judged.
    var share: Double? {
        guard evaluated > 0 else { return nil }
        return min(max(Double(passing) / Double(evaluated) * 100, 0), 100)
    }
}
