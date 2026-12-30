package import FabricCore
package import AppKit
internal import FabricComponents
package import FabricRichText

/// The interactive preview of a person or room in a transcript. Only one preview can follow the pointer.
@MainActor
package final class TimelineHoverPreview {
    /// The app's hover card.
    package static let shared = TimelineHoverPreview()

    package struct Request: Equatable {
        package let target: MentionTarget
        package let timeline: TimelineKey
        let anchor: CGRect
        let leading: Bool
        fileprivate let point: CGPoint?
        fileprivate let id: UInt64
    }

    /// The window supplies the display data and actions for the target.
    package var reveal: (@MainActor (Request, NSView) -> Void)?
    private var request: Request?
    private var overAnchor = false
    /// Runs `action` after `delay` seconds; tests replace it.
    package var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void = HoverDelay.schedule
    /// The target the pointer rests on, waiting or shown.
    package private(set) weak var owner: NSView?
    /// The card, while shown.
    package private(set) var popover: CardPopover?
    /// What the shown card needs kept alive, such as its photo's read.
    private var kept: AnyObject?
    /// Counts rests and leaves, so a later one makes an earlier wait do nothing.
    private var turn: UInt64 = 0
    /// Whether the pointer is on the card.
    private var insideCard = false
    /// Hears the pointer come onto the card and leave it.
    private var watch: CardWatch?
    /// Closes the card on a click elsewhere, a key or a scroll.
    private var monitor: Any?

    /// The time the pointer has to cross between the picture and the card.
    static let grace: TimeInterval = 0.15

    /// A hover card that shows nothing.
    init() {}

    /// Whether the card shows now.
    package var isShown: Bool {
        popover != nil
    }

    /// A small adjustment can keep the original delay. Travelling across a
    /// name or picture is still movement, even within a single hit target.
    package func rest(on view: NSView, target: MentionTarget, in timeline: TimelineKey, anchor: CGRect, alignLeading: Bool, at point: CGPoint? = nil) {
        guard EmojiPickerController.showing(in: FormKit.window(of: view)) == nil else { return }
        // The photo and name in one message lead to the same card. Keep its
        // original position while crossing the gap so the buttons don't move.
        let senderHost = (view as? SenderTargetView)?.senderHost
        let sameSender = popover != nil && senderHost != nil && senderHost === (owner as? SenderTargetView)?.senderHost
        if let request, request.target == target, request.timeline == timeline,
            sameSender || (owner === view && request.anchor == anchor) {
            if popover == nil, let start = request.point, let point, hypot(start.x - point.x, start.y - point.y) > 5 {
                turn &+= 1
            } else {
                if !overAnchor || owner !== view {
                    owner = view
                    overAnchor = true
                    turn &+= 1
                }
                return
            }
        } else {
            close()
        }
        owner = view
        overAnchor = true
        let pending = Request(target: target, timeline: timeline, anchor: anchor, leading: alignLeading, point: point, id: turn)
        request = pending
        listen()
        schedule(MotionToken.previewDelay.seconds) { [weak self, weak view] in
            guard let self, let view, self.wants(pending, over: view), self.popover == nil else { return }
            self.reveal?(pending, view)
        }
    }

    /// Leaving before the read answers cancels it. A visible card gives the pointer time to cross the gap.
    package func leave(_ view: NSView) {
        guard owner === view, overAnchor else { return }
        overAnchor = false
        if popover == nil {
            close()
        } else {
            leaveSoon()
        }
    }

    package func wants(_ request: Request, over view: NSView) -> Bool {
        owner === view && self.request == request && overAnchor
    }

    /// A reused or detached view can no longer anchor its preview.
    package func discard(_ view: NSView) {
        if owner === view { close() }
    }

    package func show(_ card: NSViewController, for request: Request, over view: NSView, keeping kept: AnyObject? = nil) {
        guard wants(request, over: view), popover == nil, FormKit.window(of: view) != nil, !view.isHiddenOrHasHiddenAncestor else { return }
        // Keep the panel off adjacent mentions. Its shadow belongs outside its hit area.
        let popover = CardPopover(content: card, usesWindowShadow: true)
        self.popover = popover
        self.kept = kept
        popover.onClose = { [weak self, weak popover] in
            guard let self, let popover, self.popover === popover else { return }
            self.reset()
        }
        popover.show(relativeTo: request.anchor, of: view, placement: .above(alignLeading: request.leading), takesKeyboard: false)
        let watch = CardWatch { [weak self] inside in
            guard let self else { return }
            self.insideCard = inside
            if inside {
                self.turn &+= 1
            } else {
                self.leaveSoon()
            }
        }
        let frame = popover.frame
        let area = NSTrackingArea(
            rect: frame.bounds.insetBy(dx: frame.padding, dy: frame.padding),
            options: [.mouseEnteredAndExited, .activeAlways], owner: watch, userInfo: nil)
        frame.addTrackingArea(area)
        watch.area = area
        watch.view = frame
        self.watch = watch
    }

    /// An action can take the keyboard without a mouse or key event reaching
    /// the application monitor, for instance React through Voice Control.
    func pause(in window: NSWindow) {
        guard let owner, FormKit.window(of: owner) === window else { return }
        close()
        (owner as? SenderTargetView)?.pointerIsAt(nil)
        (owner as? MessageTextView)?.pointerIsAt(nil)
    }

    /// Closes the card, shown or waiting.
    package func close() {
        turn &+= 1
        let shown = popover
        reset()
        shown?.close()
    }

    /// Closes the card after the grace time, unless the pointer came back to the picture or onto the card.
    private func leaveSoon() {
        turn &+= 1
        let number = turn
        schedule(Self.grace) { [weak self] in
            guard let self, self.turn == number, !self.overAnchor, !self.insideCard else { return }
            self.close()
        }
    }

    /// Closes the card on a click outside it, a key or a scroll.
    private func listen() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { event in
            MainActor.assumeIsolated {
                let card = TimelineHoverPreview.shared
                if event.window == nil || event.window !== card.popover?.panel {
                    card.close()
                }
            }
            return event
        }
    }

    /// Forgets the card and the picture.
    private func reset() {
        popover = nil
        owner = nil
        request = nil
        overAnchor = false
        kept = nil
        insideCard = false
        watch?.remove()
        watch = nil
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}

/// Hears the pointer come onto the hover card and leave it.
@MainActor
final class CardWatch: NSResponder {
    /// Called with true as the pointer comes onto the card, false as it leaves.
    let changed: @MainActor (Bool) -> Void
    /// The tracking area it owns.
    weak var area: NSTrackingArea?
    weak var view: NSView?

    /// A watch calling `changed`.
    init(_ changed: @escaping @MainActor (Bool) -> Void) {
        self.changed = changed
        super.init()
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The pointer came onto the card.
    override func mouseEntered(with event: NSEvent) {
        changed(true)
    }

    /// The pointer left the card.
    override func mouseExited(with event: NSEvent) {
        changed(false)
    }

    /// Takes the area off its view.
    func remove() {
        if let area, let view {
            view.removeTrackingArea(area)
        }
    }
}
