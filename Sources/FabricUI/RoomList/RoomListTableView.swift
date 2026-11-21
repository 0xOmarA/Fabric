package import AppKit
internal import FabricStrings

/// The room list's table (ES 1.8.4): fixed row heights, one column of row views, and `refusesFirstResponder`, so a
/// click selects a room without taking keyboard focus from the composer while Tab and the key-view loop still reach
/// the list for keyboard navigation.
///
/// It reports when it gains and loses keyboard focus, because keyboard focus is what freezes reorders.
package final class RoomListTableView: NSTableView {
    /// Told when the table gains or loses keyboard focus.
    package var onKeyboardFocus: (RowFocus) -> Void = { _ in }
    /// Told of Left (collapse) and Right (expand) for the focused section (DESIGN.md 3.4.3, 3.4.10); answers whether
    /// the key did something.
    package var onDisclosureKey: (SectionDisclosure) -> Bool = { _ in false }
    /// Told of Up and Down, which stop on section headers as well as rows (C33); answers whether the key did
    /// something, otherwise the table moves its selection itself.
    package var onStepKey: (RowStep) -> Bool = { _ in false }
    /// Told of Return (3.4.10): opens the conversation under the cursor, or collapses or
    /// expands the section whose header has it; answers whether the key did something.
    package var onOpenKey: () -> Bool = { false }
    /// Update, the list's action that puts it in its current order; nil offers none. Answered through the getter, which
    /// is what an outside client (VoiceOver) asks: a list set on the table never reached one (lint L44).
    package var onUpdateOrder: (() -> Void)?
    /// The list's precise gesture handler, absent on tables without swipe commands.
    var onRowSwipe: ((CGFloat, CGFloat, NSEvent.Phase, Int) -> Bool)?
    /// Closes any action strip before ordinary scrolling.
    var onOrdinaryScroll: () -> Void = {}

    /// The context menu of the row at an index (DESIGN.md 3.4.5): a secondary click, a Control-click or a two-finger
    /// click on a row opens it; nil where the row has none.
    package var rowMenu: (Int) -> NSMenu? = { _ in nil }
    /// Told when a drag leaves the table, so the list's drop look goes with it (DESIGN.md 3.4.7).
    package var onDragExit: () -> Void = {}
    /// Whether the table holds keyboard focus, tracked from its own responder calls.
    package private(set) var keyboardFocus = RowFocus.unfocused
    /// Whether AppKit is moving the list cursor in response to a key.
    package private(set) var isMovingKeyboardCursor = false
    /// Distinguishes a requested focus handoff from AppKit proposing a focus change on mouse-down.
    private var explicitlyTakingFocus = false

    /// A configured, empty table.
    package init(identifier: String) {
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

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Refuses keyboard focus offered by a mouse press and accepts it otherwise (Tab, the key-view loop, a focus
    /// coordinator): the behaviour ES 1.8.4 asks of `refusesFirstResponder`, stated here so it does not depend on how
    /// a given AppKit release reads that property for tables.
    package override var acceptsFirstResponder: Bool {
        if explicitlyTakingFocus {
            return true
        }
        return switch NSApplication.shared.currentEvent?.type {
        case .leftMouseDown?, .rightMouseDown?, .otherMouseDown?: false
        default: true
        }
    }

    /// Takes the keyboard when a conversation has no visible editor or this list was explicitly chosen.
    func takeKeyboardFocus(in window: NSWindow) -> Bool {
        explicitlyTakingFocus = true
        defer { explicitlyTakingFocus = false }
        return window.makeFirstResponder(self)
    }

    /// The menu of the row under `event`, which AppKit opens at the pointer for a secondary click (and a Control-click);
    /// nothing outside the rows.
    package override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else {
            return nil
        }
        return rowMenu(row)
    }

    /// Horizontal trackpad input slides the row. Vertical input and ordinary wheels still scroll normally.
    package override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas, let onRowSwipe {
            let eventPoint = event.locationInWindow
            let windowPoint = event.windowNumber == 0 ? FormKit.window(of: self)?.convertPoint(fromScreen: eventPoint) ?? eventPoint : eventPoint
            let point = convert(windowPoint, from: nil)
            if event.momentumPhase.isEmpty {
                if onRowSwipe(event.scrollingDeltaX, event.scrollingDeltaY, event.phase, row(at: point)) { return }
            } else if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
                return
            }
        }
        if event.scrollingDeltaY != 0 { onOrdinaryScroll() }
        super.scrollWheel(with: event)
    }

    /// A drag left the table: its drop look goes.
    package override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        onDragExit()
    }

    /// A row or a section header takes a plain click itself while the window is not the key window, where the table's
    /// own handling drops it (`SidebarFirstClick`); any other click is the table's as before.
    package override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let event, let view = responder as? NSView, view is RoomListRowView || view is SidebarSectionHeaderView,
            SidebarFirstClick.takes(event, in: view)
        {
            return true
        }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    /// Update, when the list offers it.
    package override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let onUpdateOrder else {
            return nil
        }
        return [
            NSAccessibilityCustomAction(name: L10n.roomListUpdate()) {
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
    package override func keyDown(with event: NSEvent) {
        isMovingKeyboardCursor = true
        defer { isMovingKeyboardCursor = false }
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            let handled: Bool =
                switch event.specialKey {
                case .leftArrow?: onDisclosureKey(.collapse)
                case .rightArrow?: onDisclosureKey(.expand)
                case .upArrow?: onStepKey(.up)
                case .downArrow?: onStepKey(.down)
                case .carriageReturn?, .enter?: onOpenKey()
                default: false
                }
            if handled {
                return
            }
        }
        super.keyDown(with: event)
    }

    /// Records keyboard focus arriving.
    package override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            keyboardFocus = .focused
            onKeyboardFocus(.focused)
        }
        return accepted
    }

    /// Records keyboard focus leaving.
    package override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            keyboardFocus = .unfocused
            onKeyboardFocus(.unfocused)
        }
        return accepted
    }
}

/// What Left and Right ask of a section from the keyboard.
package enum SectionDisclosure: Sendable, Equatable {
    /// Left: collapse it.
    case collapse
    /// Right: expand it.
    case expand
}

/// A step of Up or Down through the list.
package enum RowStep: Sendable, Equatable {
    /// Up: the row above.
    case up
    /// Down: the row below.
    case down
}
