package import AppKit
internal import FabricCore
package import FabricPlatform
internal import FabricPresentation

/// The one cell view of a timeline row, which exists only for Accessibility: it draws nothing, takes no clicks and is
/// no element itself; its one subview is the message's element (`TimelineMessageElement`).
///
/// An assistive application never sees a table's row views. AppKit answers it with an element of its own for each row
/// and, inside it, one for each column's cell. Where a column has no cell view, that cell element copies the row view's
/// label and lists its custom actions twice, and has no children, so a message's links, pills and replies bar cannot be
/// reached, whatever the row view's `accessibilityChildren()` returns. Where the cell has a view, AppKit shows that
/// view inside its cell element instead, and copies the view's label and actions (twice) if the view is an element;
/// this view is not one, so AppKit's cell stays empty and the message's element under it carries the label, the
/// actions once and the parts.
package final class TimelineRowCell: NSView {
    /// The reuse identifier of the timeline's cell views.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("fabric.timeline.cell")

    /// The message's element.
    package let element = TimelineMessageElement()
    /// The row view the cell is placed in, set and cleared by that row view (`didAddSubview`, `willRemoveSubview`): a
    /// cell placed in a row is never made to answer for another (`tableView(_:viewFor:row:)`).
    package internal(set) weak var placedIn: TimelineRowView?

    /// An empty cell; the table places it in its row view.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        element.frame = bounds
        element.autoresizingMask = [.width, .height]
        addSubview(element)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Framed from the top, as the row view is.
    package override var isFlipped: Bool {
        true
    }

    /// Clicks, hover and drags reach the row view's parts under the cell.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// A timeline message as Accessibility sees it: role cell (inside AppKit's empty cell, so VoiceOver reads it by its
/// label as it reads a table cell, and acceptance rows find it as before), the row view's label, actions, parts, press
/// and focus, all answered by the row view it lies in (`TimelineRowView`), which builds them when asked.
package final class TimelineMessageElement: NSView {
    /// The row view this element lies in, set by the row view when the table places the cell in it.
    package internal(set) weak var row: TimelineRowView?
    /// What the element says for a row the table has no row view for. AppKit asks the table's delegate for a cell of
    /// every row an assistive client walks, loaded or not (80,343 times in one walk of row K6), and is handed the same
    /// reused cell each time; such a cell answers its own row's words, read from the row's item, and lists no parts
    /// until the row is loaded. Without it every row not loaded answered the words and parts of the row view its reused
    /// cell had last served (row K6: rows 18 to 39 all read row 18).
    package internal(set) var standIn: TimelineRowDescription?

    /// An element; the cell gives it its frame.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Framed from the top, as the row view is, so its parts' frames read the same in both.
    package override var isFlipped: Bool {
        true
    }

    /// Clicks reach the row view's parts.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The row's label, or the words of the row the table has no row view for (`standIn`).
    package override func accessibilityLabel() -> String? {
        row?.accessibilityLabel() ?? standIn?.label
    }

    /// The current or offscreen row's shield explanation.
    package override func accessibilityHelp() -> String? {
        row?.accessibilityHelp() ?? standIn?.help
    }

    /// The row's actions, each once, each answering the assistive application before it acts
    /// (`TimelineMessageElement.afterAnswering`).
    package override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        row?.accessibilityCustomActions()?.map { action in
            let handler = action.handler
            return NSAccessibilityCustomAction(name: action.name) {
                Self.afterAnswering { _ = handler?() }
                return true
            }
        }
    }

    /// Runs `work` on the main actor's next turn, after the call of an assistive application that asked for it has
    /// answered. Opening a thread or an editor changes the window while that call waits for its answer, and the
    /// Accessibility server then reports the action as failed (AXError -25200) although it acted, which every assistive
    /// application reads as broken.
    package static func afterAnswering(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                work()
            }
        }
    }

    /// The row's parts, each with this element as its parent, while this element is the one its row view lists. A row
    /// outside what the table keeps loaded (its prepared content) lists only the parts that are controls or views (a
    /// thread root's replies, the sender's picture), not the ones it draws (its picture, its links, the failure line):
    /// to read such a row, AppKit configures a reused row view for it and sets it in the table at the row's place for
    /// the read, and for a drawn part an assistive client gets a parent element that is not equal to the element
    /// listing it (row K6: 24 pictures). A cell the delegate hands out for a loaded row it is not placed in lists
    /// none: the row's own element lists them and is their parent.
    package override func accessibilityChildren() -> [Any]? {
        guard let row, row.messageElement === self else {
            return []
        }
        let parts = row.accessibilityParts(listedBy: self)
        guard let table = row.enclosingScrollView?.documentView as? NSTableView, row.frame.intersects(table.preparedContentRect) else {
            return parts.filter { !($0 is NSAccessibilityElement) }
        }
        return parts
    }

    /// The row's press opens its thread from a Threads card, or opens its media in the viewer.
    package override func accessibilityPerformPress() -> Bool {
        row?.accessibilityPerformPress() ?? false
    }

    /// A menu while the row has one, so AppKit lists Show Menu among the element's actions: it lists that action only
    /// for a view whose `menu` is set, and refused it on this one (AXError -25206). The menu returned is an empty
    /// stand-in, never shown (`menu(for:)`). A set menu is ignored.
    package override var menu: NSMenu? {
        get { row?.hasMessageMenu == true ? Self.listsShowMenu : nil }
        set { _ = newValue }
    }

    /// The stand-in `menu` answers while the row has a menu.
    private static let listsShowMenu = NSMenu()

    /// Show Menu from an assistive application (VoiceOver's VO-Shift-M, any client's AXShowMenu): once AppKit has
    /// answered the request it asks the element for its menu with a right mouse-down of its own making, and would show
    /// what comes back. The message's menu opens instead, the items a right click shows and the hover bar's More opens,
    /// ending with who has seen it, as Slack's card under the message's top (`TimelineRowView.showMessageMenu`), which
    /// the assistive application reads row by row; AppKit is given nothing to show. No click reaches this element
    /// (`hitTest`), and a right click's menu is the row view's, so only that request asks it.
    package override func menu(for event: NSEvent) -> NSMenu? {
        row?.showMessageMenu()
        return nil
    }

    /// Lists Press when the message can open, including in a Threads card whose cell role doesn't imply Press.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's action names")
    nonisolated package override func accessibilityActionNames() -> [NSAccessibility.Action] {
        let names = super.accessibilityActionNames()
        let offersPress = MainActor.assumeIsolated { row?.offersMessagePress == true }
        return offersPress && !names.contains(.press) ? names + [.press] : names
    }

    /// Press and Show Menu dispatch to the element so the window updates after AppKit answers the client.
    /// AppKit's default Show Menu waits for a run-loop timer, which may fire after the next turn of the main queue.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request; overridden, never called")
    nonisolated package override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        let performed = MainActor.assumeIsolated {
            switch action {
            case .press: accessibilityPerformPress()
            case .showMenu: accessibilityPerformShowMenu()
            default: false
            }
        }
        if !performed {
            super.accessibilityPerformAction(action)
        }
    }

    /// Show Menu asked through the NSAccessibility method itself or a client's request (`accessibilityPerformAction`):
    /// the message's card, once the request has been answered (`afterAnswering`).
    package override func accessibilityPerformShowMenu() -> Bool {
        guard let row, row.hasMessageMenu else {
            return false
        }
        Self.afterAnswering { row.showMessageMenu() }
        return true
    }

    /// A press is offered only on a row it opens, so a text message lists no press that does nothing; Show Menu only on
    /// a row with a menu (not a day divider or the conversation's beginning).
    package override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(accessibilityPerformPress): row?.offersMessagePress == true
        case #selector(accessibilityPerformShowMenu): row?.hasMessageMenu ?? false
        default: super.isAccessibilitySelectorAllowed(selector)
        }
    }

    /// Whether accessibility focus sits on the row.
    package override func isAccessibilityFocused() -> Bool {
        row?.isAccessibilityFocused() ?? false
    }

    /// Accessibility focus set by an assistive application goes to the row, which tells the controller.
    package override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        row?.setAccessibilityFocused(accessibilityFocused)
    }
}

/// What the in-app driver reads of a message as it is drawn (`SuiteRows`): its row view's identity and configure count,
/// its label, its cell kind and whether it draws text lines, so a real-app row can tell a row kept from a row made again
/// at every frame of a send.
extension TimelineMessageElement: SuiteDrawnRow {
    /// The body as drawn, without the sender, time, or row background.
    package var suiteBodyView: NSView? {
        guard let text = row?.textView, !text.isHidden, !text.lineFrames.isEmpty else { return nil }
        return text
    }

    /// The row this element lies in, as drawn now; nil before the table places the element in a row.
    package var suiteRowState: SuiteRowState? {
        guard let row else {
            return nil
        }
        /// What the row draws, in the window.
        let drawn = row.drawnInWindow
        let timeline = (row.configuration?.handler as? TimelineViewController)?.shownTimeline
        let thread: String? =
            if case .thread(root: let root)? = timeline?.thread { root.rawValue } else { nil }
        return SuiteRowState(
            view: "\(ObjectIdentifier(row))", configurations: row.configurationCount, label: accessibilityLabel() ?? "",
            kind: row.identifier?.rawValue ?? "", textDrawn: !row.textView.isHidden && !row.textView.lineFrames.isEmpty,
            lines: drawn.lines.map { SuiteDrawnPart(name: $0.text, frame: $0.frame) },
            marks: drawn.marks.map { SuiteDrawnPart(name: $0.shape, frame: $0.frame) },
            parts: row.partsInWindow.map { SuiteDrawnPart(name: $0.name, frame: $0.frame) }, room: timeline?.room.rawValue, thread: thread,
            event: row.configuration?.item.shownEvent?.rawValue)
    }
}
