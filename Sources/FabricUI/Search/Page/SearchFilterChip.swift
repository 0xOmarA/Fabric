package import FabricSearch
package import AppKit
package import FabricPresentation

/// The geometry of the results page (DESIGN.md 3.6.3, C64).
nonisolated package enum SearchPageMetrics {
    /// The title row's height.
    package static let titleRow: CGFloat = 44
    /// The space between the title row and the filter row.
    package static let rowTop: CGFloat = 8
    /// A chip's height.
    package static let chipHeight: CGFloat = 28
    /// A chip's corner radius.
    package static let chipRadius: CGFloat = 6
    /// A chip's side padding.
    package static let chipPadding: CGFloat = 10
    /// The space between chips.
    package static let chipGap: CGFloat = 8
    /// The space between wrapped lines of chips.
    package static let chipLineGap: CGFloat = 6
    /// The divider's height and the space either side of it.
    package static let divider = (height: CGFloat(20), side: CGFloat(8))
    /// The space between the filter row and the sort line.
    package static let sortTop: CGFloat = 10
    /// The space between the sort line and the count line.
    package static let countTop: CGFloat = 4
    /// The sort and count lines' height.
    package static let metaLine: CGFloat = 17
    /// The space between the count line and the coverage note.
    package static let noteTop: CGFloat = 8
    /// The space above the first result.
    package static let firstResultTop: CGFloat = 8
    /// The widest the page's column is: Slack's 1,310 at 0.9 (`search/022` and `search/023`, measured 2026-11-16, both
    /// windows about 1,700 wide: cards from x 297 to 1,607 in a pane from 196 to 1,708). The title, the row, the lines
    /// and the cards share the column's edges, as Slack's do.
    package static let widest: CGFloat = 1_180
    /// The least space each side of the column: Slack's 28 in a narrower window (`search/029`) at 0.9.
    package static let wideMargin: CGFloat = 24
    /// The space between cards: Slack's 10 at 0.9.
    package static let cardGap: CGFloat = 9
    /// A card's corner radius.
    package static let cardRadius: CGFloat = 10
    /// A card's top padding, above the avatar: Slack's 16 at 0.9.
    package static let cardPadding: CGFloat = 14
    /// A card's bottom padding, under its last line: Slack's 17 at 0.9.
    package static let cardBottom: CGFloat = 15
    /// A card's side padding.
    package static let cardSide: CGFloat = 16
    /// The sender's avatar: Slack's 40 at 0.9.
    package static let avatar: CGFloat = 36
    /// The space between the avatar and the text.
    package static let avatarGap: CGFloat = 10
    /// The name line's height.
    package static let nameLine: CGFloat = 18
    /// The space between the name line and the body: the name's line to the body's first is 22, Slack's 24 at 0.9.
    package static let bodyTop: CGFloat = 1
    /// The body's line height.
    package static let bodyLine: CGFloat = 19
    /// The most body lines a card shows before Show More.
    package static let bodyLines = 3
    /// The space above the files and the replies line.
    package static let attachmentTop: CGFloat = 8
    /// A file card's height.
    package static let fileCard: CGFloat = 52
    /// The replies line's height.
    package static let repliesLine: CGFloat = 22
    /// A replier's face.
    package static let face: CGFloat = 20
}

/// What a chip of the filter row is (S13).
nonisolated package enum SearchChipRole: Sendable, Hashable {
    /// The kind chooser: a menu.
    case kind
    /// From: a popover of people.
    case from
    /// In: a popover of conversations.
    case `in`
    /// A quick toggle.
    case toggle(SearchQuickToggle)
    /// More: a menu of the other filters.
    case more
    /// A filter chosen through More, with an `xmark` that removes it.
    case chosen(SearchModifier)
}

/// A chip of the filter row (DESIGN.md 3.6.3): 28 pt, radius 6, 10 pt side padding, a 13 pt symbol, 6 pt, the words in
/// 13 pt Semibold, and for a menu chip 5 pt and a 9 pt `chevron.down`. Unchosen on `cardBackground` with a 1 pt
/// `controlEdge` and `bodyText` ink; chosen filled `filterChipChosen` with `filterChipChosenText` ink.
///
/// It reads as a pop-up button naming its value ("From, Ava Chen") when it opens a menu or popover, and as a toggle
/// button with its state otherwise. Like every control of the results page, it does nothing on the click that only
/// brings Fabric forward from another app.
package final class SearchFilterChip: NSButton {
    /// What the chip is.
    package let role: SearchChipRole
    /// Its symbol.
    package private(set) var symbol: SymbolName
    /// Its words.
    package private(set) var words: String
    /// Whether it is chosen (filled).
    package private(set) var chosen: Bool
    /// The spoken name of a menu chip ("From") before its value.
    private let spokenName: String
    /// A person in the In chip, using the sidebar's avatar source.
    private var avatar: AvatarView?

    /// A chip of `role` showing `symbol` and `words`, chosen or not; `spokenName` is what VoiceOver names a menu chip.
    package init(role: SearchChipRole, symbol: SymbolName, words: String, chosen: Bool, spokenName: String) {
        self.role = role
        self.symbol = symbol
        self.words = words
        self.chosen = chosen
        self.spokenName = spokenName
        super.init(frame: CGRect(x: 0, y: 0, width: 80, height: SearchPageMetrics.chipHeight))
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        focusRingType = .default
        refreshAccessibility()
    }

    /// Chips are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `words`, chosen or not.
    package func show(words: String, chosen: Bool, symbol: SymbolName? = nil) {
        let symbol = symbol ?? self.symbol
        guard words != self.words || chosen != self.chosen || symbol != self.symbol else {
            return
        }
        self.words = words
        self.chosen = chosen
        self.symbol = symbol
        invalidateIntrinsicContentSize()
        needsDisplay = true
        refreshAccessibility()
    }

    /// The chip uses the member's picture for a direct conversation.
    func showConversation(_ conversation: SearchConversation?, photo: CGImage?) {
        if let conversation, SearchConversationBadge.isDrawn(conversation.mark), conversation.mark != .privateRoom {
            let view = avatar ?? AvatarView(side: 13, surface: .card)
            let content: AvatarContent
            switch conversation.mark {
            case .person(let user), .group(let user):
                content = photo.map(AvatarContent.photo) ?? .defaultAvatar(userID: user)
            default:
                content = .personNotKnown
            }
            if view.content != content {
                view.show(content)
            }
            if avatar == nil {
                avatar = view
                addSubview(view)
            }
        } else {
            guard let avatar else {
                return
            }
            avatar.show(.personNotKnown)
            avatar.removeFromSuperview()
            self.avatar = nil
        }
        needsLayout = true
        needsDisplay = true
    }

    /// Places the avatar in the glyph's slot.
    override package func layout() {
        super.layout()
        avatar?.frame = CGRect(x: SearchPageMetrics.chipPadding, y: (bounds.height - 13) / 2, width: 13, height: 13)
    }

    /// Whether the chip opens a menu or popover: it draws the chevron.
    package var opensChoice: Bool {
        switch role {
        case .kind, .from, .in, .more: true
        case .toggle, .chosen: false
        }
    }

    /// The chip's width: padding, symbol, words, chevron or `xmark`, padding.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: ceil(Self.width(words: words, trailing: trailing)), height: SearchPageMetrics.chipHeight)
    }

    /// The width of a chip of `words` with `trailing`.
    static func width(words: String, trailing: SymbolName?) -> CGFloat {
        let text = (words as NSString).size(withAttributes: [.font: font]).width
        let end: CGFloat = trailing.map { $0 == .xmark ? 6 + 9 : 5 + 9 } ?? 0
        return SearchPageMetrics.chipPadding + 13 + 6 + text + end + SearchPageMetrics.chipPadding
    }

    /// The symbol after the words: the chevron of a menu chip, the `xmark` of a More filter.
    private var trailing: SymbolName? {
        if case .chosen = role {
            return .xmark
        }
        return opensChoice ? .chevronDown : nil
    }

    /// The words' font.
    static var font: NSFont {
        FabricFont.font(size: 13, weight: .semibold, design: .standard)
    }

    /// Draws the capsule, the symbol, the words and the chevron.
    override package func draw(_ dirtyRect: NSRect) {
        let bounds = bounds
        let radius = SearchPageMetrics.chipRadius
        let ink = FabricColor.color(chosen ? .filterChipChosenText : .bodyText)
        if chosen {
            FabricColor.color(.filterChipChosen).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        } else {
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
            FabricColor.color(isHighlighted ? .rowHover : .cardBackground).setFill()
            edge.fill()
            FabricColor.color(.controlEdge).setStroke()
            edge.lineWidth = 1
            edge.stroke()
        }
        var x = SearchPageMetrics.chipPadding
        if avatar == nil, let image = FabricSymbol.image(SymbolUse(symbol, 13), hierarchicalColour: ink) {
            let size = image.size
            image.draw(in: CGRect(x: x + (13 - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
        }
        x += 13 + 6
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: ink]
        let size = (words as NSString).size(withAttributes: attributes)
        (words as NSString).draw(at: CGPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        x += size.width
        if let trailing, let image = FabricSymbol.image(SymbolUse(trailing, 9, .semibold), hierarchicalColour: ink) {
            x += trailing == .xmark ? 6 : 5
            let side = image.size
            image.draw(in: CGRect(x: x, y: (bounds.height - side.height) / 2, width: side.width, height: side.height))
        }
    }

    /// The page draws top to bottom.
    override package var isFlipped: Bool {
        true
    }

    /// The click that only brings Fabric forward does nothing (3.6.3; the brief of 2026-11-16).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// The pointing hand over the chip.
    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    /// What VoiceOver reads: a pop-up button naming its value, or a toggle with its state.
    private func refreshAccessibility() {
        if opensChoice {
            setVoiceOverRole(.popUpButton)
            setVoiceOverLabel(spokenName)
            setVoiceOverValue(words == spokenName ? nil : words)
        } else if case .chosen = role {
            setVoiceOverRole(.button)
            setVoiceOverLabel(words)
            setVoiceOverValue(nil)
        } else {
            setVoiceOverRole(.checkBox)
            setVoiceOverLabel(words)
            setVoiceOverValue(chosen ? 1 : 0)
        }
    }
}

/// The 1 pt `hairline` between In and the toggles, 20 pt tall, 8 pt each side (`search/022`).
package final class SearchFilterDivider: NSView {
    /// Draws the line.
    override package func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.hairline).setFill()
        CGRect(x: (bounds.width - 1) / 2, y: 0, width: 1, height: bounds.height).fill()
    }

    /// Not read by VoiceOver.
    override package func isAccessibilityElement() -> Bool {
        false
    }
}
