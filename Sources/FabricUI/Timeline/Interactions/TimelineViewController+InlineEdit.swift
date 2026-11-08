package import AppKit
package import FabricCore
internal import FabricPresentation
internal import FabricSync

/// A message edited in place (DESIGN.md C61, Slack's `composer/047`): the editor stands in the message's row, over its
/// name and body, from the top of the avatar to Cancel and Save Changes; the row takes the editor's height and Slack's
/// faint row tint; the avatar stays in its column. The editor's cover lies in the clip view above the table, in the
/// table's coordinates, so it scrolls with its row and no row view is ever drawn over it, and it is placed again each
/// time the table tiles its rows. As Slack does, the list scrolls the edited row into view when the editor opens and
/// each time it grows, so typing never goes into a box out of sight; a list following the newest message keeps following
/// it while the row grows or shrinks.
extension TimelineViewController {
    /// The box's top above the avatar's top, as Slack raises it.
    static let inlineEditRaise: CGFloat = 2
    /// The space under Cancel and Save Changes to the row's bottom.
    static let inlineEditBottom: CGFloat = 10

    /// Shows `editor` in the row of `event`, replacing an editor shown before, and scrolls the row into view; whether the
    /// row is shown.
    @discardableResult
    package func showInlineEditor(_ editor: InlineEditorView, for event: EventId) -> Bool {
        guard let index = displayed.firstIndex(where: { $0.id == .item(.event(event)) }) else {
            return false
        }
        let pinned = isPinnedToLiveEdge
        let cover = InlineEditCover(editor: editor)
        let item = displayed[index].id
        let previous = inlineEdit?.item
        inlineEdit?.cover.removeFromSuperview()
        inlineEdit = InlineEditPlacement(item: item, cover: cover)
        scrollView.contentView.addSubview(cover, positioned: .above, relativeTo: table)
        table.onTile = { [weak self] in
            self?.placeInlineEditor()
        }
        hideHoverBar()
        if let previous, previous != item {
            remeasure(previous)
        }
        applyInlineEditHeight(pinned: pinned)
        return true
    }

    /// Takes the editor away; its row takes its message's height again, and a list following the newest message keeps
    /// following it.
    package func hideInlineEditor() {
        guard let inlineEdit else {
            return
        }
        let pinned = isPinnedToLiveEdge
        self.inlineEdit = nil
        inlineEdit.cover.removeFromSuperview()
        table.onTile = {}
        remeasure(inlineEdit.item)
        if pinned {
            scrollToLiveEdge()
        }
    }

    /// The editor shown, if any.
    package var inlineEditor: InlineEditorView? {
        inlineEdit?.cover.editor
    }

    /// The editor's height changed (its text took or gave back a line): its row takes the new height and stays in view.
    package func inlineEditorHeightChanged() {
        applyInlineEditHeight(pinned: isPinnedToLiveEdge)
    }

    /// Gives the edited row the editor's height, keeps a list that was `pinned` to the newest message pinned, places the
    /// editor and scrolls the row into view.
    private func applyInlineEditHeight(pinned: Bool) {
        guard let inlineEdit, let height = inlineEditHeight(of: inlineEdit.item), let index = displayed.firstIndex(where: { $0.id == inlineEdit.item })
        else {
            return
        }
        heights[inlineEdit.item] = height
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
        if pinned {
            scrollToLiveEdge()
        }
        placeInlineEditor()
        revealInlineEditor(at: index)
    }

    /// Scrolls the least that shows the edited row whole: its top at the viewport's top when it lies above or is taller
    /// than the viewport, else its bottom (Cancel and Save Changes) at the viewport's bottom when it lies below.
    private func revealInlineEditor(at index: Int) {
        let row = table.rect(ofRow: index)
        let visible = scrollView.contentView.documentVisibleRect
        if row.minY < visible.minY || row.height > visible.height {
            scroll(toY: row.minY)
        } else if row.maxY > visible.maxY {
            scroll(toY: row.maxY - visible.height)
        }
    }

    /// The edited row's height: the editor's, raised to the avatar's top, with Slack's space under the buttons; `nil` for
    /// every other row.
    func inlineEditHeight(of item: TimelineRowID) -> CGFloat? {
        guard let inlineEdit, inlineEdit.item == item else {
            return nil
        }
        let editor = inlineEdit.cover.editor.height(cardHeight: max(scrollView.frame.height, 1))
        return TimelineRowMetrics.runTop - Self.inlineEditRaise + editor + Self.inlineEditBottom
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
                cover.refocus = composer.window?.firstResponder === composer.textView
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
        let leading = TimelineRowMetrics.textLeading
        let width = max(row.width - leading - TimelineRowMetrics.trailingInset, 1)
        let height = inlineEdit.cover.editor.height(cardHeight: max(scrollView.frame.height, 1))
        let top = TimelineRowMetrics.runTop - Self.inlineEditRaise
        inlineEdit.cover.editor.frame = CGRect(x: leading, y: top, width: width, height: height)
    }

    /// Measures the row of `item` again at the current width, as it is shown when not edited.
    private func remeasure(_ item: TimelineRowID) {
        guard let model, let width = layoutWidth, let index = displayed.firstIndex(where: { $0.id == item }) else {
            return
        }
        heights[item] = height(of: displayed[index], width: width, key: model.key)
        table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
    }
}

/// The edited row and the view over it.
struct InlineEditPlacement {
    /// The row.
    let item: TimelineRowID
    /// The view over it.
    let cover: InlineEditCover
}

/// The view over an edited row: Slack's faint neutral tint across the row (`composerEditRow`), opaque from the text
/// column on so the message's own name and body don't show around the editor, with the editor inside.
final class InlineEditCover: NSView {
    /// The editor.
    let editor: InlineEditorView
    /// Whether the editor had the keyboard focus when the cover was hidden, so it takes it back when shown.
    var refocus = false

    /// A cover holding `editor`.
    init(editor: InlineEditorView) {
        self.editor = editor
        super.init(frame: .zero)
        addSubview(editor)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Rows count from the top, as the table does.
    override var isFlipped: Bool {
        true
    }

    /// The card under the text column, then the row tint across the row.
    override func draw(_ dirtyRect: NSRect) {
        let column = TimelineRowMetrics.textLeading - TimelineRowMetrics.avatarGap / 2
        FabricColor.color(.cardBackground).setFill()
        CGRect(x: column, y: 0, width: max(bounds.width - column, 0), height: bounds.height).fill()
        FabricColor.color(.composerEditRow).setFill()
        bounds.fill(using: .sourceOver)
    }

    /// The editor, and nothing behind it takes clicks over the cover.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in the clip view's coordinates, which share the cover's orientation.
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        guard bounds.contains(local) else {
            return nil
        }
        return editor.hitTest(local) ?? self
    }

    /// The editor is the cover's one accessibility child.
    override func accessibilityChildren() -> [Any]? {
        [editor]
    }
}
