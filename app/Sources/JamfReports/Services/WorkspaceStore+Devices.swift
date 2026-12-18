import Foundation

extension WorkspaceStore {
    /// The rules the device list judges by: the loaded config's stale, contact-gap, certificate
    /// and security values, and the issues block's crossed figures, whose reasons sort first.
    func deviceRules(overLevel: Set<IssueFigure>) -> DeviceRules {
        let agent = RiskScoringService.configuredAgent(configState.securityAgents)
        return DeviceRules(
            staleRule: configState.staleRule, contactGapDays: configState.contactGapDaysValue,
            securityPolicy: securityPolicy,
            certWarningDays: max(
                Int(configState.certWarningDays) ?? ManagementHealth.defaultWarningDays, 1),
            diskLevels: configState.diskLevels,
            securityAgent: agent.map {
                .init(column: $0.column, connectedValue: $0.connectedValue)
            },
            overLevel: overLevel)
    }

    /// Loads the device store for the active workspace. The list calls it on appear and when
    /// `overviewHealthLoadKey` changes, which a collect, a Refresh and a config save raise.
    func loadFleetDevices() async {
        dropChangeLogReader()
        let health = await loadOverviewHealth()
        let rules = deviceRules(overLevel: Set(health.crossed.map(\.figure)))
        await fleetDevices.load(
            workspace: profile, rules: rules, demoMode: demoMode, products: environmentProducts)
    }
}
