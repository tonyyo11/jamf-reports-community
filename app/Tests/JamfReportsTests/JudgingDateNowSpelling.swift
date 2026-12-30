import Foundation
@testable import JamfReports

/// The age functions judged at one instant, for tests with no file to date.

extension StaleRule {
    func age(of inputs: StaleInputs, now: Date) -> StaleAge? {
        age(of: inputs, judging: .now(now))
    }

    func isStale(_ inputs: StaleInputs, now: Date) -> Bool {
        isStale(inputs, judging: .now(now))
    }

    func isStale(_ inputs: StaleInputs, binaryMissing: Bool, now: Date) -> Bool {
        isStale(inputs, binaryMissing: binaryMissing, judging: .now(now))
    }

    func isActive(_ inputs: StaleInputs, binaryMissing: Bool, now: Date) -> Bool {
        isActive(inputs, binaryMissing: binaryMissing, judging: .now(now))
    }
}

extension DeviceInventoryRecord {
    func isStale(_ rule: StaleRule, now: Date) -> Bool { isStale(rule, judging: .now(now)) }

    func isStale(atDays days: Int, now: Date) -> Bool { isStale(atDays: days, judging: .now(now)) }

    func staleAge(_ rule: StaleRule, now: Date) -> StaleAge? { staleAge(rule, judging: .now(now)) }
}

extension DeviceComplianceRow {
    func isStale(atDays days: Int, now: Date = Date()) -> Bool {
        isStale(atDays: days, judging: .now(now))
    }

    func isStale(_ rule: StaleRule, computers: ComputerDateIndex?, now: Date) -> Bool {
        isStale(rule, computers: computers, judging: .now(now))
    }

    func staleAge(_ rule: StaleRule, computers: ComputerDateIndex?, now: Date) -> StaleAge? {
        staleAge(rule, computers: computers, judging: .now(now))
    }

    func isActive(_ rule: StaleRule, computers: ComputerDateIndex?, now: Date) -> Bool {
        isActive(rule, computers: computers, judging: .now(now))
    }
}

extension ManagementHealth {
    init(
        records: [DeviceInventoryRecord], rule: StaleRule,
        warningDays: Int = ManagementHealth.defaultWarningDays, now: Date,
        serverVersion: BinaryVersion? = nil, sections: MacSectionFacts, diskLevels: DiskLevels
    ) {
        self.init(
            records: records, rule: rule, warningDays: warningDays, now: now,
            checkInsAsOf: .now(now), serverVersion: serverVersion, sections: sections,
            diskLevels: diskLevels)
    }
}

extension FleetDeviceStore {
    nonisolated static func noBinaryMacs(
        in band: DevicePredicate, records: [DeviceInventoryRecord], rule: StaleRule, now: Date,
        scope: FleetScope = .whole, keys: UnmanagedKeys? = nil
    ) -> Int {
        noBinaryMacs(
            in: band, records: records, rule: rule, judging: .now(now), scope: scope, keys: keys)
    }
}

extension RiskScoringService {
    static func risk(
        for record: DeviceInventoryRecord, readings: [SecurityControl: Bool?]? = nil,
        agentCheck: SecurityAgentCheck? = nil, policy: SecurityControlPolicy,
        staleRule: StaleRule, now: Date
    ) -> DeviceRisk {
        risk(
            for: record, readings: readings, agentCheck: agentCheck, policy: policy,
            staleRule: staleRule, judging: .now(now))
    }
}

extension RiskScoringService.Input {
    static func from(
        record: DeviceInventoryRecord, readings: [SecurityControl: Bool?]? = nil,
        agentCheck: RiskScoringService.SecurityAgentCheck? = nil, policy: SecurityControlPolicy,
        staleRule: StaleRule, now: Date
    ) -> Self {
        from(
            record: record, readings: readings, agentCheck: agentCheck, policy: policy,
            staleRule: staleRule, judging: .now(now))
    }
}

extension HtmlReport {
    func staleComputers(
        _ computers: [[String: Any]], now: Date,
        interventions: ManagementReport.Interventions = .none
    ) -> [(item: [String: Any], age: StaleAge)] {
        staleComputers(computers, judging: .now(now), interventions: interventions)
    }

    func contactGap(
        of item: [String: Any], now: Date, interventions: ManagementReport.Interventions = .none
    ) -> ContactGap? {
        contactGap(of: item, judging: .now(now), interventions: interventions)
    }

    func contactGapCounts(
        _ computers: [[String: Any]], now: Date,
        interventions: ManagementReport.Interventions = .none
    ) -> [ContactGap: Int] {
        contactGapCounts(computers, judging: .now(now), interventions: interventions)
    }

    func interventionMacs(
        _ computers: [[String: Any]], now: Date,
        interventions: ManagementReport.Interventions = .none
    ) -> [InterventionMac] {
        interventionMacs(computers, judging: .now(now), interventions: interventions)
    }

    func buildInterventionList(
        computersInventory: [[String: Any]], now: Date,
        interventions: ManagementReport.Interventions = .none
    ) -> HtmlBlock {
        buildInterventionList(
            computersInventory: computersInventory, judging: .now(now),
            interventions: interventions)
    }

    func buildTopNonCompliantTable(
        deviceCompliance: [[String: Any]], computersInventory: [[String: Any]]
    ) -> String {
        buildTopNonCompliantTable(
            deviceCompliance: deviceCompliance, computersInventory: computersInventory,
            judging: .now(now))
    }
}

extension ManagementReport {
    static func health(
        computers: [[String: Any]], compliance: [[String: Any]], complianceDate: Date?,
        rule: StaleRule, warningDays: Int, now: Date, serverVersion: BinaryVersion? = nil,
        sections: MacSectionFacts, diskLevels: ManagementHealth.DiskLevels,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> ManagementHealth? {
        health(
            computers: computers, compliance: compliance, complianceDate: complianceDate,
            rule: rule, warningDays: warningDays, checkInsAsOf: .now(now), now: now,
            serverVersion: serverVersion, sections: sections, diskLevels: diskLevels,
            onLine: onLine)
    }

    static func health(
        merged: Merged, rule: StaleRule, warningDays: Int, now: Date,
        serverVersion: BinaryVersion? = nil, sections: MacSectionFacts,
        diskLevels: ManagementHealth.DiskLevels
    ) -> ManagementHealth? {
        health(
            merged: merged, rule: rule, warningDays: warningDays, checkInsAsOf: .now(now),
            now: now, serverVersion: serverVersion, sections: sections, diskLevels: diskLevels)
    }
}

extension StaleDeviceService {
    static func snapshot(
        from records: [DeviceInventoryRecord], staleDays: Int = 30,
        staleBasis: [StaleBasis] = StaleBasis.default, dataCollectedDate: Date? = nil,
        now: Date, scope: FleetScope = .whole, keys: UnmanagedKeys? = nil
    ) -> Snapshot {
        snapshot(
            from: records, staleDays: staleDays, staleBasis: staleBasis,
            dataCollectedDate: dataCollectedDate, judging: .now(now), scope: scope, keys: keys)
    }
}

extension ReportEngine {
    /// A summary written at `day` itself, for tests with no collect before the write.
    @discardableResult
    func emitSummaryJSON(
        summariesDir: URL, provenance: Provenance? = nil, liveKinds: Set<String>? = nil,
        day: Date, changes: ScopedChanges? = nil,
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    ) -> SummaryEmitOutcome {
        emitSummaryJSON(
            summariesDir: summariesDir, provenance: provenance, liveKinds: liveKinds, day: day,
            run: day, changes: changes, onLine: onLine)
    }
}

extension StaleAgeCounts {
    static func measure(
        _ rows: [DeviceComplianceRow], rule: StaleRule, computers: ComputerDateIndex?, now: Date
    ) -> (ages: StaleAgeCounts, rule: StaleRule) {
        measure(rows, rule: rule, computers: computers, judging: .now(now))
    }
}

extension SummaryDeviceMaps {
    static func computers(
        _ records: [DeviceInventoryRecord], rule: StaleRule, now: Date
    ) -> (
        osMajor: [String: Int], modelFamily: [String: Int], lastSeen: LastSeenBuckets.Counts?,
        osVersion: [String: Int]
    ) {
        computers(records, rule: rule, judging: .now(now))
    }

    static func jamfPro(
        computersData: Data?, mobileData: Data?, rule: StaleRule, now: Date,
        scope: FleetScope = .whole, keys: UnmanagedKeys? = nil
    ) -> Fields {
        jamfPro(
            computersData: computersData, mobileData: mobileData, rule: rule, judging: .now(now),
            mobileDay: now, scope: scope, keys: keys)
    }
}
