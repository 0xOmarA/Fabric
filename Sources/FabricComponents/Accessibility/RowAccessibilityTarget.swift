public import AppKit

/// The element an assistive application reads and presses for a table row: a view filling the row (or the cell it is
/// added to), invisible to the pointer, that carries the row's role, name, value, press and custom actions.
///
/// Out of process, AppKit serves a table's row as its own unnamed row element whose one cell is the row view (or the
/// row's cell view); a press performed on that cell runs the view's `accessibilityPerformPress` but answers the caller
/// `kAXErrorAttributeUnsupported` whatever the view returns, so VoiceOver, Voice Control and every client by process id
/// see a press that failed. A press performed on an element inside the cell answers as it should. So a row that acts
/// when pressed is read through this target, and the view hosting it is no element itself (`RowAccessibilityTarget.install`).
///
/// ```swift
/// let target = RowAccessibilityTarget()
/// target.install(in: self)
/// target.read = { [weak self] in self?.spoken }
/// target.press = { [weak self] in self?.onPress() ?? false }
/// ```
open class RowAccessibilityTarget: NSView {
    /// The role it reads as: a cell for a row a person chooses (a conversation, a result, a member, a suggestion), as the
    /// Settings list's rows read; a button for a row that runs a command (Add People); a disclosure triangle for a
    /// section header; static text for a row that only reads.
    package var role = NSAccessibility.Role.button
    /// What it reads: the row's name, read when asked, so it follows the row as it is reused.
    package var read: () -> String? = { nil }
    /// Its value, when the role has one (a disclosure triangle's state).
    package var value: () -> Any? = { nil }
    /// What a press does; answers whether it did something.
    package var press: () -> Bool = { false }
    /// The row's custom actions (a context menu's items, as VoiceOver's Actions rotor offers them).
    package var actions: () -> [NSAccessibilityCustomAction]? = { nil }
    /// Opens the row's menu as the right click's card; nil for a row with no menu, where Show Menu is not offered.
    package var showMenu: (() -> Bool)?
    /// Whether the row is expanded, for a role that expands (a section header); nil for one that does not.
    package var expanded: () -> Bool? = { nil }
    /// Whether accessibility focus sits on the row, as the host keeps it.
    package var focused: () -> Bool = { false }
    /// Told when an assistive application moves its focus onto or off the row.
    package var onFocus: (Bool) -> Void = { _ in }

    /// Fills `host`, added to it, with `host` taken out of what VoiceOver reads so the row reads once. The host must
    /// not answer a name of its own either: AppKit names the cell it makes of the host from it, and the row would read
    /// twice.
    package func install(in host: NSView) {
        frame = host.bounds
        autoresizingMask = [.width, .height]
        host.addSubview(self)
        host.setAccessibilityElement(false)
    }

    /// The pointer goes to the row under it: the target only reads and presses.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The row's element.
    override public func isAccessibilityElement() -> Bool {
        true
    }

    /// The row's role.
    override public func accessibilityRole() -> NSAccessibility.Role? {
        role
    }

    /// The row's name.
    override public func accessibilityLabel() -> String? {
        read()
    }

    /// The row's value.
    override public func accessibilityValue() -> Any? {
        value()
    }

    /// The row's custom actions.
    override public func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        actions()
    }

    /// The row's press.
    override public func accessibilityPerformPress() -> Bool {
        press()
    }

    /// A stand-in menu while the row has one, so AppKit lists Show Menu among the element's actions; never shown.
    override public var menu: NSMenu? {
        get { showMenu == nil ? nil : Self.listsShowMenu }
        set { _ = newValue }
    }

    /// The stand-in `menu` answers while the row has a menu.
    private static let listsShowMenu = NSMenu()

    /// AppKit's own Show Menu asks for a menu with a right mouse-down of its own making: the card opens instead.
    override public func menu(for event: NSEvent) -> NSMenu? {
        _ = showMenu?()
        return nil
    }

    /// Show Menu from an assistive application opens the row's card once the request has been answered.
    override public func accessibilityPerformShowMenu() -> Bool {
        guard let showMenu else {
            return false
        }
        MessageAccessibilityCell.afterResponding { _ = showMenu() }
        return true
    }

    /// Show Menu goes to the element itself, so the card opens on the next turn of the main queue.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request; overridden, never called")
    nonisolated override public func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        let performed = MainActor.assumeIsolated { action == .showMenu && accessibilityPerformShowMenu() }
        if !performed {
            super.accessibilityPerformAction(action)
        }
    }

    /// Show Menu only on a row with a menu.
    override public func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        selector == #selector(accessibilityPerformShowMenu) ? showMenu != nil : super.isAccessibilitySelectorAllowed(selector)
    }

    /// Whether the row is expanded.
    override public func isAccessibilityExpanded() -> Bool {
        expanded() ?? false
    }

    /// Whether accessibility focus sits on the row.
    override public func isAccessibilityFocused() -> Bool {
        focused()
    }

    /// An assistive application moved its focus onto or off the row.
    override public func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        onFocus(accessibilityFocused)
    }
}
