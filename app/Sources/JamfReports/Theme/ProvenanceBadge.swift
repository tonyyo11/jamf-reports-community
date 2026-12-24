import SwiftUI

/// Provenance chip for digest-driven screens (Overview, Trends, Fleet
/// Overview): the numbers come from the once-a-day summary digest, not live
/// inventory. When the digest recorded its input sources (R4) and any were
/// cached or missing, the chip says so instead of letting stale data wear a
/// fresh date.
struct ProvenanceBadge: View {
    /// Digest date (`DailySummary.date`); nil when no summary exists yet.
    let asOf: String?
    /// `DailySummary.collectionSources` — kind → "live" | "cache" | "absent".
    var sources: [String: String]? = nil

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
            Text(label)
                .font(.caption)
        }
        .foregroundStyle(degradedNote == nil ? Theme.Colors.fg2 : Theme.Colors.warn)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .detailPopover(helpText)
        .accessibilityLabel(label)
    }

    /// Public for tests.
    var label: String {
        let base = asOf.map { L("Daily summary digest · \(IssuesBlockText.day($0))") }
            ?? L("Daily summary digest · none yet")
        guard let degradedNote else { return base }
        return "\(base) · \(degradedNote)"
    }

    /// "N cached, M missing" when the digest's recorded inputs were not all
    /// live; nil when all live or unrecorded. Public for tests.
    var degradedNote: String? { Self.degradedNote(sources) }

    /// Shared with the Overview's collecting line.
    nonisolated static func degradedNote(_ sources: [String: String]?) -> String? {
        guard let sources, !sources.isEmpty else { return nil }
        let cached = sources.values.filter { $0 == "cache" }.count
        let absent = sources.values.filter { $0 == "absent" }.count
        guard cached > 0 || absent > 0 else { return nil }
        var parts: [String] = []
        if cached > 0 { parts.append(L("\(cached) cached")) }
        if absent > 0 { parts.append(L("\(absent) missing")) }
        return L("sources: \(Localization.joined(parts))")
    }

    private var helpText: String { Self.helpText(sources) }

    nonisolated static func helpText(_ sources: [String: String]?) -> String {
        var text = L("This screen renders the once-a-day summary digest, not live inventory. Per-device truth lives on the Devices, Patch, Updates, and posture screens.")
        if let sources, !sources.isEmpty {
            let detail = sources.sorted { $0.key < $1.key }
                .map { "\($0.key): \($0.value)" }
                .joined(separator: ", ")
            text += L("\nDigest inputs — \(detail).")
        }
        return text
    }
}

extension View {
    /// `detail` as a tooltip that a keyboard and VoiceOver can also open (WCAG 2.1.1). Nil or
    /// empty leaves the view as it was.
    func detailPopover(_ detail: String?) -> some View {
        modifier(DetailPopover(detail: detail))
    }
}

private struct DetailPopover: ViewModifier {
    let detail: String?
    @State private var shown = false

    func body(content: Content) -> some View {
        if let detail, !detail.isEmpty {
            Button { shown.toggle() } label: { content.multilineTextAlignment(.leading) }
                .buttonStyle(.plain)
                .help(detail)
                .popover(isPresented: $shown, arrowEdge: .bottom) {
                    Text(verbatim: detail)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 280, alignment: .leading)
                        .padding(10)
                }
        } else {
            content
        }
    }
}

#if DEBUG
#Preview("Provenance badge") {
    ProvenanceBadge(asOf: "2026-12-14", sources: ["computers": "cache"])
        .padding()
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
