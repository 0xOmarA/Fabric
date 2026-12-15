public import AppKit

/// The common background, leading accents, and keyboard focus outline of a transcript row.
open class TranscriptRowChrome: NSTableRowView {
    /// Most rows are never search hits or thread roots. Keep an ordering anchor for those
    /// decorations without attaching four hidden views to every message that scrolls by.
    private weak var ink: NSView?
    private var jump: (tint: NSView, bar: MessageRowMark)?
    /// The hover and selection fill where it is not the row's bounds (`highlightFrame`).
    private var highlightFill: NSView?
    /// The hover and selection fill's frame when it is not the row's bounds: a thread's root in its card reaches up
    /// over the card's top band and stops above its replies divider, as Slack's root row does.
    package var highlightFrame: CGRect? {
        didSet {
            guard highlightFrame != oldValue else { return }
            if let highlightFrame {
                if highlightFill == nil { highlightFill = addFill(below: jump?.tint ?? ink) }
                highlightFill?.frame = highlightFrame
                clipsToBounds = false
            } else {
                highlightFill?.isHidden = true
            }
            needsDisplay = true
        }
    }
    /// The open thread's leading stripe.
    private var threadBar: MessageRowMark?
    /// The inset keyboard focus outline, the only mark of a keyboard selection, as in Slack.
    private let focusRing = MessageRowMark(.focus)

    /// The open thread's stripe token for render and layout inspection.
    package static let threadRootBarIdentifier = NSUserInterfaceItemIdentifier("fabric.part.thread-root-bar")

    /// Installs the chrome after the message's other parts have been attached.
    package func installChrome(below ink: NSView) {
        self.ink = ink
        addSubview(focusRing)
    }

    private func addFill(below anchor: NSView?) -> NSView {
        let fill = NSView()
        fill.wantsLayer = true
        fill.isHidden = true
        addSubview(fill, positioned: .below, relativeTo: anchor)
        return fill
    }

    /// The focus outline, selection stripe and background are computed by the component.
    public override func drawSelection(in dirtyRect: NSRect) {}

    /// The applied search-result tint.
    package var jumpTintColour: CGColor? { showsJumpBar ? jump?.tint.layer?.backgroundColor : nil }

    /// Whether the leading stripe of the search result is visible.
    package var showsJumpBar: Bool {
        guard let bar = jump?.bar else { return false }
        return !bar.isHidden && bar.alphaValue > 0
    }

    /// The applied open-thread stripe.
    package var threadRootBar: (colour: CGColor, frame: CGRect)? {
        guard let threadBar, !threadBar.isHidden, let colour = threadBar.layer?.backgroundColor else { return nil }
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
        (layer?.backgroundColor?.alpha ?? 0) > 0 || highlightFill?.isHidden == false || !focusRing.isHidden
    }

    /// Positions the adornments within the row's current bounds.
    package func layoutChrome() {
        if let jump, !jump.bar.isHidden {
            jump.tint.frame = bounds
            jump.bar.frame = jump.bar.frame(in: bounds, direction: userInterfaceLayoutDirection)
        }
        if let threadBar, !threadBar.isHidden {
            threadBar.frame = threadBar.frame(in: bounds, direction: userInterfaceLayoutDirection)
        }
        if !focusRing.isHidden {
            focusRing.frame = focusRing.frame(in: bounds, direction: userInterfaceLayoutDirection)
        }
    }

    /// Shows the active search result's two parts under its content.
    package func showJumpChrome(
        _ shown: Bool, tint: @autoclosure () -> NSColor, bar: @autoclosure () -> NSColor, fadeOut: CABasicAnimation? = nil
    ) {
        if shown, jump == nil {
            let mark = MessageRowMark(.navigation)
            addSubview(mark, positioned: .below, relativeTo: focusRing)
            jump = (addFill(below: ink), mark)
        }
        guard let jump, shown || !jump.bar.isHidden else { return }
        if shown {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                jump.tint.layer?.backgroundColor = tint().cgColor
                jump.bar.paint(bar())
            }
        }
        let fadeOut = showsJumpBar && !shown ? fadeOut : nil
        for view in [jump.tint, jump.bar] {
            view.layer?.removeAnimation(forKey: "jumpFade")
            view.isHidden = !shown && fadeOut == nil
            view.alphaValue = shown ? 1 : 0
            if let fadeOut { view.layer?.add(fadeOut, forKey: "jumpFade") }
        }
        layoutChrome()
    }

    /// Shows the active thread's stripe in its designated colour.
    package func showThreadChrome(_ shown: Bool, ink: @autoclosure () -> NSColor) {
        guard shown else {
            threadBar?.isHidden = true
            return
        }
        if threadBar == nil {
            let mark = MessageRowMark(.navigation, identifier: Self.threadRootBarIdentifier)
            addSubview(mark, positioned: .below, relativeTo: jump?.bar ?? focusRing)
            threadBar = mark
        }
        guard let threadBar else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance { threadBar.paint(ink()) }
        threadBar.isHidden = false
        threadBar.frame = threadBar.frame(in: bounds, direction: userInterfaceLayoutDirection)
    }

    /// Uses a readable row tint and the focus outline for keyboard selection.
    package func showSelectionChrome(
        focused: Bool, highlighted: Bool, fill: @autoclosure () -> NSColor, focus: @autoclosure () -> NSColor
    ) {
        let own = highlightFrame == nil
        if !highlighted || !own { layer?.backgroundColor = NSColor.clear.cgColor }
        highlightFill?.isHidden = !highlighted || own
        if highlighted || focused {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                if highlighted {
                    if own { layer?.backgroundColor = fill().cgColor } else { highlightFill?.layer?.backgroundColor = fill().cgColor }
                }
                if focused { focusRing.paint(focus()) }
            }
        }
        layer?.borderWidth = 0
        focusRing.isHidden = !focused
        if focused, focusRing.frame != focusRing.frame(in: bounds, direction: userInterfaceLayoutDirection) {
            layoutChrome()
        }
    }

    /// A reused row starts with neither a flash nor a thread marker.
    package func clearExtraChrome() {
        if let jump {
            jump.tint.isHidden = true
            jump.bar.isHidden = true
            jump.tint.layer?.removeAnimation(forKey: "jumpFade")
            jump.bar.layer?.removeAnimation(forKey: "jumpFade")
        }
        threadBar?.isHidden = true
    }
}
