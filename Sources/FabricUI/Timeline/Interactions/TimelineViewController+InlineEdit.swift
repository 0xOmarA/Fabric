internal import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricSync
internal import FabricStore
internal import FabricTextLayout

/// A message edited in place (DESIGN.md C61, Slack's `message-actions/033`): the editor stands in the message's row, over
/// its name and body, its box's top level with the avatar's and its edge on the text column; the row takes the editor's
/// height and keeps any pin label above the editor. The editor's cover lies in the clip view above the table, in the table's
/// coordinates, so it scrolls with its row and no row view is ever drawn over it, and it is placed again each time the
/// table tiles its rows; VoiceOver finds the editor as the last part of the edited message. As Slack does,
/// the list scrolls the edited row into view when the editor opens and each time it grows, so typing never goes into a
/// box out of sight; a list following the newest message keeps following it while the row grows or shrinks. A saved
/// edit's editor stays over its row until the row shows the save (the queued edit's local echo), and the two change
/// places with the focus's move to the composer in one frame.
extension TimelineViewController {
    /// The space under the box to the row's bottom.
    static let inlineEditBottom: CGFloat = 8
    /// The longest a saved edit's editor waits for its row to show the save. The rows show the queued edit as soon as the
    /// timeline reads it, an update after the save; past the wait the row shows its message as the store has it.
    package static let inlineSaveWait = Duration.seconds(1)

    /// A saved edit can stay drawn until its echo arrives, but it accepts no more input.
    package var activeEditor: InlineEditor? {
        guard let editor = inlineEdit?.editor, !editor.saved else { return nil }
        return editor
    }

    package func editInPlace(_ message: EditableMessage, from composer: ComposerController, formatting: ComposerFormattingPreference) {
        guard let key = model?.key, key == composer.draftKey else { return }
        if let editor = activeEditor, editor.timeline == key, editor.message.target == message.target {
            composer.window?.makeFirstResponder(editor.composer.textView)
            return
        }
        closeActiveEdit()
        guard let item = displayed.first(where: { message.identifies($0) }) else { return }
        let editor = InlineEditor(message: message, from: composer, formatting: formatting, in: key)
        install(editor, in: item)
        editor.view.focusNewEdit(in: composer.window)
    }

    /// Leaving a room or thread preserves typed changes, including a save still in flight.
    package func leaveInlineEdit() {
        guard let editor = activeEditor else { return }
        if editor.hasChanges {
            // A sidebar click can have moved first responder to the list already.
            editor.resumeFocus = editor.view.wasWriting && editor.composer.textView.isEditable
            parkedEdits[editor.timeline] = editor
        }
        closeActiveEdit()
    }

    /// The composer was replaced by a standing bar. The account can no longer send here.
    package func discardInlineEdit(for composer: ComposerController?) {
        closeActiveEdit()
        if let key = composer?.draftKey {
            parkedEdits[key] = nil
        }
    }

    package func forgetEdits(of account: AccountKey) {
        parkedEdits = parkedEdits.filter { $0.key.account != account }
    }

    /// Removal ends an active edit. A parked edit waits for its own timeline and message to return.
    package func refreshInlineEditor(for composer: ComposerController) {
        // A model can deliver its first rows before the pane replaces the previous composer.
        guard let key = model?.key, key == composer.draftKey else { return }
        if activeEditor?.timeline == key, inlineEditedMessageIsGone { closeActiveEdit() }
        guard inlineEdit == nil,
            let editor = parkedEdits[key], let item = displayed.first(where: { editor.message.identifies($0) || $0.answers(to: .item(editor.message.target)) })
        else { return }
        parkedEdits[key] = nil
        guard editor.isEditing, editor.message.identifies(item) else { return }
        if let event = item.editableEvent {
            guard model?.hidesRemovedMessage(event) != true else { return }
            editor.accepted(as: event)
        }
        editor.reattach(to: composer)
        install(editor, in: item)
        resumeInlineEdit()
    }

    /// The edit and the ordinary draft share a timeline key. A fast return must distinguish them before
    /// either one appears, even if the message is removed before the first rows arrive.
    package func returningEdit(for key: TimelineKey) -> ComposerController? {
        guard let editor = parkedEdits[key], editor.resumeFocus, editor.isEditing else { return nil }
        return editor.composer
    }

    /// The rows and the conversation focus can arrive in either order. Move only the initial focus
    /// on the new composer, preserving the existing editor's native selection and undo stack.
    package func resumeInlineEdit() {
        guard let editor = activeEditor, editor.resumeFocus, let origin = editor.composer.editOrigin,
            let window = origin.window, window.firstResponder === origin.textView else { return }
        editor.resumeFocus = false
        let field = editor.composer.textView
        guard !origin.changedByPerson, !origin.textView.hasMarkedText(), editor.isEditing,
            let root = window.contentView, field.isDescendant(of: root), field.isEditable, !field.isHiddenOrHasHiddenAncestor else { return }
        window.makeFirstResponder(field)
    }

    private func closeActiveEdit() {
        guard let editor = activeEditor else { return }
        editor.close()
        hideInlineEditor()
    }

    private func install(_ editor: InlineEditor, in row: TimelineItem) {
        if case .outgoing(let echo) = row.content, echo.recorded { editor.recorded(echo.transaction) }
        editor.onEnd = { [weak self, weak editor] in
            guard let self, let editor, self.inlineEdit?.editor === editor else { return }
            editor.close()
            if editor.saved {
                self.hideInlineEditorOnceSaved()
            } else {
                self.hideInlineEditor()
                self.focusOrigin(of: editor)
            }
        }
        editor.view.heightChanged = { [weak self, weak editor] in
            guard let self, let editor, self.inlineEdit?.editor === editor else { return }
            self.inlineEditorHeightChanged()
        }
        editor.onDeleteRequested = { [weak self, weak editor] event in
            guard let self, let editor, self.activeEditor === editor, self.model?.key == editor.timeline,
                let item = TimelineItem.row(.item(.event(event)), in: self.displayed)
            else { return }
            self.actions?.perform(.delete, on: item, in: editor.timeline)
        }
        let pinned = isPinnedToLiveEdge
        let cover = InlineEditCover(
            editor: editor.view, textColumn: TimelineRowMetrics.textLeading - TimelineRowMetrics.avatarGap / 2,
            background: FabricColor.color(.cardBackground))
        let item = row.id
        let previous = inlineEdit?.item
        inlineEdit?.deadline?.cancel()
        inlineEdit?.cover.removeFromSuperview()
        inlineEdit = InlineEditPlacement(editor: editor, item: item, cover: cover, opened: row.content)
        scrollView.contentView.addSubview(cover, positioned: .below, relativeTo: readMarkerLabel)
        listEditorInItsRow()
        table.onTile = { [weak self] in
            self?.placeInlineEditor()
        }
        hideHoverBar()
        if let previous, previous != item {
            remeasure(previous)
        }
        applyInlineEditHeight(pinned: pinned)
    }

    /// Takes the editor away; its row takes its message's height again, and a list following the newest message keeps
    /// following it.
    private func hideInlineEditor() {
        guard let inlineEdit else {
            return
        }
        let pinned = isPinnedToLiveEdge
        removeInlineEditor()
        remeasure(inlineEdit.item, pinned: pinned)
        if pinned {
            scrollToLiveEdge()
        }
    }

    /// Keep the editor in place until the local echo can replace it in one frame. Only return focus
    /// to the original composer if the user has not moved it elsewhere.
    private func hideInlineEditorOnceSaved() {
        guard let placement = inlineEdit else { return }
        guard let row = displayed.first(where: { $0.id == placement.item }), Self.showsSameEdit(row.content, as: placement.opened) else {
            hideInlineEditor()
            return
        }
        placement.cover.takesInput = false
        let clock = environment.clock
        let deadline = clock.now().advanced(by: Self.inlineSaveWait)
        inlineEdit?.deadline = tasks.spawnCancellable { [weak self, weak editor = placement.editor] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            guard let self, let editor, self.inlineEdit?.editor === editor, !Task.isCancelled else { return }
            self.hideInlineEditor()
        }
    }

    /// Called by `apply` with the rows it is about to show, before it measures them: a saved edit's editor whose row now
    /// shows the save, or is no longer among them, goes, so the row takes its new text and height in that same update.
    func releaseSavedInlineEdit(arriving target: [TimelineItem]) {
        guard let placement = inlineEdit, placement.editor.saved else {
            return
        }
        if let row = target.first(where: { $0.id == placement.item }), Self.showsSameEdit(row.content, as: placement.opened) {
            return
        }
        removeInlineEditor()
    }

    /// Takes away a saved edit's editor still waiting for its row: the rows it waited on go (another timeline, or none).
    func dropSavedInlineEdit() {
        if inlineEdit?.editor.saved == true {
            removeInlineEditor()
        }
    }

    /// Takes the editor and its cover away, leaving the row's height to the caller.
    private func removeInlineEditor() {
        guard let inlineEdit else {
            return
        }
        inlineEdit.deadline?.cancel()
        let composer = inlineEdit.editor.composer
        let focused = composer.window.map { $0.firstResponder === composer.textView || $0.firstResponder === $0 } ?? false
        self.inlineEdit = nil
        inlineEdit.cover.removeFromSuperview()
        let view = inlineEdit.editor.view
        if view.wasWriting { view.formatting.setWriter(nil, in: composer.window) }
        table.onTile = {}
        listEditorInItsRow()
        if focused, inlineEdit.editor.saved { focusOrigin(of: inlineEdit.editor) }
    }

    private func focusOrigin(of editor: InlineEditor) {
        guard model?.key == editor.timeline, let origin = editor.composer.editOrigin, !origin.textView.isHiddenOrHasHiddenAncestor else { return }
        origin.window?.makeFirstResponder(origin.textView)
    }

    /// Whether `content` shows what `opened` showed, as far as an edit's save changes a row: a message's text, its author's
    /// paragraph breaks kept for editing and its edit mark; any other row's whole content.
    static func showsSameEdit(_ content: TimelineItemContent, as opened: TimelineItemContent) -> Bool {
        guard case .message(let now) = content, case .message(let then) = opened else {
            return content == opened
        }
        return now.document == then.document && now.editingBody == then.editingBody && now.header.edit == then.header.edit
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

    /// Whether the edited message is going away: its row shows a removed message, a removal of it is on its way, or it
    /// is no message any more. An edit of it would send an `m.replace` of a removed event, so its host ends the edit. A row
    /// that is merely out of the loaded window is not going away.
    private var inlineEditedMessageIsGone: Bool {
        guard let inlineEdit else { return false }
        let editor = inlineEdit.editor
        if let event = editor.message.event, model?.hidesRemovedMessage(event) == true { return true }
        guard let item = displayed.first(where: { $0.id == inlineEdit.item }) else { return false }
        guard editor.message.identifies(item) else { return true }
        if let event = item.editableEvent {
            editor.accepted(as: event)
        } else if case .outgoing(let echo) = item.content, echo.recorded {
            editor.recorded(echo.transaction)
        }
        return false
    }

    /// The editor's height changed (its text took or gave back a line): its row takes the new height and stays in view.
    package func inlineEditorHeightChanged() {
        applyInlineEditHeight(pinned: isPinnedToLiveEdge)
    }

    /// Gives the edited row the editor's height, keeps a list that was `pinned` to the newest message pinned, places the
    /// editor and scrolls the row into view.
    func applyInlineEditHeight(pinned: Bool, revealsEditor: Bool = true) {
        guard let item = inlineEdit?.item, let index = index(of: item), let height = inlineEditHeight(of: displayed[index]) else {
            return
        }
        placeInlineEditHeight(height, at: index, pinned: pinned, revealsEditor: revealsEditor)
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
    func inlineEditHeight(of item: TimelineItem) -> CGFloat? {
        guard let inlineEdit, inlineEdit.item == item.id else { return nil }
        // The table already accounts for the current scrollbar and content insets. A hypothetical
        // scroll view can differ by a scrollbar's width and would rewrap the live field during measurement.
        let rows = table.bounds.width
        let editor = inlineEdit.cover.editor.height(cardHeight: max(scrollView.frame.height, 1), width: Self.inlineEditorFrame(inRowWidth: rows).width)
        return TimelineRowMetrics.lead(of: item, scale: previewScale) + TimelineRowMetrics.avatarTop + editor + Self.inlineEditBottom
    }

    /// The editor's leading edge and width in a row `width` wide: its box's edge on the text column, as Slack's stands
    /// (`message-actions/033`), to the text column's end.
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
        cover.frame = table.convert(row, to: scrollView.contentView)
        let neighbor = [index - 1, index + 1].first { displayed.indices.contains($0) && displayed[$0].id == .readMarker }
        cover.unreadLabel = neighbor.map { unreadLabelFrame(at: $0, in: cover) } ?? .null
        let place = Self.inlineEditorFrame(inRowWidth: row.width)
        let item = displayed[index]
        let pinned = TimelineRowHeader.header(of: item.content)?.pinned ?? .notPinned
        cover.rowTint = TimelineRowLines.backgroundTint(pinned: pinned, thread: threadOpening(for: item)).map { FabricColor.color($0) }
        let lead = TimelineRowMetrics.lead(of: item, scale: previewScale)
        cover.headingHeight = lead + TimelineRowMetrics.runTop
        let top = lead + TimelineRowMetrics.avatarTop
        let height = max(0, row.height - top - Self.inlineEditBottom)
        inlineEdit.cover.editor.frame = LayoutMirror(width: row.width, direction: inlineEdit.cover.userInterfaceLayoutDirection)(
            CGRect(x: place.x, y: top, width: place.width, height: height))
        inlineEdit.cover.needsDisplay = true
    }

    /// Measures the row of `item` again at the current width, as it is shown when not edited, and gives the row that
    /// height at once, keeping the reading position (or the newest message, when `pinned`).
    private func remeasure(_ item: TimelineRowID, pinned: Bool = false) {
        guard let model, let width = layoutWidth, let index = displayed.firstIndex(where: { $0.id == item }) else {
            return
        }
        // Live resizing skips the message under the editor. Fit both its text and the reply preview
        // before uncovering the row, including Cancel and saves that don't produce a new event.
        let row = displayed[index]
        let layout = environment.textLayout
        let prepared = layout.textRow(for: row, width: width).map { layout.prepareTextNow($0, in: model.key) }
        let measurement = measure(of: row, width: width, key: model.key, preparedHeight: prepared?.measurement.height)
        let shown = rowMeasurements[item]?.height
        rowMeasurements[item] = measurement
        if let shown {
            rowMeasurements[item]?.height = shown
            placeInlineEditHeight(measurement.height, at: index, pinned: pinned, revealsEditor: false)
        } else {
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
        }
        if let view = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView,
           !view.reflow(row, prepared: prepared, measurement: measurement, columnWidth: CGFloat(width.points)),
           let configuration = configuration(at: index) {
            view.configure(configuration)
        }
    }
}

/// The edited row and the view over it.
struct InlineEditPlacement {
    let editor: InlineEditor
    let item: TimelineRowID
    let cover: InlineEditCover<InlineEditorView>
    /// What the row showed when the editor opened over it, which a saved edit's row changes.
    let opened: TimelineItemContent
    var deadline: ModelTask?
}

private extension EditableMessage {
    func identifies(_ row: TimelineItem) -> Bool {
        if let event { return row.editableEvent == event }
        guard row.id == .item(target) else { return false }
        if case .outgoing(let echo) = row.content {
            return echo.kind == .message && echo.media == nil && echo.heldAct == nil
        }
        return row.editableEvent != nil
    }
}
