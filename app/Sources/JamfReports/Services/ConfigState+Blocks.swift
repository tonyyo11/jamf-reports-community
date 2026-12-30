extension ConfigState {
    /// Takes the fields the Config screen writes to `blocks` from `other`.
    mutating func take(_ blocks: some Sequence<String>, from other: ConfigState) {
        for block in blocks { take(block, from: other) }
    }

    private mutating func take(_ block: String, from other: ConfigState) {
        switch block {
        case "thresholds": takeThresholds(from: other)
        case "compliance":
            complianceEnabled = other.complianceEnabled
            baselineLabel = other.baselineLabel
            failuresCountColumn = other.failuresCountColumn
            failuresListColumn = other.failuresListColumn
        case "platform":
            complianceBenchmarks = other.complianceBenchmarks
            benchmarkRowIDs = other.benchmarkRowIDs
        case "output": takeOutput(from: other)
        case "jamf_cli":
            jamfCLIUseCachedData = other.jamfCLIUseCachedData
            jamfCLIRequireManifest = other.jamfCLIRequireManifest
        case "branding":
            orgName = other.orgName
            logoPath = other.logoPath
            accentColor = other.accentColor
        default: takeOneFieldBlock(block, from: other)
        }
    }

    private mutating func takeOneFieldBlock(_ block: String, from other: ConfigState) {
        switch block {
        case "custom_eas": customEAs = other.customEAs
        case "security_agents": securityAgents = other.securityAgents
        case "devices": excludeUnmanaged = other.excludeUnmanaged
        default: break
        }
    }

    private mutating func takeThresholds(from other: ConfigState) {
        staleDeviceDays = other.staleDeviceDays
        checkinOverdueDays = other.checkinOverdueDays
        warningDiskPercent = other.warningDiskPercent
        criticalDiskPercent = other.criticalDiskPercent
        certWarningDays = other.certWarningDays
        profileErrorWarning = other.profileErrorWarning
        staleBasis = other.staleBasis
        contactGapDays = other.contactGapDays
        deploymentFailureWarningPercent = other.deploymentFailureWarningPercent
        deploymentFailureCriticalPercent = other.deploymentFailureCriticalPercent
    }

    private mutating func takeOutput(from other: ConfigState) {
        outputDir = other.outputDir
        archiveDir = other.archiveDir
        timestampOutputs = other.timestampOutputs
        archiveEnabled = other.archiveEnabled
        keepLatestRuns = other.keepLatestRuns
        filePrefix = other.filePrefix
        latestCopy = other.latestCopy
    }
}
