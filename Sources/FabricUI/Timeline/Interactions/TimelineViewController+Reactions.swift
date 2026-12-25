internal import AppKit
internal import FabricComponents
internal import FabricPresentation
internal import FabricRuntime
internal import FabricSync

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
        readReactors(in: list, from: model, header: header)
    }

    private func readReactors(in list: ReactionsListController, from model: TimelineModel, header: EventHeader) {
        let event = header.event
        list.readingPeople?.cancel()
        list.event = event
        list.reactions = header.reactions
        list.readingPeople = tasks.spawnCancellable { [weak self, weak list] in
            let reactions = await model.reactions(of: event)
            guard !Task.isCancelled, self?.model === model else { return }
            list?.show(reactions)
        }
    }

    /// Follow the same message while its popover is open, including across a recycled row view.
    func refreshOpenReactions() {
        guard let list = reactionsPopover?.content as? ReactionsListController, let event = list.event else { return }
        guard let model, let item = TimelineItem.row(.item(.event(event)), in: displayed),
              let header = TimelineRowHeader.header(of: item.content), !header.reactions.isEmpty else {
            closeReactions()
            return
        }
        reactionsSource = reactionsAnchor(of: item)
        if list.reactions != header.reactions { readReactors(in: list, from: model, header: header) }
    }

    /// Shows `list` from `anchor` in a transient popover (C66), which Escape or a click outside closes, or through
    /// `presentReactions` where a test holds it. A list already showing gives way.
    func showReactionsPopover(_ list: ReactionsListController, from anchor: NSView) {
        closeReactions()
        if let presentReactions {
            presentReactions(list, anchor)
            return
        }
        guard let window = FormKit.window(of: anchor), let content = window.contentView,
              let rect = reactionsFrame(for: list, from: anchor, in: content) else { return }
        list.heightLimit = rect.height
        let popover = CardPopover(content: list, usesWindowShadow: true)
        popover.cornerRadius = ShellCardMetrics.reactionsRadius
        reactionsPopover = popover
        reactionsSource = anchor
        (window as? ShellWindow)?.reactionList = popover
        popover.onClose = { [weak self, weak list] in
            list?.readingPeople?.cancel()
            self?.reactionsPopover = nil
            self?.reactionsSource = nil
        }
        list.fitPopover = { [weak self] _ in self?.fitReactionsPopover() }
        popover.show(relativeTo: rect, of: content, placement: .body, takesKeyboard: false)
    }

    /// Follow the pills as people arrive or the transcript moves. When the row leaves the
    /// viewport, dismiss the card instead of leaving it floating over an unrelated message.
    func fitReactionsPopover() {
        guard let popover = reactionsPopover, let list = popover.content as? ReactionsListController else { return }
        guard let anchor = reactionsSource, let content = FormKit.window(of: anchor)?.contentView,
              let rect = reactionsFrame(for: list, from: anchor, in: content) else {
            closeReactions()
            return
        }
        list.heightLimit = rect.height
        popover.updateBody(rect)
    }

    /// Align the list with the pills and keep it in the same pane whenever it fits there.
    private func reactionsFrame(for list: ReactionsListController, from anchor: NSView, in content: NSView) -> CGRect? {
        let toolbar = FormKit.window(of: content) is ShellWindow ? FabricMetric.toolbarBand : 0
        var area = content.bounds
        area.size.height -= min(toolbar, area.height)
        if content.isFlipped { area.origin.y += min(toolbar, content.bounds.height) }
        let source = (anchor as? ReactionPillsView)?.reactionsRect ?? anchor.bounds
        guard source.intersects(anchor.visibleRect) else { return nil }
        let opener = content.convert(source, from: anchor)
        let pane = content.convert(view.bounds, from: view).intersection(area)
        let width = ReactionsListController.width
        let margin = MenuCardViewport.margin
        let bounds = pane.width >= width + 2 * margin ? pane : area
        return ReactionsPopoverPlacement.frame(
            size: CGSize(width: width, height: list.naturalHeight), minimum: list.minimumHeight,
            anchor: opener, in: bounds, flipped: content.isFlipped, rightToLeft: LayoutMirror(anchor).rightToLeft)
    }

    /// Closes the reactions list, as when the timeline shows another conversation or is hidden.
    func closeReactions() {
        reactionsPopover?.close()
    }

    /// The view the list springs from: the row's pills while its row is loaded and they show, else the row, else the list.
    private func reactionsAnchor(of item: TimelineItem) -> NSView {
        guard let index = index(of: item.id), let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else {
            return table
        }
        return row.pills.isHidden ? row : row.pills
    }
}
