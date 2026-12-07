internal import AppKit
internal import FabricComponents
internal import FabricPresentation
internal import FabricTextLayout

/// A click on a `details` block's summary in a message opens the block, a second click closes it (ES 1.7.2, the
/// `RegionTarget.disclosure` region): the message's text reaches the timeline through the responder chain, the layout
/// toggles the block for that message, and its row is typeset again off the main actor and takes its new height in one
/// anchored update, so the message read keeps its place and a list pinned to the newest message stays pinned.
extension TimelineViewController {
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
            RowHeightChange.commit {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
                reconfigure(rows: IndexSet(integer: index))
            }
        }
        rowHeightsChanged()
    }
}
