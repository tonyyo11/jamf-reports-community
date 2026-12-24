import Foundation

/// A source an HTML or PDF report says it could not read: there, and not a list the report can
/// show as no findings. A run that wrote the report without one ends partial (exit 7), and each
/// place that says so names the source in its own words (`sentence`, `logName`), not as sheets.
enum UnreadSource: String, Sendable {
    case computersSnapshot = "the computers snapshot"
    case auditSnapshot = "the audit snapshot"
    case platformAudit = "the Platform audit checks"
    case patchFailureScan = "the patch failure scan"
    case updateFailureScan = "the update failure scan"
    case protectAgents = "the Protect agent files"
    /// The computers file was read; a signature or installer baseline was not.
    case protectAgentBaselines = "some Protect agent data"
    case protectAlerts = "the Protect alerts file"

    /// A failure scan by the label `HtmlReport.Inputs.unreadableFailureScans` holds ("patch",
    /// "update"); nil for a label with no case.
    init?(failureScan label: String) {
        self.init(rawValue: "the \(label) failure scan")
    }

    /// The English words the run log, the `[partial]` line and the webhook card use.
    var logName: String { rawValue }

    /// What the Generate sheet says, one whole sentence per source.
    var sentence: String {
        switch self {
        case .computersSnapshot:
            L("The computers snapshot could not be read, so the report was written without it.")
        case .auditSnapshot:
            L("The audit snapshot could not be read, so the report was written without it.")
        case .platformAudit:
            L("The Platform API checks could not be read, so the report was written without them.")
        case .patchFailureScan:
            L("The patch failure scan could not be read, so the report was written without it.")
        case .updateFailureScan:
            L("The update failure scan could not be read, so the report was written without it.")
        case .protectAgents:
            L("The Protect agent files could not be read, so the report was written without them.")
        case .protectAgentBaselines:
            L("Some Protect agent data could not be read, so some agent checks were left out.")
        case .protectAlerts:
            L("The Protect alerts file could not be read, so the report was written without it.")
        }
    }
}
