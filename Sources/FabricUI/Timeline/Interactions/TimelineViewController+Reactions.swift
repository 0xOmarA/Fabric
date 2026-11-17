internal import AppKit
internal import FabricPresentation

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
        let list = ReactionsListController(reactions: header.reactions, times: model.formatter)
        _ = list.view
        presentReactions(list, reactionsAnchor(of: item))
        let event = header.event
        tasks.spawn {
            list.show(await model.reactions(of: event))
        }
    }

    /// The view the list springs from: the row's pills while its row is loaded and they show, else the row, else the list.
    private func reactionsAnchor(of item: TimelineItem) -> NSView {
        guard let index = index(of: item.id), let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else {
            return table
        }
        return row.pills.isHidden ? row : row.pills
    }
}
