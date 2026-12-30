public import AppKit

/// A loaded transcript row's live accessibility data.
@MainActor
package protocol MessageAccessibilitySource: AnyObject {
    /// The row as spoken by an assistive application.
    func accessibilityLabel() -> String?
    /// Explanation associated with this row.
    func accessibilityHelp() -> String?
    /// The row's installed accessibility actions.
    func accessibilityCustomActions() -> [NSAccessibilityCustomAction]?
    /// Binds a deferred action to the message that offered it, even when the table reuses its views.
    func forCurrentMessage(_ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void
    /// The parts the host is currently able to expose.
    func messageAccessibilityChildren(of element: MessageAccessibilityCell) -> [Any]
    /// Whether the message can be opened.
    var offersMessagePress: Bool { get }
    /// Runs the row's primary accessibility action.
    func accessibilityPerformPress() -> Bool
    /// Whether a context menu is available.
    var hasMessageMenu: Bool { get }
    /// Opens the row's menu.
    func showMessageMenu()
    /// Whether an assistive app currently focuses the row.
    func isAccessibilityFocused() -> Bool
    /// Sets the row's accessibility focus.
    func setAccessibilityFocused(_ focused: Bool)
}

/// The accessibility element of a transcript row, which keeps its label and actions while the row's view is unloaded.
open class MessageAccessibilityCell: FlippedProgrammaticView {
    /// The row whose current accessibility actions and label this cell exposes.
    package weak var source: (any MessageAccessibilitySource)?
    /// The label of an offscreen row without a loaded view.
    package var placeholderLabel: String?
    /// The help of an offscreen row without a loaded view.
    package var placeholderHelp: String?

    /// An element; the cell gives it its frame.
    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    /// Clicks reach the row view's parts.
    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The live row's label or the description held while its view is offscreen.
    public override func accessibilityLabel() -> String? {
        source?.accessibilityLabel() ?? placeholderLabel
    }

    /// The current or offscreen row's shield explanation.
    public override func accessibilityHelp() -> String? {
        source?.accessibilityHelp() ?? placeholderHelp
    }

    /// The row's actions, each once, each answering the assistive application before it acts
    /// (`MessageAccessibilityCell.afterResponding`).
    public override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let source else { return nil }
        return source.accessibilityCustomActions()?.map { action in
            let handler = action.handler
            let perform = source.forCurrentMessage { _ = handler?() }
            return NSAccessibilityCustomAction(name: action.name) {
                Self.afterResponding(perform)
                return true
            }
        }
    }

    /// Runs `work` on the main actor's next turn, after the call of an assistive application that asked for it has
    /// answered. Opening a thread or an editor changes the window while that call waits for its answer, and the
    /// Accessibility server then reports the action as failed (AXError -25200) although it acted, which every assistive
    /// application reads as broken.
    nonisolated package static func afterResponding(_ work: @escaping @MainActor () -> Void) {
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
    public override func accessibilityChildren() -> [Any]? {
        source?.messageAccessibilityChildren(of: self) ?? []
    }

    /// The row's press opens its thread from a Threads card, or opens its media in the viewer.
    public override func accessibilityPerformPress() -> Bool {
        source?.accessibilityPerformPress() ?? false
    }

    /// A menu while the row has one, so AppKit lists Show Menu among the element's actions: it lists that action only
    /// for a view whose `menu` is set, and refused it on this one (AXError -25206). The menu returned is an empty
    /// stand-in, never shown (`menu(for:)`). A set menu is ignored.
    public override var menu: NSMenu? {
        get { source?.hasMessageMenu == true ? Self.listsShowMenu : nil }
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
    public override func menu(for event: NSEvent) -> NSMenu? {
        source?.showMessageMenu()
        return nil
    }

    /// Lists Press when the message can open, including in a Threads card whose cell role doesn't imply Press.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's action names")
    nonisolated public override func accessibilityActionNames() -> [NSAccessibility.Action] {
        let names = super.accessibilityActionNames()
        let offersPress = MainActor.assumeIsolated { source?.offersMessagePress == true }
        return offersPress && !names.contains(.press) ? names + [.press] : names
    }

    /// Press and Show Menu dispatch to the element so the window updates after AppKit answers the client.
    /// AppKit's default Show Menu waits for a run-loop timer, which may fire after the next turn of the main queue.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request; overridden, never called")
    nonisolated public override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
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
    /// the message's card, once the request has been answered (`afterResponding`).
    public override func accessibilityPerformShowMenu() -> Bool {
        guard let source, source.hasMessageMenu else {
            return false
        }
        Self.afterResponding(source.forCurrentMessage { source.showMessageMenu() })
        return true
    }

    /// A press is offered only on a row it opens, so a text message lists no press that does nothing; Show Menu only on
    /// a row with a menu (not a day divider or the conversation's beginning).
    public override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(accessibilityPerformPress): source?.offersMessagePress == true
        case #selector(accessibilityPerformShowMenu): source?.hasMessageMenu ?? false
        default: super.isAccessibilitySelectorAllowed(selector)
        }
    }

    /// Whether accessibility focus sits on the row.
    public override func isAccessibilityFocused() -> Bool {
        source?.isAccessibilityFocused() ?? false
    }

    /// Accessibility focus set by an assistive application goes to the row, which tells the controller.
    public override func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        source?.setAccessibilityFocused(accessibilityFocused)
    }
}
