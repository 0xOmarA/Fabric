package import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricSync

/// A message edited in place (DESIGN.md C61, Slack's `message-actions/033`): the editor stands in the message's row, over
/// its name and body, its box's top level with the avatar's and its edge on the text column; the row takes the editor's
/// height and Slack's yellow across its whole width and height; the avatar stays in its column. The editor's cover lies in the clip view above the table, in the table's
/// coordinates, so it scrolls with its row and no row view is ever drawn over it, and it is placed again each time the
/// table tiles its rows; VoiceOver finds the editor as the last part of the edited message. As Slack does,
/// the list scrolls the edited row into view when the editor opens and each time it grows, so typing never goes into a
/// box out of sight; a list following the newest message keeps following it while the row grows or shrinks.
extension TimelineViewController {
    /// The box's top above the avatar's top: none, the two level as Slack's are (`message-actions/033`).
    static let inlineEditRaise: CGFloat = 0
    /// The space under the box to the row's bottom.
    static let inlineEditBottom: CGFloat = 8

    /// Shows `editor` in the row of `event`, replacing an editor shown before, and scrolls the row into view; whether the
    /// row is shown.
    @discardableResult
    package func showInlineEditor(_ editor: InlineEditorView, for event: EventId, from composer: NSView? = nil) -> Bool {
        guard let index = TimelineItem.index(ofRow: .item(.event(event)), in: displayed) else {
            return false
        }
        finishInlineEditHeight()
        let pinned = isPinnedToLiveEdge
        let source = inlineEditSource(composer) ?? inlineEditBodyInWindow(at: index)
        cancelInlineDeparture()
        let cover = InlineEditCover(
            editor: editor, textColumn: TimelineRowMetrics.textLeading - TimelineRowMetrics.avatarGap / 2,
            background: FabricColor.color(.cardBackground), highlight: FabricColor.color(.composerEditRow))
        let item = displayed[index].id
        let previous = inlineEdit?.item
        inlineEdit?.cover.removeFromSuperview()
        inlineEdit = InlineEditPlacement(item: item, cover: cover)
        scrollView.contentView.addSubview(cover, positioned: .above, relativeTo: table)
        listEditorInItsRow()
        table.onTile = { [weak self] in
            self?.placeInlineEditor()
        }
        hideHoverBar()
        if let previous, previous != item {
            remeasure(previous)
        }
        applyInlineEditHeight(pinned: pinned, animated: true)
        cover.enter(fromWindow: source, motion: inlineEditMotion)
        return true
    }

    /// Takes the editor away; its row takes its message's height again, and a list following the newest message keeps
    /// following it.
    package func hideInlineEditor(toward composer: NSView? = nil) {
        guard let inlineEdit else {
            return
        }
        let pinned = isPinnedToLiveEdge
        let startingHeight = rowMeasurements[inlineEdit.item]?.height
        let leaving = inlineEdit.cover.departingEditor()
        cancelInlineEditHeight()
        cancelInlineDeparture()
        self.inlineEdit = nil
        inlineEdit.cover.removeFromSuperview()
        table.onTile = {}
        listEditorInItsRow()
        remeasure(inlineEdit.item, startingHeight: startingHeight, pinned: pinned)
        if pinned {
            scrollToLiveEdge()
        }
        if let leaving {
            let original = inlineEditSource(composer) ?? index(of: inlineEdit.item).flatMap(inlineEditBodyInWindow(at:))
            depart(leaving, towards: original)
        }
    }

    /// The actual body rectangle the person was editing, in the window before or after the row was fitted; none while
    /// the table does not hold that row yet (an edit restored as `displayed` changes, before the table took the rows).
    private func inlineEditBodyInWindow(at index: Int) -> CGRect? {
        guard index < table.numberOfRows,
            let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView, !row.textView.isHidden
        else { return nil }
        return row.textView.convert(row.textView.bounds, to: nil)
    }

    /// The window preferences decide between C61's 250 ms geometry and 150 ms opacity.
    private var inlineEditMotion: InlineEditMotion {
        let fadesOnly = environment.options.options.motion == .reduced
        return .init(duration: fadesOnly ? MotionToken.quick.seconds : MotionToken.standard.seconds, fadesOnly: fadesOnly)
    }

    /// Retires only the editor's passive image, with no second placement of the native control.
    private func depart(_ departure: InlineEditDeparture, towards original: CGRect?) {
        let motion = inlineEditMotion
        fadingInlineEdit = departure
        let clock = environment.clock
        let deadline = clock.now().advanced(by: .seconds(motion.duration))
        departure.leave(
            in: scrollView.contentView, toWindow: original, motion: motion,
            wait: { try await clock.sleep(until: deadline) }
        ) { [weak self, weak departure] in
            guard let self, self.fadingInlineEdit === departure else { return }
            self.fadingInlineEdit = nil
        }
    }

    /// Drops a disappearing editor when navigation or another edit takes ownership.
    func cancelInlineDeparture() {
        fadingInlineEdit?.cancel()
        fadingInlineEdit = nil
    }

    /// Reads a composer frame only when it belongs to the same mounted timeline's window.
    private func inlineEditSource(_ composer: NSView?) -> CGRect? {
        guard let composer, let window = FormKit.window(of: view), FormKit.window(of: composer) === window,
            !composer.isHiddenOrHasHiddenAncestor
        else { return nil }
        return composer.convert(composer.bounds, to: nil)
    }

    /// Gives each loaded row view the editor when it is the edited row, so the message's element lists the editor
    /// among its parts, and takes it from the others.
    func listEditorInItsRow() {
        table.enumerateAvailableRowViews { view, row in
            guard let view = view as? TimelineRowView else {
                return
            }
            view.inlineEditor = displayed.indices.contains(row) && displayed[row].id == inlineEdit?.item ? inlineEdit?.cover.editor : nil
        }
    }

    /// The editor shown, if any.
    package var inlineEditor: InlineEditorView? {
        inlineEdit?.cover.editor
    }

    /// The edited row's index among the rows shown, while its row is shown.
    private var inlineEditRow: Int? {
        guard let inlineEdit else {
            return nil
        }
        return displayed.firstIndex { $0.id == inlineEdit.item }
    }

    /// Whether the edited message is going away: its row shows a removed message, a removal of it is on its way, or it
    /// is no message any more. An edit of it would send an `m.replace` of a removed event, so its host ends the edit. A row
    /// that is merely out of the loaded window is not going away.
    package var inlineEditedMessageIsGone: Bool {
        guard let inlineEdit, let item = displayed.first(where: { $0.id == inlineEdit.item }) else {
            return false
        }
        switch item.content {
        case .message(let message): return message.header.pendingRedaction != .none
        default: return true
        }
    }

    /// The editor's height changed (its text took or gave back a line): its row takes the new height and stays in view.
    package func inlineEditorHeightChanged() {
        cancelInlineEditHeight()
        applyInlineEditHeight(pinned: isPinnedToLiveEdge)
    }

    /// Gives the edited row the editor's height, keeps a list that was `pinned` to the newest message pinned, places the
    /// editor and scrolls the row into view.
    private func applyInlineEditHeight(pinned: Bool, animated: Bool = false) {
        guard let item = inlineEdit?.item, let height = measuredInlineEditorHeight(of: item), let index = index(of: item) else {
            return
        }
        let start = rowMeasurements[item]?.height ?? table.rect(ofRow: index).height
        if animated {
            changeInlineEditHeight(of: item, from: start, to: height, pinned: pinned, revealsEditor: true)
        } else {
            placeInlineEditHeight(height, at: index, pinned: pinned, revealsEditor: true)
        }
    }

    /// Advances actual table geometry, so neighboring rows and pointer targets move together.
    private func changeInlineEditHeight(of item: TimelineRowID, from start: CGFloat, to target: CGFloat, pinned: Bool, revealsEditor: Bool) {
        guard let index = index(of: item) else { return }
        let motion = inlineEditMotion
        guard !motion.fadesOnly, abs(target - start) >= 1, FormKit.window(of: view)?.isVisible == true else {
            placeInlineEditHeight(target, at: index, pinned: pinned, revealsEditor: revealsEditor)
            return
        }
        inlineEditHeightChange = InlineEditHeightChange(item: item, height: start, target: target)
        placeInlineEditHeight(start, at: index, pinned: pinned, revealsEditor: revealsEditor)
        let clock = environment.clock
        let started = clock.now()
        let deadline = started.advanced(by: .seconds(motion.duration))
        inlineEditHeightTask = tasks.spawnCancellable { [weak self] in
            while !Task.isCancelled {
                do {
                    try await clock.sleep(until: min(deadline, clock.now().advanced(by: .milliseconds(16))))
                } catch {
                    return
                }
                let now = clock.now()
                let elapsed = started.duration(to: now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                let finished = now >= deadline
                let height = finished ? target : motion.height(from: start, to: target, elapsed: seconds)
                guard !Task.isCancelled, self?.advanceInlineEditHeight(height, of: item, finished: finished, revealsEditor: revealsEditor) == true else {
                    return
                }
            }
        }
    }

    /// Installs a measured step and keeps either the same reading position or the live end.
    private func advanceInlineEditHeight(_ height: CGFloat, of item: TimelineRowID, finished: Bool, revealsEditor: Bool) -> Bool {
        guard inlineEditHeightChange?.item == item, let index = index(of: item) else {
            cancelInlineEditHeight()
            return false
        }
        inlineEditHeightChange?.height = height
        placeInlineEditHeight(height, at: index, pinned: isPinnedToLiveEdge, revealsEditor: revealsEditor)
        guard !Task.isCancelled else { return false }
        if finished {
            inlineEditHeightChange = nil
            inlineEditHeightTask = nil
        }
        return !finished
    }

    /// Applies a height before placing the row and restoring the viewport that was reading it.
    private func placeInlineEditHeight(_ height: CGFloat, at index: Int, pinned: Bool, revealsEditor: Bool) {
        let item = displayed[index].id
        let oldRow = table.rect(ofRow: index)
        let top = scrollView.contentView.documentVisibleRect.minY
        rowMeasurements[item]?.height = height
        if oldRow.height != height {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
            table.placeRowViews(afterUpdate: true)
            if pinned {
                scrollToLiveEdge()
            } else if !revealsEditor, oldRow.maxY <= top {
                scroll(toY: top + table.rect(ofRow: index).height - oldRow.height)
            }
        }
        placeInlineEditor()
        if revealsEditor { revealInlineEditor(at: index) }
    }

    /// Ends the geometry transition before a new scroll or viewport resize begins.
    func finishInlineEditHeight() {
        guard let change = inlineEditHeightChange else { return }
        cancelInlineEditHeight()
        if let index = index(of: change.item) {
            placeInlineEditHeight(change.target, at: index, pinned: isPinnedToLiveEdge, revealsEditor: false)
        }
    }

    /// Cancels a row transition when navigation or a new edit takes ownership.
    func cancelInlineEditHeight() {
        inlineEditHeightTask?.cancel()
        inlineEditHeightTask = nil
        inlineEditHeightChange = nil
    }

    /// Scrolls the least that shows the edited row whole: its top at the viewport's top when it lies above or is taller
    /// than the viewport, else its bottom (the box's Cancel and Save) at the viewport's bottom when it lies below.
    private func revealInlineEditor(at index: Int) {
        let row = table.rect(ofRow: index)
        let visible = scrollView.contentView.documentVisibleRect
        if row.minY < visible.minY || row.height > visible.height {
            scroll(toY: row.minY)
        } else if row.maxY > visible.maxY {
            scroll(toY: row.maxY - visible.height)
        }
    }

    /// The edited row's height: the editor's at the width it is about to take, from the avatar's top, with Slack's space
    /// under the box; `nil` for every other row.
    func inlineEditHeight(of item: TimelineRowID) -> CGFloat? {
        if let change = inlineEditHeightChange, change.item == item { return change.height }
        return measuredInlineEditorHeight(of: item)
    }

    /// The native editor's settled height at the transcript's measured width.
    private func measuredInlineEditorHeight(of item: TimelineRowID) -> CGFloat? {
        guard let inlineEdit else {
            return nil
        }
        guard inlineEdit.item == item else {
            return nil
        }
        let rows = NSScrollView.contentSize(
            forFrameSize: scrollView.frame.size, horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self, borderType: scrollView.borderType,
            controlSize: .regular, scrollerStyle: scrollView.scrollerStyle
        ).width
        let editor = inlineEdit.cover.editor.height(cardHeight: max(scrollView.frame.height, 1), width: Self.inlineEditorFrame(inRowWidth: rows).width)
        return TimelineRowMetrics.runTop - Self.inlineEditRaise + editor + Self.inlineEditBottom
    }

    /// The editor's leading edge and width in a row `width` wide: its box's edge on the text column, as Slack's stands
    /// (`message-actions/033`), to Slack's 24 pt trailing margin.
    static func inlineEditorFrame(inRowWidth width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let leading = TimelineRowMetrics.textLeading
        return (leading, max(width - leading - InlineEditorView.trailingMargin, 1))
    }

    /// Frames the cover over its row and the editor from the row's text column to the pane's trailing margin, as Slack's
    /// edit box runs; hides them while the row is not in the list (it scrolled out of the loaded window, another
    /// timeline shows, or the rows are measured again at a new width). An editor that had the keyboard focus when its
    /// row went takes it back when the row returns, unless something else took the focus meanwhile.
    func placeInlineEditor() {
        guard let inlineEdit else {
            return
        }
        let cover = inlineEdit.cover
        let composer = cover.editor.composer
        guard let index = displayed.firstIndex(where: { $0.id == inlineEdit.item }) else {
            if !cover.isHidden {
                // Hiding the cover takes the keyboard focus from the editor inside it; it goes back when the row does.
                // The window holds it meanwhile: AppKit passes a hidden first responder's focus on along the key-view
                // loop (DESIGN.md 3.32.5), which would leave it in another control the editor cannot take it back from.
                let focused = composer.window?.firstResponder === composer.textView
                cover.refocus = focused
                if focused {
                    composer.window?.makeFirstResponder(nil)
                }
                cover.isHidden = true
            }
            return
        }
        let row = table.rect(ofRow: index)
        if cover.isHidden {
            cover.isHidden = false
            if cover.refocus, let window = composer.window, window.firstResponder === window {
                window.makeFirstResponder(composer.textView)
            }
            cover.refocus = false
        }
        inlineEdit.cover.frame = row.offsetBy(dx: table.frame.minX, dy: table.frame.minY)
        let place = Self.inlineEditorFrame(inRowWidth: row.width)
        let height = inlineEdit.cover.editor.height(cardHeight: max(scrollView.frame.height, 1), width: place.width)
        let top = TimelineRowMetrics.runTop - Self.inlineEditRaise
        inlineEdit.cover.editor.frame = LayoutMirror(width: row.width, direction: inlineEdit.cover.userInterfaceLayoutDirection)(
            CGRect(x: place.x, y: top, width: place.width, height: height))
        inlineEdit.cover.needsDisplay = true
    }

    /// Measures the row of `item` again at the current width, as it is shown when not edited.
    private func remeasure(_ item: TimelineRowID, startingHeight: CGFloat? = nil, pinned: Bool = false) {
        guard let model, let width = layoutWidth, let index = displayed.firstIndex(where: { $0.id == item }) else {
            return
        }
        let measurement = measure(of: displayed[index], width: width, key: model.key)
        rowMeasurements[item] = measurement
        if let startingHeight {
            rowMeasurements[item]?.height = startingHeight
            changeInlineEditHeight(of: item, from: startingHeight, to: measurement.height, pinned: pinned, revealsEditor: false)
        } else {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
        }
    }
}

/// A row preserves one height while the viewport advances the editor transition.
struct InlineEditHeightChange {
    /// The row (stable even if another message arrives).
    let item: TimelineRowID
    /// The currently measured height.
    var height: CGFloat
    /// The settled height after the edit opens or closes.
    let target: CGFloat
}

/// The edited row and the view over it.
struct InlineEditPlacement {
    /// The row.
    let item: TimelineRowID
    /// The view over it.
    let cover: InlineEditCover<InlineEditorView>
}
