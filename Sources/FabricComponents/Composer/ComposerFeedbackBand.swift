package import AppKit

/// C56 feedback geometry for composer warnings and trust messages.
package enum ComposerFeedbackBand {
    /// The glyph in a 16 pt slot.
    package static let glyphSide: CGFloat = 13
    /// Space before an available link action.
    private static let linkGap: CGFloat = 12
    /// Trust and notice reserve the same pitch as their sentence wraps.
    private nonisolated static let firstLineHeight: CGFloat = 36
    /// Extra lines take the measured feedback line pitch.
    private nonisolated static let linePitch: CGFloat = 16
    /// A notice that takes more space is displayed as two lines.
    private static let noticeWrapHeight: CGFloat = 20
    /// The printed band is capped at two lines. The full sentence remains available on hover.
    nonisolated package static let maximumNoticeLines = 2

    /// The band's height including the separator.
    nonisolated package static func height(lines: Int, most: Int) -> CGFloat {
        firstLineHeight + CGFloat(min(max(lines, 1), most) - 1) * linePitch
    }

    /// The content width after reserving room for a link and dismiss when available.
    package static func captionWidth(in width: CGFloat, link: NSView? = nil, dismiss: NSView? = nil) -> CGFloat {
        let linkWidth = link.flatMap { $0.isHidden ? nil : $0.intrinsicContentSize.width + linkGap } ?? 0
        let closeWidth = dismiss.flatMap { $0.isHidden ? nil : ComposerReplyMetrics.closeSide + ComposerReplyMetrics.gap } ?? 0
        return max(width - textLeading - ComposerFieldMetrics.textInset - linkWidth - closeWidth, 0)
    }

    /// Measures the notice at the same width it takes in the band.
    package static func noticeLines(_ text: NSAttributedString, width: CGFloat) -> Int {
        noticeHeight(text, width: max(captionWidth(in: width), 1)) > noticeWrapHeight ? maximumNoticeLines : 1
    }

    /// Measures the trust message alongside the actions it currently supports.
    package static func trustLines(_ sentence: NSTextField, width: CGFloat, link: NSView, dismiss: NSView, compact: Bool) -> Int {
        if compact { return 1 }
        return fieldHeight(sentence, width: max(captionWidth(in: width, link: link, dismiss: dismiss), 1)) > firstLineHeight ? 3 : 2
    }

    /// Fits the same lines used to measure the band and aligns the glyph with the first line.
    package static func placeNotice(in bounds: CGRect, glyph: NSView, sentence: NSTextField, direction: NSUserInterfaceLayoutDirection) {
        let width = captionWidth(in: bounds.width)
        let fullHeight = noticeHeight(sentence.attributedStringValue, width: max(width, 1))
        let twoLines = noticeWrapHeight + linePitch
        let available = max(bounds.height - ComposerFieldMetrics.edge, 0)
        let visibleHeight = min(fullHeight, twoLines, available)
        place(in: bounds, glyph: glyph, sentence: sentence, width: width, height: visibleHeight)
        glyph.frame.origin.y = sentence.frame.minY + max(noticeWrapHeight - glyph.frame.height, 0) / 2
        sentence.toolTip = fullHeight > visibleHeight ? sentence.stringValue : nil
        mirror([glyph, sentence], about: bounds.width, direction: direction)
    }

    /// Aligns the link with the first text baseline rather than the centre of a wrapped message.
    package static func placeTrust(
        in bounds: CGRect, glyph: NSView, sentence: NSTextField, link: NSView, dismiss: NSView,
        linkBaseline: CGFloat, direction: NSUserInterfaceLayoutDirection
    ) {
        let width = max(captionWidth(in: bounds.width, link: link, dismiss: dismiss), 1)
        place(in: bounds, glyph: glyph, sentence: sentence, width: width, height: fieldHeight(sentence, width: width))
        let side = ComposerReplyMetrics.closeSide
        let captionInset = ComposerFieldMetrics.textInset
        let linkSize = link.intrinsicContentSize
        let closing = dismiss.isHidden ? 0 : side + ComposerReplyMetrics.gap
        let inner = bounds.height - ComposerFieldMetrics.edge
        dismiss.frame = CGRect(x: bounds.width - captionInset - side, y: ((inner - side) / 2).rounded(), width: side, height: side)
        let top = link.isHidden ? 0 : sentence.frame.minY + sentence.firstBaselineOffsetFromTop - linkBaseline
        link.frame = CGRect(x: bounds.width - captionInset - closing - linkSize.width, y: top, width: linkSize.width, height: linkSize.height)
        mirror([glyph, sentence, link, dismiss], about: bounds.width, direction: direction)
    }

    /// The shared starting edge of the text.
    private static let textLeading = ComposerFieldMetrics.textInset + ComposerReplyMetrics.iconSide + ComposerReplyMetrics.gap

    /// The notice uses its attributed text's wrapped height at this width.
    private static func noticeHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        let measured = NSMutableAttributedString(attributedString: text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        measured.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: measured.length))
        return measured.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height.rounded(.up)
    }

    /// The trust sentence includes the native label's own fitting rules.
    private static func fieldHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
        field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up)
    }

    /// Places the glyph and sentence in leading-to-trailing coordinates.
    private static func place(in bounds: CGRect, glyph: NSView, sentence: NSTextField, width: CGFloat, height: CGFloat) {
        let side = ComposerReplyMetrics.iconSide
        let inner = bounds.height - ComposerFieldMetrics.edge
        glyph.frame = CGRect(x: ComposerFieldMetrics.textInset, y: (inner - side) / 2, width: side, height: side)
        sentence.frame = CGRect(x: textLeading, y: ((inner - height) / 2).rounded(), width: width, height: height)
    }

    /// Flips the live child frames in a right-to-left layout.
    private static func mirror(_ views: [NSView], about width: CGFloat, direction: NSUserInterfaceLayoutDirection) {
        guard direction == .rightToLeft else { return }
        for view in views {
            view.frame.origin.x = width - view.frame.maxX
        }
    }
}
