package import FabricSearch
package import AppKit
package import FabricPresentation

/// What a chip of the filter row is (S13).
nonisolated package enum SearchChipRole: Sendable, Hashable {
    /// One result category, with mutually exclusive selection.
    case kind(SearchResultKind)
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
    /// The display contrast supplied by the page.
    var contrast: ContrastSetting = .standard {
        didSet { needsDisplay = true }
    }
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
        super.init(frame: .zero)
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
            let view = avatar ?? AvatarView(side: SearchPageMetrics.chipSymbolSide, surface: .card)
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
        let side = SearchPageMetrics.chipSymbolSide
        avatar?.frame = CGRect(x: SearchPageMetrics.chipPadding, y: (bounds.height - side) / 2, width: side, height: side)
    }

    /// Whether the chip opens a menu or popover: it draws the chevron.
    package var opensChoice: Bool {
        switch role {
        case .from, .in, .more: true
        case .kind, .toggle, .chosen: false
        }
    }

    /// The chip's width: padding, symbol, words, chevron or `xmark`, padding.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: ceil(Self.width(words: words, trailing: trailing)), height: SearchPageMetrics.chipHeight)
    }

    /// The width of a chip of `words` with `trailing`.
    static func width(words: String, trailing: SymbolName?) -> CGFloat {
        let text = (words as NSString).size(withAttributes: [.font: font]).width
        let end: CGFloat = trailing.map { trailingGap($0) + SearchPageMetrics.chipTrailingSide } ?? 0
        return SearchPageMetrics.chipPadding * 2 + SearchPageMetrics.chipSymbolSide + SearchPageMetrics.chipSymbolGap + text + end
    }

    /// The space before the trailing symbol, in points.
    private static func trailingGap(_ symbol: SymbolName) -> CGFloat {
        symbol == .xmark ? SearchPageMetrics.chipRemoveGap : SearchPageMetrics.chipMenuGap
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
        FabricFont.font(size: SearchPageMetrics.chipFontSize, weight: .semibold, design: .standard)
    }

    /// Draws the capsule, the symbol, the words and the chevron.
    override package func draw(_ dirtyRect: NSRect) {
        let bounds = bounds
        let radius = SearchPageMetrics.chipRadius
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let ink = FabricColor.resolved(chosen ? .filterChipChosenText : .bodyText, in: appearance).color
        if chosen {
            FabricColor.resolved(.filterChipChosen, in: appearance).color.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        } else {
            let stroke = SearchPageMetrics.chipStroke
            let inside = stroke / 2
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: inside, dy: inside), xRadius: radius - inside, yRadius: radius - inside)
            FabricColor.resolved(isHighlighted ? .rowHover : .cardBackground, in: appearance).color.setFill()
            edge.fill()
            FabricColor.resolved(.controlEdge, in: appearance).color.setStroke()
            edge.lineWidth = stroke
            edge.stroke()
        }
        var x = SearchPageMetrics.chipPadding
        let glyphSide = SearchPageMetrics.chipSymbolSide
        if avatar == nil, let image = FabricSymbol.image(SymbolUse(symbol, glyphSide), hierarchicalColour: ink) {
            let size = image.size
            image.draw(in: CGRect(x: x + (glyphSide - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height))
        }
        x += glyphSide + SearchPageMetrics.chipSymbolGap
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: ink]
        let size = (words as NSString).size(withAttributes: attributes)
        (words as NSString).draw(at: CGPoint(x: x, y: (bounds.height - size.height) / 2), withAttributes: attributes)
        x += size.width
        if let trailing, let image = FabricSymbol.image(SymbolUse(trailing, SearchPageMetrics.chipTrailingSide, .semibold), hierarchicalColour: ink) {
            x += Self.trailingGap(trailing)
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
        } else if case .kind = role {
            setVoiceOverRole(.radioButton)
            setVoiceOverLabel(words)
            setVoiceOverValue(chosen ? 1 : 0)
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
