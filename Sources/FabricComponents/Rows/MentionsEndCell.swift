package import AppKit

/// A status at the end of the Mentions table with an optional older-history retry.
package final class MentionsEndCell: NSTableCellView {
    /// The measured minimum height for a one-line status (DESIGN.md 3.5.6).
    nonisolated package static let minimumHeight: CGFloat = 52
    /// Distance from the caption to the top when the retry appears below it.
    private static let top: CGFloat = 6
    /// Minimum separation of the caption and retry.
    private static let gap: CGFloat = 6
    /// Edge below a retry button.
    private static let bottom: CGFloat = 4
    /// One line of ordinary history status.
    private static let lineHeight: CGFloat = 16
    /// The inline AppKit command's usual measured height.
    private static let retryHeight: CGFloat = 20
    /// The cell padding inside the label's frame.
    private static let labelPadding: CGFloat = 4

    /// History status localized by the caller.
    package let line = NSTextField(wrappingLabelWithString: "")
    /// A separate native action which the caller connects to the current history request.
    package let retry: NSButton

    /// A passive status or a failure with a native retry button drawn as a link in `retryInk` on no plate, as the
    /// transcript's inline fixes are (V2N-22: AppKit's grey inline pill read as a disabled control).
    package init(line text: String, font: NSFont, ink: NSColor, retryTitle: String?, retryInk: NSColor = .linkColor) {
        retry = NSButton(title: retryTitle ?? "", target: nil, action: nil)
        super.init(frame: .zero)
        line.stringValue = text
        line.font = font
        line.textColor = ink
        line.alignment = .center
        line.maximumNumberOfLines = 0
        line.lineBreakMode = .byWordWrapping
        retry.isBordered = false
        LinkButtonPresentation.setTitle(retryTitle ?? "", on: retry, font: font, ink: retryInk, alignment: .center)
        retry.isHidden = retryTitle == nil
        addSubview(line)
        addSubview(retry)
    }

    /// The list owns the illustrated model and supplies the text and styling.
    package required init?(coder: NSCoder) { nil }

    /// The height the native table should reserve for this same caption and command.
    package static func height(forWidth width: CGFloat, text: String, font: NSFont, showsRetry: Bool) -> CGFloat {
        let caption = captionHeight(text: text, font: font, width: width)
        let padding = showsRetry ? top + gap + retryHeight + bottom : top * 2
        return max(minimumHeight, caption + padding)
    }

    /// Reserves as many single-line heights as the full failure text requires at this width.
    private static func captionHeight(text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let measure = max(width - ActivityCardGeometry.mentionFooterInset * 2 - labelPadding, 1)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let height = attributed.boundingRect(
            with: CGSize(width: measure, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        return max(lineHeight, ceil(height))
    }

    /// The native control and the complete reason are centered at the fitted row height.
    package override func layout() {
        super.layout()
        let inset = ActivityCardGeometry.mentionFooterInset
        let width = max(bounds.width - inset * 2, 0)
        let height = Self.captionHeight(text: line.stringValue, font: line.font ?? .systemFont(ofSize: 12), width: bounds.width)
        let y = retry.isHidden ? bounds.midY - height / 2 : bounds.maxY - Self.top - height
        line.frame = CGRect(x: bounds.minX + inset, y: y, width: width, height: height)
        let size = retry.fittingSize
        retry.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.minY + Self.bottom, width: size.width, height: size.height)
    }
}
