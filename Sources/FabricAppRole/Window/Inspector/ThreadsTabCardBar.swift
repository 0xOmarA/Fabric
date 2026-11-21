internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricUI

/// A Threads tab card's ⋯ (DESIGN.md C54, Slack's Threads view, `threads/029`): while the pointer is over a card, the
/// conversation's hover bar [C51] with its More cell alone floats on the card's top edge, 18 pt inside its trailing
/// edge, half over the card as Slack's; pressing it opens the card's menu (View thread, Copy Link), the menu a
/// secondary click on the card opens. The bar shows on hover only and does nothing else: no receipt, no read marker,
/// nothing sent. VoiceOver reaches the same items as the card top's actions.
extension ThreadListViewController {
    /// The space between the bar's trailing edge and the card's.
    static let cardBarInset: CGFloat = 18

    /// Shows the bar over the card of the table's row `row`, or takes it away for nil or a row outside any card (the field
    /// between cards); with `keepingOverBar` (the pointer's own moves), the pointer over the bar keeps it.
    package func hoverCard(atRow row: Int?, keepingOverBar: Bool = false) {
        guard let row, let span = cardSpans.first(where: { $0.contains(row) }) else {
            if !(keepingOverBar && pointerIsOverCardBar) {
                hideCardBar()
            }
            return
        }
        let root = rows[span.lowerBound].id.root
        let top = table.rect(ofRow: span.lowerBound)
        let width = TimelineHoverBar.width(of: [.more])
        let height = TimelineHoverBar.height
        let inTable = NSRect(x: top.maxX - Self.cardBarInset - width, y: top.minY - height / 2, width: width, height: height)
        cardBar.frame = view.convert(inTable, from: table)
        cardBar.isHidden = false
        hoveredCard = root
    }

    /// Takes the bar away.
    func hideCardBar() {
        cardBar.isHidden = true
        cardBar.pressMore(false)
        hoveredCard = nil
    }

    /// Whether the pointer is over the shown bar now.
    private var pointerIsOverCardBar: Bool {
        guard !cardBar.isHidden, let window = FormKit.window(of: view) else {
            return false
        }
        let point = cardBar.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return cardBar.bounds.contains(point)
    }

    /// The bar's More was pressed: the hovered card's menu opens under it, More drawn pressed while it shows.
    func pressCardMore(_ anchor: NSView) {
        guard let root = hoveredCard else {
            return
        }
        cardBar.pressMore(true)
        popUpCardMenu(cardMenu(of: root), anchor)
        cardBar.pressMore(false)
    }

    /// Sets the bar up in `container`, hidden: its one cell, its press, and the pointer leaving it.
    func installCardBar(in container: NSView) {
        cardBar.show([.more], disabled: [])
        cardBar.isHidden = true
        cardBar.onCell = { [weak self] _, anchor in
            self?.pressCardMore(anchor)
        }
        cardBar.onPointer = { [weak self] move, point in
            guard let self, move == .left else {
                return
            }
            // Off the bar: the card under the pointer keeps it, the field or another card's row decides.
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
        }
    }
}
