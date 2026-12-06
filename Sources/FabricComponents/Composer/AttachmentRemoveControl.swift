package import AppKit

/// Reveals the chip's Remove action while the chip or the action has the pointer, or the action has keyboard focus.
/// The action and its disc live in `overlay`, which the chip band mounts above the chip so it can overhang the corner.
package final class AttachmentRemoveControl {
    /// The native button used for focus, tracking and activation.
    private let button: NSButton
    /// The tracking rectangle is replaced when the host changes bounds.
    private var tracking: NSTrackingArea?
    /// Whether the pointer has reached the chip.
    private var chipHovered = false
    /// Whether the pointer is on the shown action.
    private var overlayHovered = false
    /// Whether the button owns keyboard focus.
    private var isFocused = false
    /// The action and its dark disc, placed by the band over the chip's top trailing corner.
    package let overlay = RemoveOverlay()
    /// Hears when the control shows or hides, so the chip can dim its picture.
    package var revealed: ((Bool) -> Void)?

    /// The button remains mounted for key traversal even when it is transparent.
    package init(button: NSButton, disc: NSView) {
        self.button = button
        overlay.alphaValue = 0
        overlay.addSubview(disc)
        overlay.addSubview(button)
        let target = ComposerAttachmentMetrics.removeTarget
        let side = ComposerAttachmentMetrics.removeSide
        button.frame = CGRect(x: 0, y: 0, width: target, height: target)
        disc.frame = CGRect(x: (target - side) / 2, y: (target - side) / 2, width: side, height: side)
        overlay.pointerInside = { [weak self] inside in
            guard let self else { return }
            overlayHovered = inside && overlay.alphaValue > 0
            refresh()
        }
    }

    /// The target overhangs the chip's top trailing corner, its disc centred just inside it, as Slack's.
    package static func frame(in bounds: CGRect, visual: Bool) -> CGRect {
        let side = ComposerAttachmentMetrics.removeTarget
        let overhang = visual ? ComposerAttachmentMetrics.removeOverhangTrailing : ComposerAttachmentMetrics.fileRemoveOverhangTrailing
        return CGRect(
            x: bounds.maxX + overhang - side, y: bounds.minY - ComposerAttachmentMetrics.removeOverhangTop,
            width: side, height: side)
    }

    /// Tracks the visible chip.
    package func installTracking(on chip: NSView) {
        if let tracking {
            chip.removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: chip.bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow], owner: chip)
        chip.addTrackingArea(area)
        tracking = area
    }

    /// The chip converts the event once. An invisible action exposes no hover or hit area of its own.
    package func followPointer(at point: CGPoint, inside bounds: CGRect, isReachable: Bool) {
        chipHovered = isReachable && bounds.contains(point)
        refresh()
    }

    /// The pointer left the chip.
    package func pointerLeft() {
        chipHovered = false
        refresh()
    }

    /// Focus can reveal the button independently of the pointer.
    package func focusChanged(_ focused: Bool) {
        isFocused = focused
        refresh()
    }

    /// Visibility never changes keyboard admission.
    private func refresh() {
        let shown = chipHovered || overlayHovered || isFocused
        overlay.alphaValue = shown ? 1 : 0
        revealed?(shown)
    }
}

/// Remove's target and disc, mounted beside the chip in the band's document; it tells its control when the pointer is on it.
package final class RemoveOverlay: NSView {
    /// Hears the pointer enter and leave.
    var pointerInside: ((Bool) -> Void)?
    /// The tracking rectangle, replaced when the bounds change.
    private var tracking: NSTrackingArea?

    /// The band's document is flipped, and so is the overlay.
    override package var isFlipped: Bool { true }

    /// Its chip lists the action, so the band does not list it again.
    override package func accessibilityChildren() -> [Any]? { [] }

    /// A hidden action takes no click.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        alphaValue > 0 ? super.hitTest(point) : nil
    }

    /// Tracks the whole target.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer reached the target.
    override package func mouseEntered(with event: NSEvent) { pointerInside?(true) }

    /// The pointer left the target.
    override package func mouseExited(with event: NSEvent) { pointerInside?(false) }
}
