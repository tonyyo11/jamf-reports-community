import SwiftUI

/// One quiet line under a page header saying what `devices.exclude_unmanaged` left out of the
/// figures below: how many, which could not be counted, and which figures count every device.
/// It draws nothing with the switch off (no note) or when the note has nothing to say.
struct ScopeFootnote: View {
    let note: FleetScopeNote?

    var body: some View {
        if let note, !note.sentences.isEmpty {
            Label(note.text, systemImage: "eye.slash")
                .font(.caption)
                .foregroundStyle(Theme.Colors.fgMuted)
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
#endif
