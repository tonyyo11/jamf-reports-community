import Foundation

extension ConfigDoctorService {
    /// The finding id a script looks for in `check --json`. Fixed, where several other ids are
    /// list positions.
    static let backgroundItemFindingID = "automation.background_item"

    /// The verdict for this Mac's item; quiet in a test process or an isolated harness run,
    /// which must not read the Mac's own Login Items.
    static func liveBackgroundItemVerdict() -> TickerWakeCheck.Verdict {
        #if DEBUG
        if NSClassFromString("XCTestCase") != nil || WorkspaceRootStore.isIsolatedTestRun() {
            return .quiet
        }
        #endif
        return TickerWakeCheck.reading().verdict
    }

    /// What Config Doctor says in the app: a silent item only when the window says it too
    /// (`TickerSilenceWatch`, read from the issue it published). `check` has no window.
    static func verdictBesideTheWindow(
        _ raw: TickerWakeCheck.Verdict, issues: [AutomationHealthIssue]
    ) -> TickerWakeCheck.Verdict {
        guard raw == .silent || raw == .noEvidence else { return raw }
        return windowSaysSilent(issues) ? .silent : .quiet
    }

    /// The window also files an unreadable record under `.tickerSilent`, with a reason.
    static func windowSaysSilent(_ issues: [AutomationHealthIssue]) -> Bool {
        issues.contains { $0.kind == .tickerSilent && $0.reason == nil }
    }

    /// The background item has not run scheduled work. A warning, so `check` still exits 0:
    /// nothing in the workspace is wrong.
    static func backgroundItemRows(_ verdict: TickerWakeCheck.Verdict) -> [DoctorRow] {
        let detail: String
        let hint: String?
        switch verdict {
        case .quiet, .noEvidence:
            return []
        case .silent:
            detail = L("Scheduled runs are not starting.")
            hint = L("Restart this Mac, then open \(ProductName.display).")
        case .notAllowed:
            detail = L("""
                Scheduled runs are not starting, and \(ProductName.display) is not allowed to \
                run in the background.
                """)
            hint = L("""
                Turn it on under Login Items › Allow in the Background (Login Items may list \
                it as \(ProductName.listedName)).
                """)
        case .unreadable:
            detail = L("The record of the last background run cannot be read.")
            hint = nil
        }
        return [DoctorRow(
            id: backgroundItemFindingID, severity: .warn, title: L("Background item"),
            detail: detail, hint: hint)]
    }
}
