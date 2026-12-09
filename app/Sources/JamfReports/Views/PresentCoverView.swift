import AppKit
import SwiftUI

/// What a main window shows while Present covers it: no sidebar, screen, toolbar item or sheet,
/// only this placeholder and the way back.
struct PresentCoverView: View {
    @Environment(PresentController.self) private var controller: PresentController?

    var body: some View {
        EmptyStateView(
            systemImage: "rectangle.on.rectangle",
            title: L("Presenting in another window"),
            message: L("This window stays covered until you stop presenting."),
            primaryAction: EmptyStateAction(label: L("Stop presenting"), icon: "stop.fill") {
                controller?.stopPresenting()
            })
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.Colors.winBG.ignoresSafeArea())
        // Minimizing waits for a cover to be in a window, so its Dock thumbnail shows the cover.
        .onAppear { controller?.coverAppeared() }
    }
}

/// `ContentView`'s root: the setup screens before a workspace, or the shell, each under
/// Present's cover. `attach` adds the launch work to the shell's container, outside the cover.
struct PresentRoot<BeforeShell: View, Shell: View, Attached: View>: View {
    let covered: Bool
    let showsShell: Bool
    @ViewBuilder let beforeShell: () -> BeforeShell
    @ViewBuilder let shell: () -> Shell
    let attach: (PresentCoverContainer<Shell>) -> Attached

    var body: some View {
        if showsShell {
            attach(PresentCoverContainer(covered: covered, content: shell))
        } else {
            PresentCoverContainer(covered: covered, content: beforeShell)
        }
    }
}

/// Draws `content` or the cover. It keeps its identity while the cover comes and goes, so work
/// attached to it (the launch task) runs once.
struct PresentCoverContainer<Content: View>: View {
    let covered: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        if covered {
            PresentCoverView()
        } else {
            content()
        }
    }
}

/// Hands its window to `register` once it is in one, so Present can minimize it.
struct MainWindowRegistrar: NSViewRepresentable {
    let register: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> RegistrarView {
        let view = RegistrarView()
        view.register = register
        return view
    }

    func updateNSView(_ nsView: RegistrarView, context: Context) {
        nsView.register = register
    }

    final class RegistrarView: NSView {
        var register: (@MainActor (NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { register?(window) }
        }
    }
}
