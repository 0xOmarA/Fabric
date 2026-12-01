package import AppKit

/// Reveals the chip's Remove action while the chip has the pointer or the action has keyboard focus.
package final class AttachmentRemoveControl {
    /// The native button used for focus, tracking and activation.
    private let button: NSButton
    /// The tracking rectangle is replaced when the host changes bounds.
    private var tracking: NSTrackingArea?
    /// Whether the pointer has reached the chip or its already visible button.
    private var isHovered = false
    /// Whether the button owns keyboard focus.
    private var isFocused = false

    /// The button remains mounted for key traversal even when it is transparent.
    package init(button: NSButton) {
        self.button = button
        button.alphaValue = 0
    }

    /// Places the entire control at the chip's top trailing corner.
    package func layout(in bounds: CGRect) {
        button.frame = Self.frame(in: bounds)
    }

    /// The 20 pt target sits entirely inside the chip.
    package static func frame(in bounds: CGRect) -> CGRect {
        let side = ComposerAttachmentMetrics.removeSide
        let inset = ComposerAttachmentMetrics.removeInset
        return CGRect(x: bounds.maxX - side - inset, y: bounds.minY + inset, width: side, height: side)
    }

    /// Tracks the visible chip.
    package func installTracking(on chip: NSView) {
        if let tracking {
            chip.removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(
            rect: chip.bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow],
            owner: chip)
        chip.addTrackingArea(area)
        tracking = area
    }

    /// The chip converts the event once. An invisible action exposes no hover or hit area of its own.
    package func followPointer(at point: CGPoint, inside bounds: CGRect, isReachable: Bool) {
        isHovered = isReachable && bounds.contains(point)
        refresh()
    }

    /// The pointer left the chip and the entire button.
    package func pointerLeft() {
        isHovered = false
        refresh()
    }

    /// Focus can reveal the button independently of the pointer.
    package func focusChanged(_ focused: Bool) {
        isFocused = focused
        refresh()
    }

    /// Visibility never changes keyboard admission.
    private func refresh() {
        button.alphaValue = isHovered || isFocused ? 1 : 0
    }
}
