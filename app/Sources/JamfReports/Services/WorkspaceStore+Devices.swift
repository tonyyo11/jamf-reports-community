import Foundation

extension WorkspaceStore {
    /// The rules the device list judges by: the loaded config's stale, contact-gap, certificate
    /// and security values, and the issues block's crossed figures, whose reasons sort first.
    func deviceRules(overLevel: Set<IssueFigure>, scope: FleetScope = .whole) -> DeviceRules {
        let agent = RiskScoringService.configuredAgent(configState.securityAgents)
        var rules = DeviceRules(
            staleRule: configState.staleRule, contactGapDays: configState.contactGapDaysValue,
            securityPolicy: securityPolicy,
            certWarningDays: max(
                Int(configState.certWarningDays) ?? ManagementHealth.defaultWarningDays, 1),
            diskLevels: configState.diskLevels,
            securityAgent: agent.map {
                .init(column: $0.column, connectedValue: $0.connectedValue)
            },
            overLevel: overLevel, excludeUnmanaged: scope.excludesUnmanaged)
        rules.scopeUnreadable = scope.unreadable
        return rules
    }

    /// The scope demo mode counts under: its live setting, since a demo workspace has no
    /// config.yaml. Every demo screen that reads `DemoData` takes its scope from here, so a
    /// toggle in Config changes them together.
    var demoFleetScope: FleetScope { FleetScope(excludesUnmanaged: configState.excludeUnmanaged) }

    /// The scope the Devices screens count under: the saved config.yaml (never an unsaved edit),
    /// read off the main actor; demo mode has no file, so its live setting. An unreadable file
    /// counts the whole fleet and the read logs it (`FleetScope.load`); `unreadable` is set for
    /// a screen that says so.
    func fleetScopeForDevices() async -> FleetScope {
        if demoMode { return demoFleetScope }
        let profile = profile
        return await Task.detached { FleetScope.load(profile: profile) }.value
    }

    /// Loads the device store for the active workspace. The list calls it on appear and when
    /// `overviewHealthLoadKey` changes, which a collect, a Refresh and a config save raise;
    /// `refresh` for the Refresh command, which judges certificate and profile expiry again.
    /// `afterStart` runs once the load has taken the profile and demo mode it started under:
    /// a test changes either there, not by racing the load with a scheduler yield.
    func loadFleetDevices(refresh: Bool = false, afterStart: @MainActor () -> Void = {}) async {
        dropChangeLogReader()
        // A load that finishes after the sidebar moved to another workspace, or after the demo
        // flip, must not build that list from this one's health and scope; the load key carries
        // both, so the new state starts its own load.
        let started = profile
        let startedDemo = demoMode
        afterStart()
        let health = await loadOverviewHealth()
        guard profile == started, demoMode == startedDemo else { return }
        let scope = await fleetScopeForDevices()
        guard profile == started, demoMode == startedDemo else { return }
        let rules = deviceRules(overLevel: Set(health.crossed.map(\.figure)), scope: scope)
        await fleetDevices.load(
            workspace: started, rules: rules, demoMode: startedDemo, products: environmentProducts,
            refresh: refresh)
    }
}
