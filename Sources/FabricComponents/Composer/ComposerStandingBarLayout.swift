package import AppKit

/// Fits a C60 replacement caption and only the currently available native actions in the composer slot.
package enum ComposerStandingBarLayout {
    /// The caption and the action group share this edge inset.
    private static let inset: CGFloat = 12
    /// Consecutive actions and the caption have the same spacing.
    private static let gap: CGFloat = 8
    /// One line fits the compact bar.
    private static let compactHeight: CGFloat = 44
    /// Wrapped captions reserve a taller bar.
    private static let wrappedHeight: CGFloat = 64
    /// Caption heights above one line use the wrapped bar.
    private static let singleLine: CGFloat = 20
    /// The ordinary caption displays at most two lines.
    private static let captionCap: CGFloat = 40
    /// The usual caption weight comes from the caller's design font family.
    package static let captionSize: CGFloat = 14
    /// Initial fitting width before the composer host supplies its bounds.
    package static let initialWidth: CGFloat = 400

    /// Measures with exactly the width the caption will receive beside the available actions.
    package static func height(width: CGFloat, caption: NSAttributedString, buttonWidths: [CGFloat], extended: Bool) -> CGFloat {
        let text = captionHeight(caption, width: captionWidth(width, buttons: buttonWidths))
        if extended {
            return max(wrappedHeight, (text + 2 * inset).rounded(.up))
        }
        return text > singleLine ? wrappedHeight : compactHeight
    }

    /// Places the visible caption and the ordered actions with the same insets as measurement.
    package static func place(
        in bounds: CGRect, label: NSView, caption: NSAttributedString, buttons: [NSView], buttonWidths: [CGFloat], extended: Bool
    ) {
        let width = captionWidth(bounds.width, buttons: buttonWidths)
        let natural = captionHeight(caption, width: width)
        let height = extended ? natural : min(natural, captionCap)
        label.frame = CGRect(x: inset, y: (bounds.height - height) / 2, width: width, height: height)
        var trailing = bounds.width - inset
        let actionHeight = ComposerTextActionMetrics.height
        for (button, buttonWidth) in zip(buttons, buttonWidths).reversed() {
            trailing -= buttonWidth
            button.frame = CGRect(x: trailing, y: (bounds.height - actionHeight) / 2, width: buttonWidth, height: actionHeight)
            trailing -= gap
        }
    }

    /// The widths of the visible actions are reserved before measuring text.
    private static func captionWidth(_ width: CGFloat, buttons: [CGFloat]) -> CGFloat {
        let trailing = inset + buttons.reduce(0, +) + CGFloat(buttons.count) * gap
        return max(width - inset - trailing, 1)
    }

    /// Measures the wrapped text rather than the already truncated label cell.
    private static func captionHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        text.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height.rounded(.up)
    }
}
