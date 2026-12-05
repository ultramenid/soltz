//
//  LineFragmentView.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 8/14/23.
//

import AppKit

/// Displays a line fragment.
open class LineFragmentView: NSView {
    public weak var lineFragment: LineFragment?
    public weak var renderer: LineFragmentRenderer?
#if DEBUG_LINE_INVALIDATION
    private var backgroundAnimation: CABasicAnimation?
#endif

    open override var isFlipped: Bool {
        true
    }

    open override var isOpaque: Bool {
        false
    }

    open override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Soltz: its frame is the layout manager's alone. With the constraints its autoresizing mask is made into,
        // each line placed in a scroll changed the engine SwiftUI hosts the editor in, and SwiftUI measured the whole
        // editor again, every line's view with it: a quarter of each step of a scroll.
        translatesAutoresizingMaskIntoConstraints = false
        // Soltz: a layer of its own, drawn again only when the line says so. With the one its layer-backed text view
        // gave it, every line on screen was drawn again for each step of a scroll, though only those scrolled in changed.
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required public init?(coder: NSCoder) {
        super.init(coder: coder)
    }

#if DEBUG_LINE_INVALIDATION
    /// Setup background animation from random color to clear when this fragment is invalidated.
    private func setupBackgroundAnimation() {
        self.wantsLayer = true

        let randomColor = NSColor(
            red: CGFloat.random(in: 0...1),
            green: CGFloat.random(in: 0...1),
            blue: CGFloat.random(in: 0...1),
            alpha: 0.3
        )

        self.layer?.backgroundColor = randomColor.cgColor

        let animation = CABasicAnimation(keyPath: "backgroundColor")
        animation.fromValue = randomColor.cgColor
        animation.toValue = NSColor.clear.cgColor
        animation.duration = 1.0
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        self.layer?.add(animation, forKey: "backgroundColorAnimation")

        DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) {
            self.layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
#endif

    open override func prepareForReuse() {
        super.prepareForReuse()
        lineFragment = nil

#if DEBUG_LINE_INVALIDATION
        setupBackgroundAnimation()
#endif
    }

    /// Set a new line fragment for this view, updating view size.
    /// - Parameter newFragment: The new fragment to use.
    open func setLineFragment(_ newFragment: LineFragment, fragmentRange: NSRange, renderer: LineFragmentRenderer) {
        self.lineFragment = newFragment
        self.renderer = renderer
        self.frame.size = CGSize(width: newFragment.width, height: newFragment.scaledHeight)
        stale = true
    }

    // MARK: - Soltz: drawn once, kept

    /// Its picture no longer shows its line: drawn again at the next display. AppKit asks a line's layer to display
    /// for reasons of its own as well (in a scroll, every line on screen, every step, though none changed): those keep
    /// the picture it has.
    private var stale = true

    override open var wantsUpdateLayer: Bool { true }

    override open func setNeedsDisplay(_ invalidRect: NSRect) {
        stale = true
        super.setNeedsDisplay(invalidRect)
    }

    override open var needsDisplay: Bool {
        didSet { if needsDisplay { stale = true } }
    }

    override open func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override open func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The line drawn into a picture of the layer's size, as `draw(_:)` would draw it into the layer.
    override open func updateLayer() {
        guard stale, let layer else { return }
        stale = false
        let scale = window?.backingScaleFactor ?? layer.contentsScale
        let width = Int((bounds.width * scale).rounded(.up)), height = Int((bounds.height * scale).rounded(.up))
        guard let lineFragment, let renderer, width > 0, height > 0,
              let space = window?.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            layer.contents = nil
            return
        }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: bounds.height) // flipped, as the view is
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            renderer.draw(lineFragment: lineFragment, in: context, yPos: 0.0)
        }
        NSGraphicsContext.restoreGraphicsState()
        layer.contentsScale = scale
        layer.contents = context.makeImage()
    }

    /// Draws the line fragment in the graphics context.
    open override func draw(_ dirtyRect: NSRect) {
        guard let lineFragment, let context = NSGraphicsContext.current?.cgContext else {
            return
        }

        renderer?.draw(lineFragment: lineFragment, in: context, yPos: 0.0)
    }
}
