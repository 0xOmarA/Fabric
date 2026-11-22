internal import AppKit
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
        let list = ReactionsListController(reactions: header.reactions, times: model.formatter, avatars: environment.people?.source) {
            try await clock.sleep(until: deadline)
        }
        _ = list.view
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
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = list
        popover.contentSize = list.preferredContentSize
        list.fitPopover = { [weak popover] size in popover?.contentSize = size }
        reactionsPopover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    /// Closes the reactions list, as when the timeline shows another conversation or is hidden.
    func closeReactions() {
        reactionsPopover?.close()
        reactionsPopover = nil
    }

    /// The view the list springs from: the row's pills while its row is loaded and they show, else the row, else the list.
    private func reactionsAnchor(of item: TimelineItem) -> NSView {
        guard let index = index(of: item.id), let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else {
            return table
        }
        return row.pills.isHidden ? row : row.pills
    }
}
