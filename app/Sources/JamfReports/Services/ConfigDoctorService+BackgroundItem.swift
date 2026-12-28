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

    /// What Config Doctor says in the app: what the window says, where the window waits
    /// (`Verdict.isWatched`, read from the issue it published). `check` has no window.
    static func verdictBesideTheWindow(
        _ raw: TickerWakeCheck.Verdict, issues: [AutomationHealthIssue]
    ) -> TickerWakeCheck.Verdict {
        guard raw.isWatched else { return raw }
        return issues.compactMap(\.ticker).first(where: \.isWatched) ?? .quiet
    }

    /// The background item has not run scheduled work, or that cannot be told. A warning, so
    /// `check` still exits 0: nothing in the workspace is wrong.
    static func backgroundItemRows(_ verdict: TickerWakeCheck.Verdict) -> [DoctorRow] {
        guard let detail = verdict.detail else { return [] }
        return [DoctorRow(
            id: backgroundItemFindingID, severity: .warn, title: L("Background item"),
            detail: detail, hint: verdict.fix, reason: verdict.reason)]
    }
}
