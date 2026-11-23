public import AppKit

/// Covers a conversation's incoming controls during the brief presentation of its previous frame.
open class ConversationTransitionCover: NSImageView {
    /// The covered pane is restored to its earlier accessibility visibility.
    private weak var pane: NSView?
    /// The host that owns the current key target.
    private weak var hostWindow: NSWindow?
    /// The earlier key target may still belong to the pane when the cover lifts.
    private weak var previousFocus: NSView?
    /// A focus request made for the incoming controls under the cover.
    private weak var deferredFocus: NSView?
    /// The focus to leave in place if the person moved elsewhere after making the request.
    private weak var focusWhenDeferred: NSResponder?
    /// The pane's accessibility visibility before the cover.
    private var wasHiddenFromAccessibility = false

    /// The card's backing covers any transparency in the outgoing picture.
    private let backing: NSColor

    /// A picture of the preceding conversation, with no semantic content of its own.
    package init(frame: CGRect, backing: NSColor = .windowBackgroundColor) {
        self.backing = backing.withAlphaComponent(1)
        super.init(frame: frame)
        imageScaling = .scaleAxesIndependently
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
        cell?.setAccessibilityElement(false)
    }

    /// Covers are assembled from a conversation's last frame.
    public required init?(coder: NSCoder) { nil }

    /// The picture and its backing cover the entire incoming conversation.
    override public var isOpaque: Bool { true }

    /// The outgoing picture's transparent pixels must not show the new title underneath.
    override public func draw(_ dirtyRect: NSRect) {
        backing.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }

    /// Takes pointer, text and accessibility actions away from the hidden controls.
    package func cover(_ pane: NSView, in window: NSWindow?) {
        self.pane = pane
        hostWindow = window
        wasHiddenFromAccessibility = pane.isAccessibilityHidden()
        pane.addSubview(self, positioned: .above, relativeTo: nil)
        if let focused = window?.firstResponder as? NSView, focused.isDescendant(of: pane) {
            previousFocus = focused
            window?.makeFirstResponder(self)
        }
        pane.setAccessibilityHidden(true)
    }

    /// Records requests for the hidden transcript while allowing focus elsewhere in the window.
    package func deferFocus(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView, view !== self, let pane, view.isDescendant(of: pane) else {
            return false
        }
        deferredFocus = view
        focusWhenDeferred = hostWindow?.firstResponder
        return true
    }

    /// Whether `view` asked for the keyboard under the picture and takes it when the picture lifts.
    package func defers(_ view: NSView) -> Bool {
        deferredFocus === view
    }

    /// Lets the incoming conversation receive actions once its real chrome and rows are visible.
    package func lift() {
        pane?.setAccessibilityHidden(wasHiddenFromAccessibility)
        if let hostWindow {
            let coveringFocus = hostWindow.firstResponder === self
            let pending = hostWindow.firstResponder === focusWhenDeferred ? deferredFocus : nil
            let candidates = [pending, coveringFocus ? previousFocus : nil]
            let returnTo = candidates.compactMap { $0 }.first {
                guard let pane else { return false }
                return $0.isDescendant(of: pane) && !$0.isHiddenOrHasHiddenAncestor
            }
            if coveringFocus || returnTo != nil { hostWindow.makeFirstResponder(returnTo) }
        }
        removeFromSuperview()
    }

    /// A covered focus stays away from the new composer or a message action.
    override public var acceptsFirstResponder: Bool { true }

    /// A click that started while the previous picture was visible stops here.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHiddenOrHasHiddenAncestor, frame.contains(point) else { return nil }
        return self
    }

    /// Pointer clicks in the old frame do not reach the new pane.
    override public func mouseDown(with event: NSEvent) {}

    /// Context actions in the old frame do not reach the new pane.
    override public func rightMouseDown(with event: NSEvent) {}

    /// A wheel motion over the picture does not scroll the newly selected conversation.
    override public func scrollWheel(with event: NSEvent) {}

    /// Direct typing while a former focus is covered does not reach either conversation.
    override public func keyDown(with event: NSEvent) {}
}
