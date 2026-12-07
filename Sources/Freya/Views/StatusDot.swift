import SwiftUI
import AppKit

/// Status dot drawn by Core Animation.
///
/// The pulse is a `CABasicAnimation` on a layer, which the render server runs by itself, so the
/// app's process stays idle. A SwiftUI `repeatForever` animation instead redraws every frame
/// from our process (measured at ~5% CPU while "thinking").
struct StatusDot: NSViewRepresentable {
    let color: NSColor
    let pulsing: Bool
    let diameter: CGFloat

    func makeNSView(context: Context) -> DotView { DotView(diameter: diameter) }

    func updateNSView(_ view: DotView, context: Context) {
        view.update(color: color, pulsing: pulsing)
    }

    final class DotView: NSView {
        private let diameter: CGFloat

        init(diameter: CGFloat) {
            self.diameter = diameter
            super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
            wantsLayer = true
            layer?.cornerRadius = diameter / 2
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var intrinsicContentSize: NSSize { NSSize(width: diameter, height: diameter) }

        func update(color: NSColor, pulsing: Bool) {
            layer?.backgroundColor = color.cgColor
            let key = "pulse"
            if pulsing {
                guard layer?.animation(forKey: key) == nil else { return }
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = 1.0
                animation.toValue = 0.25
                animation.duration = 0.8
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer?.add(animation, forKey: key)
            } else {
                layer?.removeAnimation(forKey: key)
            }
        }
    }
}
