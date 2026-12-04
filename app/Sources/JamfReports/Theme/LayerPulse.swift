import AppKit
import SwiftUI

/// A repeating pulse that Core Animation runs. A SwiftUI `repeatForever` advances the whole
/// page's view graph on every frame, which held a quarter to half of the main thread on Trends;
/// a layer animation runs in the render server. Still under Reduce Motion (shows `from`).
struct LayerPulse: NSViewRepresentable {
    struct Spec: Equatable {
        var circle: Bool
        var cornerRadius: CGFloat = 0
        var color: Color
        var fromOpacity: Float
        var toOpacity: Float
        var toScale: CGFloat = 1
        var duration: Double
        var autoreverses: Bool
    }

    let spec: Spec
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> LayerPulseView { LayerPulseView() }

    func updateNSView(_ view: LayerPulseView, context: Context) {
        view.apply(spec, animated: !reduceMotion)
    }
}

final class LayerPulseView: NSView {
    private let shape = CALayer()
    private var spec: LayerPulse.Spec?
    private var animated = false
    private static let key = "pulse"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(shape)
    }

    required init?(coder: NSCoder) { nil }

    // Decoration only: hover and clicks go to the view underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.bounds = bounds
        shape.position = CGPoint(x: bounds.midX, y: bounds.midY)
        if let spec {
            shape.cornerRadius = spec.circle
                ? min(bounds.width, bounds.height) / 2 : spec.cornerRadius
        }
        CATransaction.commit()
    }

    // A layer can drop its animations when the view leaves the window; add it back on return.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        restartIfNeeded()
    }

    func apply(_ spec: LayerPulse.Spec, animated: Bool) {
        guard spec != self.spec || animated != self.animated else { return }
        self.spec = spec
        self.animated = animated
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.cornerCurve = .continuous
        shape.backgroundColor = NSColor(spec.color).cgColor
        shape.opacity = spec.fromOpacity
        CATransaction.commit()
        needsLayout = true
        shape.removeAnimation(forKey: Self.key)
        restartIfNeeded()
    }

    private func restartIfNeeded() {
        guard let spec, animated, window != nil, shape.animation(forKey: Self.key) == nil
        else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = spec.fromOpacity
        fade.toValue = spec.toOpacity
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = spec.toScale
        let group = CAAnimationGroup()
        group.animations = [fade, scale]
        group.duration = spec.duration
        group.autoreverses = spec.autoreverses
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        shape.add(group, forKey: Self.key)
    }
}
