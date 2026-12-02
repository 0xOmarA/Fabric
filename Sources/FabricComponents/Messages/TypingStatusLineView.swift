public import AppKit

/// A passive typing line with a mark, a compact fallback, and a full description for VoiceOver.
open class TypingStatusLineView: NSView {
    /// The animated or still mark.
    package private(set) var indicator: NSView
    /// The named line before width fitting.
    private var named: NSAttributedString?
    /// The collective wording when the named line will not fit.
    private var compact: String?
    private var fitCompact: (((String) -> Bool) -> String?)?
    /// The visible text field.
    package let words = NSTextField(labelWithString: "")
    /// The full wording, or nil while nobody types.
    package var text: String? { named?.string }
    /// The styled full wording.
    package var attributedText: NSAttributedString { named ?? NSAttributedString() }
    /// The width the full named line needs, including the mark.
    package var preferredWidth: CGFloat {
        guard let named else { return 0 }
        return indicatorWidth + ceil(Self.fieldWidth(of: named, like: words)) + TranscriptOverlayMetrics.labelInset
    }

    /// The width `field` needs to draw `text` on one line, its cell's own padding included: the string's bare width
    /// left the field a few points short, and the words wrapped out of sight (C-120: "Several people are").
    private static func fieldWidth(of text: NSAttributedString, like field: NSTextField) -> CGFloat {
        guard let cell = field.cell?.copy() as? NSCell else {
            return text.size().width
        }
        cell.attributedStringValue = oneLine(text)
        return cell.cellSize.width
    }

    /// `text` set on one line, cut at its tail when it must be: a paragraph style that wraps overrides the field's own
    /// truncation.
    private static func oneLine(_ text: NSAttributedString) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let line = NSMutableAttributedString(attributedString: text)
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        return line
    }
    /// The width before the words.
    private var indicatorWidth: CGFloat { indicator.frame.width + TranscriptOverlayMetrics.typingGap }

    /// Makes an inactive line with its mark and typography.
    package init(frame: NSRect, indicator: NSView, font: NSFont, ink: NSColor) {
        self.indicator = indicator
        super.init(frame: frame)
        words.font = font
        words.textColor = ink
        words.lineBreakMode = .byTruncatingTail
        words.setAccessibilityElement(false)
        words.cell?.setAccessibilityElement(false)
        addSubview(indicator)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        isHidden = true
    }

    /// Typing lines are created in code.
    public required init?(coder: NSCoder) { nil }

    /// Shows the active typists and preserves their full description at any width.
    package func show(named: NSAttributedString?, compact: String?, spoken: String?, fitCompact: (((String) -> Bool) -> String?)? = nil) {
        self.fitCompact = fitCompact
        self.named = named
        self.compact = compact
        setAccessibilityValue(spoken)
        isHidden = named == nil
        needsLayout = true
    }

    /// Uses the mark for the current motion and contrast settings.
    package func replaceDots(_ mark: NSView) {
        indicator.removeFromSuperview()
        indicator = mark
        addSubview(mark)
        needsLayout = true
    }

    /// Gives the available line to the full or compact copy and centers both parts vertically.
    public override func layout() {
        super.layout()
        indicator.frame.origin = CGPoint(x: 0, y: ((bounds.height - indicator.frame.height) / 2).rounded())
        if let named, bounds.width >= preferredWidth || (compact == nil && fitCompact == nil) {
            words.attributedStringValue = Self.oneLine(named)
        } else {
            let available = max(bounds.width - indicatorWidth, 0)
            let font = words.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            words.stringValue = fitCompact?({ candidate in
                let label = NSAttributedString(string: candidate, attributes: [.font: font])
                return Self.fieldWidth(of: label, like: self.words) <= available
            }) ?? compact ?? ""
        }
        let height = ceil(words.intrinsicContentSize.height)
        words.frame = CGRect(x: indicatorWidth, y: ((bounds.height - height) / 2).rounded(), width: max(bounds.width - indicatorWidth, 0), height: height)
    }
}
