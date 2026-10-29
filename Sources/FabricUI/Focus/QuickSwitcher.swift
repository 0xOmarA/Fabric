package import AppKit
package import FabricCore
internal import FabricPresentation
internal import FabricStrings

/// The quick switcher (ES 1.8.7, 1.8.8 ⌘K; DESKTOP-05): a panel with a search field and a list of rooms.
///
/// `show(focus:)` makes the panel key and its field first responder inside the call, so when the ⌘K handler returns
/// every following key event goes to the field in order, however fast the user types; the coordinator remembers the
/// owner before it and gives focus back when the switcher closes. Results come from the source off the main actor,
/// at most 50, the previous request cancelled by each change. Up, Down, Return and Escape reach the switcher through
/// the field's `doCommand`. Off screen (`SurfacePresentation.offscreen`) the panel is never ordered: the field still
/// becomes first responder and the recorder notes the show and the close.
///
/// ```swift
/// let switcher = QuickSwitcherController(source: rooms, presentation: .onScreen)
/// switcher.show(focus: focus)          // in the ⌘K handler; typing reaches the field from the next event on
/// ```
package final class QuickSwitcherController: NSObject {
    /// The most rooms shown.
    static let limit = 50

    /// The panel.
    package let panel: QuickSwitcherPanel
    /// The search field.
    package let field = NSSearchField()
    /// The rooms list.
    private let table = NSTableView()
    /// Where rooms come from.
    private let source: any QuickSwitcherSource
    /// The running request; replaced, and so cancelled, by each change.
    private var request = ModelTasks()
    /// The number of the latest query.
    private var generation: UInt64 = 0
    /// The rooms shown.
    package private(set) var items: [QuickSwitcherItem] = []
    /// The selected row.
    package private(set) var selection = 0
    /// Hears the user's choice.
    package weak var delegate: (any QuickSwitcherDelegate)?
    /// The coordinator the switcher took focus from.
    private weak var focus: FocusCoordinator?
    /// Whether the panel is ordered on screen or recorded.
    private let presentation: SurfacePresentation

    /// A hidden switcher over `source`, shown as `presentation` says.
    package init(source: any QuickSwitcherSource, presentation: SurfacePresentation) {
        self.source = source
        self.presentation = presentation
        panel = QuickSwitcherPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        super.init()
        configure()
    }

    /// The query typed so far.
    package var query: String {
        field.stringValue
    }

    /// Shows the switcher and moves focus into its field before returning.
    package func show(focus: FocusCoordinator) {
        self.focus = focus
        field.stringValue = ""
        items = []
        table.reloadData()
        switch presentation {
        case .onScreen:
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        case .offscreen(let recorder):
            recorder.recordShown(.quickSwitcher)
        }
        focus.register(field, as: .quickSwitcher, in: panel)
        focus.push(.quickSwitcher)
    }

    /// Closes the switcher and gives focus back.
    package func close() {
        request.cancelAll()
        switch presentation {
        case .onScreen: panel.orderOut(nil)
        case .offscreen(let recorder): recorder.recordHidden(.quickSwitcher)
        }
        focus?.returnToPrevious()
        focus?.unregister(.quickSwitcher)
    }

    /// Opens the selected room.
    private func choose() {
        guard items.indices.contains(selection) else {
            return
        }
        let item = items[selection]
        close()
        delegate?.quickSwitcher(self, didChoose: item)
    }

    /// Starts a request for the field's text, cancelling the previous one.
    private func queryChanged() {
        request.cancelAll()
        request = ModelTasks()
        generation &+= 1
        let current = generation
        let text = query
        let source = self.source
        request.spawn { [weak self] in
            let found = await source.rooms(matching: text, limit: Self.limit)
            guard let self, self.generation == current, !Task.isCancelled else {
                return
            }
            self.items = Array(found.prefix(Self.limit))
            self.selection = 0
            self.table.reloadData()
            if !self.items.isEmpty {
                self.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
        }
    }

    /// Moves the selection by `offset`, wrapping.
    private func move(by offset: Int) {
        guard !items.isEmpty else {
            return
        }
        selection = ((selection + offset) % items.count + items.count) % items.count
        table.selectRowIndexes(IndexSet(integer: selection), byExtendingSelection: false)
        table.scrollRowToVisible(selection)
    }

    /// Builds the panel's content.
    private func configure() {
        field.placeholderString = L10n.quickSwitcherPlaceholder()
        field.delegate = self
        field.sendsSearchStringImmediately = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("room"))
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        let stack = NSStackView(views: [field, scroll])
        stack.orientation = .vertical
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        panel.contentView = stack
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
    }
}

/// The field's edits and commands.
extension QuickSwitcherController: NSSearchFieldDelegate {
    /// The query changed.
    package func controlTextDidChange(_ notification: Notification) {
        queryChanged()
    }

    /// Up, Down, Return and Escape belong to the switcher.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): move(by: -1)
        case #selector(NSResponder.moveDown(_:)): move(by: 1)
        case #selector(NSResponder.insertNewline(_:)): choose()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }
}

/// The rooms list.
extension QuickSwitcherController: NSTableViewDataSource, NSTableViewDelegate {
    /// The number of rooms.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    /// A room's cell.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let label = NSTextField(labelWithString: items.indices.contains(row) ? items[row].title : "")
        label.lineBreakMode = .byTruncatingTail
        return label
    }
}

/// The switcher's panel: it becomes key so the field gets the keys.
package final class QuickSwitcherPanel: NSPanel {
    /// Key, so typing reaches the field.
    override package var canBecomeKey: Bool { true }
}

/// One room the switcher offers.
nonisolated package struct QuickSwitcherItem: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its display name.
    package let title: String

    /// An item from its parts.
    package init(room: RoomId, title: String) {
        self.room = room
        self.title = title
    }
}

/// Where the switcher's rooms come from (DC's room list, ranked by the query), off the main actor.
nonisolated package protocol QuickSwitcherSource: Sendable {
    /// At most `limit` rooms matching `query`, best first; the empty query gives recent rooms.
    @concurrent func rooms(matching query: String, limit: Int) async -> [QuickSwitcherItem]
}

/// Hears the room the user chose.
package protocol QuickSwitcherDelegate: AnyObject {
    /// The user chose `item`; the switcher already closed.
    func quickSwitcher(_ switcher: QuickSwitcherController, didChoose item: QuickSwitcherItem)
}
