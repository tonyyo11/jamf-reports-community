import Foundation

/// A block the Overview shows beneath its header and banners.
///
/// Raw values are persisted in the saved layout: never rename one. A section
/// added in a later release joins a saved layout at the end, shown.
/// Declaration order is the standard layout, which matches the order the
/// Overview used before it could be customized.
enum OverviewSection: String, CaseIterable, Identifiable, Sendable {
    case aiInsight
    case changes
    case managedDevices
    case scoreCards
    case osDistribution
    case mobileDevices
    case topFailingRules
    case securityAgents
    case recentActivity
    case workspaceStatus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .managedDevices:  L("Devices")
        case .scoreCards:      L("Score Cards")
        case .aiInsight:       L("AI Fleet Insight")
        case .changes:         L("Since last collect")
        case .osDistribution:  L("macOS Distribution")
        case .mobileDevices:   L("Mobile Devices")
        case .topFailingRules: L("Top Failing Rules")
        case .securityAgents:  L("Security Agents")
        case .recentActivity:  L("Recent Activity")
        case .workspaceStatus: L("Workspace Status")
        }
    }

    /// One line for the customize sheet: what the section shows and where
    /// its numbers come from.
    var summary: String {
        switch self {
        case .managedDevices:
            L("Computers and mobile devices in the latest daily summary.")
        case .scoreCards:
            L("The metric tiles you pick below, each with its change.")
        case .aiInsight:
            L("A plain-language reading of the latest summary, generated on this Mac.")
        case .changes:
            L("Macs that enrolled, left, went stale or turned FileVault off, patch policy failures, and mobile device counts, since the collect on an earlier day.")
        case .osDistribution:
            L("Macs per macOS version, and the share on a current release.")
        case .mobileDevices:
            L("Managed, supervised, passcode, current-OS, stale and jailbroken figures for iPads and iPhones, from the latest daily summary.")
        case .topFailingRules:
            L("Compliance rules failing on the most Macs.")
        case .securityAgents:
            L("Coverage of each agent listed under security_agents in Config.")
        case .recentActivity:
            L("The Macs that checked in most recently.")
        case .workspaceStatus:
            L("jamf-cli version and how many daily summaries this workspace holds.")
        }
    }

    var sfSymbol: String {
        switch self {
        case .managedDevices:  "desktopcomputer"
        case .scoreCards:      "square.grid.2x2"
        case .aiInsight:       "sparkles"
        case .changes:         "arrow.left.arrow.right"
        case .osDistribution:  "chart.pie"
        case .mobileDevices:   "ipad.and.iphone"
        case .topFailingRules: "list.number"
        case .securityAgents:  "shield.lefthalf.filled"
        case .recentActivity:  "clock.arrow.circlepath"
        case .workspaceStatus: "externaldrive"
        }
    }

    /// Half-width sections share a row with a half-width neighbour.
    var isHalfWidth: Bool {
        self == .osDistribution || self == .mobileDevices || self == .topFailingRules
    }

    /// Whether this environment can have anything to show here. A section whose data cannot
    /// exist is left out, not drawn as an Unavailable notice: a figure that could exist after
    /// a collect or a setup step is `OverviewUnavailable`'s job instead.
    func availability(
        in composition: EnvironmentComposition, hasJamfPro: Bool = true
    ) -> OverviewAvailability {
        switch self {
        case .changes:
            // Macs or mobile devices: every Jamf Pro fleet can have a comparison.
            return hasJamfPro ? .shown : .leftOut(L("Needs Jamf Pro."))
        case .osDistribution, .topFailingRules, .securityAgents, .recentActivity:
            return composition.allowsMacs ? .shown : .leftOut(L("No Macs in this environment."))
        case .mobileDevices:
            switch composition {
            case .mobileOnly, .mixed: return .shown
            case .macsOnly: return .leftOut(L("No mobile devices in the latest daily summary."))
            case .unknown: return .leftOut(L("No daily summary lists mobile devices yet."))
            }
        case .aiInsight, .managedDevices, .scoreCards, .workspaceStatus:
            return .shown
        }
    }
}

enum OverviewAvailability: Equatable, Sendable {
    case shown
    /// Not drawn on this Overview, and listed in Customize with this reason.
    case leftOut(String)
    /// Not drawn because the person's saved layout hides it; the environment could show it.
    case hiddenByLayout

    var isShown: Bool { self == .shown }
    var reason: String? {
        switch self {
        case .shown: nil
        case .leftOut(let why): why
        case .hiddenByLayout: L("Your layout turns it off.")
        }
    }
}

/// One section of the layout with whether, and why not, the Overview draws it.
struct PlannedSection: Equatable, Sendable {
    let section: OverviewSection
    let availability: OverviewAvailability
}

/// Which Overview sections show, and in what order. App-wide rather than per
/// profile, like the score-card selection: the layout is how a person likes to
/// read the screen, and a section a profile cannot fill says so in its slot
/// instead of moving everything around on a profile switch.
struct OverviewLayout: Equatable, Sendable {
    /// Every section exactly once, in display order.
    private(set) var order: [OverviewSection]
    private(set) var hidden: Set<OverviewSection>

    init(order: [OverviewSection] = OverviewSection.allCases,
         hidden: Set<OverviewSection> = []) {
        self.order = Self.normalized(order)
        self.hidden = hidden
    }

    static let standard = OverviewLayout()

    var visible: [OverviewSection] { order.filter { !hidden.contains($0) } }

    func isVisible(_ section: OverviewSection) -> Bool { !hidden.contains(section) }

    mutating func setVisible(_ section: OverviewSection, _ isVisible: Bool) {
        if isVisible { hidden.remove(section) } else { hidden.insert(section) }
    }

    /// Trades places with `other`. The editor moves a section past the
    /// neighbour it lists rather than by one index, because a section it does
    /// not list (the AI card on a Mac that cannot run it) may sit between
    /// them, and a one-place move would then look like it did nothing.
    mutating func swap(_ section: OverviewSection, with other: OverviewSection) {
        guard let from = order.firstIndex(of: section),
              let to = order.firstIndex(of: other) else { return }
        order.swapAt(from, to)
    }

    /// The saved order with duplicates dropped and any section the save
    /// predates appended, so every section appears exactly once.
    static func normalized(_ order: [OverviewSection]) -> [OverviewSection] {
        var seen = Set<OverviewSection>()
        var result = order.filter { seen.insert($0).inserted }
        result += OverviewSection.allCases.filter { !seen.contains($0) }
        return result
    }

    /// Every section the Overview accounts for, in layout order: drawn, or left out with the
    /// reason. The AI card is absent where it cannot run (the rule Customize uses); in demo mode
    /// it and Workspace Status are left out, since neither describes a real workspace.
    static func plan(
        layout: OverviewLayout, composition: EnvironmentComposition, hasJamfPro: Bool,
        demoMode: Bool, aiSupported: Bool
    ) -> [PlannedSection] {
        layout.order.compactMap { section in
            if section == .aiInsight, !aiSupported { return nil }
            if layout.hidden.contains(section) {
                return PlannedSection(section: section, availability: .hiddenByLayout)
            }
            let base = section.availability(in: composition, hasJamfPro: hasJamfPro)
            if base.isShown, demoMode, section == .aiInsight || section == .workspaceStatus {
                return PlannedSection(
                    section: section, availability: .leftOut(L("Not shown in demo mode.")))
            }
            return PlannedSection(section: section, availability: base)
        }
    }

    /// Rows to render: two adjacent sections that are both `pairable` share a
    /// row; everything else takes a row to itself. The caller decides what is
    /// pairable — a half-width section with nothing to show renders as a thin
    /// full-width notice, and pairing one would leave half a row empty.
    static func rows(
        _ sections: [OverviewSection],
        pairable: (OverviewSection) -> Bool
    ) -> [[OverviewSection]] {
        var rows: [[OverviewSection]] = []
        var index = 0
        while index < sections.count {
            let section = sections[index]
            let next = index + 1 < sections.count ? sections[index + 1] : nil
            if let next, pairable(section), pairable(next) {
                rows.append([section, next])
                index += 2
            } else {
                rows.append([section])
                index += 1
            }
        }
        return rows
    }

    /// Whether a platform choice leaves a section out: the three Mac sections under a mobile
    /// platform, the mobile section under macOS, nothing under no choice. The lens is a
    /// parameter, so this file never names the store that holds it. Not a reason `plan` gives:
    /// those say what a workspace cannot fill, and this one is the person's choice.
    static func leavesOut(_ section: OverviewSection, lens: DevicePlatform?) -> Bool {
        guard let lens else { return false }
        switch section {
        case .osDistribution, .topFailingRules, .securityAgents: return lens != .macOS
        case .mobileDevices: return lens == .macOS
        case .aiInsight, .changes, .managedDevices, .scoreCards, .recentActivity,
             .workspaceStatus: return false
        }
    }

    // MARK: Persistence

    private struct Stored: Codable {
        var order: [String]
        var hidden: [String]
    }

    /// JSON for UserDefaults.
    var serialized: String {
        let stored = Stored(order: order.map(\.rawValue),
                            hidden: hidden.map(\.rawValue).sorted())
        guard let data = try? JSONEncoder().encode(stored) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Lenient: an unknown raw value (a section a later release added, then a
    /// downgrade) is dropped rather than failing the whole layout, and an
    /// unreadable value falls back to the standard layout.
    static func parse(_ raw: String?) -> OverviewLayout {
        guard let raw, let data = raw.data(using: .utf8),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
            return .standard
        }
        return OverviewLayout(
            order: stored.order.compactMap(OverviewSection.init(rawValue:)),
            hidden: Set(stored.hidden.compactMap(OverviewSection.init(rawValue:)))
        )
    }
}

/// Why a section has nothing to show on the active profile.
struct OverviewUnavailable: Equatable, Sendable {
    let reason: String
    /// The screen that fixes it, when one does.
    var remedy: Tab? = nil

    /// Reasons Present gives too, in the Overview's words.
    static var noScoreCardsSelected: String { L("No score cards are selected.") }
    static var noScoreCardApplies: String {
        L("None of the selected score cards applies here: the security policy does not count its control (Config › Scoring), or this environment has no devices of its type.")
    }
    static var noComparisonYet: String {
        L("No comparison yet: needs devices collected on two different days.")
    }
}

/// Which score cards the Overview draws from the person's saved selection.
enum OverviewScoreCards {
    /// What a mobile-only environment shows when none of the saved cards applies to it.
    static let mobileDefaults: [TrendSeries.Metric] = [
        .mobileOSCurrent, .mobilePasscode, .mobileSupervised, .mobileDataProtection,
    ]

    /// The saved cards that are offered, in their saved order. On a mobile-only environment
    /// where none of a non-empty selection is, the mobile defaults stand in (mobile spec 3.2).
    /// The selection itself is never rewritten here, so switching back to an environment
    /// with Macs restores it; an empty selection stays empty, as the person chose.
    static func shown(
        selected: [TrendSeries.Metric], composition: EnvironmentComposition,
        isOffered: (TrendSeries.Metric) -> Bool
    ) -> [TrendSeries.Metric] {
        let offered = selected.filter(isOffered)
        guard offered.isEmpty, !selected.isEmpty, composition == .mobileOnly else {
            return offered
        }
        return mobileDefaults.filter(isOffered)
    }

    /// True for the only card a mobile-only environment shows. Switching it off would leave the
    /// saved selection with nothing offered, and the mobile defaults would stand in again, so the
    /// switch is held on; the Score Cards section's own switch is how to remove them.
    static func isLastOnMobileOnly(
        _ metric: TrendSeries.Metric, shown: [TrendSeries.Metric],
        composition: EnvironmentComposition
    ) -> Bool {
        composition == .mobileOnly && shown == [metric]
    }

    /// The selection with the cards `shown` drew in its place made part of it, for the first
    /// edit made while the mobile defaults stand in; otherwise the selection unchanged.
    static func adopting(
        selected: [TrendSeries.Metric], composition: EnvironmentComposition,
        isOffered: (TrendSeries.Metric) -> Bool
    ) -> [TrendSeries.Metric] {
        guard !selected.contains(where: isOffered) else { return selected }
        return selected + shown(selected: selected, composition: composition, isOffered: isOffered)
    }
}

extension TrendSeries.Metric {
    /// What a profile has to collect before this score card has a value. Shown
    /// on a selected card that has none, and in the customize sheet.
    var dataRequirement: String {
        switch self {
        case .stability:
            L("Needs patch status, jamf-cli's security report, or a compliance EA.")
        case .activeDevices, .stale:
            L("Needs the device-compliance report.")
        case .compliance:
            L("Needs jamf-cli's security report, or a compliance EA mapped in Config.")
        case .fileVault, .securityScore, .sip, .firewall, .gatekeeper:
            L("Needs jamf-cli's security report.")
        case .osCurrent:
            L("Needs the inventory summary and the SOFA feed.")
        case .edrAgent, .agent:
            L("Needs a security agent in Config and extension-attribute results.")
        case .patch:
            L("Needs the patch-status report.")
        case .mscpBandTrend:
            L("Needs a compliance baseline mapped in Config.")
        case .managedDevices:
            L("Needs a collected inventory.")
        case .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
             .mobileDataProtection, .mobileStale, .mobileJailbroken:
            L("Needs the mobile device inventory.")
        case .mobilePlatform(_, let figure):
            figure.metric.dataRequirement
        case .protectComputers, .protectMatched, .protectOpenAlerts,
             .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected:
            L("Needs Jamf Protect collected for this environment.")
        case .securityCloudDevices, .securityCloudMatched, .securityCloudHighRisk,
             .securityCloudMediumRisk:
            L("Needs Jamf Security Cloud collected for this environment.")
        case .serverCredentialSoonestDays, .jamfProNotifications, .lapsPending, .adeSyncFailing:
            L("Needs the server health sources collected for this Jamf Pro server.")
        case .appInstallersAtLevel, .patchPoliciesAtLevel:
            L("Needs App Installers deployments or patch policies collected for this Jamf Pro server.")
        case .mdmProfileNotExpired, .userApprovedMdm, .automatedEnrollment, .attested:
            L("Needs the computer inventory collected for this Jamf Pro server.")
        }
    }

    /// The security-policy control this card reports on; nil for any other card.
    var securityControl: SecurityControl? {
        switch self {
        case .fileVault: .fileVault
        case .sip: .sip
        case .firewall: .firewall
        case .gatekeeper: .gatekeeper
        default: nil
        }
    }

    /// False for a card whose control the policy does not count, for a Mac card where the
    /// environment has no Macs, and for a mobile card where it has no mobile devices: there
    /// is nothing to report on, so the Overview and its editor leave the card out. A stored
    /// selection naming it is kept, and shows again if the policy or the environment changes.
    /// The default composition is `.unknown`, which offers every Mac card and no mobile one.
    func isOffered(
        under policy: SecurityControlPolicy, in composition: EnvironmentComposition = .unknown
    ) -> Bool {
        // WorkspaceStore.isOffered checks the product
        if isProtect || isSecurityCloud || isServerHealth || isDeployment || isManagement {
            return true
        }
        if isMobile || isPlatformLine { return composition.allowsMobile }
        guard composition.allowsMacs else { return false }
        guard let control = securityControl else { return true }
        return policy.level(for: control) != .ignore
    }
}

extension Array where Element: Equatable {
    /// A copy with `element` moved `offset` places, clamped to the ends.
    /// Unchanged when `element` is absent.
    func moving(_ element: Element, by offset: Int) -> [Element] {
        guard let from = firstIndex(of: element) else { return self }
        let to = Swift.min(Swift.max(from + offset, 0), count - 1)
        guard to != from else { return self }
        var copy = self
        copy.remove(at: from)
        copy.insert(element, at: to)
        return copy
    }

    /// A copy with `element` moved to where `neighbour` sits. Steps over anything
    /// hidden between the two, which `moving(_:by:)` would swap with instead.
    func moving(_ element: Element, to neighbour: Element) -> [Element] {
        guard let from = firstIndex(of: element), let to = firstIndex(of: neighbour) else {
            return self
        }
        return moving(element, by: to - from)
    }
}

/// The Overview's score cards under a platform choice (spec 2.1). A card that counts the chosen
/// platform alone is drawn as that platform's; one that counts it and more stays, with a note
/// saying what it covers; one that counts only other platforms is left out and named. The
/// choice is a parameter and the stored selection is never edited: a swapped card is a
/// `mobilePlatform` metric, which a stored list refuses.
enum OverviewLens {
    typealias Metric = TrendSeries.Metric

    /// What a card that stays with more than the chosen platform covers.
    enum Note: Equatable, Sendable {
        case coversAllMobile, coversSecurityCloud, coversEveryPlatform

        var text: String {
            switch self {
            case .coversAllMobile: L("Covers all mobile devices")
            case .coversSecurityCloud: L("Covers Security Cloud devices on every platform")
            case .coversEveryPlatform: L("Covers every platform")
            }
        }
    }

    /// `shown` is the card in the person's selection, `drawn` the figure it reads now.
    struct Card: Equatable, Identifiable {
        let shown: Metric
        let drawn: Metric
        let note: Note?

        var id: String { shown.rawValue }
    }

    struct Result: Equatable {
        let cards: [Card]
        /// The shown cards the choice leaves out, which the "Not shown for" line counts.
        let leftOut: [Metric]
    }

    /// `offered` holds the chosen platform's lines the Trends picker offers
    /// (`TrendMetricOffer`), so a swap never draws a figure that platform has no series for.
    static func cards(shown: [Metric], lens: DevicePlatform?, offered: Set<Metric>) -> Result {
        guard let lens else {
            return Result(cards: shown.map { Card(shown: $0, drawn: $0, note: nil) }, leftOut: [])
        }
        let isMac = lens == .macOS
        var cards: [Card] = []
        var leftOut: [Metric] = []
        for metric in shown {
            switch metric.covers {
            case .macs, .macsFromServer, .protectComputers:
                if isMac { cards.append(Card(shown: metric, drawn: metric, note: nil)) }
                else { leftOut.append(metric) }
            case .platform:
                if case .mobilePlatform(let word, _) = metric, !isMac, word == lens.rawValue {
                    cards.append(Card(shown: metric, drawn: metric, note: nil))
                } else {
                    leftOut.append(metric)
                }
            case .allMobile:
                if isMac { leftOut.append(metric); continue }
                let line = TrendSeries.MobileFigure(metric: metric)
                    .map { Metric.mobilePlatform(lens.rawValue, $0) }
                if let line, offered.contains(line) {
                    cards.append(Card(shown: metric, drawn: line, note: nil))
                } else {
                    cards.append(Card(shown: metric, drawn: metric, note: .coversAllMobile))
                }
            case .securityCloud:
                cards.append(Card(shown: metric, drawn: metric, note: .coversSecurityCloud))
            case .server:
                cards.append(Card(shown: metric, drawn: metric, note: .coversEveryPlatform))
            }
        }
        return Result(cards: cards, leftOut: leftOut)
    }

    /// The one line under the header naming what the choice left out; nil when nothing is.
    /// `sections` are the ones the Overview would draw without the choice, `cards` the count
    /// `cards(...)` left out.
    static func notShownLine(
        lens: DevicePlatform, sections: [OverviewSection], cards: Int
    ) -> String? {
        var parts = sections.filter { OverviewLayout.leavesOut($0, lens: lens) }.map(\.title)
        if cards > 0 {
            parts.append(lens == .macOS
                ? (cards == 1 ? L("\(cards) mobile score card") : L("\(cards) mobile score cards"))
                : (cards == 1 ? L("\(cards) Mac score card") : L("\(cards) Mac score cards")))
        }
        guard !parts.isEmpty else { return nil }
        return L("Not shown for \(LShown(lens.rawValue)): \(parts.joined(separator: ", "))")
    }

    /// The Devices tile's count: the Macs for macOS, else the platform's own device count from
    /// the summary's per-platform figures. nil where the summary has no entry, never 0.
    static func devicesCount(
        lens: DevicePlatform, totalDevices: Int?, platforms: [String: MobileSummary]?
    ) -> Int? {
        lens == .macOS ? totalDevices : platforms?[lens.rawValue]?.devices
    }

    /// The summary's form-factor counts cut to the platform's own device type, for the mobile
    /// section's Devices line. nil in, nil out.
    static func formFactors(_ counts: [String: Int]?, lens: DevicePlatform) -> [String: Int]? {
        let key: String? = switch lens {
        case .iPadOS: "iPad"
        case .iOS: "iPhone"
        case .tvOS: "Apple TV"
        case .visionOS: "Vision Pro"
        case .macOS, .watchOS, .unknown: nil
        }
        return counts.map { all in all.filter { $0.key == key } }
    }
}
