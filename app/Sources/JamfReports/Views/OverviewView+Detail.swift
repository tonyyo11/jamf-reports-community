import SwiftUI

extension OverviewView {
    @ViewBuilder
    func overviewDetail(_ destination: OverviewDrillDown) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Metrics.detailSectionGap) {
                switch destination {
                case .metric(let metric):
                    metricDetail(metric)
                case .osDistribution:
                    osDistributionDetail
                case .failingRules:
                    failingRulesDetail
                case .securityAgent(let name):
                    if let agent = agents.first(where: { $0.name == name }) {
                        securityAgentDetail(agent)
                    }
                case .recentActivity:
                    recentActivityDetail
                }
            }
            .padding(EdgeInsets(top: Theme.Metrics.pagePadTop,
                                leading: Theme.Metrics.pagePadH,
                                bottom: Theme.Metrics.pagePadBottom,
                                trailing: Theme.Metrics.pagePadH))
        }
        .background(Theme.Colors.winBG)
        // Esc pops the drill-down. Hidden zero-size button with .cancelAction
        // is the canonical SwiftUI pattern — system back-chevron doesn't expose
        // a keyboard-shortcut surface, so we add our own.
        .background {
            Button("", action: popDrillDown)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    private func metricDetail(_ metric: TrendSeries.Metric) -> some View {
        let values = metricValues(metric)
        let dates = workspace.demoMode ? [] : trendStore.currentPoints(metric: metric).map(\.date)
        let current = values.last ?? 0
        let first = values.first ?? current
        // A share's change is taken between the figures as printed, as on the tiles.
        let shown = metric.unit == "%" ? values.map(percentFormat.rounded) : values
        let figures = MetricDetailFigures.make(
            values: shown,
            // Printed values, so "Previous" is the figure the Trends hero printed that day.
            comparable: (workspace.demoMode
                ? values : trendStore.comparablePoints(metric: metric).map(\.printedValue))
                .map { metric.unit == "%" ? percentFormat.rounded($0) : $0 },
            value: { metricValueLabel($0, metric: metric) },
            delta: { metricDeltaLabel($0, metric: metric) })
        // Same reasoning as the Overview tiles: name the day rather than imply
        // a fixed cadence. "Previous" alone gave no way to tell yesterday from
        // three weeks ago after a run of missed collects.
        let previousLabel = dates.count > 1
            ? IssuesBlockText.day(dates[dates.count - 2])
            : nil
        return VStack(alignment: .leading, spacing: Theme.Metrics.detailSectionGap) {
            PageHeader(
                kicker: metricDetailTitle(metric),
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: metricDetailTitle(metric),
                subtitle: MetricDetailFigures.summaryCount(
                    values.count,
                    of: workspace.demoMode ? nil : trendStore.filteredSummaries.count)
                    + " · \(workspace.profile)"
            )
            // DRAFT — needs visual verification at PageScaffold.minSupportedWidth; same fix as
            // the security-agent drill-down: one height for the row.
            EqualHeightTileGrid(minTileWidth: 180, spacing: Theme.Metrics.detailTileGap) {
                StatTile(label: L("Current"), value: figures.current, fillsHeight: true)
                StatTile(label: L("Previous"), value: figures.previous, sub: previousLabel,
                         fillsHeight: true)
                StatTile(label: L("Change"), value: figures.change,
                         sub: figures.hasChange
                            ? previousLabel.map { L("vs \($0)") } ?? L("vs the previous snapshot")
                            : nil,
                         fillsHeight: true)
            }
            Card(padding: Theme.Metrics.cardPad) {
                VStack(alignment: .leading, spacing: Theme.Metrics.detailCardContentGap) {
                    SectionHeader(title: L("Snapshot Values"))
                    if values.isEmpty {
                        Text("No data yet: no trend summary has a value for this metric.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    } else {
                        Sparkline(
                            values: values, color: Color(hex: metric.colorHex),
                            domain: metric.unit == "%" ? 0...100 : nil
                        )
                        .frame(height: 90)
                        HStack {
                            Mono(text: L("First \(metricValueLabel(first, metric: metric))"))
                            Spacer()
                            Mono(text: L("Latest \(metricValueLabel(current, metric: metric))"),
                                 color: Theme.Colors.goldBright)
                        }
                    }
                    Divider().background(Theme.Colors.hairline)
                    HStack {
                        detailHint(for: metric)
                        Spacer()
                        ForEach(relatedDestinations(metric, latest: values.last)) { destination in
                            PNPButton(
                                title: destination.title, icon: destination.tab.sfSymbol, size: .sm
                            ) {
                                if let query = destination.query { query.open() } else {
                                    navigate(to: destination.tab)
                                }
                            }
                            .help(destination.help)
                        }
                    }
                }
            }
        }
    }

    private var osDistributionDetail: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.detailSectionGap) {
            PageHeader(
                kicker: L("macOS Distribution"),
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: L("macOS Distribution"),
                subtitle: osDeviceCount == 1 ? L("1 device across 1 version")
                    : osVersionCount == 1 ? L("\(osDeviceCount) devices across 1 version")
                    : L("\(osDeviceCount) devices across \(osVersionCount) versions")
            )
            Card(padding: Theme.Metrics.cardPad) {
                VStack(alignment: .leading, spacing: Theme.Metrics.detailCardContentGap) {
                    ForEach(osRows) { item in
                        let row = detailProgressRow(
                            label: item.version,
                            value: item.pct,
                            trailing: "\(item.count) · \(percentFormat.text(item.pct))",
                            color: Color(hex: item.colorHex)
                        )
                        if let query = Self.osReleaseQuery(
                            item, opensDeviceList: workspace.opensDeviceList) {
                            Button { query.open() } label: {
                                HStack(spacing: 6) {
                                    row
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(Theme.Text.tertiary(contrast))
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L("Open Devices filtered to these Macs."))
                            .accessibilityHint(L("Opens Devices filtered to these Macs."))
                        } else {
                            row
                        }
                    }
                    Divider().background(Theme.Colors.hairline)
                    HStack {
                        Text("Devices lists every Mac and filters them by macOS version.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                        Spacer()
                        if let query = Self.allMacsQuery(
                            opensDeviceList: workspace.opensDeviceList) {
                            PNPButton(title: L("Open all Macs"), icon: Tab.devices.sfSymbol, size: .sm) {
                                query.open()
                            }
                        }
                    }
                }
            }
        }
    }

    /// A macOS Distribution row's Devices link: the Macs on that release, carrying the row's
    /// count. The row counts the inventory summary, the list the device store, so a gap gets
    /// the list's usual sentence. Nil for a pooled row or with no device list. The distribution
    /// counts every Mac whatever the switch says, so the list opens with unmanaged ones included.
    static func osReleaseQuery(_ row: OSDistribution, opensDeviceList: Bool) -> DeviceQuery? {
        guard opensDeviceList, let release = row.release else { return nil }
        return DeviceQuery(platforms: [.macOS], predicates: [.field(.osRelease, release)],
                           shown: ShownFigure(count: row.count, figure: .other),
                           listsWholeFleet: true)
    }

    private var failingRulesDetail: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.detailSectionGap) {
            PageHeader(
                kicker: L("Top Failing Rules"),
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: L("Top Failing Rules"),
                subtitle: L("\(failingRulesLabel) · highest failure counts")
            )
            Card(padding: Theme.Metrics.cardPad) {
                VStack(alignment: .leading, spacing: Theme.Metrics.detailCardContentGap) {
                    ForEach(failingRules) { rule in
                        detailProgressRow(
                            label: rule.ruleID,
                            value: Double(rule.fails),
                            maxValue: Double(failingRules.map(\.fails).max() ?? 1),
                            trailing: rule.fails == 1 ? L("\(rule.fails) device") : L("\(rule.fails) devices"),
                            color: Theme.Colors.gold
                        )
                    }
                    if failingRuleTotal > failingRules.count {
                        Text("Showing the \(failingRules.count) rules failing on the most Macs, of \(failingRuleTotal) failing in all.")
                            .font(.caption)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                    }
                    Divider().background(Theme.Colors.hairline)
                    HStack {
                        Text("Open Health Audit for finding context and remediation guidance.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                        Spacer()
                        PNPButton(title: L("Open Health Audit"), icon: Tab.audit.sfSymbol, size: .sm) {
                            navigate(to: .audit)
                        }
                    }
                }
            }
        }
    }

    private func securityAgentDetail(_ agent: SecurityAgent) -> some View {
        let fleet = overviewWholeFleetCount
        return VStack(alignment: .leading, spacing: Theme.Metrics.detailSectionGap) {
            PageHeader(
                kicker: agent.displayName,
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: agent.displayName,
                subtitle: L("\(agent.installed) installed · mapped from \(agent.displayColumn)")
            )
            // DRAFT — needs visual verification at PageScaffold.minSupportedWidth. An HStack
            // left the tile without a caption shorter than its neighbour; the grid gives
            // the row one height, three across at the minimum width (3 x 180 + 2 x 12).
            EqualHeightTileGrid(minTileWidth: 180, spacing: Theme.Metrics.detailTileGap) {
                StatTile(label: L("Coverage"), value: agent.coverageText(percentFormat),
                         fillsHeight: true)
                StatTile(label: L("Installed"), value: "\(agent.installed)",
                         sub: fleet > 0 ? L("of \(fleet) Macs") : L("Macs"),
                         fillsHeight: true)
                if let trend = agent.trend {
                    StatTile(label: L("Trend"), value: LShown(trend.rawValue.capitalized),
                             sub: L("vs the previous snapshot"), fillsHeight: true)
                }
            }
            Card(padding: Theme.Metrics.cardPad) {
                VStack(alignment: .leading, spacing: Theme.Metrics.detailCardContentGap) {
                    detailProgressRow(
                        label: agent.displayName,
                        value: agent.pct,
                        trailing: agent.coverageText(percentFormat),
                        color: agent.isAtRisk ? Theme.Colors.warn : Theme.Colors.ok
                    )
                    Divider().background(Theme.Colors.hairline)
                    HStack {
                        Text("Open Devices for host-level status, or Config to adjust tracked agent columns.")
                            .font(.footnote)
                            .foregroundStyle(Theme.Text.tertiary(contrast))
                        Spacer()
                        PNPButton(title: L("Devices"), icon: Tab.devices.sfSymbol, size: .sm) {
                            navigate(to: .devices)
                        }
                        PNPButton(title: L("Config"), icon: Tab.config.sfSymbol, size: .sm) {
                            navigate(to: .config)
                        }
                    }
                }
            }
        }
    }

    private var recentActivityDetail: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.detailSectionGap) {
            PageHeader(
                kicker: L("Recent Activity"),
                breadcrumbs: [Breadcrumb(label: L("Overview"), action: { popDrillDown() })],
                title: L("Recent Activity"),
                subtitle: recentRows.count == 1 ? L("The Mac that checked in most recently")
                    : L("The \(recentRows.count) Macs that checked in most recently")
            )
            Card(padding: 0) {
                recentTable()
            }
            HStack {
                Spacer()
                PNPButton(title: L("Open Full Computer Inventory"), icon: Tab.devices.sfSymbol) {
                    navigate(to: .devices)
                }
            }
        }
    }

    private func detailProgressRow(
        label: String,
        value: Double,
        maxValue: Double = 100,
        trailing: String,
        color: Color
    ) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.Colors.fg2)
                .lineLimit(2)
                .frame(width: 260, alignment: .leading)
            GeometryReader { geo in
                let width = maxValue == 0 ? 0 : min(value / maxValue, 1) * geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.06))
                    Capsule().fill(color).frame(width: width)
                }
            }
            .frame(height: 8)
            Mono(text: trailing, color: Theme.Colors.fg)
                .frame(minWidth: 112, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }

    /// Whether the latest day's Active count is the older one, which counted every Mac that was
    /// not stale. Only a day that has a count and read that definition says so: a profile before
    /// its first summary and a day with no stale measure have none (the tile then states no
    /// figure: `currentPoints` is empty), and demo mode draws its own figure whatever live
    /// summaries the store kept. The hint and the Devices link both read this.
    static func olderActive(in summaries: [DailySummary], demoMode: Bool) -> Bool {
        !demoMode && (summaries.last?.activeCountIsOlder ?? false)
    }

    /// The Macs the Active card says it does not count: the latest loaded day's, and none in
    /// demo mode, whose tile figure is not read from a day.
    static func unagedMacs(in summaries: [DailySummary], demoMode: Bool) -> Int? {
        demoMode ? nil : summaries.last?.unagedMacs
    }

    /// The rule to word beside the latest loaded day's Active and stale figures: the rule that
    /// day was counted under (`DailySummary.countedRule`), and the configured one in demo mode,
    /// whose figures are not read from a day.
    static func countedStaleRule(
        in summaries: [DailySummary], configured: StaleRule, demoMode: Bool
    ) -> StaleRule {
        demoMode ? configured : summaries.last?.countedRule(orElse: configured) ?? configured
    }

    /// The Active tile's detail for the latest loaded day (`olderActive(in:)` picks the wording,
    /// `countedStaleRule` the dates).
    static func activeDevicesHint(
        rule: StaleRule, in summaries: [DailySummary], demoMode: Bool
    ) -> String {
        activeDevicesHint(
            rule: countedStaleRule(in: summaries, configured: rule, demoMode: demoMode),
            dated: !olderActive(in: summaries, demoMode: demoMode))
    }

    /// What the Active tile counts. "Not counted" names Macs only on a day that read the dated
    /// definition; an older day's count included them.
    static func activeDevicesHint(rule: StaleRule, dated: Bool) -> String {
        switch (dated, rule.usesDefaultBasis) {
        case (true, true):
            L("Macs with a date within \(rule.days)d. Macs with no usable date or no Jamf binary are not counted. Open Devices to inspect records contributing to this count.")
        case (true, false):
            L("Macs with a date within \(rule.days)d (\(rule.basisPhrase)). Macs with no usable date or no Jamf binary are not counted. Open Devices to inspect records contributing to this count.")
        case (false, true):
            L("Every Mac that is not stale at \(rule.days)d, including a Mac with no usable date or no Jamf binary. Open Devices to inspect records contributing to this count.")
        case (false, false):
            L("Every Mac that is not stale at \(rule.days)d (\(rule.basisPhrase)), including a Mac with no usable date or no Jamf binary. Open Devices to inspect records contributing to this count.")
        }
    }

    private func detailHint(for metric: TrendSeries.Metric) -> some View {
        Text(Self.detailHintText(
            for: metric, rule: workspace.configState.staleRule,
            in: trendStore.filteredSummaries, demoMode: workspace.demoMode))
            .font(.footnote)
            .foregroundStyle(Theme.Text.tertiary(contrast))
    }

    /// The drill-down's footnote. It reads the latest stored day for the compliance basis and the
    /// stale measurement, and none in demo mode, whose figures are not read from a day.
    static func detailHintText(
        for metric: TrendSeries.Metric, rule: StaleRule, in summaries: [DailySummary],
        demoMode: Bool
    ) -> String {
        let latest = demoMode ? nil : summaries.last
        return switch metric {
        case .stability:
            // Reflect which components feed the index and whether compliance
            // is proxy-backed (4-control estimate vs. real mSCP EA data).
            TrendSeries.stabilityBasis(
                compliancePct: latest?.compliancePct,
                patchPct: latest?.patchPct,
                complianceIsProxy: latest?.complianceIsProxy,
                staleMeasured: latest?.staleCount != nil
            ) ?? L("Composite of compliance, patch posture, and stale-device pressure.")
        case .activeDevices:
            activeDevicesHint(rule: rule, in: summaries, demoMode: demoMode)
        case .compliance:
            latest?.complianceIsProxy == true
                ? L("Control-gap proxy (FileVault/SIP/Firewall/Gatekeeper). Configure a Compliance EA for true mSCP banding.")
                : L("Open Health Audit for controls, findings, and recommendations.")
        case .fileVault:
            L("Open Devices to inspect FileVault state on individual Macs.")
        case .osCurrent:
            L("Open Devices to inspect macOS versions and filter inventory.")
        case .edrAgent, .agent:
            L("Open Devices or Config to review security-agent tracking.")
        case .stale:
            L("Open Devices to focus on stale inventory records.")
        case .patch:
            L("Open Devices to review Macs with patch failures.")
        case .securityScore:
            L("Weighted composite from Security Posture. Open that tab to see the breakdown.")
        case .mscpBandTrend:
            L("Per-baseline mSCP compliance band trends over time. Open Compliance Posture for current distribution.")
        case .managedDevices:
            L("Historical Mac count. Open Devices to inspect current records.")
        case .mobileManaged, .mobileOSCurrent, .mobilePasscode, .mobileSupervised,
             .mobileDataProtection, .mobileStale, .mobileJailbroken, .mobilePlatform:
            L("Open Mobile Devices to inspect current records.")
        case .protectComputers, .protectMatched, .protectOpenAlerts,
             .protectSignaturesBehind, .protectAgentBehind, .protectDisconnected:
            L("Open Jamf Protect to inspect current records.")
        case .securityCloudDevices, .securityCloudMatched, .securityCloudHighRisk,
             .securityCloudMediumRisk:
            L("Open Jamf Security Cloud to inspect current records.")
        case .serverCredentialSoonestDays, .jamfProNotifications, .lapsPending, .adeSyncFailing:
            L("Open Health Audit to see the server and admin health card.")
        case .appInstallersAtLevel, .patchPoliciesAtLevel:
            L("Open Health Audit to see the deployments and patch policies card.")
        case .mdmProfileNotExpired, .userApprovedMdm, .automatedEnrollment, .attested:
            L("Open Health Audit to see the management health card.")
        case .sip, .firewall, .gatekeeper:
            L("Open Security Posture for the per-control breakdown.")
        }
    }

    /// A metric drill-down's buttons: where it leads, and the device list behind the metric
    /// when there is one.
    struct RelatedDestination: Identifiable, Equatable {
        let tab: Tab
        let query: DeviceQuery?
        /// From the tab and the query's conditions, never from `label`: that is translated text.
        var id: String { "\(tab.rawValue)|\(query?.predicates.map { "\($0)" }.joined() ?? "")" }

        init(_ tab: Tab, query: DeviceQuery? = nil) {
            self.tab = tab
            self.query = query
        }

        /// The list's one condition in words ("Stale", "FileVault off"); nil for a whole platform.
        var label: String? {
            switch query?.predicates.first {
            case nil: nil
            case .reason(let reason)?: reason.screenTitle
            case .reading(.patchFailures, _)?: L("Patch")
            case .reading(.fileVault, .off)?: L("FileVault off")
            case .reading(.sip, .off)?: L("SIP off")
            case .reading(.firewall, .off)?: L("Firewall off")
            case .reading(.gatekeeper, .off)?: L("Gatekeeper off")
            case .reading(.managed, .off)?: L("Not managed")
            case .reading(.supervised, .off)?: L("Not supervised")
            case let predicate?:
                DeviceListText.words(predicate, rule: StaleRule(days: 30), sources: [])
            }
        }

        var title: String {
            guard let label else { return tab.label }
            return L("\(tab.label): \(label)")
        }

        var help: String {
            guard let label else { return L("Opens \(tab.label)") }
            return L("Opens \(tab.label), filtered to \(label)")
        }
    }

    func relatedDestinations(
        _ metric: TrendSeries.Metric, latest: Double?
    ) -> [RelatedDestination] {
        Self.relatedDestinations(
            metric, latest: latest, opensDeviceList: workspace.opensDeviceList,
            staleDays: workspace.configState.staleRule.days,
            olderActive: Self.olderActive(
                in: trendStore.filteredSummaries, demoMode: workspace.demoMode))
    }

    /// The drill-down's buttons on a workspace: no device list where it has none.
    nonisolated static func relatedDestinations(
        _ metric: TrendSeries.Metric, latest: Double?, opensDeviceList: Bool, staleDays: Int,
        olderActive: Bool
    ) -> [RelatedDestination] {
        relatedDestinations(
            for: metric, shown: latest.map { Int($0.rounded()) }, staleDays: staleDays,
            olderActive: olderActive)
            .filter { $0.query == nil || opensDeviceList }
    }

    /// Every list here holds the devices the metric is about or its complement, and the button's
    /// title names the condition. A count carries the figure shown (`shown`); a share does not.
    nonisolated static func relatedDestinations(
        for metric: TrendSeries.Metric, shown: Int? = nil, staleDays: Int = 30,
        olderActive: Bool = false
    ) -> [RelatedDestination] {
        let mobile = DevicePlatform.mobile
        func devices(
            _ platforms: Set<DevicePlatform>, _ predicate: DevicePredicate? = nil,
            counted figure: ShownFigure.Figure? = nil
        ) -> RelatedDestination {
            RelatedDestination(.devices, query: DeviceQuery(
                platforms: platforms, predicates: predicate.map { [$0] } ?? [],
                shown: figure.flatMap { kind in shown.map { ShownFigure(count: $0, figure: kind) } },
                // A figure that counts every device whatever the switch says opens a list that
                // does too (`scopeReach` is the one place that says which).
                listsWholeFleet: metric.scopeReach == .none))
        }
        let off: (DeviceFact) -> DevicePredicate = { .reading($0, .off) }
        switch metric {
        case .stability:
            return [.init(.trends), .init(.audit)]
        case .stale:
            return [devices([.macOS], .reason(.stale), counted: .staleMacs)]
        case .patch:
            return [devices([.macOS], .reading(.patchFailures, .some))]
        case .fileVault:
            return [devices([.macOS], off(.fileVault))]
        case .activeDevices:
            // The tile counts the Macs in contact within the stale days, not every Mac: the
            // band `StaleRule` names, which the list reads on the same ages.
            let recent = StaleRule(days: staleDays).bounds(of: .recent)
            return [devices(
                [.macOS], .ageBand(overDays: recent.over, upToDays: recent.upTo),
                counted: olderActive ? .activeMacsNotStale : .activeMacs)]
        case .osCurrent, .managedDevices:
            return [devices([.macOS])]
        case .compliance, .securityScore, .mscpBandTrend:
            return [.init(.securityPosture), .init(.compliancePosture)]
        case .edrAgent, .agent:
            return [devices([.macOS]), .init(.config)]
        case .mobileManaged: return [devices(mobile, off(.managed))]
        case .mobileSupervised: return [devices(mobile, off(.supervised))]
        case .mobilePasscode: return [devices(mobile, .reason(.passcode))]
        case .mobileDataProtection: return [devices(mobile, .reason(.dataProtection))]
        case .mobileOSCurrent: return [devices(mobile, .reason(.osBehind))]
        case .mobileStale: return [devices(mobile, .reason(.stale), counted: .other)]
        case .mobileJailbroken: return [devices(mobile, .reason(.jailbroken), counted: .other)]
        case .mobilePlatform(let word, let figure):
            // The inner figure's links, narrowed to the platform; "Other" has no platform of
            // its own, so it keeps every mobile platform.
            let platforms = DevicePlatform(rawValue: word).map { [$0] } ?? mobile
            return relatedDestinations(for: figure.metric, shown: shown, staleDays: staleDays)
                .map { link in
                    guard var query = link.query else { return link }
                    query.platforms = platforms
                    return RelatedDestination(link.tab, query: query)
                }
        case .protectDisconnected:
            return [.init(.protectDashboard),
                    devices([.macOS], .reason(.agentDisconnected), counted: .other)]
        case .protectSignaturesBehind:
            return [.init(.protectDashboard),
                    devices([.macOS], .reason(.signaturesBehind), counted: .other)]
        case .protectAgentBehind:
            return [.init(.protectDashboard),
                    devices([.macOS], .reason(.agentBehindInstaller), counted: .other)]
        case .protectComputers, .protectMatched, .protectOpenAlerts:
            return [.init(.protectDashboard)]
        case .securityCloudDevices, .securityCloudMatched, .securityCloudHighRisk,
             .securityCloudMediumRisk:
            return [.init(.securityCloud)]
        case .serverCredentialSoonestDays, .jamfProNotifications, .lapsPending, .adeSyncFailing,
             .appInstallersAtLevel, .patchPoliciesAtLevel, .mdmProfileNotExpired,
             .userApprovedMdm, .automatedEnrollment, .attested:
            return [.init(.audit)]
        case .sip:
            return [.init(.securityPosture), devices([.macOS], off(.sip))]
        case .firewall:
            return [.init(.securityPosture), devices([.macOS], off(.firewall))]
        case .gatekeeper:
            return [.init(.securityPosture), devices([.macOS], off(.gatekeeper))]
        }
    }

    /// A score card's title, also its drill-down's and the Customize sheet's: the tenant's own
    /// label, or the proxy's name when the newest compliance figure is the four-control proxy.
    func metricDetailTitle(_ metric: TrendSeries.Metric) -> String {
        metric.displayLabel(metricLabelInputs)
    }

    var metricLabelInputs: MetricLabelInputs {
        Self.metricLabelInputs(
            benchmarkLabel: workspace.complianceBenchmarkLabel,
            edrAgentName: workspace.edrAgentName, complianceIsProxy: complianceIsProxy,
            summaries: trendStore.filteredSummaries, configured: workspace.configState.staleRule,
            demoMode: workspace.demoMode,
            agentNames: workspace.agentMetrics.compactMap(\.agentName))
    }

    /// The label inputs name the rule the newest day was counted under, as the tile's own title
    /// reads it (`ScoreCardFigures.make`), so the hover help, the accessibility label and the
    /// drill-down header never name another day count than the tile.
    static func metricLabelInputs(
        benchmarkLabel: String?, edrAgentName: String?, complianceIsProxy: Bool,
        summaries: [DailySummary], configured: StaleRule, demoMode: Bool, agentNames: [String] = []
    ) -> MetricLabelInputs {
        MetricLabelInputs(
            benchmarkLabel: benchmarkLabel, edrAgentName: edrAgentName,
            complianceIsProxy: complianceIsProxy,
            staleDays: countedStaleRule(
                in: summaries, configured: configured, demoMode: demoMode).days,
            agentNames: agentNames)
    }

    /// The demo fleet's compliance is a benchmark's; a live one reads its newest summary.
    var complianceIsProxy: Bool {
        !workspace.demoMode && trendStore.latestComplianceIsProxy
    }

    func metricValues(_ metric: TrendSeries.Metric) -> [Double] {
        if workspace.demoMode {
            return DemoData.trends(
                for: workspace.profile, scope: workspace.demoFleetScope)[metric] ?? []
        }
        return trendStore.currentPoints(metric: metric).map(\.printedValue)
    }

    private func metricValueLabel(_ value: Double, metric: TrendSeries.Metric) -> String {
        metric.unit == "%"
            ? percentFormat.text(value)
            : "\(Int(value.rounded()))"
    }

    private func metricDeltaLabel(_ value: Double, metric: TrendSeries.Metric) -> String {
        let prefix = value >= 0 ? "+" : "-"
        let absValue = abs(value)
        return metric.unit == "%"
            ? "\(prefix)\(percentFormat.changeNumberText(absValue))pp"
            : "\(prefix)\(Int(absValue.rounded()))"
    }

    func navigate(to tab: Tab, userInfo: [String: String] = [:]) {
        NotificationCenter.default.post(
            name: .navigateToTab,
            object: nil,
            userInfo: userInfo.merging(["tab": tab.rawValue]) { $1 }
        )
    }
}

#if DEBUG
#Preview("Overview detail: metric") { overviewDetailPreview(.metric(.fileVault)) }
#Preview("Overview detail: macOS Distribution") { overviewDetailPreview(.osDistribution) }
#Preview("Overview detail: Top Failing Rules") { overviewDetailPreview(.failingRules) }
#Preview("Overview detail: Security Agent") {
    overviewDetailPreview(.securityAgent("CrowdStrike Falcon"))
}
#Preview("Overview detail: Recent Activity") { overviewDetailPreview(.recentActivity) }

@MainActor
private func overviewDetailPreview(_ destination: OverviewDrillDown) -> some View {
    pagePreview(OverviewView(previewing: destination))
}
#endif
