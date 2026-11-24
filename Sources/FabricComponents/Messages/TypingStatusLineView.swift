public import AppKit

/// A passive typing line with a mark, a compact fallback, and a full description for VoiceOver.
open class TypingStatusLineView: NSView {
    /// The animated or still mark.
    package private(set) var indicator: NSView
    /// The named line before width fitting.
    private var named: NSAttributedString?
    /// The collective wording when the named line will not fit.
    private var compact: String?
    /// The visible text field.
    package let words = NSTextField(labelWithString: "")
    /// The full wording, or nil while nobody types.
    package var text: String? { named?.string }
    /// The styled full wording.
    package var attributedText: NSAttributedString { named ?? NSAttributedString() }
    /// The width the full named line needs, including the mark.
    package var preferredWidth: CGFloat {
        guard let named else { return 0 }
        return indicatorWidth + ceil(named.size().width) + TranscriptOverlayMetrics.labelInset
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
    package func show(named: NSAttributedString?, compact: String?, spoken: String?) {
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
        if let named, bounds.width >= preferredWidth || compact == nil {
            words.attributedStringValue = named
        } else {
            words.stringValue = compact ?? ""
        }
        let height = ceil(words.intrinsicContentSize.height)
        words.frame = CGRect(x: indicatorWidth, y: ((bounds.height - height) / 2).rounded(), width: max(bounds.width - indicatorWidth, 0), height: height)
    }
}
