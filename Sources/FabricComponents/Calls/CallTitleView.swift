public import AppKit

/// The call window's title: Slack's centred outlined headphones and "Huddle with …" line (`huddles/013`, `huddles/031`),
/// here "Call with Ava Chen" in Bold white, the headphones 13 pt wide before 15 pt words in the large window and 11 pt
/// before 13 pt words in the small one. It is a button that opens the call's conversation; a remote share and the
/// failure texts take its words (3.25.4, 3.25.5).
open class CallTitleView: NSView {
    /// The button: the glyph and the words.
    package let button: ActionButtonView
    /// The text, glyph and colour from the host for the current measured size.
    private let titleAppearance: (CGFloat) -> (font: NSFont, glyph: NSImage?, ink: NSColor)
    /// What a press does.
    package var onPress: () -> Void
    /// The words' size: 15 pt in the large window, 13 pt in the small one.
    package var size = CallVisualMetrics.titleLarge {
        didSet {
            show(text)
        }
    }
    /// The words shown.
    package private(set) var text = ""

    /// A title whose press calls `onPress`.
    package init(
        button: ActionButtonView, tooltip: String, appearance: @escaping (CGFloat) -> (NSFont, NSImage?, NSColor),
        onPress: @escaping () -> Void = {}
    ) {
        self.button = button
        titleAppearance = appearance
        self.onPress = onPress
        super.init(frame: .zero)
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.target = self
        button.action = #selector(pressed)
        button.toolTip = tooltip
        button.setAccessibilityHelp(tooltip)
        button.cell?.setAccessibilityHelp(tooltip)
        button.identifier = NSUserInterfaceItemIdentifier("nameCapsule")
        (button.cell as? NSButtonCell)?.highlightsBy = []
        addSubview(button)
    }

    /// Titles are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Shows `text` after the headphones glyph.
    package func show(_ text: String) {
        self.text = text
        let form = titleAppearance(size)
        button.image = form.glyph
        button.contentTintColor = form.ink
        button.attributedTitle = NSAttributedString(string: " " + text, attributes: [.font: form.font, .foregroundColor: form.ink])
        button.setAccessibilityLabel(text)
        button.cell?.setAccessibilityLabel(text)
        needsLayout = true
    }

    /// The headphones' width before words of `size`: Slack's 13 pt before 15 pt words (`huddles/013`) and 11 pt before
    /// 13 pt words (`huddles/037`).
    package static func glyphWidth(forWords size: CGFloat) -> CGFloat {
        size - CallVisualMetrics.titleGlyphDifference
    }

    /// The title's width: the glyph and the words.
    package var fittingWidth: CGFloat {
        ceil(button.fittingSize.width)
    }

    /// The button fills the title.
    override public func layout() {
        super.layout()
        button.frame = bounds
    }

    /// Forwards a press.
    @objc private func pressed() {
        onPress()
    }
}
