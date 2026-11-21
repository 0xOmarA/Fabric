package import AppKit
internal import FabricComponents

/// The pointer and the click of a part a row draws that a click acts on (a reply's context and quote, the replies bar, a
/// picture or a file): the pointing hand where a click would reach the part (`receivesClick(at:)`, so never under the
/// hover bar or a card lying over it), the arrow elsewhere, and the action on the release of a press that began on the
/// part, over the part, so a press dragged off cancels as a button's does (Slack's are buttons). It owns the part's one
/// cursor tracking area; the part hands it its mouse-down and mouse-up.
///
/// ```swift
/// let click = RowClickTarget()
/// click.attach(to: self)                                  // from init
/// click.install(on: self)                                 // from updateTrackingAreas
/// override func mouseDown(with event: NSEvent) { click.press(event, in: self) }
/// override func mouseUp(with event: NSEvent) { click.release(event, in: self, perform: onActivate) }
/// ```
@MainActor
package final class RowClickTarget: NSResponder {
    /// The shape shown, through the system cursor or a test's recorder.
    package let cursor = PointerCursor()
    /// Whether a click acts on the part now; the hand shows only while it does.
    package var acts: () -> Bool = { true }
    /// The part tracked.
    private weak var view: NSView?
    /// The cursor tracking area installed.
    private var area: NSTrackingArea?
    /// Whether a press began on the part and has not been released.
    private var click = ClickRelease()
    /// Whether the target is tracking a press.
    var pressed: Bool { click.pressed }

    /// A target that tracks nothing yet.
    override package init() {
        super.init()
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Makes `view` the part the target decides for, before AppKit first asks it for its tracking areas.
    package func attach(to view: NSView) {
        self.view = view
    }

    /// Installs the cursor area on `view` over its visible bounds, in place of the one installed before.
    package func install(on view: NSView) {
        if let area, let previous = self.view {
            previous.removeTrackingArea(area)
        }
        self.view = view
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        view.addTrackingArea(area)
        self.area = area
    }

    /// The shape for the pointer at `point` (window coordinates): the hand where a click acting on the part reaches it.
    package func shape(at point: CGPoint) -> PointerShape {
        guard let view, acts(), view.receivesClick(at: point) else {
            return .arrow
        }
        return .pointingHand
    }

    /// The pointer came over the part.
    override package func cursorUpdate(with event: NSEvent) {
        cursor.follow(shape(at: event.locationInWindow))
    }

    /// The pointer moved over the part, onto or off a piece something else covers.
    override package func mouseMoved(with event: NSEvent) {
        cursor.follow(shape(at: event.locationInWindow))
    }

    /// The pointer left the part: a hand it set goes back to the arrow.
    override package func mouseExited(with event: NSEvent) {
        cursor.leave()
    }

    /// A press on `view`: remembered, so its release acts.
    package func press(_ event: NSEvent, in view: NSView) {
        click.press(inside: acts())
    }

    /// The release of a press on `view`: `perform` runs when the press began on it and the release is over it.
    package func release(_ event: NSEvent, in view: NSView, perform: () -> Void) {
        let inside = acts() && view.bounds.contains(view.convert(event.locationInWindow, from: nil))
        guard click.release(inside: inside) else {
            return
        }
        perform()
    }
}

/// A clear target over a part the row draws that opens the message's file (a file's card, a picture's or video's name
/// line, DESIGN C42: a click opens Quick Look): it takes the click rather than the row under it, shows the pointing hand
/// where a click reaches it and opens on release. It draws nothing and is no VoiceOver element: the message's press and
/// its Open action already open the file.
package final class RowOpenTargetView: NSView {
    /// What a click does; nil leaves the target inert.
    package var onOpen: (() -> Void)?
    /// The hand and the click on release.
    package let click = RowClickTarget()

    /// A target that opens nothing yet.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
        click.acts = { [weak self] in self?.onOpen != nil }
        click.attach(to: self)
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Tracks the pointer for its shape.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        click.install(on: self)
    }

    /// A press on it.
    package override func mouseDown(with event: NSEvent) {
        click.press(event, in: self)
    }

    /// A release over it after a press on it opens the file.
    package override func mouseUp(with event: NSEvent) {
        click.release(event, in: self) { onOpen?() }
    }
}

/// The full date and time over a message's time, as its tooltip (C40): a clear view over where the time is drawn that
/// carries the tooltip. It takes no click, so a click on the time still goes to the row, unless the row's handler makes
/// times links (the Threads tab's cards, as Slack's): then it shows the pointing hand and a click on it goes to the
/// message, on release.
package final class TimeTipView: NSView {
    /// What a click does, where the time is a link; nil leaves the time to the row.
    package var onClick: (() -> Void)?
    /// The hand and the click on release.
    private let click = RowClickTarget()

    /// Built clear, over the time drawn by the row.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityRole(.link)
        click.acts = { [weak self] in self?.onClick != nil }
        click.attach(to: self)
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// VoiceOver can reach the time where it links to the message.
    package override func isAccessibilityElement() -> Bool {
        !isHidden && onClick != nil
    }

    /// Only a visible time link offers Press.
    package override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformPress) {
            return isAccessibilityElement()
        }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    /// Lists the timestamp's action when AppKit asks for the actions on this link.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's action names")
    nonisolated package override func accessibilityActionNames() -> [NSAccessibility.Action] {
        let names = super.accessibilityActionNames()
        let offersPress = MainActor.assumeIsolated { isAccessibilityElement() }
        return offersPress && !names.contains(.press) ? names + [.press] : names
    }

    /// Handles a client's press on the link.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request")
    nonisolated package override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        if action == .press && MainActor.assumeIsolated({ accessibilityPerformPress() }) {
            return
        }
        super.accessibilityPerformAction(action)
    }

    /// Goes to the message after the assistive client's request has been answered.
    package override func accessibilityPerformPress() -> Bool {
        guard !isHidden, let onClick else {
            return false
        }
        TimelineMessageElement.afterAnswering { onClick() }
        return true
    }

    /// The target of a click only where the time is a link.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        onClick == nil ? nil : super.hitTest(point)
    }

    /// Tracks the pointer for its shape.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        click.install(on: self)
    }

    /// A press on it.
    package override func mouseDown(with event: NSEvent) {
        click.press(event, in: self)
    }

    /// A release over it after a press on it goes to the message.
    package override func mouseUp(with event: NSEvent) {
        click.release(event, in: self) { onClick?() }
    }
}
