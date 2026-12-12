public import AppKit

/// The room list's table (ES 1.8.4): fixed row heights, one column of row views, and `refusesFirstResponder`, so a
/// click selects a room without taking keyboard focus from the composer while Tab and the key-view loop still reach
/// the list for keyboard navigation.
///
/// It reports when it gains and loses keyboard focus, because keyboard focus is what freezes reorders.
open class SidebarListTable: NSTableView {
    /// Told when the table gains or loses keyboard focus.
    package var onFocusChanged: (Bool) -> Void = { _ in }
    /// An unmodified arrow can move through headers and rows or unfold the focused section.
    package var onArrowKey: (NSEvent.SpecialKey) -> Bool = { _ in false }
    /// Told of Return (3.4.10): opens the conversation under the cursor, or collapses or
    /// expands the section whose header has it; answers whether the key did something.
    package var onOpenKey: () -> Bool = { false }
    /// Gives the application's current key assignments first refusal while the list owns keyboard focus.
    package var onShortcutKey: (NSEvent) -> Bool = { _ in false }
    /// Update, the list's action that puts it in its current order; nil offers none. Answered through the getter, which
    /// is what an outside client (VoiceOver) asks: a list set on the table never reached one (lint L44).
    package var onUpdateOrder: (() -> Void)?
    /// The list's precise gesture handler, absent on tables without swipe commands.
    package var onRowSwipe: ((CGFloat, NSEvent.Phase, Int) -> Bool)?
    /// Closes any action strip before ordinary scrolling.
    package var onOrdinaryScroll: () -> Void = {}
    /// Space clipped above the rows by the unread capsule, inside the native scroll viewport.
    package var topScrollClearance: CGFloat = 0

    /// The context menu of the row at an index (DESIGN.md 3.4.5): a secondary click, a Control-click or a two-finger
    /// click on a row opens it; nil where the row has none.
    package var rowMenu: (Int) -> NSMenu? = { _ in nil }
    /// Opens row `index`'s menu as the app's card with its corner at a window point; true when a card opened.
    package var showRowMenu: ((Int, NSPoint) -> Bool)?
    /// Told when a drag leaves the table, so the list's drop look goes with it (DESIGN.md 3.4.7).
    package var onDragExit: () -> Void = {}
    /// Whether the table holds keyboard focus, tracked from its own responder calls.
    package private(set) var hasKeyboardFocus = false
    /// Whether AppKit is moving the list cursor in response to a key.
    package private(set) var isMovingKeyboardCursor = false
    /// Whether the pointer brought the list its focus: a click focuses the list without its keyboard ring, as macOS
    /// lists and Slack's sidebar do, and the next key the list takes shows the ring (C33).
    package private(set) var focusedByPointer = false
    /// Whether the list draws its keyboard ring: it has keyboard focus that a key, not a click, last moved.
    package var showsKeyboardRing: Bool {
        hasKeyboardFocus && !focusedByPointer
    }
    /// Distinguishes a requested focus handoff from AppKit proposing one on mouse-down.
    private var explicitlyTakingFocus = false
    /// The application name of the optional reorder action.
    private let updateTitle: String?
    /// Whether a supplied row takes the first click of a non-key window.
    package var routesFirstClick: (NSResponder, NSEvent) -> Bool = { _, _ in false }

    private enum ScrollDirection {
        case deciding(horizontal: CGFloat, verticalTravel: CGFloat)
        case vertical
        case swipe(row: Int)
    }

    private var scrollDirection = ScrollDirection.vertical
    private var swipeOwnsMomentum = false

    /// A configured, empty table.
    package init(identifier: String, updateTitle: String? = nil) {
        self.updateTitle = updateTitle
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        style = .plain
        intercellSpacing = .zero
        usesAutomaticRowHeights = false
        columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        allowsEmptySelection = true
        allowsMultipleSelection = false
        allowsTypeSelect = true
        refusesFirstResponder = true
    }

    /// Conversation lists draw their own plates and keep ordinary typing with the composer.
    package func useConversationAppearance() {
        backgroundColor = .clear
        selectionHighlightStyle = .regular
        allowsTypeSelect = false
    }

    /// Views are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Refuses keyboard focus offered by a mouse press and accepts it otherwise (Tab, the key-view loop, a focus
    /// coordinator): the behaviour ES 1.8.4 asks of `refusesFirstResponder`, stated here so it does not depend on how
    /// a given AppKit release reads that property for tables.
    public override var acceptsFirstResponder: Bool {
        if explicitlyTakingFocus {
            return true
        }
        return switch NSApplication.shared.currentEvent?.type {
        case .leftMouseDown?, .rightMouseDown?, .otherMouseDown?: false
        default: true
        }
    }

    /// Takes the keyboard when a conversation has no editor or this list was explicitly chosen.
    package func takeKeyboardFocus(in window: NSWindow) -> Bool {
        explicitlyTakingFocus = true
        defer { explicitlyTakingFocus = false }
        return window.makeFirstResponder(self)
    }

    /// The menu of the row under `event` for a secondary click (and a Control-click): the app's card at the pointer where
    /// one opens, leaving AppKit nothing to show, else AppKit's menu; nothing outside the rows.
    public override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else {
            return nil
        }
        if let showRowMenu, showRowMenu(row, event.locationInWindow) {
            return nil
        }
        return rowMenu(row)
    }

    /// Horizontal trackpad input slides the row. Vertical input and ordinary wheels still scroll normally.
    public override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas, let onRowSwipe, routeSwipe(event, to: onRowSwipe) {
            return
        }
        if event.scrollingDeltaY != 0 { onOrdinaryScroll() }
        super.scrollWheel(with: event)
    }

    public override func scrollRowToVisible(_ row: Int) {
        if topScrollClearance > 0, row >= 0, row < numberOfRows, let scroll = enclosingScrollView {
            let frame = rect(ofRow: row)
            if frame.minY < scroll.documentVisibleRect.minY + topScrollClearance {
                let top = max(0, frame.minY - topScrollClearance)
                scrollToVisible(CGRect(x: frame.minX, y: top, width: frame.width, height: frame.maxY - top))
                return
            }
        }
        super.scrollRowToVisible(row)
    }

    /// Requires clear horizontal travel before claiming a gesture, then keeps its direction until the fingers lift.
    private func routeSwipe(_ event: NSEvent, to swipe: (CGFloat, NSEvent.Phase, Int) -> Bool) -> Bool {
        guard event.momentumPhase.isEmpty else { return swipeOwnsMomentum }
        let phase = event.phase
        guard !phase.isEmpty, !phase.contains(.mayBegin) else { return false }
        if phase.contains(.began) {
            scrollDirection = .deciding(horizontal: 0, verticalTravel: 0)
            swipeOwnsMomentum = false
        }
        let finishing = !phase.intersection([.ended, .cancelled]).isEmpty
        defer { if finishing { scrollDirection = .vertical } }

        switch scrollDirection {
        case .vertical:
            return false
        case .swipe(let row):
            _ = swipe(event.scrollingDeltaX, phase, row)
            return true
        case .deciding(let horizontal, let verticalTravel):
            guard !finishing else { return false }
            let horizontal = horizontal + event.scrollingDeltaX
            let vertical = verticalTravel + abs(event.scrollingDeltaY)
            if abs(horizontal) >= 12, abs(horizontal) >= 2 * vertical {
                let eventPoint = event.locationInWindow
                let point = event.windowNumber == 0 ? eventWindow?.convertPoint(fromScreen: eventPoint) ?? eventPoint : eventPoint
                let row = self.row(at: convert(point, from: nil))
                let tookSwipe = swipe(horizontal, .began, row)
                scrollDirection = tookSwipe ? .swipe(row: row) : .vertical
                swipeOwnsMomentum = tookSwipe
                return tookSwipe
            }
            scrollDirection = vertical >= 8 ? .vertical : .deciding(horizontal: horizontal, verticalTravel: vertical)
            return false
        }
    }

    /// Resolves an attached window without reading a potentially stale native view pointer.
    private var eventWindow: NSWindow? {
        NSApp?.windows.first { $0.contentView.map { isDescendant(of: $0) } ?? false }
    }

    /// A drag left the table: its drop look goes.
    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        onDragExit()
    }

    /// A row or a section header takes a plain click itself while the window is not the key window, where the table's
    /// own handling drops it (`SidebarFirstClick`); any other click is the table's as before.
    public override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let event, routesFirstClick(responder, event) {
            return true
        }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    /// Update, when the list offers it.
    public override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let onUpdateOrder, let updateTitle else {
            return nil
        }
        return [
            NSAccessibilityCustomAction(name: updateTitle) {
                onUpdateOrder()
                return true
            }
        ]
    }

    // No `accessibilityChildren` override: AppKit serves a table's rows to VoiceOver as rows of its own, each holding
    // the row view as its cell, which reads through its `RowPressTarget`. A table that answered its row views as its
    // children read as an empty table out of process (`AccessibilityAudit` walks tables as AppKit serves them).

    /// Up and Down step through rows and section headers, Left collapses the focused section and Right expands it,
    /// Return opens the row or toggles the header under the cursor; every other key is the table's.
    public override func keyDown(with event: NSEvent) {
        movingKeyboardCursor { handleKey(event) }
    }

    /// A shortcut handled by the window can move the cursor before AppKit calls keyDown on the table.
    /// Tell the selection delegate that both paths move the highlight without opening the conversation.
    package func movingKeyboardCursor(_ action: () -> Void) {
        let previous = isMovingKeyboardCursor
        focusedByPointer = false
        isMovingKeyboardCursor = true
        defer { isMovingKeyboardCursor = previous }
        action()
    }

    private func handleKey(_ event: NSEvent) {
        if onShortcutKey(event) { return }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            let handled: Bool =
                switch event.specialKey {
                case let key? where key == .leftArrow || key == .rightArrow || key == .upArrow || key == .downArrow: onArrowKey(key)
                case .carriageReturn?, .enter?: onOpenKey()
                default: false
                }
            if handled {
                return
            }
        }
        super.keyDown(with: event)
    }

    /// A click in the list: the focus it brings draws no keyboard ring.
    public override func mouseDown(with event: NSEvent) {
        notePointerPress()
        isTrackingPress = true
        defer {
            isTrackingPress = false
            didTrackClick()
        }
        super.mouseDown(with: event)
    }

    /// Native mouse tracking can run the event loop while the original row is held.
    package private(set) var isTrackingPress = false

    /// Lets the host restore the row cursor after native selection or dragging ends.
    package var didTrackClick: () -> Void = {}

    /// A pointer press reached the list: until the next key it takes, its focus draws no keyboard ring.
    package func notePointerPress() {
        focusedByPointer = true
    }

    /// Records keyboard focus arriving, and whether a pointer press brought it.
    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            let pointer: Set<NSEvent.EventType> = [
                .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp,
            ]
            focusedByPointer = NSApplication.shared.currentEvent.map { pointer.contains($0.type) } ?? false
            hasKeyboardFocus = true
            onFocusChanged(true)
        }
        return accepted
    }

    /// Records keyboard focus leaving.
    public override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            hasKeyboardFocus = false
            onFocusChanged(false)
        }
        return accepted
    }
}
