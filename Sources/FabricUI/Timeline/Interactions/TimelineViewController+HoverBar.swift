package import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import FabricSync
internal import FabricTextLayout

/// The card's hover bar and the rows' interactions (DESIGN.md C51 to C54): the timeline places its one bar 18 pt above
/// the hovered row's top and 18 pt inside the card's trailing edge (8 pt inside the row when the row is the first under
/// the header), its emoji the first three of the window's recent reactions (the account's `m.recent_emoji`, then Slack's
/// defaults), keeps it while the pointer is over the row or the bar, and hands the bar's cells and the rows'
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
            guard let item = row.item, inlineEdit?.item != item.id else {
                return
            }
            let shown = HoverBarCells.cells(for: item, context: rowContext, recents: environment.reactions.list)
            guard !shown.cells.isEmpty else {
                hideHoverBar()
                return
            }
            if let shown = hoveredRow, shown !== row {
                shown.setHovering(false)
            }
            hoveredItem = item.id
            hoverBar.show(shown.cells, disabled: shown.disabled, selected: HoverBarCells.given(shown.cells, on: item))
            placeHoverBar()
            hoverBar.isHidden = false
        } else if hoveredItem == row.item?.id, menuItem != row.item?.id, !pointerIsOverHoverBar(row.exitPoint) {
            hideHoverBar()
        }
    }

    /// Opens `row`'s message menu as Slack's card (C65) from `anchor`: the row keeps its hover look and the bar shows with
    /// More pressed for as long as the card shows, as Slack's do (`message-actions/015`, `001`). False when the row has no
    /// menu.
    @discardableResult
    package func openMessageMenu(of row: TimelineRowView, from anchor: NSView, placement: MenuCard.Placement) -> Bool {
        guard let item = row.item, let menu = row.messageMenu() else {
            return false
        }
        if !row.hovering {
            row.setHovering(true)
        }
        menuItem = item.id
        hoverBar.pressMore(true)
        guard let card = MenuCard.show(menu, from: anchor, placement: placement, onClose: { [weak self] _ in self?.messageMenuClosed() }) else {
            messageMenuClosed()
            return false
        }
        menuCard = card
        return true
    }

    /// A secondary click on `row` at `point`: its message menu opens there.
    package func openMessageMenu(of row: TimelineRowView, at point: NSPoint) -> Bool {
        openMessageMenu(of: row, from: row, placement: .at(point))
    }

    /// Whether `row` keeps its hover look: its message menu shows.
    package func holdsHover(of row: TimelineRowView) -> Bool {
        menuItem != nil && menuItem == row.item?.id
    }

    /// Whether another row's message menu card covers `row`: while it shows, the pointer crossing `row` neither hovers it
    /// nor moves the bar.
    package func menuCovers(_ row: TimelineRowView) -> Bool {
        menuItem != nil && menuItem != row.item?.id
    }

    /// The message menu card closed: More is no longer pressed, and the row and bar keep their hover only while the
    /// pointer is over one of them; a row the pointer went into while the card covered it takes the hover now.
    private func messageMenuClosed() {
        let held = menuItem
        menuItem = nil
        menuCard = nil
        hoverBar.pressMore(false)
        if let held, let index = displayed.firstIndex(where: { $0.id == held }),
            let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView,
            !row.pointerInside, !hoverBar.pointerInside
        {
            row.setHovering(false)
            if hoveredItem == held {
                hideHoverBar()
            }
        }
        guard !hoverBar.pointerInside else {
            return
        }
        var under: TimelineRowView?
        table.enumerateAvailableRowViews { view, _ in
            if under == nil, let row = view as? TimelineRowView, row.pointerInside, !row.hovering {
                under = row
            }
        }
        under?.setHovering(true)
    }

    /// Places the bar over the hovered row, or hides it when the row left the list or its visible part. The row is found
    /// by item and measured by the table, so a reload of the rows (a restyle, an update) keeps the bar over its message.
    func placeHoverBar() {
        guard let hoveredItem, !hoverBar.cells.isEmpty, let index = displayed.firstIndex(where: { $0.id == hoveredItem }) else {
            if !hoverBar.isHidden {
                hideHoverBar()
            }
            return
        }
        let rowInTable = table.rect(ofRow: index)
        guard rowInTable.intersects(scrollView.contentView.documentVisibleRect) else {
            hideHoverBar()
            return
        }
        let rise = FabricMetric[.hoverBarRise]
        let inset = FabricMetric[.hoverBarInset]
        let height = TimelineHoverBar.height
        let width = hoverBar.width
        let rowRect = view.convert(rowInTable, from: table)
        let visible = view.convert(scrollView.contentView.documentVisibleRect, from: table)
        let flipped = view.isFlipped
        let rowTop = flipped ? rowRect.minY : rowRect.maxY
        let visibleTop = flipped ? visible.minY : visible.maxY
        var top = flipped ? rowTop - rise : rowTop + rise
        let crossesTop = flipped ? top < visibleTop : top > visibleTop
        if crossesTop {
            top = flipped ? rowTop + 8 : rowTop - 8
        }
        let y = flipped ? top : top - height
        // At the row's trailing end: its top left corner in a right-to-left language (C40).
        hoverBar.frame = LayoutMirror(view)(CGRect(x: view.bounds.maxX - inset - width, y: y, width: width, height: height))
    }

    /// Takes the bar away.
    func hideHoverBar() {
        hoverBar.isHidden = true
        hoveredItem = nil
    }

    /// The row view the bar shows over, while its row is on screen: found by item, so the bar stays over its message
    /// when the rows are reloaded (a restyle, an update).
    var hoveredRow: TimelineRowView? {
        guard let hoveredItem, let index = displayed.firstIndex(where: { $0.id == hoveredItem }) else {
            return nil
        }
        return table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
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
        guard menuItem == nil else {
            return
        }
        guard let row = hoveredRow else {
            hideHoverBar()
            return
        }
        if !row.bounds.contains(row.convert(point, from: nil)) {
            row.setHovering(false)
            hideHoverBar()
        }
    }

    /// A cell of the bar was chosen: the emoji toggle their reaction, Add Reaction opens the picker from the cell, Reply,
    /// Reply in Thread and Forward act as the row's actions, More opens the message menu card from the cell.
    package func hoverCellChosen(_ cell: TimelineHoverBar.Cell, anchor: NSView) {
        guard let row = hoveredRow, let item = row.item else {
            return
        }
        switch cell {
        case .emoji(let key): interact(.toggleReaction(key), on: item, anchor: anchor)
        case .addReaction: interact(.addReaction, on: item, anchor: anchor)
        case .reply: perform(.reply, on: item)
        case .replyInThread: perform(.replyInThread, on: item)
        case .forward: perform(.forward, on: item)
        case .more:
            openMessageMenu(of: row, from: anchor, placement: .besideLeading)
        }
    }

    /// The message menu (C65) of the shown row `id`, built from its item, so it exists whether or not the row is
    /// scrolled into view and has a row view (the thread card's ⋯ opens the root's while the card shows its newest
    /// replies); nil when the row is not shown or offers nothing.
    package func messageMenu(of id: TimelineRowID) -> NSMenu? {
        guard let item = displayed.first(where: { $0.id == id }) else {
            return nil
        }
        let actions = TimelineRowAction.available(for: item, capabilities: rowContext.capabilities, room: rowContext.room, thread: rowContext.thread)
        let menu = MessageMenu.menu(of: actions, target: self, selector: #selector(itemMenuAction(_:))) { ItemMenuChoice(action: $0, item: item) } ?? NSMenu()
        addReceipts(to: menu, for: item)
        return menu.items.isEmpty ? nil : menu
    }

    /// Adds the More actions menu's last section for `item` (owner 2026-11-08): the delivery row on the account's own
    /// message, then the Seen by row, whose readers are read from the store now and filled in when the read lands (a
    /// receipt that arrives while the menu stays open is not followed). The message's sender never counts as a reader.
    package func addReceipts(to menu: NSMenu, for item: TimelineItem) {
        let today = rowContext.today
        let times = model?.formatter ?? .current
        guard let section = MessageMenuReceipts.append(to: menu, item: item, times: times, today: today), section.seenBy != nil else {
            return
        }
        guard let event = MessageMenuReceipts.seenEvent(of: item), let model else {
            section.leaveOutSeenBy()
            return
        }
        let sender = TimelineRowHeader.header(of: item.content)?.sender
        openReceipts = section
        tasks.spawn { [weak self] in
            let read = await model.readers(of: event)
            let seen = sender.map(read.excluding) ?? read
            guard let self else {
                return
            }
            if case .readers(let readers) = seen {
                self.environment.people?.wantForMenu(
                    Set(readers.prefix(MessageMenuReceipts.namedReaders).compactMap(\.avatar).map { PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.rowPixels) }))
            }
            section.fill(
                seen, times: times, today: today, target: self, selector: #selector(self.seenByPersonChosen(_:)), photos: self.environment.people?.images ?? [:])
        }
    }

    /// A person of a Seen by list was chosen: their profile opens, as a click on their name in a message does.
    @objc func seenByPersonChosen(_ sender: NSMenuItem) {
        guard let person = sender.representedObject as? SeenByPerson else {
            return
        }
        open(.mention(.user(person.user)))
    }

    /// An item of a menu `messageMenu(of:)` built was chosen.
    @objc func itemMenuAction(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ItemMenuChoice else {
            return
        }
        perform(choice.action, on: choice.item)
    }

    /// Return or Space on the selected message (3.8.5): Return on a thread root opens its thread in the thread card,
    /// Space on a media message opens it in its viewer; false for any other row, so Space types into the composer.
    func selectionKey(_ key: TranscriptKey) -> Bool {
        guard let model, displayed.indices.contains(table.selectedRow) else {
            return false
        }
        let item = displayed[table.selectedRow]
        switch key {
        case .return:
            guard let header = TimelineRowHeader.header(of: item.content), case .root = header.thread,
                model.key.thread != .thread(root: header.event)
            else {
                return false
            }
            environment.actions.interact(.openThread, on: item, in: model.key, anchor: nil)
            return true
        case .space:
            guard case .media = item.content else {
                return false
            }
            environment.actions.openRow(item, in: model.key)
            return true
        }
    }

    /// Hands a row's interaction to the app with this timeline; Show Original first scrolls to the original when this
    /// timeline shows it.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {
        guard let model else {
            return
        }
        if case .showOriginal(let event) = interaction, displayed.contains(where: { $0.id == .item(.event(event)) }) {
            showOriginal(event)
            return
        }
        environment.actions.interact(interaction, on: item, in: model.key, anchor: anchor)
    }
}

/// A message menu item's action and the item it acts on.
private final class ItemMenuChoice: NSObject {
    /// The action.
    let action: TimelineRowAction
    /// The item.
    let item: TimelineItem

    /// A choice of `action` on `item`.
    init(action: TimelineRowAction, item: TimelineItem) {
        self.action = action
        self.item = item
    }
}

extension TimelineViewController {
    /// What Slack's "Delete message" modal shows of `event` (C68): its row's sender, time and one line of its words, in
    /// the rows' locale; nil when this card does not show it.
    package func messagePreview(of event: EventId) -> MessagePreview? {
        guard let item = displayed.first(where: { $0.id == .item(.event(event)) }), let header = TimelineRowHeader.header(of: item.content) else {
            return nil
        }
        return MessagePreview(
            sender: TimelineText.sender(header.senderLabel).revealForDisplay(), senderID: header.sender.rawValue, time: header.time,
            text: TimelineText.summary(of: item.content, context: rowContext))
    }

    /// The row view of `id` while the table has it loaded, to anchor a picker or a menu to.
    package func shownRowView(of id: TimelineRowID) -> NSView? {
        guard let index = displayed.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        return table.rowView(atRow: index, makeIfNecessary: false)
    }
}
