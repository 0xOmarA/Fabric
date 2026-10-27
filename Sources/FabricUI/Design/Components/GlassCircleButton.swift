package import AppKit
internal import FabricStrings

/// The sizes of a Fabric glass circle (DESIGN.md C15): where a system `.glass` `NSButton` (24, 28 or 36) cannot take the
/// size.
nonisolated package enum GlassCircleSize: Int, CaseIterable, Sendable {
    /// 18 pt.
    case size18 = 18
    /// 24 pt (file save).
    case size24 = 24
    /// 30 pt (composer plus and emoji).
    case size30 = 30
    /// 32 pt (floating buttons).
    case size32 = 32

    /// The diameter.
    package var diameter: CGFloat {
        CGFloat(rawValue)
    }
}

/// A glass circle holding a borderless button with a template symbol in `labelColor` (DESIGN.md C15, 2.9): an
/// `NSGlassEffectView` with `cornerRadius = size / 2`, interactive where the system offers it, and the button as its
/// `contentView` (only the content view of a glass view holds subviews).
///
/// ```swift
/// let goUp = GlassCircleButton(size: .size32, symbol: .goUp, label: L10n.designGoUp())
/// goUp.button.target = controller; goUp.button.action = #selector(Controller.goUp(_:))
/// ```
package final class GlassCircleButton: NSGlassEffectView {
    /// The button inside the glass.
    package let button: NSButton
    /// The circle's size.
    package let size: GlassCircleSize
    /// The symbol shown.
    package let symbol: SymbolRole

    /// A circle of `size` showing `symbol`, labelled `label` for VoiceOver and the tooltip.
    package init(size: GlassCircleSize, symbol: SymbolRole, label: String) {
        self.size = size
        self.symbol = symbol
        button = NSButton(frame: CGRect(x: 0, y: 0, width: size.diameter, height: size.diameter))
        super.init(frame: CGRect(x: 0, y: 0, width: size.diameter, height: size.diameter))
        cornerRadius = size.diameter / 2
        if #available(macOS 27.0, *) {
            effectIsInteractive = true
        }
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = FabricSymbol.image(symbol, pointSize: Self.symbolPointSize(for: size), weight: .medium)
        button.contentTintColor = FabricColor.color(.label)
        button.setAccessibilityLabel(label)
        button.toolTip = label
        button.refusesFirstResponder = false
        contentView = button
    }

    /// Glass circles are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The circle's natural size.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: size.diameter, height: size.diameter)
    }

    /// The symbol's point size in a circle of `size`: about half the diameter.
    package static func symbolPointSize(for size: GlassCircleSize) -> CGFloat {
        (size.diameter * 0.47).rounded()
    }
}

/// The floating buttons of the transcript (DESIGN.md C15, [R]).
nonisolated package enum FloatingJump: Sendable, Hashable {
    /// Go Up (`chevron.up`): unread messages are above the visible rect.
    case goUp
    /// "@" (`at`): an unseen mention of the user is above.
    case mention
    /// "12 New Messages" with `arrow.down`: the view is not at the live edge.
    case newMessages(count: Int)

    /// The words VoiceOver reads and the capsule shows.
    package var label: String {
        switch self {
        case .goUp: L10n.designGoUp()
        case .mention: L10n.designJumpToMention()
        case .newMessages(let count): count == 1 ? L10n.designNewMessageOne() : L10n.designNewMessagesCount(count: count)
        }
    }
}

/// The "12 New Messages" glass capsule centred 8 pt above the composer (DESIGN.md C15), replacing ES's "new messages"
/// pill: an `NSGlassEffectView` capsule holding the count and `arrow.down`, laid out by the capsule itself with even
/// padding on both sides, under a borderless button that takes the click, the keyboard focus and the accessibility
/// label. The capsule is as wide as its words, the arrow and the padding, so nothing reaches the glass rim.
///
/// ```swift
/// let capsule = NewMessagesCapsule(count: 12)
/// capsule.button.action = #selector(Controller.jumpToLatest(_:))
/// ```
package final class NewMessagesCapsule: NSGlassEffectView {
    /// The button over the capsule's content: it takes the click, focus and VoiceOver.
    package let button: NSButton
    /// The count's words.
    package let title: NSTextField
    /// The `arrow.down` after the words.
    package let arrow: NSImageView
    /// The count shown.
    package private(set) var count: Int
    /// The glass's content view, which lays the words, the arrow and the button out.
    private let content: NewMessagesContent

    /// The capsule's height.
    package static let height: CGFloat = 32
    /// The space between the composer's top and the capsule.
    package static let gapAboveComposer: CGFloat = 8
    /// The horizontal padding inside the capsule, the same on both sides.
    package static let padding: CGFloat = 14
    /// The space between the words and the arrow.
    package static let arrowSpacing: CGFloat = 4
    /// The weight of the words and of the arrow beside them.
    package static let weight: FontWeight = .regular

    /// A capsule showing `count` new messages.
    package init(count: Int) {
        self.count = count
        button = NSButton(title: "", target: nil, action: nil)
        title = NSTextField(labelWithString: "")
        // The system control font, as a glass push button draws its title: the capsule stands in for one at a height
        // the system button does not take. The arrow takes the words' size and weight (DESIGN.md 2.8 rendering rules).
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .regular), weight: Self.weight.appKit)
        arrow = NSImageView(image: FabricSymbol.image(.jumpToLatest, pointSize: font.pointSize, weight: Self.weight) ?? NSImage())
        content = NewMessagesContent(title: title, arrow: arrow, button: button)
        super.init(frame: CGRect(x: 0, y: 0, width: 160, height: Self.height))
        cornerRadius = Self.height / 2
        if #available(macOS 27.0, *) {
            effectIsInteractive = true
        }
        title.font = font
        title.textColor = FabricColor.color(.label)
        title.setAccessibilityElement(false)
        arrow.contentTintColor = FabricColor.color(.label)
        arrow.imageScaling = .scaleNone
        arrow.setAccessibilityElement(false)
        button.isBordered = false
        button.isTransparent = true
        button.refusesFirstResponder = false
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        contentView = content
        update(count: count)
    }

    /// Capsules are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `count` new messages and resizes to fit.
    package func update(count: Int) {
        self.count = count
        let label = FloatingJump.newMessages(count: count).label
        title.stringValue = label
        button.setAccessibilityLabel(label)
        button.toolTip = label
        setFrameSize(intrinsicContentSize)
        content.needsLayout = true
    }

    /// The capsule's natural size: the words, the spacing and the arrow, with the padding on both sides.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: content.contentWidth + 2 * Self.padding, height: Self.height)
    }
}

/// The content of the new-messages capsule: the words and the arrow centred as one line between even padding, the
/// button over them all.
private final class NewMessagesContent: NSView {
    /// The words.
    private let title: NSTextField
    /// The arrow.
    private let arrow: NSImageView
    /// The button over both.
    private let button: NSButton

    /// Content holding `title`, `arrow` and `button`.
    init(title: NSTextField, arrow: NSImageView, button: NSButton) {
        self.title = title
        self.arrow = arrow
        self.button = button
        super.init(frame: .zero)
        addSubview(title)
        addSubview(arrow)
        addSubview(button)
    }

    /// Content views are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// The width of the words, the spacing and the arrow, rounded up to whole points.
    var contentWidth: CGFloat {
        textSize.width + NewMessagesCapsule.arrowSpacing + arrowSize.width
    }

    /// The arrow's full image size. An image view's intrinsic size is a symbol's alignment rectangle, which is shorter
    /// than the symbol, and the view scales the image down into it; framed at the image's own size the arrow draws at
    /// the words' point size.
    private var arrowSize: CGSize {
        arrow.image?.size ?? arrow.intrinsicContentSize
    }

    /// The words' own size, without the field's padding, rounded up to whole points.
    private var textSize: CGSize {
        let size = title.fittingSize
        return CGSize(width: (size.width - 2 * TextFieldPadding.horizontal).rounded(.up), height: size.height.rounded(.up))
    }

    /// Centres the words and the arrow as one line and lays the button over the whole capsule; the title's frame
    /// reaches the field's padding past the words, so the words themselves sit at the even padding.
    override func layout() {
        super.layout()
        let words = textSize
        let leading = ((bounds.width - contentWidth) / 2).rounded(.down)
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let textX = rightToLeft ? bounds.maxX - leading - words.width : bounds.minX + leading
        let arrowX = rightToLeft ? textX - NewMessagesCapsule.arrowSpacing - arrowSize.width : textX + words.width + NewMessagesCapsule.arrowSpacing
        title.frame = TextFieldPadding.frame(
            around: CGRect(x: textX, y: ((bounds.height - words.height) / 2).rounded(), width: words.width, height: words.height))
        arrow.frame = CGRect(x: arrowX, y: ((bounds.height - arrowSize.height) / 2).rounded(), width: arrowSize.width, height: arrowSize.height)
        button.frame = bounds
    }
}
