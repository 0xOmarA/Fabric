package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricPresentation

/// Slack's member hover card (`p-member_profile_hover_card`) over a message's picture: once the pointer has rested on
/// the picture for the tooltip delay, the app builds the person's card (`reveal`) and it shows beside the picture in a
/// card that takes clicks but never the keyboard. It stays while the pointer is on the picture or the card, and closes
/// when the pointer leaves both, on a click elsewhere, a key or a scroll. At most one shows.
@MainActor
package final class ProfileHoverCard {
    /// The app's hover card.
    package static let shared = ProfileHoverCard()

    /// Builds the card of the person whose picture `view` is, in `timeline`, and shows it (`show`); the app sets it.
    package var reveal: (@MainActor (UserId, TimelineKey, NSView) -> Void)?
    /// Runs `action` after `delay` seconds; tests replace it.
    package var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { action() } }
    }
    /// The picture the pointer rests on, waiting or shown.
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

    /// Slack's gap between the picture and the card.
    static let gap: CGFloat = 8
    /// How far above the picture's top the card's photo starts.
    static let photoRise: CGFloat = 4
    /// The time the pointer has to cross between the picture and the card.
    static let grace: TimeInterval = 0.15

    /// A hover card that shows nothing.
    init() {}

    /// Whether the card shows now.
    package var isShown: Bool {
        popover != nil
    }

    /// The pointer rests on `view`, the picture of `user` in `timeline`: the card shows after the tooltip delay, and one
    /// already shown for it stays.
    package func rest(on view: NSView, person user: UserId, in timeline: TimelineKey) {
        turn &+= 1
        if owner === view, popover != nil {
            return
        }
        if owner !== view {
            close()
            owner = view
            listen()
        }
        let number = turn
        schedule(MotionToken.tooltipDelay.seconds) { [weak self, weak view] in
            guard let self, let view, self.owner === view, self.turn == number, self.popover == nil else { return }
            self.reveal?(user, timeline, view)
        }
    }

    /// The pointer left `view`: its card closes unless the pointer comes back or reaches the card first.
    package func leave(_ view: NSView) {
        guard owner === view else { return }
        leaveSoon()
    }

    /// Shows `card` beside `view`, if the pointer still rests there, keeping `kept` until it closes.
    package func show(_ card: ProfileCardController, beside view: NSView, keeping kept: AnyObject? = nil) {
        guard owner === view, popover == nil, FormKit.window(of: view) != nil, !view.isHiddenOrHasHiddenAncestor else { return }
        let popover = CardPopover(content: card)
        self.popover = popover
        self.kept = kept
        popover.onClose = { [weak self, weak popover] in
            guard let self, let popover, self.popover === popover else { return }
            self.reset()
        }
        let rise = card.photoTop + Self.photoRise
        popover.show(relativeTo: view.bounds, of: view, placement: .beside(gap: Self.gap, rise: rise), takesKeyboard: false)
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
            rect: frame.bounds.insetBy(dx: CardPopoverFrame.margin, dy: CardPopoverFrame.margin),
            options: [.mouseEnteredAndExited, .activeAlways], owner: watch, userInfo: nil)
        frame.addTrackingArea(area)
        watch.area = area
        watch.view = frame
        self.watch = watch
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
            guard let self, self.turn == number, !self.insideCard else { return }
            self.close()
        }
    }

    /// Closes the card on a click outside it, a key or a scroll.
    private func listen() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { event in
            MainActor.assumeIsolated {
                let card = ProfileHoverCard.shared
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
private final class CardWatch: NSResponder {
    /// Called with true as the pointer comes onto the card, false as it leaves.
    let changed: @MainActor (Bool) -> Void
    /// The tracking area it owns.
    weak var area: NSTrackingArea?
    /// The view that holds the area.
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
