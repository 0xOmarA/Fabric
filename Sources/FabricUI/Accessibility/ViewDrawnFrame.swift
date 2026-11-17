package import AppKit

/// The screen frame of something a view draws, read when an assistive application asks for it: the view converts its
/// own rectangle (flipped or not, scrolled or not) to its window and the window to the screen. An element that
/// stored a frame when its parent's children were read kept that place after the view moved (a later message pushing a
/// link up, a scroll), and one stored in a flipped parent's space was read from the parent's bottom; a client's click
/// or VoiceOver's outline at that frame met something else.
///
/// ```swift
/// override func accessibilityFrame() -> NSRect {
///     MainActor.assumeIsolated { ViewDrawnFrame.onScreen(rect, of: view) }
/// }
/// ```
@MainActor
package enum ViewDrawnFrame {
    /// Where `rect` of `view` (in the view's own coordinates) is on the screen now; zero when the view is gone or in no
    /// window.
    package static func onScreen(_ rect: NSRect, of view: NSView?) -> NSRect {
        guard let view, let window = FormKit.window(of: view) else {
            return .zero
        }
        return window.convertToScreen(view.convert(rect, to: nil))
    }
}

/// A picture a row draws, as an accessibility element: role image, named by its description, framed where the view
/// draws it now (`ViewDrawnFrame`). `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass;
/// assistive applications call it on the main thread.
package nonisolated final class DrawnImageElement: NSAccessibilityElement {
    /// The view that draws the picture over its whole bounds.
    private weak var view: NSView?

    /// The picture `view` draws, described by `label`.
    package init(label: String, view: NSView) {
        self.view = view
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(label)
    }

    /// Where the view draws the picture now.
    override package func accessibilityFrame() -> NSRect {
        let view = view
        return MainActor.assumeIsolated {
            ViewDrawnFrame.onScreen(view?.bounds ?? .zero, of: view)
        }
    }

    /// Enabled: an element of the app's own (no view) answers false by default, which VoiceOver reads as "dimmed".
    override package func isAccessibilityEnabled() -> Bool {
        true
    }
}

/// A part of a row that a view draws and Accessibility shows as one group (a failed message's line), framed where the
/// view draws it now (`ViewDrawnFrame`). A frame handed over in a flipped parent's space was read from the parent's
/// bottom: the line's frame lay over the message's words, so VoiceOver outlined the wrong place and a click at the line
/// met the text instead of Try Again.
package nonisolated final class DrawnGroupElement: NSAccessibilityElement {
    /// The view that draws the part.
    private weak var view: NSView?
    /// Where the view draws the part now, in its own coordinates, read from the view.
    private let rect: @MainActor (NSView) -> NSRect

    /// The part of `view` at `rect`, read from the view when asked.
    package init(view: NSView, rect: @escaping @MainActor (NSView) -> NSRect) {
        self.view = view
        self.rect = rect
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Where the view draws the part now.
    override package func accessibilityFrame() -> NSRect {
        let view = view
        let rect = rect
        return MainActor.assumeIsolated {
            ViewDrawnFrame.onScreen(view.map(rect) ?? .zero, of: view)
        }
    }
}
