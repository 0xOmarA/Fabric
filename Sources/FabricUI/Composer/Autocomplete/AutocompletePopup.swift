internal import AppKit

/// The autocomplete popup: a borderless, non-activating panel with a list that never becomes key, so every key
/// keeps going to the composer, which forwards the popup's keys through `doCommand(by:)` (I18N-03). Off screen
/// (`SurfacePresentation.offscreen`) the panel is filled but never ordered, and the recorder notes each show and close.
final class AutocompletePopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// The panel.
    let panel: SuggestionPanel
    /// The list.
    private let table = NSTableView()
    /// The titles shown.
    private(set) var titles: [String] = []
    /// Whether the panel is ordered on screen or recorded.
    private let presentation: SurfacePresentation

    /// A hidden popup, shown as `presentation` says.
    init(presentation: SurfacePresentation) {
        self.presentation = presentation
        panel = SuggestionPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 200), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        let scroll = NSScrollView(frame: panel.contentLayoutRect)
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width, .height]
        panel.contentView = scroll
        panel.hidesOnDeactivate = true
        panel.level = .popUpMenu
    }

    /// Shows `titles` with `selected` highlighted, its top edge at the bottom of `anchor` (screen coordinates) when
    /// one is known.
    func show(_ titles: [String], selected: Int, below anchor: NSRect?) {
        self.titles = titles
        table.reloadData()
        select(selected)
        switch presentation {
        case .onScreen:
            if let anchor {
                panel.setFrameTopLeftPoint(NSPoint(x: anchor.minX, y: anchor.minY))
            }
            panel.orderFront(nil)
        case .offscreen(let recorder):
            recorder.recordShown(.autocompletePopup)
        }
    }

    /// Highlights the row at `index`.
    func select(_ index: Int) {
        guard titles.indices.contains(index) else {
            return
        }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    /// Hides the popup.
    func close() {
        titles = []
        switch presentation {
        case .onScreen:
            panel.orderOut(nil)
        case .offscreen(let recorder):
            if recorder.isVisible(.autocompletePopup) {
                recorder.recordHidden(.autocompletePopup)
            }
        }
    }

    /// The number of suggestions.
    func numberOfRows(in tableView: NSTableView) -> Int {
        titles.count
    }

    /// A suggestion's cell.
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: titles.indices.contains(row) ? titles[row] : "")
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}

/// A panel that can never become the key window.
final class SuggestionPanel: NSPanel {
    /// Never key: the composer keeps every key event.
    override var canBecomeKey: Bool { false }
    /// Never main.
    override var canBecomeMain: Bool { false }
}
