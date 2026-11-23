package import AppKit

/// Availability shared by the file menu and the actions on its card.
package struct OriginalFileActionState {
    /// The explanation while the original is being prepared.
    private let pendingReason: String?

    /// A pending action names when it will become available.
    package init(pendingReason: String?) {
        self.pendingReason = pendingReason
    }

    /// Whether the original action can be taken now.
    package var enabled: Bool { pendingReason == nil }

    /// Presents the same reason to a pointer and to assistive technology.
    package func apply(to button: NSButton, title: String) {
        button.isEnabled = enabled
        button.toolTip = pendingReason ?? title
        button.setAccessibilityHelp(pendingReason)
        button.cell?.setAccessibilityHelp(pendingReason)
    }

    /// The native menu keeps the action visible while it explains the wait.
    package func apply(to item: NSMenuItem) {
        item.isEnabled = enabled
        item.subtitle = pendingReason
    }
}
