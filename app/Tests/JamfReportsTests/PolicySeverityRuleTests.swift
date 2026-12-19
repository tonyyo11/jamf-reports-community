import SwiftUI
import XCTest
@testable import JamfReports

/// Class-level `@MainActor`: the statics sit on a `View` type, which Swift 6.1 isolates to the
/// main actor.
@MainActor
final class PolicySeverityRuleTests: XCTestCase {
    /// The pill and its icon read the same rule as the cap and the sort: a word that is neither
    /// critical nor warning is Info in all four, so a "high" finding is never red in one place.
    func testTheSeverityPillAndIconFollowTheCapsRule() {
        for (word, priority) in [("CRITICAL", 0), ("Critical", 0), ("warning", 1), ("info", 2),
                                 ("high", 2), ("", 2)] {
            XCTAssertEqual(PolicyProfileView.severityPriority(word), priority, word)
        }
        XCTAssertEqual(PolicyProfileView.severityTone(for: "critical"), .danger)
        XCTAssertEqual(PolicyProfileView.severityTone(for: "warning"), .warn)
        XCTAssertEqual(PolicyProfileView.severityTone(for: "high"), .muted)
        XCTAssertEqual(PolicyProfileView.severityIcon(for: "critical"),
                       Theme.Severity.critical.systemImage)
        XCTAssertEqual(PolicyProfileView.severityIcon(for: "warning"),
                       Theme.Severity.high.systemImage)
        XCTAssertEqual(PolicyProfileView.severityIcon(for: "high"),
                       Theme.Severity.low.systemImage)
    }
}
