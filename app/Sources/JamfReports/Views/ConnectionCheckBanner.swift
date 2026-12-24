import SwiftUI

/// The connection check's verdict, shown by onboarding's Validate step and the Update
/// credentials sheet.
struct ConnectionCheckBanner: View {
    let verdict: ConnectionCheck.Verdict
    /// Starts a Jamf School workspace; offered only for a verdict that suggests one.
    var onSetUpSchool: (() -> Void)?
    /// A tenant-level (legacy) integration, whose non-Jamf Pro tenant may not be Jamf School.
    var tenantLevel = false
    /// False where the screen says the verdict in an announcement of its own.
    var announced = true

    var body: some View {
        InlineBanner(
            icon: Self.icon(for: verdict), tone: Self.tone(for: verdict), action: schoolAction,
            announcement: announced ? verdict.message(tenantLevel: tenantLevel) : nil
        ) {
            Text(verbatim: verdict.message(tenantLevel: tenantLevel))
                .font(.footnote)
                .foregroundStyle(Theme.Colors.fg2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var schoolAction: InlineBannerAction? {
        guard verdict.suggestsJamfSchool, let onSetUpSchool else { return nil }
        return InlineBannerAction(
            label: L("Set up Jamf School"), icon: "graduationcap.fill", handler: onSetUpSchool
        )
    }

    nonisolated static func tone(for verdict: ConnectionCheck.Verdict) -> InlineBannerTone {
        switch verdict {
        case .accepted: .info
        case .rejectedID: .danger
        case .noJamfPro, .missingPermission, .undecided: .warn
        }
    }

    nonisolated static func icon(for verdict: ConnectionCheck.Verdict) -> String {
        switch verdict {
        case .accepted: "checkmark.seal"
        case .rejectedID: "xmark.octagon.fill"
        case .noJamfPro, .missingPermission, .undecided: "exclamationmark.triangle.fill"
        }
    }
}
