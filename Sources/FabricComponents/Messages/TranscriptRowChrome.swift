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
    /// The keyboard selection's leading stripe.
    private let selectionBar = MessageRowMark(.selection)
    /// The inset keyboard focus outline.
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
        addSubview(selectionBar)
        addSubview(focusRing)
    }

    /// The focus outline, selection stripe and background are computed by the component.
    public override func drawSelection(in dirtyRect: NSRect) {}

    /// The applied search-result tint.
    package var jumpTintColour: CGColor? { jumpTint.isHidden ? nil : jumpTint.layer?.backgroundColor }

    /// Whether the leading stripe of the search result is visible.
    package var showsJumpBar: Bool { !jumpBar.isHidden }

    /// The applied open-thread stripe.
    package var threadRootBar: (colour: CGColor, frame: CGRect)? {
        guard !threadBar.isHidden, let colour = threadBar.layer?.backgroundColor else { return nil }
        return (colour, threadBar.frame)
    }

    /// The applied keyboard selection geometry and appearance.
    package var selectionLook: (bar: CGRect, barColour: CGColor?, ring: CGRect, ringColour: CGColor?, ringRadius: CGFloat)? {
        updateLayer()
        guard !selectionBar.isHidden, !focusRing.isHidden else { return nil }
        return (selectionBar.frame, selectionBar.layer?.backgroundColor, focusRing.frame, focusRing.layer?.borderColor, focusRing.layer?.cornerRadius ?? 0)
    }

    /// Whether the row presently has a hover or selection treatment.
    package var showsSelectionChrome: Bool {
        (layer?.backgroundColor?.alpha ?? 0) > 0 || !highlightFill.isHidden || !focusRing.isHidden || !selectionBar.isHidden
    }

    /// Positions the adornments within the row's current bounds.
    package func layoutChrome() {
        jumpTint.frame = bounds
        jumpBar.frame = jumpBar.frame(in: bounds, direction: userInterfaceLayoutDirection)
        threadBar.frame = jumpBar.frame
        selectionBar.frame = selectionBar.frame(in: bounds, direction: userInterfaceLayoutDirection)
        focusRing.frame = focusRing.frame(in: bounds, direction: userInterfaceLayoutDirection)
    }

    /// Shows the active search result's two parts under its content.
    package func showJumpChrome(_ shown: Bool, tint: NSColor, bar: NSColor) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            jumpTint.layer?.backgroundColor = shown ? tint.cgColor : nil
            jumpBar.paint(bar)
        }
        jumpTint.isHidden = !shown
        jumpBar.isHidden = !shown
        layoutChrome()
    }

    /// Shows the active thread's stripe in its designated colour.
    package func showThreadChrome(_ shown: Bool, ink: NSColor) {
        effectiveAppearance.performAsCurrentDrawingAppearance { threadBar.paint(ink) }
        threadBar.isHidden = !shown
        threadBar.frame = threadBar.frame(in: bounds, direction: userInterfaceLayoutDirection)
    }

    /// Uses a readable row tint and two geometry cues for keyboard selection.
    package func showSelectionChrome(focused: Bool, highlighted: Bool, fill: NSColor, accent: NSColor, focus: NSColor) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let own = highlightFrame == nil
            layer?.backgroundColor = highlighted && own ? fill.cgColor : NSColor.clear.cgColor
            highlightFill.layer?.backgroundColor = fill.cgColor
            highlightFill.isHidden = !highlighted || own
            selectionBar.paint(accent)
            focusRing.paint(focus)
        }
        layer?.borderWidth = 0
        selectionBar.isHidden = !focused
        focusRing.isHidden = !focused
        if focused, focusRing.frame != focusRing.frame(in: bounds, direction: userInterfaceLayoutDirection) {
            layoutChrome()
        }
    }

    /// A reused row starts with neither a flash nor a thread marker.
    package func clearExtraChrome() {
        jumpTint.isHidden = true
        jumpBar.isHidden = true
        threadBar.isHidden = true
    }
}
