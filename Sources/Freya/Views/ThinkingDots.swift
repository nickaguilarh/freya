import SwiftUI
import AppKit

/// Three dots that fade in turn while waiting for a reply.
///
/// Like `StatusDot`, the motion is a Core Animation layer animation run by the render server, so
/// the app's process stays idle however long the server takes.
struct ThinkingDots: NSViewRepresentable {
    /// False shows the dots still (the "animate status dot" feature flag is off).
    let animated: Bool

    func makeNSView(context: Context) -> DotsView { DotsView() }

    func updateNSView(_ view: DotsView, context: Context) {
        view.setAnimated(animated)
    }

    final class DotsView: NSView {
        private static let count = 3
        private static let dotSize: CGFloat = 5
        private static let spacing: CGFloat = 4

        private var dots: [CALayer] = []
        private var animated = true

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            for _ in 0..<Self.count {
                let dot = CALayer()
                dot.backgroundColor = NSColor.white.cgColor
                dot.cornerRadius = Self.dotSize / 2
                dot.opacity = 0.55
                layer?.addSublayer(dot)
                dots.append(dot)
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override var intrinsicContentSize: NSSize {
            NSSize(width: Self.dotSize * CGFloat(Self.count) + Self.spacing * CGFloat(Self.count - 1),
                   height: Self.dotSize)
        }

        override func layout() {
            super.layout()
            for (index, dot) in dots.enumerated() {
                dot.frame = CGRect(x: CGFloat(index) * (Self.dotSize + Self.spacing),
                                   y: (bounds.height - Self.dotSize) / 2,
                                   width: Self.dotSize, height: Self.dotSize)
            }
        }

        // Layer animations are dropped when the view leaves a window, so start them when it enters one.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            applyAnimation()
        }

        func setAnimated(_ animated: Bool) {
            guard animated != self.animated else { return }
            self.animated = animated
            applyAnimation()
        }

        private func applyAnimation() {
            let key = "fade"
            for (index, dot) in dots.enumerated() {
                dot.removeAnimation(forKey: key)
                guard animated, window != nil else { continue }

                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.2
                fade.toValue = 1.0
                fade.duration = 0.5
                fade.autoreverses = true
                fade.repeatCount = .infinity
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                // Each dot starts a little later, so the fade travels along the row.
                fade.beginTime = CACurrentMediaTime() + Double(index) * 0.16
                fade.fillMode = .backwards
                dot.add(fade, forKey: key)
            }
        }
    }
}
