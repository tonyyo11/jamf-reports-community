import SwiftUI

/// Why a device count does not open the device list, one case per count that stays unlinked.
/// The words are the design's; each case names the count it explains.
enum CountHelp: CaseIterable, Sendable {
    case complianceBand, benchmarkDevices, ddmBucket, extensionAttributeValue, updateErrors
    case commandHealth, duplicateSerials, patchTitleFailures
    case adeNotEnrolled
    case mobileChange
    case benchmarkRuleFailures
    case patchOnLatest, patchFleetCompliance
    case securityActionItems, platformSecurityGaps
    case jailbreakNotCollected, enrollmentNotReported
    case serverAuditAffected
    case deploymentHealth, blueprintRow, groupMembers, schoolInJamfSchool

    /// The server audit's findings; the app's own findings open their devices.
    static func auditAffected(_ finding: AuditFinding) -> CountHelp? {
        auditActionQuery(for: finding, isSchool: false) == nil ? .serverAuditAffected : nil
    }

    /// Only the purchased-not-enrolled row counts devices; the rest count users, groups, classes.
    static func schoolHealth(_ item: SchoolDeviceHealth.Item) -> CountHelp? {
        item == .adeNotEnrolled ? .adeNotEnrolled : nil
    }

    /// jamf-cli's own "Devices" label: the one device count on the "In Jamf School" card.
    static func inJamfSchool(resource: String) -> CountHelp? {
        resource == "Devices" ? .schoolInJamfSchool : nil
    }

    /// A dash for no failure scan is not a count.
    static func patchFailures(_ count: Int?) -> CountHelp? {
        count == nil ? nil : .patchTitleFailures
    }

    var text: String {
        switch self {
        case .complianceBand, .benchmarkDevices, .ddmBucket, .extensionAttributeValue,
             .updateErrors, .commandHealth, .duplicateSerials, .patchTitleFailures:
            L("This count cannot open a device list yet.")
        case .adeNotEnrolled:
            L("These are purchased devices that have not enrolled, so they are not in the device list.")
        case .mobileChange:
            L("A difference between two days' totals. The devices behind it are not recorded.")
        case .benchmarkRuleFailures:
            L("Collected data holds each device's total, not which rules it failed.")
        case .patchOnLatest, .patchFleetCompliance:
            L("Counts device-and-title pairs, not devices.")
        case .securityActionItems, .platformSecurityGaps:
            L("Counts failed checks. A Mac with two gaps counts twice.")
        case .jailbreakNotCollected:
            L("The device list has no jailbreak reading for this workspace.")
        case .enrollmentNotReported:
            L("Devices that report no enrollment method. The device list cannot filter to them yet.")
        case .serverAuditAffected:
            L("The server returns a number, not devices.")
        case .deploymentHealth, .blueprintRow, .groupMembers, .schoolInJamfSchool:
            L("A total from the server. No device rows are collected for it.")
        }
    }
}

extension View {
    /// The reason a count is not linked, as a tooltip and a VoiceOver hint; nil adds neither.
    func countHelp(_ help: CountHelp?) -> some View {
        self.help(help?.text ?? "").accessibilityHint(help?.text ?? "")
    }

    /// `countHelp` for a table cell: a dash carries none, as `TableCellText.hover` says, so
    /// VoiceOver does not read a hint after "Not available".
    func countHelp(_ help: CountHelp?, shown: String) -> some View {
        countHelp(shown == TableCellText.dash ? nil : help)
    }
}
