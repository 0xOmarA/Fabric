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
