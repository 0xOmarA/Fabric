package import AppKit

/// Placement of button titles beside text.
extension NSButton {
    /// The title's first baseline measured down from the top of the button.
    package var contentTitleBaselineFromTop: CGFloat {
        let titleRect = cell?.titleRect(forBounds: bounds) ?? bounds
        let top = isFlipped ? titleRect.minY - bounds.minY : bounds.maxY - titleRect.maxY
        return top + firstBaselineOffsetFromTop
    }
}
