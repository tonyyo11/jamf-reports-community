import SwiftUI

/// The Present window (spec §3, §5). It reads only the controller's session; nothing here reads
/// `WorkspaceStore`. With no session it closes itself.
struct PresentView: View {
    @Environment(PresentController.self) private var controller
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if let session = controller.session {
                PresentSessionView(session: session, covered: controller.windowsCovered)
                    .onDisappear { controller.presentWindowClosed(session) }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Colors.winBG.ignoresSafeArea())
        .onAppear { if controller.session == nil { dismissWindow(id: "present") } }
        .onChange(of: controller.session == nil) { _, ended in
            if ended { dismissWindow(id: "present") }
        }
    }
}

struct PresentSessionView: View {
    @Bindable var session: PresentSession
    /// Whether the main windows are covered, so the status line only says so when they are.
    let covered: Bool
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            switch session.state {
            case .checking, .preparing:
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("Preparing…").foregroundStyle(Theme.Text.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .nothingToPresent:
                EmptyStateView(
                    systemImage: "rectangle.on.rectangle.slash",
                    title: L("Nothing to present yet"),
                    message: L("Present needs at least one collect."))
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unreadable:
                EmptyStateView(
                    systemImage: "exclamationmark.triangle",
                    title: L("Present couldn't read this workspace's summaries"),
                    message: L(
                        "The summary files are there, but none could be read. Collect again, then open Present."))
                .announced()
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready(let snapshot):
                PresentStepsView(session: session, snapshot: snapshot)
            }
        }
        .padding(32)
        .environment(\.percentFormat, session.settings.percentFormat)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Presenting").font(.largeTitle.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if session.settings.demoProfile != nil {
                        Pill(text: L("Demo"), tone: .gold)
                    }
                }
                if let snapshot = session.snapshot {
                    Text(L("As of \(snapshot.asOf.formatted(date: .long, time: .omitted))"))
                        .foregroundStyle(Theme.Text.secondary)
                    ScopeFootnote(notes: snapshot.scopeNotes)
                }
                if covered {
                    Text("Workspace switching and demo mode are off while presenting.")
                        .font(.caption)
                        .foregroundStyle(Theme.Text.tertiary(contrast))
                }
            }
            Spacer()
            // Esc closes the window (CUJ 4b); the cover over the main windows stays.
            PNPButton(title: L("Close"), icon: "xmark", style: .ghost) {
                dismissWindow(id: "present")
            }
            .keyboardShortcut(.cancelAction)
        }
    }
}

/// The steps the snapshot offers, with Back and Next, the arrow keys and VoiceOver actions.
struct PresentStepsView: View {
    @Bindable var session: PresentSession
    let snapshot: PresentSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(session.step.title).font(.title.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                stepContent
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .accessibilityAction(named: Text("Next")) { session.move(by: 1) }
        .accessibilityAction(named: Text("Back")) { session.move(by: -1) }
    }

    @ViewBuilder
    private var stepContent: some View {
        switch session.step {
        case .stand:
            VStack(alignment: .leading, spacing: 20) {
                PresentStandStep(snapshot: snapshot)
                PresentNotShownList(items: snapshot.notShown)
            }
        case .changes:
            if let changes = snapshot.changes {
                PresentChangesStep(changes: changes, asOf: snapshot.asOf)
            }
        case .overTime:
            PresentTrendStep(session: session, snapshot: snapshot)
        }
    }

    private var footer: some View {
        let steps = snapshot.steps
        let position = (steps.firstIndex(of: session.step) ?? 0) + 1
        return HStack {
            PNPButton(title: L("Back"), icon: "chevron.left") { session.move(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(!session.canGoBack)
            Spacer()
            Text(L("Step \(position) of \(steps.count)"))
                .font(.callout)
                .foregroundStyle(Theme.Text.secondary)
            Spacer()
            PNPButton(title: L("Next"), icon: "chevron.right") { session.move(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(!session.canGoForward)
        }
    }
}

/// The parts Present leaves out, each with its G3 wording and a detail.
struct PresentNotShownList: View {
    let items: [LeftOut]
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Not shown here").fontWeight(.semibold)
                    .accessibilityAddTraits(.isHeader)
                ForEach(items) { item in
                    Text(L("\(item.name): \(item.wording.text). \(item.detail)"))
                }
            }
            .font(.callout)
            .foregroundStyle(Theme.Text.tertiary(contrast))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

#if DEBUG
/// A demo Present session on `step`, for previews and the render harness. `profile` picks the
/// demo workspace (the School one, say); nil keeps the default.
struct PresentPreviewHost: View {
    let profile: String?
    let step: PresentStep
    var unmanagedLeftOut = false
    @State private var controller = PresentController()
    @State private var workspace = WorkspaceStore(demoMode: true)

    var body: some View {
        PresentView()
            .environment(controller)
            .preferredColorScheme(.dark)
            .task {
                if let profile { workspace.setProfile(profile) }
                workspace.configState.excludeUnmanaged = unmanagedLeftOut
                controller.open(workspace: workspace)
                await controller.startTask?.value
                controller.session?.step = step
            }
    }
}

#Preview("Present: Where we stand") {
    PresentPreviewHost(profile: nil, step: .stand).frame(width: 960, height: 640)
}

#Preview("Present: What changed") {
    PresentPreviewHost(profile: nil, step: .changes).frame(width: 960, height: 640)
}

#Preview("Present: Over time") {
    PresentPreviewHost(profile: nil, step: .overTime).frame(width: 960, height: 640)
}

#Preview("Present: School") {
    PresentPreviewHost(profile: DemoData.schoolWorkspace, step: .stand)
        .frame(width: 960, height: 640)
}

#Preview("Present: unmanaged left out") {
    PresentPreviewHost(profile: nil, step: .stand, unmanagedLeftOut: true)
        .frame(width: 960, height: 640)
}

#Preview("Present: School, unmanaged left out") {
    PresentPreviewHost(profile: DemoData.schoolWorkspace, step: .stand, unmanagedLeftOut: true)
        .frame(width: 960, height: 640)
}
#endif
