package import AppKit

/// The autocomplete popup: a borderless, non-activating panel with a list that never becomes key, so every key
/// keeps going to the composer, which forwards the popup's keys through `doCommand(by:)` (I18N-03). Off screen
/// (`SurfacePresentation.offscreen`) the panel is filled and sized but never ordered, and the recorder notes each show
/// and close.
final class AutocompletePopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// The panel.
    let panel: SuggestionPanel
    /// The list.
    private let table = NSTableView()
    /// The list's scroll view, inside the panel's 6 pt top and bottom padding.
    private let list = NSScrollView()
    /// The panel's rounded surface.
    private let surface = ComposerFillView(fill: .floatingPillOpaque, radius: SuggestionPlacement.radius, edge: .hairline)
    /// The titles shown.
    private(set) var titles: [String] = []
    /// Whether the panel is ordered on screen or recorded.
    private let presentation: SurfacePresentation

    /// A hidden popup, shown as `presentation` says.
    init(presentation: SurfacePresentation) {
        self.presentation = presentation
        panel = SuggestionPanel(
            contentRect: NSRect(x: 0, y: 0, width: SuggestionPlacement.width, height: 200), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: true)
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.rowHeight = SuggestionPlacement.rowHeight
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        column.resizingMask = .autoresizingMask
        list.documentView = table
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.drawsBackground = false
        list.autoresizingMask = [.width, .height]
        surface.layer?.masksToBounds = true
        surface.addSubview(list)
        panel.contentView = surface
        layOutList()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.level = .popUpMenu
    }

    /// Shows `titles` with `selected` highlighted, at `placement` (screen coordinates) when one is known.
    func show(_ titles: [String], selected: Int, at placement: SuggestionPlacement) {
        self.titles = titles
        if let frame = placement.frame {
            panel.setFrame(frame, display: true)
        }
        layOutList()
        table.reloadData()
        select(selected)
        switch presentation {
        case .onScreen:
            panel.orderFront(nil)
        case .offscreen(let recorder):
            recorder.recordShown(.autocompletePopup)
        }
    }

    /// The list fills the panel's surface inside the padding, its one column as wide as the list.
    private func layOutList() {
        let bounds = surface.bounds
        list.frame = bounds.insetBy(dx: 0, dy: min(SuggestionPlacement.padding, bounds.height / 2))
        table.sizeLastColumnToFit()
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
        SuggestionCell(title: titles.indices.contains(row) ? titles[row] : "")
    }
}

/// One suggestion's row: its title 12 pt in from either side, centred, laid out at whatever width the list gives it.
final class SuggestionCell: NSView {
    /// The title.
    let label: NSTextField

    /// A row showing `title`.
    init(title: String) {
        label = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        label.lineBreakMode = .byTruncatingTail
        label.font = FabricFont.font(size: 14, weight: .regular, design: .standard)
        addSubview(label)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The title across the row inside 12 pt insets.
    override func layout() {
        super.layout()
        label.frame = CGRect(x: 12, y: (bounds.height - 18) / 2, width: max(bounds.width - 24, 0), height: 18)
    }
}

/// Where the autocomplete panel sits (DESIGN.md 3.11.9): its bottom edge 6 pt above the composer's glass, so it never
/// covers the composer; its leading edge 12 pt before the caret, kept inside the composer's width; 320 pt wide, or
/// 380 pt for commands, never wider than the composer; up to eight 32 pt rows before it scrolls. Without the composer's
/// frame it hangs below the caret's line.
nonisolated package struct SuggestionPlacement: Sendable, Equatable {
    /// The panel's frame on screen, when the caret or the composer is known.
    package let frame: CGRect?

    /// The panel's width for people, conversations and emoji.
    package static let width: CGFloat = 320
    /// The panel's width for commands.
    package static let commandWidth: CGFloat = 380
    /// A row's height.
    package static let rowHeight: CGFloat = 32
    /// The rows shown before the list scrolls.
    package static let visibleRows = 8
    /// The panel's corner radius.
    package static let radius: CGFloat = 12
    /// The list's inset at the panel's top and bottom.
    package static let padding: CGFloat = 6
    /// The panel's bottom edge above the composer's top edge.
    package static let gap: CGFloat = 6

    /// The placement for `rows` results with the caret at `caret` over a composer at `composer` (screen coordinates,
    /// y up).
    package init(caret: CGRect?, composer: CGRect?, rows: Int, commands: Bool) {
        let height = CGFloat(min(max(rows, 1), Self.visibleRows)) * Self.rowHeight + 2 * Self.padding
        let wanted = commands ? Self.commandWidth : Self.width
        if let composer {
            let width = min(wanted, composer.width)
            let leading = (caret?.minX ?? composer.minX + 12) - 12
            let x = min(max(leading, composer.minX), composer.maxX - width)
            frame = CGRect(x: x, y: composer.maxY + Self.gap, width: width, height: height)
        } else if let caret {
            frame = CGRect(x: caret.minX, y: caret.minY - height, width: wanted, height: height)
        } else {
            frame = nil
        }
    }
}

/// A panel that can never become the key window.
final class SuggestionPanel: NSPanel {
    /// Never key: the composer keeps every key event.
    override var canBecomeKey: Bool { false }
    /// Never main.
    override var canBecomeMain: Bool { false }
}
