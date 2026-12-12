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
    case securityActionItems
    case serverAuditAffected
    case deploymentHealth, blueprintRow, groupMembers, schoolInJamfSchool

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
        case .securityActionItems:
            L("Counts failed checks. A Mac with two gaps counts twice.")
        case .serverAuditAffected:
            L("The server returns a number, not devices.")
        case .deploymentHealth, .blueprintRow, .groupMembers, .schoolInJamfSchool:
            L("A total from the server. No device rows are collected for it.")
        }
    }
}

extension View {
    /// The reason a count is not linked, as a tooltip and a VoiceOver hint.
    func countHelp(_ help: CountHelp) -> some View {
        self.help(help.text).accessibilityHint(help.text)
    }
}
