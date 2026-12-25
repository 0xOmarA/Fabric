package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricUI

/// A Threads card message's hover bar (DESIGN.md C51, Slack's Threads view): while the pointer is over a card's message
/// (its root, with the card's top, or a reply), the conversation's hover bar floats over the message's top, 18 pt inside
/// the card's trailing edge, rising over the card's edge for the root as Slack's does. Its cells are Slack's: Add
/// Reaction, Open in Conversation and View thread (on the root only), Forward…, Matrix's Reply in the place of Slack's Add
/// to-do, and More, which opens the card's menu (View thread, Copy Link), the menu a secondary click on the card opens. Each cell acts as
/// the transcript's does; the bar is a shortcut, never the only way.
extension ThreadListViewController {
    /// The space between the bar's trailing edge and the card's.
    static let cardBarInset: CGFloat = 18
    /// How far the root's bar rises over the card's edge.
    package static let rootBarRise: CGFloat = 15
    /// The root's cells, in Slack's order.
    package static let rootBarCells: [TimelineHoverBar.Cell] = [.addReaction, .openInConversation, .viewThread, .forward, .reply, .more]
    /// A deleted root's cells, Slack's without Add to-do, as the transcript's deleted root leaves it out.
    package static let deletedRootBarCells: [TimelineHoverBar.Cell] = [.openInConversation, .viewThread, .more]
    /// A reply's cells, in Slack's order: the root's without Open in Conversation and View thread.
    static let replyBarCells: [TimelineHoverBar.Cell] = [.addReaction, .forward, .reply, .more]

    /// Shows the bar over the message of the table's row `row` (the card's top stands for its root), or takes it away for
    /// nil or a row that is no message (the field, a card's head, its More line, reply box or bottom); with
    /// `keepingOverBar` (the pointer's own moves), the pointer over the bar keeps it.
    package func hoverCard(atRow row: Int?, keepingOverBar: Bool = false) {
        guard let row, let span = cardSpans.first(where: { $0.contains(row) }), let message = messageRow(at: row, in: span),
              let item = rows[message].item else {
            if !(keepingOverBar && pointerIsOverCardBar) {
                hideCardBar()
            }
            return
        }
        // The root's message starts at the card's edge, over the card's top; a reply's bar rises as the transcript's does.
        let isRoot = message == span.lowerBound + 1
        let top = isRoot ? table.rect(ofRow: span.lowerBound) : table.rect(ofRow: message)
        // The card's root carries no thread mark, so a deleted root is a deleted message at the root's place.
        let deletedRoot: Bool = if case .redacted = item.content { isRoot } else { false }
        let cells = !isRoot ? Self.replyBarCells : deletedRoot ? Self.deletedRootBarCells : Self.rootBarCells
        let rise = isRoot ? Self.rootBarRise : FabricMetric.hoverBarRise
        let width = TimelineHoverBar.width(of: cells)
        let height = TimelineHoverBar.height
        let x = table.userInterfaceLayoutDirection == .rightToLeft ? top.minX + Self.cardBarInset : top.maxX - Self.cardBarInset - width
        let inTable = NSRect(x: x, y: top.minY - rise, width: width, height: height)
        cardBar.show(cells, disabled: [])
        cardBar.frame = view.convert(inTable, from: table)
        cardBar.isHidden = false
        hoveredCard = rows[span.lowerBound].id.root
        hoveredMessage = item
    }

    /// The row of the message `row` shows in the card `span`: the root for the card's top, the message itself for a
    /// message row; nil for every other row.
    private func messageRow(at row: Int, in span: ClosedRange<Int>) -> Int? {
        switch rows[row].part {
        case .top:
            let root = row + 1
            return span.contains(root) && rows[root].item?.shownEvent != nil ? root : nil
        case .row(let item):
            return item.shownEvent != nil ? row : nil
        case .head, .more, .reply, .bottom, .gap:
            return nil
        }
    }

    /// Takes the bar away.
    func hideCardBar() {
        cardBar.isHidden = true
        cardBar.pressMore(false)
        hoveredCard = nil
        hoveredMessage = nil
    }

    /// Whether the pointer is over the shown bar now.
    private var pointerIsOverCardBar: Bool {
        guard !cardBar.isHidden, let window = FormKit.window(of: view) else {
            return false
        }
        let point = cardBar.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return cardBar.bounds.contains(point)
    }

    /// The bar's More was pressed: the hovered message's menu, less what the bar's cells offer, opens as a menu card clear
    /// of the bar, as the transcript's does, More drawn pressed while it shows, with the thread's replies' notifications,
    /// as Slack's Threads card's More has on the root and each reply. The card's menu stands in for a message with no row.
    func pressCardMore(_ anchor: NSView) {
        guard let root = hoveredCard else {
            return
        }
        let message = hoveredMessage
        let base = message.flatMap(messageRowView(showing:))?.messageMenu(leaving: TimelineViewController.barActions(cardBar.cells))
        let notifications = repliesNotificationItem
        cardBar.pressMore(true)
        menuTasks.spawn { [weak self, weak anchor] in
            let follow = await notifications(root)
            guard let self, let anchor, self.hoveredCard == root else {
                self?.cardBar.pressMore(false)
                return
            }
            let menu = base ?? self.cardMenu(of: root)
            if let follow {
                MessageMenu.insertReplies(follow, in: menu)
            }
            self.openCardMenu(menu, from: anchor)
        }
    }

    /// The table's row view showing `item` in a card, nil while it is scrolled out.
    private func messageRowView(showing item: TimelineItem) -> TimelineRowView? {
        guard let row = rows.firstIndex(where: { $0.item?.id == item.id }) else {
            return nil
        }
        return table.rowView(atRow: row, makeIfNecessary: false) as? TimelineRowView
    }

    /// Opens `menu` from the bar's More `anchor`, More drawn pressed while it shows.
    private func openCardMenu(_ menu: NSMenu, from anchor: NSView) {
        let bar = cardBar.convert(cardBar.bounds, to: nil)
        _ = showCardMessageMenu(menu, from: anchor, placement: .belowBar(bar), pressingMore: true)
    }

    /// Shows a message's menu and releases its reader preview when it closes.
    @discardableResult
    func showCardMessageMenu(_ menu: NSMenu, from anchor: NSView, placement: MenuCard.Placement, pressingMore: Bool = false) -> Bool {
        if let popUpCardMenu {
            cardBar.pressMore(false)
            popUpCardMenu(menu, anchor)
            return true
        }
        cardBar.pressMore(pressingMore)
        let shown = MenuCard.show(menu, from: anchor, placement: placement) { [weak self, weak menu] reason in
            self?.cardBar.pressMore(false)
            if let menu { self?.clearReceiptMenu(menu, keepingSelection: reason == .chosen) }
        }
        if shown == nil {
            cardBar.pressMore(false)
            if pressingMore { clearReceiptMenu(menu) }
        }
        return shown != nil
    }

    /// A cell was chosen on the hovered message: More opens the card's menu; Open in Conversation goes to the message in
    /// its conversation, as its time does; View thread opens the thread at the message, as a click on it does; Reply
    /// begins a reply to it in the card's own reply box; Add Reaction and Forward… go to the window, as the transcript's do.
    func messageCellChosen(_ cell: TimelineHoverBar.Cell, anchor: NSView) {
        guard let root = hoveredCard, let item = hoveredMessage else {
            return
        }
        switch cell {
        case .more:
            pressCardMore(anchor)
        case .openInConversation:
            if let event = item.shownEvent {
                goToMessage(event)
            }
        case .viewThread, .replyInThread, .replyToThread:
            if let event = item.shownEvent, event != root {
                openThreadAt(root, event)
            } else {
                openThread(root)
            }
        case .reply:
            replyToMessage(item, in: root)
        case .addReaction, .emoji:
            act(.react, item, root, anchor)
        case .forward:
            act(.forward, item, root, anchor)
        }
    }

    /// Begins a reply to `item` in the card of `root`'s box, its live composer focused; where the thread panel shows the
    /// thread (its composer the thread's one), the thread opens there at the message instead.
    private func replyToMessage(_ item: TimelineItem, in root: EventId) {
        guard let event = item.shownEvent else {
            return
        }
        reply(in: root)
        guard replyingIn == root, let composer = liveReply?.composer, composer.beginReply(to: event, thread: .thread(root: root)) else {
            openThreadAt(root, event)
            return
        }
    }

    /// Sets the bar up in `container`, hidden: its cells' presses, and the pointer leaving it.
    func installCardBar(in container: NSView) {
        cardBar.show(Self.rootBarCells, disabled: [])
        cardBar.isHidden = true
        cardBar.onCell = { [weak self] cell, anchor in
            self?.messageCellChosen(cell, anchor: anchor)
        }
        cardBar.onPointer = { [weak self] move, point in
            guard let self, move == .left else {
                return
            }
            // Off the bar: the message under the pointer keeps it, the field or another row decides.
            let inTable = table.convert(point, from: nil)
            let row = table.row(at: inTable)
            hoverCard(atRow: row >= 0 ? row : nil, keepingOverBar: true)
        }
        container.addSubview(cardBar)
        table.onPointer = { [weak self] row in
            self?.hoverCard(atRow: row, keepingOverBar: true)
        }
        scrollView.contentView.postsBoundsChangedNotifications = true
        // A scroll moves the cards from under the bar: it goes until the pointer moves again.
        cardBarScroll = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scrollView.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.hideCardBar()
            self?.requestMediaViewport()
            self?.followReadingContext()
        }
    }
}
