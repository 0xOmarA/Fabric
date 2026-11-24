package import AppKit

/// The rule under the Home list's header (C32), Slack's line under its workspace name (owner-02: a 1 pt line 57 pt
/// below the pane's top, 7 pt under a 50 pt header, inset 8 pt from both sides of the pane, about white 18% in dark;
/// sidebar/041 and 047: about white 13% in light, with 12 pt clear before the next row): a band under the header that
/// draws one 1 pt `listRule` line 7 pt from its top, inset `listRowInset` from both sides, and leaves 12 pt under it
/// before the list starts. The list scrolls below it, so the line stays under the header.
package final class ListHeaderRule: NSView {
    /// The band's height: 7 pt above the line, the line, 12 pt under it.
    package static let band: CGFloat = lineTop + 1 + 12
    /// The line's distance from the band's top.
    package static let lineTop: CGFloat = 7

    /// The lead and trail inset for the divider.
    private let inset: CGFloat
    /// The ink resolved against the current sidebar appearance.
    private let ink: (NSAppearance) -> NSColor

    /// A band with the one-point line and its live appearance.
    package init(inset: CGFloat, ink: @escaping (NSAppearance) -> NSColor) {
        self.inset = inset
        self.ink = ink
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Framed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// Clicks reach the list below.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The line's frame in the band (tests read it back).
    package var lineFrame: NSRect {
        return NSRect(x: inset, y: Self.lineTop, width: max(bounds.width - 2 * inset, 0), height: 1)
    }

    /// The line's colour in the current appearance (tests read it back).
    package var lineColour: NSColor {
        ink(effectiveAppearance)
    }

    /// The line.
    package override func draw(_ dirtyRect: NSRect) {
        lineColour.setFill()
        lineFrame.fill(using: .sourceOver)
    }

    /// Redraws in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// An image view that takes no clicks, so they reach the view below it (the space menu's chevron over its button).
package final class ClickThroughImageView: NSImageView {
    /// Never the view hit.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// The list pane's root view: it tells the list when it is about to move into a window, so the list follows that
/// window's key state.
package final class ListPaneView: NSView {
    /// Told with the new window, if any.
    package var onWindow: (NSWindow?) -> Void = { _ in }

    /// Reports the window the view moves into.
    package override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        onWindow(newWindow)
    }
}
