internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation

/// A pinned message's hover bar (Slack's Pins tab, `message-actions` on a pinned row): while the pointer is over a card,
/// the transcript's bar [C51] floats over the card's top trailing corner, as Slack's does, with Add Reaction, Reply in
/// Thread, Forward…, Matrix's Reply in the place of Slack's Add to-do, and More, which opens the card's own menu. Each
/// cell acts as the transcript's does, through the window (`act`); the bar is a shortcut, never the only way.
extension PinsTabViewController {
    /// The space between the bar's trailing edge and the card's.
    static let barInset: CGFloat = 11
    /// Align to the top gutter so the bar clears the first line of text even in a narrow pane.
    static let barDrop: CGFloat = -8
    /// The bar's cells, in Slack's order.
    static let barCells: [TimelineHoverBar.Cell] = [.addReaction, .replyInThread, .forward, .reply, .more]

    /// Shows the bar over `card`, inside its top trailing corner; a card with no message shown takes it away.
    func hoverCard(_ card: PinCardView) {
        guard let pin = card.pin, case .shown = pin, !card.isHidden else {
            hideHoverBar()
            return
        }
        hoveredPin = pin.event
        placeHoverBar()
    }

    /// Places the bar on the hovered card's frame, above the cards.
    func placeHoverBar() {
        guard let event = hoveredPin, let card = card(of: event), !card.isHidden else {
            hideHoverBar()
            return
        }
        let width = TimelineHoverBar.width(of: Self.barCells)
        let frame = card.frame
        let x = card.userInterfaceLayoutDirection == .rightToLeft ? frame.minX + Self.barInset : frame.maxX - Self.barInset - width
        hoverBar.show(Self.barCells, disabled: [])
        hoverBar.frame = CGRect(x: x, y: frame.minY + Self.barDrop, width: width, height: TimelineHoverBar.height)
        // Over the cards, which are added as pins arrive.
        if list.subviews.last !== hoverBar {
            list.addSubview(hoverBar, positioned: .above, relativeTo: nil)
        }
        hoverBar.isHidden = false
    }

    /// Takes the bar away.
    func hideHoverBar() {
        hoverBar.isHidden = true
        hoverBar.pressMore(false)
        hoveredPin = nil
    }

    /// The pointer left `card` at `point` of the window: the bar goes unless the pointer is over it.
    func pointerLeftCard(_ card: PinCardView, at point: CGPoint) {
        guard hoveredPin == card.pin?.event, !hoverBar.isHidden else {
            return
        }
        if !hoverBar.bounds.contains(hoverBar.convert(point, from: nil)) {
            hideHoverBar()
        }
    }

    /// Sets the bar up, hidden: its cells' presses and the pointer leaving it.
    func installHoverBar() {
        hoverBar.isHidden = true
        hoverBar.onCell = { [weak self] cell, anchor in
            self?.hoverCellChosen(cell, anchor: anchor)
        }
        hoverBar.onPointer = { [weak self] move, point in
            guard let self, move == .left, let event = hoveredPin, let card = card(of: event) else {
                return
            }
            if !card.bounds.contains(card.convert(point, from: nil)) {
                hideHoverBar()
            }
        }
    }

    /// A cell was chosen on the hovered card: More opens the card's menu clear of the bar; the others act on its message.
    func hoverCellChosen(_ cell: TimelineHoverBar.Cell, anchor: NSView) {
        guard let event = hoveredPin, let item = shownPins.first(where: { $0.event == event }).flatMap(Self.item(of:)) else {
            return
        }
        switch cell {
        case .more:
            hoverBar.pressMore(true)
            let bar = hoverBar.convert(hoverBar.bounds, to: nil)
            let shown = showMenu(of: event, from: anchor, placement: .belowBar(bar)) { [weak self] in
                self?.hoverBar.pressMore(false)
            }
            if !shown {
                hoverBar.pressMore(false)
            }
        case .addReaction, .emoji:
            act(.react, item, anchor)
        case .replyInThread, .viewThread, .replyToThread:
            act(.replyInThread, item, anchor)
        case .forward:
            act(.forward, item, anchor)
        case .reply:
            act(.reply, item, anchor)
        case .openInConversation:
            openPin(event)
        }
    }
}
