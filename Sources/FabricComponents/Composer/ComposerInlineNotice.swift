package import AppKit

/// The recovery line below an inline message editor keeps the native draft intact.
package final class ComposerInlineNotice {
    /// The failed-save message starts below the editing controls.
    nonisolated package static let gap: CGFloat = 8
    /// One line of the compact warning.
    nonisolated package static let lineHeight: CGFloat = 18
    /// The symbol slot aligns with the text's first line.
    private static let glyphSide: CGFloat = 16
    /// The symbol and its warning text have a distinct gap.
    private static let glyphGap: CGFloat = 6
    /// The fitted line needs a little extra room above the measured text.
    private static let lineTolerance: CGFloat = 2
    /// The inline row keeps two lines visible and exposes the rest on hover.
    private static let maximumLines = 2

    /// The warning mark precedes the native label.
    package let glyph = NSImageView()
    /// The error message and its visible typography.
    package let sentence = NSTextField(wrappingLabelWithString: "")
    /// The same font measures and displays the warning.
    private let font: NSFont

    /// Uses the same warning icon and ink as the conversation's notice band.
    package init(image: NSImage?, glyphInk: NSColor, font: NSFont, ink: NSColor) {
        self.font = font
        glyph.image = image
        glyph.contentTintColor = glyphInk
        glyph.setAccessibilityElement(false)
        glyph.cell?.setAccessibilityElement(false)
        sentence.font = font
        sentence.textColor = ink
        sentence.maximumNumberOfLines = Self.maximumLines
        sentence.lineBreakMode = .byWordWrapping
        sentence.cell?.truncatesLastVisibleLine = true
        sentence.setAccessibilityRole(.staticText)
        sentence.cell?.setAccessibilityRole(.staticText)
        glyph.isHidden = true
        sentence.isHidden = true
    }

    /// The warning sits with the editor's existing parts.
    package func install(in view: NSView) {
        view.addSubview(glyph)
        view.addSubview(sentence)
    }

    /// Measures one or two lines at the width the editor is about to take.
    package func height(for text: String, width: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let needed = inkHeight(text, width: width)
        let lines = needed > Self.lineHeight + Self.lineTolerance ? Self.maximumLines : 1
        return Self.gap + CGFloat(lines) * Self.lineHeight
    }

    /// Places both native views and makes the full sentence reachable when it would otherwise be truncated.
    package func place(below boxHeight: CGFloat, width: CGFloat, height: CGFloat) {
        sentence.isHidden = height == 0
        glyph.isHidden = sentence.isHidden
        guard !sentence.isHidden else { return }
        let y = boxHeight + Self.gap
        let inset = ComposerFieldMetrics.textInset
        let bodyHeight = height - Self.gap
        let glyphTop = y + (Self.lineHeight - Self.glyphSide) / 2
        glyph.frame = CGRect(x: inset, y: glyphTop, width: Self.glyphSide, height: Self.glyphSide)
        sentence.frame = CGRect(x: Self.textLeading, y: y, width: textWidth(width), height: bodyHeight)
        sentence.toolTip = inkHeight(sentence.stringValue, width: width) > bodyHeight + Self.lineTolerance ? sentence.stringValue : nil
    }

    /// The body begins after the warning mark.
    private static let textLeading = ComposerFieldMetrics.textInset + glyphSide + glyphGap

    /// The visible body width follows the same measurement and placement.
    private func textWidth(_ width: CGFloat) -> CGFloat {
        max(width - Self.textLeading - ComposerFieldMetrics.textInset, 0)
    }

    /// Measures the warning's copy without asking its truncated label.
    private func inkHeight(_ text: String, width: CGFloat) -> CGFloat {
        let size = CGSize(width: max(textWidth(width), 1), height: .greatestFiniteMagnitude)
        return NSAttributedString(string: text, attributes: [.font: font])
            .boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading]).height
    }
}
