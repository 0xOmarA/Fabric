import AppKit

/// Shows popovers of an account's contacts without its scope.
@MainActor
final class Contacts: NSViewController {
    /// Shows the popovers.
    func show(_ popover: NSPopover, from anchor: NSView, card: NSViewController) {
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
        present(card, asPopoverRelativeTo: anchor.bounds, of: anchor, preferredEdge: .minY, behavior: .transient)
    }
}
