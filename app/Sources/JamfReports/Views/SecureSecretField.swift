import AppKit
import SwiftUI

// MARK: - SecureSecretField

/// `NSSecureTextField` wrapper that avoids binding a `String` property on every
/// keystroke, reducing the window during which `@Observable` diffing can capture
/// intermediate credential state (P9-A-07).
///
/// The coordinator reads `NSSecureTextField.stringValue` **only** when the user
/// moves focus away or presses Return. At that point it calls `onFinalize` with
/// the UTF-8 bytes, then immediately overwrites the field's `stringValue` to
/// drop the temporary NSString copy.
///
/// `onTextChange` receives a Bool on every keystroke: true while a secret is typed or
/// held. This drives button-enabled state without ever exposing the in-progress string
/// value to `@Observable` diffing (P9-A-07). The caller sets `holdsSecret` false when it
/// wipes the bytes it was handed.
///
/// Usage in `OnboardingView`:
/// ```swift
/// SecureSecretField(label: "Client Secret", placeholder: "OAuth client secret",
///                  holdsSecret: flow.secretFieldHasText,
///                  onTextChange: { flow.secretFieldHasText = $0 }) { data in
///     flow.setClientSecret(data)
/// }
/// ```
struct SecureSecretField: View {

    /// The visible label, which names the field.
    let label: String
    var placeholder: String = ""
    /// A secret is typed or held. The field empties when it loses focus, so it says so.
    let holdsSecret: Bool
    /// Called on every keystroke with `true` while a secret is typed or held.
    /// The Bool is the ENTIRE payload — the string itself is never passed.
    var onTextChange: ((Bool) -> Void)?
    var onFinalize: (Data) -> Void

    /// Drawn with `PNPTextField`'s chrome rather than the native bezel, which is
    /// shorter and styled differently from the Client ID field it sits beside.
    var body: some View {
        NativeField(
            label: label, placeholder: holdsSecret ? L("Secret entered") : placeholder,
            holdsSecret: holdsSecret, onTextChange: onTextChange, onFinalize: onFinalize)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                Color.white.opacity(0.05),
                in: RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
                    .strokeBorder(Theme.Colors.fieldBorder, lineWidth: 0.5)
            )
    }

    struct NativeField: NSViewRepresentable {
        var label: String
        var placeholder: String
        var holdsSecret: Bool
        var onTextChange: ((Bool) -> Void)?
        var onFinalize: (Data) -> Void

        func makeNSView(context: Context) -> NSSecureTextField {
            let field = NSSecureTextField()
            field.placeholderString = placeholder
            field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            field.isBezeled = false
            field.isBordered = false
            field.drawsBackground = false
            field.delegate = context.coordinator
            field.target = context.coordinator
            field.action = #selector(Coordinator.fieldAction(_:))
            // The cell is the element VoiceOver meets; a label set on the control alone is lost.
            field.cell?.setAccessibilityLabel(label)
            return field
        }

        func updateNSView(_ nsView: NSSecureTextField, context: Context) {
            nsView.placeholderString = placeholder
            nsView.cell?.setAccessibilityLabel(label)
            context.coordinator.onFinalize = onFinalize
            context.coordinator.onTextChange = onTextChange
            context.coordinator.sync(holdsSecret: holdsSecret, field: nsView)
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(onFinalize: onFinalize, onTextChange: onTextChange)
        }
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var onFinalize: (Data) -> Void
        var onTextChange: ((Bool) -> Void)?
        /// The caller has bytes from this field, or from the one it replaced.
        private var handedOver = false

        init(onFinalize: @escaping (Data) -> Void, onTextChange: ((Bool) -> Void)? = nil) {
            self.onFinalize = onFinalize
            self.onTextChange = onTextChange
        }

        /// A wipe is forgotten whatever the field shows. Only an empty field takes the caller's
        /// word that bytes are held, so a rebuilt one knows of them and typed text is not
        /// mistaken for them.
        func sync(holdsSecret: Bool, field: NSSecureTextField) {
            if !holdsSecret || field.stringValue.isEmpty { handedOver = holdsSecret }
        }

        /// Called when the user presses Return (field's target-action).
        @objc func fieldAction(_ sender: NSSecureTextField) {
            finalize(sender)
        }

        /// Called when the field loses focus.
        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSSecureTextField else { return }
            finalize(field)
        }

        /// Called on every keystroke. Delivers only a Bool, never the in-progress string
        /// content (P9-A-07).
        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSSecureTextField else { return }
            onTextChange?(handedOver || !field.stringValue.isEmpty)
        }

        private func finalize(_ field: NSSecureTextField) {
            let raw = field.stringValue
            guard !raw.isEmpty else { return }
            let bytes = Data(raw.utf8)
            // Overwrite the field immediately so the NSString copy in AppKit is
            // replaced before the caller's closure fires.
            field.stringValue = ""
            handedOver = true
            onFinalize(bytes)
            // A value set without a keystroke (autofill) is held all the same.
            onTextChange?(true)
        }
    }
}

#if DEBUG
#Preview("Secret field: empty, and holding a secret") {
    VStack(alignment: .leading, spacing: 12) {
        SecureSecretField(label: "Client secret", holdsSecret: false) { _ in }
        SecureSecretField(label: "Client secret", holdsSecret: true) { _ in }
    }
    .padding()
    .frame(width: 420)
    .preferredColorScheme(.dark)
}
#endif
