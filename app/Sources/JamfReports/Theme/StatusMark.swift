import SwiftUI

/// A coloured status mark that does not rely on colour alone. With Differentiate Without
/// Color on, the dot becomes a shape that differs by status (check, triangle, octagon);
/// `word` is what VoiceOver says, or nil when the text beside the mark already says it, in
/// which case the mark is hidden from VoiceOver.
struct StatusMark: View {
    let tone: Pill.Tone
    var word: String?
    var diameter: CGFloat = 6
    /// For a mark whose colour is not the tone's (a connection dot that is green, not teal).
    var color: Color?

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        let tint = color ?? Self.color(for: tone)
        Group {
            if let glyph = Self.glyph(for: tone, differentiateWithoutColor: differentiate) {
                Image(systemName: glyph)
                    .font(.system(size: diameter + 4, weight: .bold))
                    .foregroundStyle(tint)
            } else {
                Circle().fill(tint).frame(width: diameter, height: diameter)
            }
        }
        .modifier(SpokenWord(word: word))
    }

    /// What a mark takes across: the dot's diameter, or the glyph at `diameter + 4` points
    /// bold (about 12 across for the triangle).
    nonisolated static func width(
        differentiateWithoutColor: Bool, diameter: CGFloat = 6
    ) -> CGFloat {
        differentiateWithoutColor ? diameter + 6 : diameter
    }

    /// The shape that stands in for the colour under Differentiate Without Color. Neutral
    /// tones (muted, gold) say nothing a shape would add, so they stay a dot.
    nonisolated static func glyph(for tone: Pill.Tone, differentiateWithoutColor: Bool) -> String? {
        guard differentiateWithoutColor else { return nil }
        switch tone {
        case .teal: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .danger: return "xmark.octagon.fill"
        case .muted, .gold: return nil
        }
    }

    nonisolated static func color(for tone: Pill.Tone) -> Color {
        switch tone {
        case .muted: Theme.Colors.fgMuted
        case .gold: Theme.Colors.gold
        case .teal: Theme.Colors.tealBright
        case .warn: Theme.Colors.warn
        case .danger: Theme.Colors.danger
        }
    }

    /// What VoiceOver says for a tone when the caller has no better word.
    nonisolated static func word(for tone: Pill.Tone) -> String? {
        switch tone {
        case .teal: L("OK")
        case .warn: L("Warning")
        case .danger: L("Error")
        case .muted, .gold: nil
        }
    }
}

private struct SpokenWord: ViewModifier {
    let word: String?

    func body(content: Content) -> some View {
        if let word {
            content.accessibilityLabel(word)
        } else {
            content.accessibilityHidden(true)
        }
    }
}
