import SwiftUI

/// The "Server and admin health" card on the Audit screen: the Jamf Pro server's own
/// credentials with days left, or why one could not be read. Draws nothing until a source has
/// been attempted. Copy is a DRAFT for the visual pass.
struct ServerHealthSection: View {
    let health: ServerHealth?

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        if let health, health.hasAttempt {
            Card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    SectionHeader(title: L("Server and admin health")).padding(16)
                    Divider().background(Theme.Colors.hairline)
                    // By position: a peer-written snapshot can repeat a location id.
                    let credentials = health.credentials.filter { $0.fact != .notCollected }
                    ForEach(Array(credentials.enumerated()), id: \.offset) {
                        rowView(title: Self.title($0.element), fact: $0.element.fact)
                    }
                    if health.adeSyncs != .notCollected {
                        rowView(title: L("ADE syncs"), fact: health.adeSyncs)
                        if case .value(.adeSyncs(let syncs), _) = health.adeSyncs {
                            ForEach(Array(syncs.filter(\.isFailing).enumerated()), id: \.offset) {
                                failingSync($0.element)
                            }
                        }
                    }
                    if health.volumePurchasing != .notCollected {
                        rowView(title: L("Volume purchasing licenses"),
                                fact: health.volumePurchasing)
                    }
                    if health.notifications != .notCollected {
                        rowView(title: L("Jamf Pro notifications"), fact: health.notifications)
                    }
                    let hygiene = health.adminHygiene.filter { $0.fact != .notCollected }
                    if !hygiene.isEmpty {
                        Text(L("Admin hygiene")).font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.Colors.fg2)
                            .padding(.horizontal, 16).padding(.top, 8)
                        ForEach(hygiene, id: \.kind) { rowView(title: $0.label, fact: $0.fact) }
                    }
                    Text(L("ADE tokens: see Management health"))
                        .font(.footnote)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                        .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
        }
    }

    /// One gutter for every row, as wide as its widest pill (German "FEHLGESCHLAGEN").
    private var pillGutter: CGFloat {
        PageTableMetrics.pillColumn(
            [L("EXPIRED"), L("EXPIRING"), L("FAILING")], floor: 86, glyph: differentiate)
    }

    private func rowView(title: String, fact: ServerHealth.FactState) -> some View {
        HStack(spacing: 10) {
            if Self.pillText(fact).isEmpty {
                Color.clear.frame(width: pillGutter, height: 1)
            } else {
                Pill(text: Self.pillText(fact), tone: Self.pillTone(fact))
                    .frame(width: pillGutter, alignment: .leading)
            }
            Text(title).font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.Colors.fg)
            Spacer()
            Text(ServerHealth.text(for: fact)).font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.Colors.fg2)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    /// One failing instance under the ADE syncs row: its name, Jamf's state and when.
    private func failingSync(_ sync: ServerHealth.ADESync) -> some View {
        HStack(spacing: 10) {
            Pill(text: L("FAILING"), tone: .danger).frame(width: pillGutter, alignment: .leading)
            Text(sync.name ?? L("Unknown instance")).font(.footnote)
                .foregroundStyle(Theme.Colors.fg)
            Spacer()
            Text([sync.state, sync.newest.map(ServerHealth.day)].compactMap { $0 }
                .joined(separator: " · "))
                .font(.footnote.monospacedDigit())
                .foregroundStyle(Theme.Colors.fg2)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    static func title(_ row: ServerHealth.CredentialRow) -> String {
        if row.key == "ca" { return L("Built-in CA") }
        if row.key == "sso" { return L("SSO signing certificate") }
        if ServerHealth.isVolumePurchasingKey(row.key) {
            return L("Volume purchasing token") + ": " + (row.name ?? L("Unknown location"))
        }
        return row.label
    }

    private static func state(_ fact: ServerHealth.FactState) -> CredentialExpiry.State? {
        if case .value(.credential(let credential), _) = fact { return credential.state }
        return nil
    }

    static func pillText(_ fact: ServerHealth.FactState) -> String {
        switch state(fact) {
        case .expired?: L("EXPIRED")
        case .expiring?: L("EXPIRING")
        default: ""
        }
    }

    static func pillTone(_ fact: ServerHealth.FactState) -> Pill.Tone {
        switch state(fact) {
        case .expired?: .danger
        case .expiring?: .warn
        default: .muted
        }
    }
}
