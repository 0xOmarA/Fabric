package import AppKit

/// The sender, time and message excerpt shown before a C68 action.
nonisolated package struct MessageTargetPreviewContent: Equatable, Sendable {
    /// The sender as named in the row.
    package let sender: String
    /// The displayed time.
    package let time: String
    /// The message excerpt, or a message identifier if the row has left the transcript.
    package let text: String

    /// A preview from the same display facts as the acted-on message.
    package init(sender: String, time: String, text: String) {
        self.sender = sender
        self.time = time
        self.text = text
    }
}

/// A bordered, passive C68 preview for a message report or delete confirmation.
@MainActor
package final class MessageTargetPreviewView: NSView {
    /// C68's measured sender portrait.
    package static let portraitSide: CGFloat = 24
    /// The name and excerpt's text size.
    package static let bodySize: CGFloat = 15
    /// The time's text size.
    package static let timeSize: CGFloat = 12
    /// The outline radius.
    private static let radius: CGFloat = 4
    /// The distance from the card's top to the byline and from the last line to the bottom.
    private static let verticalInset: CGFloat = 15
    /// Reserves room above the excerpt for the sender and time.
    private static let bylineHeight: CGFloat = 23
    /// Margin beside the portrait and at the text's trailing edge.
    private static let sideInset: CGFloat = 16
    /// Portrait inset from the top and leading edges.
    private static let portraitTop: CGFloat = 17
    /// The text begins after the portrait and its gap.
    private static let textLeading: CGFloat = 49
    /// Space between the name and time.
    private static let bylineGap: CGFloat = 8
    /// Lines of the excerpt above this height are elided.
    private static let maximumMessageHeight: CGFloat = 66

    /// The display facts used for measurement, drawing and the spoken label.
    private var content: MessageTargetPreviewContent
    /// The decorative sender picture, supplied by the owner of the account data.
    private let portrait: NSView
    /// The supplied type for the name, timestamp and message.
    private let fonts: (name: NSFont, time: NSFont, message: NSFont)
    /// Body, time and outline roles in the active appearance.
    private let colours: () -> (body: NSColor, time: NSColor, edge: NSColor)

    /// Creates a card from the target, the account-bound portrait, and the product's semantic styles.
    package init(
        _ content: MessageTargetPreviewContent, portrait: NSView,
        fonts: (name: NSFont, time: NSFont, message: NSFont),
        colours: @escaping () -> (body: NSColor, time: NSColor, edge: NSColor)
    ) {
        self.content = content
        self.portrait = portrait
        self.fonts = fonts
        self.colours = colours
        super.init(frame: .zero)
        addSubview(portrait)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        updateSpokenLabel()
    }

    /// The card is instantiated with its message and portrait.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Text frames start at the preview's top edge.
    package override var isFlipped: Bool { true }

    /// The excerpt's fitted vertical extent at the proposed width.
    private func messageHeight(for width: CGFloat) -> CGFloat {
        let measured = (content.text as NSString).boundingRect(
            with: CGSize(width: textWidth(for: width), height: 1_000),
            options: [.usesLineFragmentOrigin], attributes: [.font: fonts.message]
        )
        return min(ceil(measured.height), Self.maximumMessageHeight)
    }

    /// The card's height under its container's width, capped independently of the message length.
    package func measuredHeight(for width: CGFloat) -> CGFloat {
        2 * Self.verticalInset + Self.bylineHeight + messageHeight(for: width)
    }

    /// The width the intrinsic height was last measured at.
    private var measuredWidth: CGFloat = 0

    /// The card's height at its width, for a container that stacks it (Forward…'s sheet, B-76: with no height it drew
    /// its words over the pop-up under it); its width comes from the container.
    package override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: measuredHeight(for: bounds.width > 0 ? bounds.width : Self.unplacedWidth))
    }

    /// The width a card is measured at before its container gave it one.
    private static let unplacedWidth: CGFloat = 432

    /// Places the portrait and keeps it separate from the byline; a new width measures the height again.
    package override func layout() {
        super.layout()
        if bounds.width != measuredWidth {
            measuredWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
        portrait.frame = CGRect(x: Self.portraitTop, y: Self.portraitTop, width: Self.portraitSide, height: Self.portraitSide)
    }

    /// Uses the same text width for measuring the excerpt and drawing it.
    private func textWidth(for width: CGFloat) -> CGFloat {
        max(1, width - Self.textLeading - Self.sideInset)
    }

    /// Updates the words without replacing the preview or its portrait.
    package func show(_ content: MessageTargetPreviewContent) {
        guard self.content != content else {
            return
        }
        self.content = content
        updateSpokenLabel()
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// VoiceOver reads the byline and excerpt once, with no label for the decorative portrait.
    private func updateSpokenLabel() {
        setAccessibilityLabel([content.sender, content.time, content.text].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// Draws the frame, fitted byline and the capped message excerpt.
    package override func draw(_ dirtyRect: NSRect) {
        let colours = colours()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        colours.edge.setStroke()
        border.lineWidth = 1
        border.stroke()

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let column = textWidth(for: bounds.width)
        let time = NSAttributedString(string: content.time, attributes: [.font: fonts.time, .foregroundColor: colours.time])
        let name = NSAttributedString(
            string: content.sender, attributes: [.font: fonts.name, .foregroundColor: colours.body, .paragraphStyle: paragraph])
        let timeWidth = min(time.size().width, column)
        let bylineGap = timeWidth > 0 ? Self.bylineGap : 0
        let nameWidth = min(name.size().width, max(0, column - timeWidth - bylineGap))
        let byline = CGPoint(x: Self.textLeading, y: Self.verticalInset)
        name.draw(in: CGRect(origin: byline, size: CGSize(width: nameWidth, height: Self.bylineHeight)))
        time.draw(in: CGRect(
            x: byline.x + nameWidth + bylineGap, y: byline.y + name.size().height - time.size().height - 2,
            width: timeWidth, height: Self.bylineHeight
        ))
        let excerpt = NSAttributedString(
            string: content.text, attributes: [.font: fonts.message, .foregroundColor: colours.body, .paragraphStyle: paragraph])
        excerpt.draw(
            with: CGRect(x: byline.x, y: byline.y + Self.bylineHeight, width: column, height: messageHeight(for: bounds.width)),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        )
    }
}
