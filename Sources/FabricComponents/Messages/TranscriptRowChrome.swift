public import AppKit

/// The common background, leading accents, and keyboard focus outline of a transcript row.
open class TranscriptRowChrome: NSTableRowView {
    /// The active search result's background.
    private let jumpTint = NSView()
    /// The hover and selection fill where it is not the row's bounds (`highlightFrame`).
    private let highlightFill = NSView()
    /// The hover and selection fill's frame when it is not the row's bounds: a thread's root in its card reaches up
    /// over the card's top band and stops above its replies divider, as Slack's root row does.
    package var highlightFrame: CGRect? {
        didSet {
            guard highlightFrame != oldValue else { return }
            highlightFill.frame = highlightFrame ?? .zero
            if highlightFrame != nil { clipsToBounds = false }
            needsDisplay = true
        }
    }
    /// The active search result's leading stripe.
    private let jumpBar = MessageRowMark(.navigation)
    /// The open thread's leading stripe.
    private let threadBar = MessageRowMark(.navigation, identifier: TranscriptRowChrome.threadRootBarIdentifier)
    /// The inset keyboard focus outline, the only mark of a keyboard selection, as in Slack.
    private let focusRing = MessageRowMark(.focus)

    /// The open thread's stripe token for render and layout inspection.
    package static let threadRootBarIdentifier = NSUserInterfaceItemIdentifier("fabric.part.thread-root-bar")

    /// Installs the chrome after the message's other parts have been attached.
    package func installChrome(below ink: NSView) {
        jumpTint.wantsLayer = true
        jumpTint.isHidden = true
        addSubview(jumpTint, positioned: .below, relativeTo: ink)
        highlightFill.wantsLayer = true
        highlightFill.isHidden = true
        addSubview(highlightFill, positioned: .below, relativeTo: jumpTint)
        addSubview(threadBar)
        addSubview(jumpBar)
        addSubview(focusRing)
    }

    /// The focus outline, selection stripe and background are computed by the component.
    public override func drawSelection(in dirtyRect: NSRect) {}

    /// The applied search-result tint.
    package var jumpTintColour: CGColor? { showsJumpBar ? jumpTint.layer?.backgroundColor : nil }

    /// Whether the leading stripe of the search result is visible.
    package var showsJumpBar: Bool { !jumpBar.isHidden && jumpBar.alphaValue > 0 }

    /// The applied open-thread stripe.
    package var threadRootBar: (colour: CGColor, frame: CGRect)? {
        guard !threadBar.isHidden, let colour = threadBar.layer?.backgroundColor else { return nil }
        return (colour, threadBar.frame)
    }

    /// The applied keyboard selection geometry and appearance.
    package var selectionLook: (ring: CGRect, ringColour: CGColor?, ringWidth: CGFloat, ringRadius: CGFloat)? {
        updateLayer()
        guard !focusRing.isHidden else { return nil }
        return (focusRing.frame, focusRing.layer?.borderColor, focusRing.layer?.borderWidth ?? 0, focusRing.layer?.cornerRadius ?? 0)
    }

    /// Whether the row presently has a hover or selection treatment.
    package var showsSelectionChrome: Bool {
        (layer?.backgroundColor?.alpha ?? 0) > 0 || !highlightFill.isHidden || !focusRing.isHidden
    }

    /// Positions the adornments within the row's current bounds.
    package func layoutChrome() {
        jumpTint.frame = bounds
        jumpBar.frame = jumpBar.frame(in: bounds, direction: userInterfaceLayoutDirection)
        threadBar.frame = jumpBar.frame
        focusRing.frame = focusRing.frame(in: bounds, direction: userInterfaceLayoutDirection)
    }

    /// Shows the active search result's two parts under its content.
    package func showJumpChrome(_ shown: Bool, tint: NSColor, bar: NSColor, fadeOut: CABasicAnimation? = nil) {
        if shown {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                jumpTint.layer?.backgroundColor = tint.cgColor
                jumpBar.paint(bar)
            }
        }
        let fadeOut = showsJumpBar && !shown ? fadeOut : nil
        for view in [jumpTint, jumpBar] {
            view.layer?.removeAnimation(forKey: "jumpFade")
            view.isHidden = !shown && fadeOut == nil
            view.alphaValue = shown ? 1 : 0
            if let fadeOut { view.layer?.add(fadeOut, forKey: "jumpFade") }
        }
        layoutChrome()
    }

    /// Shows the active thread's stripe in its designated colour.
    package func showThreadChrome(_ shown: Bool, ink: NSColor) {
        effectiveAppearance.performAsCurrentDrawingAppearance { threadBar.paint(ink) }
        threadBar.isHidden = !shown
        threadBar.frame = threadBar.frame(in: bounds, direction: userInterfaceLayoutDirection)
    }

    /// Uses a readable row tint and the focus outline for keyboard selection.
    package func showSelectionChrome(focused: Bool, highlighted: Bool, fill: NSColor, focus: NSColor) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let own = highlightFrame == nil
            layer?.backgroundColor = highlighted && own ? fill.cgColor : NSColor.clear.cgColor
            highlightFill.layer?.backgroundColor = fill.cgColor
            highlightFill.isHidden = !highlighted || own
            focusRing.paint(focus)
        }
        layer?.borderWidth = 0
        focusRing.isHidden = !focused
        if focused, focusRing.frame != focusRing.frame(in: bounds, direction: userInterfaceLayoutDirection) {
            layoutChrome()
        }
    }

    /// A reused row starts with neither a flash nor a thread marker.
    package func clearExtraChrome() {
        jumpTint.isHidden = true
        jumpBar.isHidden = true
        jumpTint.layer?.removeAnimation(forKey: "jumpFade")
        jumpBar.layer?.removeAnimation(forKey: "jumpFade")
        threadBar.isHidden = true
    }
}
