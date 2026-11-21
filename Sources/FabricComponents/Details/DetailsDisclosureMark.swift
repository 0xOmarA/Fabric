package import AppKit

/// The measured navigation mark of a profile disclosure.
package final class DetailsDisclosureMark: NSImageView {
    /// The leading symbol size specified for the profile's disclosure.
    package static let side: CGFloat = 15

    /// A non-interactive symbol read as part of the disclosure's title and count.
    package init(image: NSImage?) {
        super.init(frame: .zero)
        self.image = image
        imageScaling = .scaleProportionallyUpOrDown
        setAccessibilityElement(false)
        cell?.setAccessibilityElement(false)
    }

    /// Profile rows provide the mark together with their text.
    package required init?(coder: NSCoder) { nil }

    /// The same slot is reserved for every appearance.
    override package var intrinsicContentSize: CGSize { CGSize(width: Self.side, height: Self.side) }
}
