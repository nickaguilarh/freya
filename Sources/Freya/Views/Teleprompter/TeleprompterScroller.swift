import SwiftUI
import AppKit

/// The scrolling script, drawn and moved by Core Animation.
///
/// The text is laid out once with TextKit and split into layers; scrolling is a single linear
/// `CABasicAnimation` on their container, which the render server runs. The app's process does
/// nothing while the text moves, so reading for an hour costs no CPU. (Animating a SwiftUI offset
/// would redraw every frame from our process.)
struct TeleprompterScroller: NSViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let pointsPerSecond: CGFloat
    let isPlaying: Bool
    /// Changing this jumps back to the start.
    let restartCount: Int
    /// Where to start when the view appears (resuming after the notch collapsed).
    let initialOffset: CGFloat
    /// Reports the scroll position whenever scrolling stops, and when the view goes away.
    let onOffsetChange: (CGFloat) -> Void
    let onFinished: () -> Void

    func makeNSView(context: Context) -> ScrollerView { ScrollerView() }

    func updateNSView(_ view: ScrollerView, context: Context) {
        view.onOffsetChange = onOffsetChange
        view.onFinished = onFinished
        view.configure(text: text, fontSize: fontSize, restartCount: restartCount, initialOffset: initialOffset)
        view.setPlaying(isPlaying, pointsPerSecond: pointsPerSecond)
    }

    static func dismantleNSView(_ view: ScrollerView, coordinator: ()) {
        view.stopAndReport()
    }

    // MARK: -

    final class ScrollerView: NSView, CAAnimationDelegate {
        var onOffsetChange: ((CGFloat) -> Void)?
        var onFinished: (() -> Void)?

        /// Layers taller than this risk exceeding the GPU texture limit (at 2x), so long scripts are
        /// split into several.
        private static let maxChunkHeight: CGFloat = 2400

        private struct Layout: Equatable {
            let text: String
            let fontSize: CGFloat
            let width: CGFloat
            let height: CGFloat
        }

        private let scrollLayer = CALayer()
        private let fadeMask = CAGradientLayer()
        /// Blank space above the first line so that it starts on the reading line.
        private var insetTop: CGFloat = 0

        private var builtLayout: Layout?
        private var wantedLayout: Layout?
        private var contentHeight: CGFloat = 0
        private var lineHeight: CGFloat = 0

        private var offset: CGFloat = 0
        private var restartSeen: Int?
        private var playing = false
        private var speed: CGFloat = 0
        private var animationID = 0

        /// How far the text can scroll: until the last line reaches the reading line.
        private var maxOffset: CGFloat { CGFloat(TeleprompterGeometry.maxOffset(contentHeight: contentHeight, lineHeight: lineHeight)) }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = true

            // Top-left anchored, so scrolling is a plain upward translation.
            scrollLayer.anchorPoint = CGPoint(x: 0, y: 1)
            layer?.addSublayer(scrollLayer)

            // Fade the lines in and out at both edges, as a real teleprompter does.
            fadeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
            fadeMask.locations = [0, 0.18, 0.82, 1]
            fadeMask.startPoint = CGPoint(x: 0.5, y: 1)
            fadeMask.endPoint = CGPoint(x: 0.5, y: 0)
            layer?.mask = fadeMask

            setAccessibilityRole(.staticText)
            setAccessibilityLabel("Teleprompter script")
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        // MARK: Configuration (called by SwiftUI on every update)

        func configure(text: String, fontSize: CGFloat, restartCount: Int, initialOffset: CGFloat) {
            if restartSeen == nil {
                offset = initialOffset
                restartSeen = restartCount
            } else if restartCount != restartSeen {
                restartSeen = restartCount
                offset = 0
                restartAnimationIfNeeded()
            }
            wantedLayout = Layout(text: text, fontSize: fontSize, width: bounds.width.rounded(), height: bounds.height.rounded())
            setAccessibilityValue(text)
            rebuildIfNeeded()
        }

        func setPlaying(_ shouldPlay: Bool, pointsPerSecond: CGFloat) {
            let speedChanged = abs(pointsPerSecond - speed) > 0.01
            speed = pointsPerSecond

            switch (playing, shouldPlay) {
            case (false, true):
                playing = true
                startAnimation()
            case (true, false):
                pause()
            case (true, true) where speedChanged:
                captureOffset()
                startAnimation()
            default:
                break
            }
        }

        override func layout() {
            super.layout()
            withoutActions {
                fadeMask.frame = bounds
                scrollLayer.position = CGPoint(x: 0, y: bounds.height)
            }
            wantedLayout = wantedLayout.map { Layout(text: $0.text, fontSize: $0.fontSize, width: bounds.width.rounded(), height: bounds.height.rounded()) }
            rebuildIfNeeded()
        }

        func stopAndReport() {
            if playing { pause() } else { onOffsetChange?(offset) }
        }

        // MARK: Layout (TextKit)

        private func rebuildIfNeeded() {
            guard let wanted = wantedLayout, wanted.width > 0, wanted.height > 0, wanted != builtLayout else { return }
            builtLayout = wanted

            let wasPlaying = playing
            stopAnimation()
            build(wanted)
            offset = min(offset, maxOffset)
            applyStaticOffset()
            if wasPlaying { startAnimation() }
        }

        private func build(_ layout: Layout) {
            scrollLayer.sublayers?.forEach { $0.removeFromSuperlayer() }

            let base = NSFont.systemFont(ofSize: layout.fontSize, weight: .semibold)
            let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: layout.fontSize) } ?? base
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineSpacing = layout.fontSize * 0.22

            let storage = NSTextStorage(attributedString: Self.styled(layout.text, font: font, paragraph: paragraph))
            let manager = NSLayoutManager()
            let container = NSTextContainer(size: CGSize(width: layout.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            storage.addLayoutManager(manager)
            manager.addTextContainer(container)
            manager.ensureLayout(for: container)

            contentHeight = ceil(manager.usedRect(for: container).height)
            lineHeight = manager.defaultLineHeight(for: font) + paragraph.lineSpacing

            // Group whole lines into chunks, each its own text layer.
            struct Chunk { var range: NSRange; var glyphs: NSRange; var top: CGFloat; var bottom: CGFloat }
            var chunks: [Chunk] = []
            manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, _, _, glyphRange, _ in
                let characters = manager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
                if var current = chunks.last, rect.maxY - current.top <= Self.maxChunkHeight {
                    current.range = NSUnionRange(current.range, characters)
                    current.glyphs = NSUnionRange(current.glyphs, glyphRange)
                    current.bottom = rect.maxY
                    chunks[chunks.count - 1] = current
                } else {
                    chunks.append(Chunk(range: characters, glyphs: glyphRange, top: rect.minY, bottom: rect.maxY))
                }
            }

            insetTop = CGFloat(TeleprompterGeometry.topPadding(viewportHeight: layout.height, lineHeight: lineHeight))
            let totalHeight = insetTop + contentHeight
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            withoutActions {
                scrollLayer.bounds = CGRect(x: 0, y: 0, width: layout.width, height: totalHeight)
                scrollLayer.position = CGPoint(x: 0, y: bounds.height)
                for chunk in chunks {
                    // Drawn with the same TextKit layout that measured the lines, so the line pitch matches
                    // `lineHeight` (a CATextLayer spaces the lines differently and drifts off the reading line).
                    let text = CALayer()
                    text.contents = Self.render(chunk.glyphs, top: chunk.top, bottom: chunk.bottom,
                                                manager: manager, width: layout.width, scale: scale)
                    text.contentsScale = scale
                    // Layer coordinates have their origin at the bottom; chunk.top counts from the top.
                    text.frame = CGRect(x: 0, y: totalHeight - insetTop - chunk.bottom,
                                        width: layout.width, height: ceil(chunk.bottom - chunk.top))
                    scrollLayer.addSublayer(text)
                }
            }
        }

        /// Draws a run of whole lines into an image, laid out by `manager`.
        private static func render(_ glyphs: NSRange, top: CGFloat, bottom: CGFloat,
                                   manager: NSLayoutManager, width: CGFloat, scale: CGFloat) -> CGImage? {
            let height = ceil(bottom - top)
            let pixelsWide = Int((width * scale).rounded(.up)), pixelsHigh = Int((height * scale).rounded(.up))
            guard pixelsWide > 0, pixelsHigh > 0,
                  let context = CGContext(data: nil, width: pixelsWide, height: pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            // TextKit draws top-down: flip, then scale points to pixels.
            context.translateBy(x: 0, y: CGFloat(pixelsHigh))
            context.scaleBy(x: scale, y: -scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            manager.drawGlyphs(forGlyphRange: glyphs, at: CGPoint(x: 0, y: -top))
            NSGraphicsContext.restoreGraphicsState()
            return context.makeImage()
        }

        /// The script's Markdown as styled text: bold and italic change the font, code is monospaced.
        private static func styled(_ markdown: String, font: NSFont, paragraph: NSParagraphStyle) -> NSAttributedString {
            let result = NSMutableAttributedString()
            let source = MarkdownText.attributed(markdown)
            for run in source.runs {
                var runFont = font
                let intent = run.inlinePresentationIntent ?? []
                if intent.contains(.code) {
                    runFont = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .medium)
                } else {
                    var traits: NSFontTraitMask = []
                    if intent.contains(.stronglyEmphasized) { traits.insert(.boldFontMask) }
                    if intent.contains(.emphasized) { traits.insert(.italicFontMask) }
                    if !traits.isEmpty { runFont = NSFontManager.shared.convert(font, toHaveTrait: traits) }
                }
                result.append(NSAttributedString(string: String(source[run.range].characters), attributes: [
                    .font: runFont,
                    .foregroundColor: NSColor.white,
                    .paragraphStyle: paragraph,
                ]))
            }
            return result
        }

        // MARK: Scrolling

        private func startAnimation() {
            guard builtLayout != nil, speed > 0 else { return }
            let remaining = maxOffset - offset
            guard remaining > 1 else {
                finish()
                return
            }

            animationID += 1
            scrollLayer.removeAllAnimations()
            withoutActions { scrollLayer.transform = CATransform3DMakeTranslation(0, maxOffset, 0) }

            let animation = CABasicAnimation(keyPath: "transform.translation.y")
            animation.fromValue = offset
            animation.toValue = maxOffset
            animation.duration = remaining / speed
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            animation.delegate = self
            animation.setValue(animationID, forKey: "id")
            scrollLayer.add(animation, forKey: "scroll")
        }

        private func restartAnimationIfNeeded() {
            stopAnimation()
            applyStaticOffset()
            if playing { startAnimation() }
        }

        /// Reads where the animation currently is.
        private func captureOffset() {
            if scrollLayer.animation(forKey: "scroll") != nil, let presentation = scrollLayer.presentation() {
                offset = min(max(presentation.transform.m42, 0), maxOffset)
            }
        }

        private func pause() {
            captureOffset()
            stopAnimation()
            playing = false
            applyStaticOffset()
            onOffsetChange?(offset)
        }

        private func stopAnimation() {
            animationID += 1 // invalidates the running animation's completion callback
            scrollLayer.removeAllAnimations()
        }

        private func applyStaticOffset() {
            withoutActions { scrollLayer.transform = CATransform3DMakeTranslation(0, offset, 0) }
        }

        private func finish() {
            offset = maxOffset
            playing = false
            applyStaticOffset()
            onOffsetChange?(offset)
            DispatchQueue.main.async { [weak self] in self?.onFinished?() }
        }

        func animationDidStop(_ animation: CAAnimation, finished: Bool) {
            MainActor.assumeIsolated {
                guard finished, animation.value(forKey: "id") as? Int == animationID else { return }
                finish()
            }
        }

        private func withoutActions(_ body: () -> Void) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            body()
            CATransaction.commit()
        }
    }
}
