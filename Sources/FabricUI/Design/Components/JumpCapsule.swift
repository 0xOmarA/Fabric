package import AppKit
internal import FabricStrings

/// The floating jumps of the transcript, the labels of C62's jump pills (W14.5 places them).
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

/// Which of the transcript's jump pills a capsule is (DESIGN C62).
nonisolated package enum JumpPillKind: Sendable, Equatable {
    /// "12 New Messages" with `arrow.down`: messages arrived below a list scrolled away from the live end.
    case newBelow
    /// "3 new messages" with `arrow.up`: unread messages lie above the visible rows.
    case unreadAbove
    /// `at` and the count: highlighted messages the account has not seen lie above the visible rows.
    case mentionsAbove

    /// The capsule's symbol.
    var symbol: SymbolUse {
        switch self {
        case .newBelow: SymbolUse(.arrowDown, 12, .semibold)
        case .unreadAbove: SymbolUse(.arrowUp, 12, .semibold)
        case .mentionsAbove: SymbolUse(.at, 12, .semibold)
        }
    }

    /// The words the capsule shows for `count`.
    func words(_ count: Int) -> String {
        switch self {
        case .newBelow: FloatingJump.newMessages(count: count).label
        case .unreadAbove: count == 1 ? L10n.timelineUnreadAboveOne() : L10n.timelineUnreadAboveMany(count: count)
        case .mentionsAbove: String(count)
        }
    }

    /// The words VoiceOver reads for `count`.
    func label(_ count: Int) -> String {
        switch self {
        case .newBelow, .unreadAbove: words(count)
        case .mentionsAbove: count == 1 ? L10n.timelineMentionsAboveOne() : L10n.timelineMentionsAboveMany(count: count)
        }
    }
}

/// The "12 New Messages" glass capsule (W14.1's capsule, which C62's jump pills build on): 28 pt, a 12 pt semibold
/// symbol and the 13 pt `jumpPill` label in the glass label colour, 12 pt padding (2.5 `jumpPill`), replacing ES's
/// "new messages" pill: an `NSGlassEffectView` capsule holding the count and `arrow.down`, laid out by the capsule itself with even
/// padding on both sides, under a borderless button that takes the click, the keyboard focus and the accessibility
/// label. The capsule is as wide as its words, the arrow and the padding, so nothing reaches the glass rim.
///
/// ```swift
/// let capsule = NewMessagesCapsule(count: 12)
/// capsule.button.action = #selector(Controller.jumpToLatestRows(_:))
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
    /// Which jump pill it is.
    package let kind: JumpPillKind
    /// The glass's content view, which lays the words, the arrow and the button out.
    private let content: NewMessagesContent

    /// The capsule's height (2.5 `jumpPill`).
    package static var height: CGFloat {
        FabricMetric[.jumpPill]
    }
    /// The space between the header's edge and the pills (2.3 `jumpPillTop`).
    package static var gapBelowHeader: CGFloat {
        FabricMetric[.jumpPillTop]
    }
    /// The horizontal padding inside the capsule, the same on both sides (2.5 `jumpPill`: 12 pt padding).
    package static let padding: CGFloat = 12
    /// The space between the words and the arrow.
    package static let arrowSpacing: CGFloat = 4
    /// The arrow (2.8: 12 pt semibold).
    package static let arrowSymbol = SymbolUse(.arrowDown, 12, .semibold)

    /// A capsule of `kind` showing `count`: new messages below unless another kind is given.
    package init(count: Int, kind: JumpPillKind = .newBelow) {
        self.count = count
        self.kind = kind
        button = NSButton(title: "", target: nil, action: nil)
        title = NSTextField(labelWithString: "")
        let font = FabricFont.font(.jumpPill)
        arrow = NSImageView(image: FabricSymbol.image(kind.symbol) ?? NSImage())
        content = NewMessagesContent(title: title, arrow: arrow, button: button, symbolLeads: kind == .mentionsAbove)
        super.init(frame: CGRect(x: 0, y: 0, width: 160, height: Self.height))
        cornerRadius = Self.height / 2
        if #available(macOS 27.0, *) {
            effectIsInteractive = true
        }
        title.font = font
        title.textColor = FabricColor.color(.glassLabel)
        title.setAccessibilityElement(false)
        arrow.contentTintColor = FabricColor.color(.glassLabel)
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

    /// Shows `count` and resizes to fit.
    package func update(count: Int) {
        self.count = count
        title.stringValue = kind.words(count)
        let label = kind.label(count)
        button.setAccessibilityLabel(label)
        button.toolTip = kind == .mentionsAbove ? L10n.designJumpToMention() : label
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
    /// Whether the symbol comes before the words (the mentions pill's `at`), not after them.
    private let symbolLeads: Bool

    /// Content holding `title`, `arrow` and `button`, the symbol leading when `symbolLeads`.
    init(title: NSTextField, arrow: NSImageView, button: NSButton, symbolLeads: Bool = false) {
        self.title = title
        self.arrow = arrow
        self.button = button
        self.symbolLeads = symbolLeads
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
        let rightToLeft = (userInterfaceLayoutDirection == .rightToLeft) != symbolLeads
        let textX = rightToLeft ? bounds.maxX - leading - words.width : bounds.minX + leading
        let arrowX = rightToLeft ? textX - NewMessagesCapsule.arrowSpacing - arrowSize.width : textX + words.width + NewMessagesCapsule.arrowSpacing
        title.frame = TextFieldPadding.frame(
            around: CGRect(x: textX, y: ((bounds.height - words.height) / 2).rounded(), width: words.width, height: words.height))
        arrow.frame = CGRect(x: arrowX, y: ((bounds.height - arrowSize.height) / 2).rounded(), width: arrowSize.width, height: arrowSize.height)
        button.frame = bounds
    }
}
