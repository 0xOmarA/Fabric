package import FabricSearch
package import AppKit
package import FabricComponents
package import FabricPresentation

/// What a chip of the filter row is (S13).
nonisolated package enum SearchChipRole: Sendable, Hashable {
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
    /// The picker may return the keyboard here without adding the chip to the ordinary Tab loop.
    private var restoringPopoverFocus = false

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

    /// AppKit can restore focus to a visible, enabled opener after the picker closes.
    override package var acceptsFirstResponder: Bool {
        restoringPopoverFocus || super.acceptsFirstResponder
    }

    /// Restores the keyboard to this picker’s opener.
    func restorePopoverFocus(in window: NSWindow) -> Bool {
        guard isEnabled, !isHiddenOrHasHiddenAncestor else { return false }
        restoringPopoverFocus = true
        defer { restoringPopoverFocus = false }
        return window.makeFirstResponder(self)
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
        avatar?.frame = Self.face.slots(words: words, end: end, in: bounds, rightToLeft: drawsRightToLeft).leading
    }

    /// Whether the chip opens a menu or popover: it draws the chevron.
    package var opensChoice: Bool {
        switch role {
        case .from, .in, .more: true
        case .toggle, .chosen: false
        }
    }

    /// The chip's width: padding, symbol, words, chevron or `xmark`, padding.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: ceil(Self.width(words: words, trailing: trailing)), height: SearchPageMetrics.chipHeight)
    }

    /// The width of a chip of `words` with `trailing`.
    static func width(words: String, trailing: SymbolName?) -> CGFloat {
        face.width(words: words, end: trailing.map { $0 == .xmark ? .removal : .disclosure })
    }

    /// The shared rendering and geometry of the chip's face, which the results kind chooser draws too (A123).
    static var face: SearchFilterChipFace {
        let metrics = SearchPageMetrics.self
        return SearchFilterChipFace(
            metrics: .init(
                inset: metrics.chipPadding, symbol: metrics.chipSymbolSide, symbolGap: metrics.chipSymbolGap, mark: metrics.chipTrailingSide,
                disclosureGap: metrics.chipMenuGap, removalGap: metrics.chipRemoveGap, radius: metrics.chipRadius, stroke: metrics.chipStroke),
            font: font)
    }

    /// The ending action slot, if present.
    private var end: SearchFilterChipFace.End? {
        trailing.map { $0 == .xmark ? .removal : .disclosure }
    }

    /// The symbols and label follow the interface direction.
    private var drawsRightToLeft: Bool { userInterfaceLayoutDirection == .rightToLeft }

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
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        let ink = FabricColor.resolved(chosen ? .filterChipChosenText : .bodyText, in: appearance).color
        let fill = FabricColor.resolved(chosen ? .filterChipChosen : isHighlighted ? .rowHover : .cardBackground, in: appearance).color
        let edge = chosen ? nil : FabricColor.resolved(.controlEdge, in: appearance).color
        let glyph = avatar == nil ? FabricSymbol.image(SymbolUse(symbol, SearchPageMetrics.chipSymbolSide), hierarchicalColour: ink) : nil
        let mark = trailing.flatMap {
            FabricSymbol.image(SymbolUse($0, SearchPageMetrics.chipTrailingSide, .semibold), hierarchicalColour: ink)
        }
        Self.face.draw(
            in: bounds, words: words, end: end, images: (glyph, mark), rightToLeft: drawsRightToLeft, ink: ink, fill: fill, edge: edge)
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
package final class SearchFilterDivider: SearchFilterDividerView {
    /// Uses the kit's measured line and the search page's current palette.
    package init() {
        super.init(stroke: SearchPageMetrics.filterDividerStroke) { appearance in
            FabricColor.resolved(.hairline, in: DesignAppearance(appearance)).color
        }
    }

    /// The page supplies the line's design roles.
    package required init?(coder: NSCoder) { nil }
}
