import SwiftUI

/// One quiet line under a page header saying what `devices.exclude_unmanaged` left out of the
/// figures below: how many, which could not be counted, and which figures count every device.
/// It draws nothing with the switch off (no note) or when the note has nothing to say.
struct ScopeFootnote: View {
    let notes: [FleetScopeNote?]
    @Environment(\.colorSchemeContrast) private var contrast

    init(note: FleetScopeNote?) { notes = [note] }

    /// Several notes for one page, in order, as one line of text.
    init(notes: [FleetScopeNote?]) { self.notes = notes }

    /// The sentences of every note that has any, in order, as the line the page draws.
    static func text(_ notes: [FleetScopeNote?]) -> String {
        var seen = Set<String>()
        return notes.compactMap { $0 }.flatMap(\.sentences)
            .filter { seen.insert($0).inserted }.joined(separator: " ")
    }

    /// The eye is crossed out where something was left out or could not be counted, and open
    /// where the note says only that every device is counted or that a measured 0 were left out.
    static func symbol(_ notes: [FleetScopeNote?]) -> String {
        notes.compactMap { $0 }.allSatisfy { $0.countsEveryDevice || $0.leftNothingOut }
            ? "eye" : "eye.slash"
    }

    var body: some View {
        let text = Self.text(notes)
        if !text.isEmpty {
            Label(text, systemImage: Self.symbol(notes))
                .font(.caption)
                .foregroundStyle(Theme.Text.tertiary(contrast))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
        }
    }
}

#if DEBUG
#Preview("Counted, with gaps") {
    ScopeFootnote(note: FleetScopeNote(
        macsLeftOut: 4, mobileLeftOut: 1, macsUnknown: 2, mobileUnknown: 0))
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Could not be counted") {
    ScopeFootnote(note: FleetScopeNote(
        macsLeftOut: nil, mobileLeftOut: nil, macsUnknown: nil, mobileUnknown: 3,
        mobileUncounted: true))
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Config unreadable") {
    ScopeFootnote(note: FleetScopeNote(macsLeftOut: nil))
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Whole-fleet figures") {
    ScopeFootnote(note: .wholeFleet(["Compliance posture", "Extension attributes"]))
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Switch off draws nothing") {
    ScopeFootnote(note: nil)
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth, height: 40)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}

#Preview("Nothing left out") {
    ScopeFootnote(note: FleetScopeNote(
        macsLeftOut: 0, mobileLeftOut: 0, wholeFleetFigures: ["Compliance posture"]))
        .padding()
        .frame(width: PageScaffold<EmptyView>.minSupportedWidth)
        .background(Theme.Colors.winBG)
        .preferredColorScheme(.dark)
}
#endif
