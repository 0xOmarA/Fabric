internal import AppKit
internal import FabricComponents
internal import FabricPresentation
internal import FabricRuntime

/// View reactions (owner report R3 of 2026-11-17; DESIGN.md C49, C66): the message menu's item and VoiceOver's action
/// open the list of everyone who reacted, every reaction with every person, from the message's pills (the row when its
/// pills are not on screen). The groups show at once from the pills; the people are read from the store now and filled
/// in when the read lands. Opening it sends, marks and changes nothing.
extension TimelineViewController {
    /// Opens the reactions list of `item`'s message; nothing for a row without reactions.
    func showReactions(of item: TimelineItem) {
        guard let model, let header = TimelineRowHeader.header(of: item.content), !header.reactions.isEmpty else {
            return
        }
        let clock = environment.clock
        let deadline = clock.now().advanced(by: MotionToken.loadingDelay.duration)
        let list = ReactionsListController(
            reactions: header.reactions, times: model.formatter, avatars: environment.people?.source,
            wait: { try await clock.sleep(until: deadline) })
        _ = list.view
        // A message out of view (its row not loaded, as VoiceOver's action or the menu can ask) comes into view first:
        // the list springs from its reactions and fits beside them inside the window (C-415).
        if let index = index(of: item.id), !scrollView.contentView.documentVisibleRect.intersects(table.rect(ofRow: index)) {
            model.keepOpeningPosition()
            table.scrollRowToVisible(index)
            view.layoutSubtreeIfNeeded()
        }
        showReactionsPopover(list, from: reactionsAnchor(of: item))
        let event = header.event
        tasks.spawn { [weak self, weak list] in
            let reactions = await model.reactions(of: event)
            guard self?.model === model else {
                return
            }
            list?.show(reactions)
        }
    }

    /// Shows `list` from `anchor` in a transient popover (C66), which Escape or a click outside closes, or through
    /// `presentReactions` where a test holds it. A list already showing gives way.
    func showReactionsPopover(_ list: ReactionsListController, from anchor: NSView) {
        closeReactions()
        if let presentReactions {
            presentReactions(list, anchor)
            return
        }
        guard let fit = reactionsFit(for: list, from: anchor) else {
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = list
        list.heightLimit = fit.height
        popover.contentSize = list.preferredContentSize
        reactionsPopover = popover
        reactionsPlacement = (anchor, fit.side)
        list.fitPopover = { [weak self] _ in self?.fitReactionsPopover() }
        popover.show(
            relativeTo: anchor.bounds, of: anchor, preferredEdge: ReactionsPopoverPlacement.edge(for: fit.side, flipped: anchor.isFlipped))
    }

    /// Fits the showing reactions list to its window again (C-415), as its people arrive or the window changes size: on the
    /// side of its opener with room, cut to that room, and closed when not even its title and two rows fit.
    func fitReactionsPopover() {
        guard let popover = reactionsPopover, popover.isShown, let list = popover.contentViewController as? ReactionsListController,
            let placement = reactionsPlacement else {
            return
        }
        guard let fit = reactionsFit(for: list, from: placement.anchor) else {
            closeReactions()
            return
        }
        list.heightLimit = fit.height
        popover.contentSize = CGSize(width: ReactionsListController.width, height: min(list.naturalHeight, fit.height))
        if fit.side != placement.side {
            reactionsPlacement = (placement.anchor, fit.side)
            popover.show(
                relativeTo: placement.anchor.bounds, of: placement.anchor,
                preferredEdge: ReactionsPopoverPlacement.edge(for: fit.side, flipped: placement.anchor.isFlipped))
        }
    }

    /// Where `list` fits between `anchor` and the edges of the window's content under its toolbar; nil without a window
    /// or room.
    private func reactionsFit(for list: ReactionsListController, from anchor: NSView) -> ReactionsPopoverPlacement.Fit? {
        guard let window = FormKit.window(of: anchor), let content = window.contentView else {
            return nil
        }
        let toolbar = window is ShellWindow ? FabricMetric[.toolbarBand] : 0
        var area = content.bounds
        area.size.height -= min(toolbar, area.height)
        if content.isFlipped { area.origin.y += min(toolbar, content.bounds.height) }
        return ReactionsPopoverPlacement.fit(
            natural: list.naturalHeight, minimum: list.minimumHeight, anchor: content.convert(anchor.bounds, from: anchor),
            in: area, flipped: content.isFlipped)
    }

    /// Closes the reactions list, as when the timeline shows another conversation or is hidden.
    func closeReactions() {
        reactionsPopover?.close()
        reactionsPopover = nil
        reactionsPlacement = nil
    }

    /// The view the list springs from: the row's pills while its row is loaded and they show, else the row, else the list.
    private func reactionsAnchor(of item: TimelineItem) -> NSView {
        guard let index = index(of: item.id), let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else {
            return table
        }
        return row.pills.isHidden ? row : row.pills
    }
}
