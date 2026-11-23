internal import AppKit
internal import FabricComponents
internal import FabricPresentation
internal import FabricTextLayout

/// A click on a `details` block's summary in a message opens the block, a second click closes it (ES 1.7.2, the
/// `RegionTarget.disclosure` region): the message's text reaches the timeline through the responder chain, the layout
/// toggles the block for that message, and its row is typeset again off the main actor and takes its new height in one
/// anchored update, so the message read keeps its place and a list pinned to the newest message stays pinned.
extension TimelineViewController {
    /// Keeps the opened message at the same reading position, including when it was the end of the conversation.
    @objc func expandMessageBody(_ sender: Any?) {
        guard let button = sender as? NSButton, let model, let width = layoutWidth,
            case let index = table.row(for: button), displayed.indices.contains(index)
        else { return }
        let item = displayed[index]
        guard rowMeasurements[item.id]?.bodyFold != nil else { return }
        let hadKeyboard = FormKit.window(of: button)?.firstResponder === button
        // A short list sits at the pane's bottom with room above it: that room stays while the message opens (C-413).
        if let clip = scrollView.contentView as? TimelineClipView, clip.bounds.origin.y < 0 {
            clip.heldTopSpace = -clip.bounds.origin.y
        }
        model.keepOpeningPosition()
        environment.textLayout.expandBody(of: item.id)
        keepingReadingPlace(of: model, holding: item.id, followingHeldEnd: false) {
            rowMeasurements[item.id] = measure(of: item, width: width, key: model.key)
            let rows = IndexSet(integer: index)
            table.noteHeightOfRows(withIndexesChanged: rows)
            table.placeRowViews(afterUpdate: true)
            reconfigure(rows: rows)
            table.rowView(atRow: index, makeIfNecessary: false)?.layoutSubtreeIfNeeded()
        }
        if hadKeyboard, let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView {
            FormKit.window(of: row)?.makeFirstResponder(row.textView)
        }
        rowHeightsChanged()
    }

    /// Toggles the block of `sender` (a `DetailsBlockClick`) in the message whose text it was clicked in. Its name is
    /// not the View menu's `toggleDetails(_:)`: with that name the timeline took Show Details off the menu router.
    @objc func toggleDetailsBlock(_ sender: Any?) {
        guard let toggle = sender as? DetailsBlockClick, let model, let width = layoutWidth, case let index = table.row(for: toggle.text),
            displayed.indices.contains(index), case let item = displayed[index], case .item(let identity) = item.id
        else {
            return
        }
        let layout = environment.textLayout
        layout.toggle(toggle.block, of: identity)
        guard let row = layout.textRow(for: item, width: width) else {
            return
        }
        let key = model.key
        tasks.spawn { [weak self] in
            await layout.prepare([row], in: key)
            self?.detailsLaidOut(item.id)
        }
    }

    /// The row of `id` was typeset with a block toggled: it takes its new height and its new lines.
    private func detailsLaidOut(_ id: TimelineRowID) {
        guard let model, let width = layoutWidth, let index = index(of: id) else {
            return
        }
        keepingReadingPlace(of: model) {
            rowMeasurements[id] = measure(of: displayed[index], width: width, key: model.key)
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
            reconfigure(rows: IndexSet(integer: index))
        }
        rowHeightsChanged()
    }
}
