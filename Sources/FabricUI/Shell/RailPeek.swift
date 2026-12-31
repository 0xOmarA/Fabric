package import AppKit
internal import FabricComponents
package import FabricCore

/// What a peek card shows beside: a rail tab, or the account tile, whose card is Slack's workspace switcher.
nonisolated package enum RailPeekTarget: Sendable, Hashable {
    case tab(RailTab)
    case space(RoomId)
    /// All unreads over Activity or when the window has no room for the sidebar.
    case unreads
    /// The account tile.
    case account
}

/// Slack's peek card beside a rail tab: once the pointer has been on a tab that is not the shown page for
/// `previewDelay`, the app gives the tab's list (`content`) and it shows in a card right of the rail that takes clicks
/// without taking the keyboard. In a narrow window, pressing the tab opens the same list for keyboard or pointer
/// selection. Only hover cards disappear when the pointer leaves.
@MainActor
package final class RailPeek {
    /// Runs `action` after `delay` seconds; tests replace it.
    package var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { action() } }
    }
    /// The card's content for a tab, or nil when that tab peeks at nothing; the app sets it.
    package var content: (@MainActor (RailPeekTarget) -> NSViewController?)?
    /// What the pointer is on, waiting or shown.
    package private(set) var target: RailPeekTarget?
    /// The tab the pointer is on, waiting or shown.
    package var tab: RailTab? {
        if case .tab(let tab) = target { tab } else { nil }
    }
    /// The card, while shown.
    package private(set) var popover: CardPopover?
    /// The tab's item, which the card's window is found from.
    private weak var item: NSView?
    /// Counts rests and leaves, so a later one makes an earlier wait do nothing.
    private var turn: UInt64 = 0
    /// Whether the pointer is on the card.
    private var insideCard = false
    /// Hears the pointer come onto the card and leave it.
    private var watch: CardWatch?
    private var resize: NotificationObservation?

    /// The card's width, Slack's.
    static let width: CGFloat = 360
    /// The card's tallest height, Slack's.
    static let height: CGFloat = 636
    /// The card's leading edge from the window's, over the rail's trailing edge as Slack's.
    static let leading: CGFloat = 67
    /// The DMs card's top from the window's top.
    static let top: CGFloat = 193
    /// The least room the card leaves under it.
    static let bottom: CGFloat = 16
    /// The card's corner radius, Slack's.
    static let radius: CGFloat = 12
    /// The switcher's leading edge from the window's, Slack's.
    static let accountLeading: CGFloat = 4
    /// The room between the account tile and the switcher under it, Slack's.
    static let accountGap: CGFloat = 9.5
    /// The time the pointer has to cross between the tab and the card.
    static let grace: TimeInterval = 0.15

    /// A peek that shows nothing.
    package init() {}

    /// Whether the card shows now.
    package var isShown: Bool {
        popover != nil
    }

    /// An intentional visit to the list stays open while the pointer moves to a row.
    package var isBrowsing: Bool { popover?.panel?.canBecomeKey == true }

    /// Keep the current conversation intact until a row is chosen.
    package func browse(_ destination: RailPeekTarget, item: NSView) {
        close()
        target = destination
        self.item = item
        show(destination, browsing: true)
    }

    /// The pointer came onto `tab`'s `item`: its card shows after the delay, and one already shown for it stays.
    package func rest(on tab: RailTab, item: NSView) {
        rest(on: .tab(tab), item: item)
    }

    /// The pointer came onto `target`'s `item`: its card shows after the delay, and one already shown for it stays.
    package func rest(on target: RailPeekTarget, item: NSView) {
        guard !isBrowsing else { return }
        turn &+= 1
        if self.target == target, popover != nil {
            return
        }
        if self.target != target {
            close()
            self.target = target
            self.item = item
        }
        let number = turn
        schedule(MotionToken.previewDelay.seconds) { [weak self] in
            guard let self, self.target == target, self.turn == number, self.popover == nil else { return }
            self.show(target)
        }
    }

    /// The pointer left `tab`: its card closes unless the pointer comes back or reaches the card first.
    package func leave(_ tab: RailTab) {
        leave(.tab(tab))
    }

    /// The pointer left `target`: its card closes unless the pointer comes back or reaches the card first.
    package func leave(_ target: RailPeekTarget) {
        guard self.target == target, !isBrowsing else { return }
        leaveSoon()
    }

    /// Closes the card, shown or waiting.
    package func close() {
        turn &+= 1
        let shown = popover
        reset()
        shown?.close()
    }

    /// The card in window coordinates. Home aligns with its rail item so the pointer can cross straight into it.
    package static func frame(in bounds: CGRect, homeItemTop: CGFloat? = nil) -> CGRect {
        let top = min(homeItemTop ?? bounds.maxY - Self.top, bounds.maxY)
        let height = max(min(Self.height, top - bounds.minY - bottom), 0)
        return CGRect(x: bounds.minX + leading, y: top - height, width: width, height: height)
    }

    /// The switcher's body under the account tile at `tile` (window coordinates), `height` tall.
    package static func accountFrame(under tile: CGRect, height: CGFloat) -> CGRect {
        CGRect(x: accountLeading, y: tile.minY - accountGap - height, width: AccountSwitcherCard.width, height: height)
    }

    /// The temporary list uses Activity’s column and its existing outside
    /// corners. An account notice below it already owns the lower edge.
    private func fit(_ popover: CardPopover, over feed: ActivityFeedPane) {
        let rect = feed.listArea
        let bottom = feed.convert(rect, to: nil).minY
        popover.cornerRadius = bottom > 0 && bottom <= FabricMetric.cardGutter + 1 ? FabricMetric.cardRadius : 0
        popover.frame.card.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        popover.updateBody(rect)
    }

    /// Shows `target`'s card, if its content is given and its window shows.
    private func show(_ target: RailPeekTarget, browsing: Bool = false) {
        guard let item, let window = FormKit.window(of: item), let host = window.contentView, !item.isHiddenOrHasHiddenAncestor,
            let controller = content?(target)
        else { return }
        let itemFrame = item.convert(item.bounds, to: nil)
        let list = controller as? RoomListViewController
        list?.isPeek = !browsing
        let top = browsing ? host.bounds.height - 48 : (target == .tab(.home) ? itemFrame.maxY : nil)
        let feed = target == .unreads ? item as? ActivityFeedPane : nil
        let body: CGRect
        if let feed {
            body = item.convert(feed.listArea, to: nil)
        } else if target == .account {
            body = Self.accountFrame(under: itemFrame, height: controller.preferredContentSize.height)
        } else {
            body = Self.frame(in: CGRect(origin: .zero, size: host.bounds.size), homeItemTop: top)
        }
        guard body.height > 0, body.width > 0 else { return }
        controller.preferredContentSize = body.size
        controller.view.frame = CGRect(origin: .zero, size: body.size)
        let popover = CardPopover(content: controller, fill: .menuCardFill, fillsPane: feed != nil)
        if let feed { fit(popover, over: feed) }
        else { popover.cornerRadius = Self.radius }
        self.popover = popover
        popover.onClose = { [weak self, weak popover] in
            guard let self, let popover, self.popover === popover else { return }
            self.reset()
        }
        popover.togglesFromAnchor = browsing && feed == nil
        popover.show(relativeTo: item.convert(body, from: nil), of: item, placement: .body, takesKeyboard: browsing)
        if browsing {
            if let list { popover.panel?.makeFirstResponder(list.table) }
            resize = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: window, delivery: .duringPost) {
                [weak self, weak window, weak feed] in
                guard let self, let popover = self.popover else { return }
                window?.layoutIfNeeded()
                guard let feed, !feed.isHiddenOrHasHiddenAncestor, !feed.listArea.isEmpty else {
                    self.close()
                    return
                }
                self.fit(popover, over: feed)
            }
            return
        }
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

    /// Closes the card after the grace time, unless the pointer came back to the tab or onto the card.
    private func leaveSoon() {
        turn &+= 1
        let number = turn
        schedule(Self.grace) { [weak self] in
            guard let self, self.turn == number, !self.insideCard else { return }
            self.close()
        }
    }

    /// Forgets the card and the tab.
    private func reset() {
        popover = nil
        target = nil
        item = nil
        insideCard = false
        resize = nil
        watch?.remove()
        watch = nil
    }

    /// Tells the peek the pointer came onto the card (true) or left it (false), as its tracking area does.
    package func pointerOnCard(_ inside: Bool) {
        watch?.changed(inside)
    }
}
