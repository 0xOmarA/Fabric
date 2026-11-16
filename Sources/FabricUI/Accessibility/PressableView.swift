package import AppKit

/// A view that does one thing when it is clicked and the same thing when an assistive application presses it
/// (VoiceOver's VO-Space, Voice Control's "click", Switch Control, any Accessibility client by process id): a part a
/// person operates that is no control, such as a photo tile, so it is never operable by the mouse alone (DESIGN.md
/// 3.32.4).
///
/// ```swift
/// let tile = PressableView()
/// tile.onPress = { open(photo) }
/// tile.setAccessibilityLabel("Photo from Alice")
/// ```
package class PressableView: NSView {
    /// What a click or a press does.
    package var onPress: () -> Void = {}

    /// A click does it.
    override package func mouseDown(with event: NSEvent) {
        onPress()
    }

    /// An Accessibility press does what a click does.
    override package func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }
}

/// A part a view draws but holds no view for (a grid's cell), as an accessibility element: a button named `label`,
/// framed where its parent view draws it now (`ViewDrawnFrame`), whose press does what a click on that part does. The
/// view that lists it keeps it for as long as it shows the part: an assistive application asks the element for its
/// role, name, frame and actions after it was listed, so an element made afresh for each listing is gone by then and
/// reads as nothing.
///
/// The frame is worked out when it is asked for, by the parent itself, which may be flipped and may scroll. A frame
/// handed over once in the parent's space was read from the parent's bottom: in the message box's emoji picker,
/// VoiceOver's outline, Voice Control's numbered overlay and an outside client's click at the frame's middle landed on
/// another emoji, while VoiceOver's own press still chose the right one.
///
/// `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass; assistive applications call it on
/// the main thread, where the press runs.
package nonisolated final class PressableElement: NSAccessibilityElement {
    /// What a press does.
    private let press: @MainActor () -> Void
    /// The part's rectangle in the parent's own coordinates.
    private let rect: NSRect
    /// The view that draws the part.
    private weak var parent: NSView?

    /// A button named `label` at `frame` in `parent`'s coordinates, pressed by `press`.
    @MainActor
    package init(label: String, frame: NSRect, in parent: NSView, press: @escaping @MainActor () -> Void) {
        self.press = press
        rect = frame
        self.parent = parent
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityParent(parent)
    }

    /// Where the parent draws the part on the screen now.
    override package func accessibilityFrame() -> NSRect {
        let parent = parent
        let rect = rect
        return MainActor.assumeIsolated {
            ViewDrawnFrame.onScreen(rect, of: parent)
        }
    }

    /// The press does what a click does.
    override package func accessibilityPerformPress() -> Bool {
        let press = press
        MainActor.assumeIsolated {
            press()
        }
        return true
    }

    /// Enabled: an element of the app's own (no view) answers false by default, which VoiceOver reads as "dimmed"
    /// around controls that work.
    override package func isAccessibilityEnabled() -> Bool {
        true
    }
}

/// The element an assistive application reads and presses for a table row: a view filling the row (or the cell it is
/// added to), invisible to the pointer, that carries the row's role, name, value, press and custom actions.
///
/// Out of process, AppKit serves a table's row as its own unnamed row element whose one cell is the row view (or the
/// row's cell view); a press performed on that cell runs the view's `accessibilityPerformPress` but answers the caller
/// `kAXErrorAttributeUnsupported` whatever the view returns, so VoiceOver, Voice Control and every client by process id
/// see a press that failed. A press performed on an element inside the cell answers as it should. So a row that acts
/// when pressed is read through this target, and the view hosting it is no element itself (`RowPressTarget.install`).
///
/// ```swift
/// let target = RowPressTarget()
/// target.install(in: self)
/// target.read = { [weak self] in self?.spoken }
/// target.press = { [weak self] in self?.onPress() ?? false }
/// ```
package final class RowPressTarget: NSView {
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
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The row's element.
    override package func isAccessibilityElement() -> Bool {
        true
    }

    /// The row's role.
    override package func accessibilityRole() -> NSAccessibility.Role? {
        role
    }

    /// The row's name.
    override package func accessibilityLabel() -> String? {
        read()
    }

    /// The row's value.
    override package func accessibilityValue() -> Any? {
        value()
    }

    /// The row's custom actions.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        actions()
    }

    /// The row's press.
    override package func accessibilityPerformPress() -> Bool {
        press()
    }

    /// Whether the row is expanded.
    override package func isAccessibilityExpanded() -> Bool {
        expanded() ?? false
    }

    /// Whether accessibility focus sits on the row.
    override package func isAccessibilityFocused() -> Bool {
        focused()
    }

    /// An assistive application moved its focus onto or off the row.
    override package func setAccessibilityFocused(_ accessibilityFocused: Bool) {
        onFocus(accessibilityFocused)
    }
}
