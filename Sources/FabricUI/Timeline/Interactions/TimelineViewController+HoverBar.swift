package import AppKit
package import FabricPresentation
internal import FabricSync

/// The card's hover bar and the rows' interactions (DESIGN.md C51 to C54): the timeline places its one bar 18 pt above
/// the hovered row's top and 18 pt inside the card's trailing edge (8 pt inside the row when the row is the first under
/// the header), keeps it while the pointer is over the row or the bar, and hands the bar's cells and the rows'
/// interactions to the app with the timeline they came from.
extension TimelineViewController {
    /// Adds the bar above the scroll view, hidden.
    func installHoverBar(in container: NSView) {
        hoverBar.isHidden = true
        hoverBar.onCell = { [weak self] cell, anchor in
            self?.hoverCellChosen(cell, anchor: anchor)
        }
        hoverBar.onExit = { [weak self] point in
            self?.hoverBarLeft(at: point)
        }
        container.addSubview(hoverBar)
    }

    /// The row the pointer entered or left, or that became or stopped being keyboard-selected.
    package func hoverChanged(_ row: TimelineRowView, hovering: Bool) {
        if hovering {
            guard let item = row.item else {
                return
            }
            let shown = HoverBarCells.cells(for: item, context: rowContext)
            guard !shown.cells.isEmpty else {
                hideHoverBar()
                return
            }
            if hoveredRow !== row {
                hoveredRow?.setHovering(false)
            }
            hoveredRow = row
            let selected = Set((TimelineRowHeader.header(of: item.content)?.reactions ?? []).filter { $0.own != .none }.map(\.key))
            hoverBar.show(shown.cells, disabled: shown.disabled, selected: selected)
            placeHoverBar()
            hoverBar.isHidden = false
        } else if hoveredRow === row, !pointerIsOverHoverBar(row.exitPoint) {
            hideHoverBar()
        }
    }

    /// Places the bar over the hovered row, or hides it when the row left the visible part of the list.
    func placeHoverBar() {
        guard let row = hoveredRow, table.row(for: row) >= 0, !hoverBar.cells.isEmpty else {
            if !hoverBar.isHidden {
                hideHoverBar()
            }
            return
        }
        let rise = FabricMetric[.hoverBarRise]
        let inset = FabricMetric[.hoverBarInset]
        let height = TimelineHoverBar.height
        let width = hoverBar.width
        let rowRect = view.convert(row.bounds, from: row)
        let visible = view.convert(scrollView.contentView.bounds, from: scrollView.contentView)
        let flipped = view.isFlipped
        let rowTop = flipped ? rowRect.minY : rowRect.maxY
        let visibleTop = flipped ? visible.minY : visible.maxY
        var top = flipped ? rowTop - rise : rowTop + rise
        let crossesTop = flipped ? top < visibleTop : top > visibleTop
        if crossesTop {
            top = flipped ? rowTop + 8 : rowTop - 8
        }
        let y = flipped ? top : top - height
        hoverBar.frame = CGRect(x: view.bounds.maxX - inset - width, y: y, width: width, height: height)
    }

    /// Takes the bar away.
    func hideHoverBar() {
        hoverBar.isHidden = true
        hoveredRow = nil
    }

    /// Whether `point` (in window coordinates, where the pointer left its row) is over the bar.
    private func pointerIsOverHoverBar(_ point: CGPoint?) -> Bool {
        guard !hoverBar.isHidden, let point else {
            return false
        }
        return hoverBar.bounds.contains(hoverBar.convert(point, from: nil))
    }

    /// The pointer left the bar at `point` (window coordinates): the bar goes unless the pointer is back over its row.
    private func hoverBarLeft(at point: CGPoint) {
        guard let row = hoveredRow else {
            hideHoverBar()
            return
        }
        if !row.bounds.contains(row.convert(point, from: nil)) {
            row.setHovering(false)
            hideHoverBar()
        }
    }

    /// A cell of the bar was chosen: the emoji toggle their reaction, Add Reaction opens the picker from the cell, Reply
    /// and Reply in Thread act as the row's actions, More opens the message menu from the cell.
    func hoverCellChosen(_ cell: TimelineHoverBar.Cell, anchor: NSView) {
        guard let row = hoveredRow, let item = row.item else {
            return
        }
        switch cell {
        case .emoji(let key): interact(.toggleReaction(key), on: item, anchor: anchor)
        case .addReaction: interact(.addReaction, on: item, anchor: anchor)
        case .reply: perform(.reply, on: item)
        case .replyInThread: perform(.replyInThread, on: item)
        case .more:
            guard let menu = row.messageMenu() else {
                return
            }
            menu.popUp(positioning: nil, at: CGPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
        }
    }

    /// Hands a row's interaction to the app with this timeline; Show Original first scrolls to the original when this
    /// timeline shows it.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {
        guard let model else {
            return
        }
        if case .showOriginal(let event) = interaction, let index = displayed.firstIndex(where: { $0.id == .item(.event(event)) }) {
            table.scrollRowToVisible(index)
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            return
        }
        environment.actions.interact(interaction, on: item, in: model.key, anchor: anchor)
    }
}
