package import QuartzCore

/// What a text or mark is, which sets the ratio it needs (DESIGN.md 2.6.12, [D24]).
nonisolated package enum ContrastKind: Sendable, Hashable, CaseIterable {
    /// Body and list text: 7:1 in every appearance.
    case body
    /// Other text: 4.5:1.
    case text
    /// A glyph or mark that carries meaning: 3:1.
    case glyph
    /// A muted or held list row, the deliberate de-emphasis [D24]: 3:1, and 4.5:1 under Increase Contrast.
    case muted

    /// The ratio needed in `appearance`.
    package func required(in appearance: DesignAppearance) -> CGFloat {
        switch self {
        case .body: 7
        case .text: 4.5
        case .glyph: 3
        case .muted: appearance.isHighContrast ? 4.5 : 3
        }
    }
}

/// The opaque surface at the bottom of a pair's layers.
nonisolated package enum ContrastBase: Sendable, Hashable, CaseIterable {
    /// A card: `cardBackground`.
    case card
    /// The list pane at its lightest pixel, by `FieldPainter` (text on the pane is light in both modes).
    case pane
    /// The field at its lightest pixel under the rail's tiles and labels.
    case field
    /// The field at the rail's foot, under the own avatar (light #481449).
    case fieldUnderOwnAvatar
    /// The call window's stage.
    case callStage
}

/// One text or mark role on its layers (top first) over a base, with what it is.
nonisolated package struct ContrastPair: Sendable, Hashable {
    /// The text's or mark's role.
    package let text: PaintRole
    /// The translucent or opaque layers under it, top first.
    package let layers: [PaintRole]
    /// The opaque surface under the layers.
    package let base: ContrastBase
    /// What the text is.
    package let kind: ContrastKind
    /// What the pair is, for failure messages.
    package let what: String

    /// A pair.
    package init(_ text: PaintRole, on layers: [PaintRole] = [], base: ContrastBase, _ kind: ContrastKind, _ what: String) {
        self.text = text
        self.layers = layers
        self.base = base
        self.kind = kind
        self.what = what
    }
}

/// The text and mark pairs Fabric draws and the contrast each needs (DESIGN.md 2.6.12, C28 to C70), checked by
/// `textPairsMeetContrast` in the four appearances.
///
/// The exemptions are exactly [D24]'s: muted rows (`ContrastKind.muted`) and the dark selected pill against the pane,
/// Slack's exact #7D3986 at about 2.4:1, which is not a registered pair (the row's weight, its text, VoiceOver's state and
/// Increase Contrast's edge carry the selection). Text on glass uses the system label roles and is measured on screen
/// by `GlassScreenCheck`, so it has no pair here.
nonisolated package enum ContrastRules {
    /// Every registered pair.
    package static let pairs: [ContrastPair] = cardPairs + listPairs + railPairs + callPairs

    /// Text and marks on cards: the card, `rowHover`, each row tint and the result cards.
    private static let cardPairs: [ContrastPair] = makeCardPairs()

    /// Builds the card pairs.
    private static func makeCardPairs() -> [ContrastPair] {
        var pairs: [ContrastPair] = []
        let surfaces: [(layers: [PaintRole], name: String)] = [
            ([], "the card"), ([.fixed(.rowHover)], "a hovered row"), ([.fixed(.threadRootTint)], "an open thread root"), ([.theme(.jumpFlashTint)], "the jump flash"),
            ([.fixed(.pinnedTint)], "a pinned row"),
        ]
        for surface in surfaces {
            pairs.append(ContrastPair(.fixed(.bodyText), on: surface.layers, base: .card, .body, "body text on \(surface.name)"))
            pairs.append(ContrastPair(.fixed(.metaText), on: surface.layers, base: .card, .text, "metadata on \(surface.name)"))
            pairs.append(ContrastPair(.fixed(.link), on: surface.layers, base: .card, .text, "a link on \(surface.name)"))
            pairs.append(ContrastPair(.fixed(.nameText), on: surface.layers, base: .card, .text, "a name on \(surface.name)"))
        }
        pairs += [
            ContrastPair(.fixed(.bodyText), on: [.fixed(.resultCard)], base: .card, .body, "body text on a result card"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.resultCard)], base: .card, .text, "metadata on a result card"),
            ContrastPair(.fixed(.nameText), on: [.fixed(.threadsField)], base: .card, .text, "a Threads card's conversation name on the field"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.threadsField)], base: .card, .text, "a Threads card's people on the field"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.tabField)], base: .card, .text, "a header tab's empty words on the field"),
            ContrastPair(.fixed(.bodyText), on: [.fixed(.threadsUnreadTint), .fixed(.cardBackground)], base: .card, .body, "an unread reply in a Threads card"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.threadsUnreadTint), .fixed(.cardBackground)], base: .card, .text, "an unread reply's time in a Threads card"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.selectedCardTint), .fixed(.resultCard)], base: .card, .text, "metadata on the chosen result"),
            ContrastPair(.fixed(.failure), base: .card, .text, "Not delivered on the card"),
            ContrastPair(.fixed(.failure), on: [.fixed(.rowHover)], base: .card, .text, "Not delivered on a hovered row"),
            ContrastPair(.fixed(.inputError), base: .card, .text, "a refusal of input on the card"),
            ContrastPair(.fixed(.inputError), on: [.fixed(.rowHover)], base: .card, .text, "a refusal of input on a hovered row"),
            ContrastPair(.fixed(.destructive), base: .card, .text, "a destructive title"),
            ContrastPair(.fixed(.newLine), base: .card, .text, "the New label"),
            ContrastPair(.fixed(.codeText), on: [.fixed(.codeBlockFill)], base: .card, .body, "code in a code block"),
            ContrastPair(.fixed(.syntaxKeyword), on: [.fixed(.codeBlockFill)], base: .card, .text, "a keyword"),
            ContrastPair(.fixed(.syntaxType), on: [.fixed(.codeBlockFill)], base: .card, .text, "a type"),
            ContrastPair(.fixed(.syntaxNumber), on: [.fixed(.codeBlockFill)], base: .card, .text, "a number"),
            ContrastPair(.fixed(.syntaxComment), on: [.fixed(.codeBlockFill)], base: .card, .text, "a comment"),
            ContrastPair(.fixed(.inlineCodeText), on: [.fixed(.inlineCodeFill)], base: .card, .text, "inline code"),
            ContrastPair(.fixed(.mentionSelfText), on: [.fixed(.mentionSelfFill)], base: .card, .text, "a mention of you"),
            ContrastPair(.fixed(.bodyText), on: [.fixed(.mentionSelfFill)], base: .card, .text, "an @room pill, and the highlight badge"),
            ContrastPair(.fixed(.mentionOtherText), on: [.fixed(.mentionOtherFill)], base: .card, .text, "a mention of someone else"),
            ContrastPair(.fixed(.searchMatchText), on: [.fixed(.searchMatchFill)], base: .card, .text, "a search match"),
            ContrastPair(.fixed(.searchMatchText), on: [.fixed(.searchMatchFill), .fixed(.resultCard)], base: .card, .text, "a match on a result card"),
            ContrastPair(.fixed(.searchTokenText), on: [.fixed(.searchTokenFill)], base: .card, .text, "a modifier clause in the search field"),
            ContrastPair(.fixed(.reactionCountOther), on: [.fixed(.reactionFill)], base: .card, .text, "a reaction's count"),
            ContrastPair(.fixed(.reactionCountOwn), on: [.fixed(.ownReactionFill)], base: .card, .text, "the own reaction's count"),
            ContrastPair(.fixed(.hoverCardText), on: [.fixed(.hoverCardFill)], base: .card, .text, "the hover card's names"),
            ContrastPair(.fixed(.hoverCardSecondaryText), on: [.fixed(.hoverCardFill)], base: .card, .text, "the rest of the hover card's sentence"),
            ContrastPair(.fixed(.onPrimary), on: [.fixed(.primaryGreen)], base: .card, .text, "a green button's title"),
            ContrastPair(.fixed(.onPrimary), on: [.fixed(.signInPrimary)], base: .card, .text, "a sign-in page's primary title"),
            ContrastPair(.fixed(.signInSecondaryText), on: [.fixed(.signInPrimaryDisabled)], base: .card, .text, "a disabled sign-in primary's title"),
            ContrastPair(.fixed(.signInSecondaryText), base: .card, .text, "a sign-in page's lead"),
            ContrastPair(.fixed(.bodyText), on: [.fixed(.signInNoteFill)], base: .card, .text, "the sign-in callout's sentence"),
            ContrastPair(.fixed(.link), on: [.fixed(.signInNoteFill)], base: .card, .text, "the sign-in callout's links"),
            ContrastPair(.fixed(.onPrimary), on: [.fixed(.destructiveFill)], base: .card, .text, "a destructive button's title"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.notEncryptedBadge)], base: .card, .text, "the Not encrypted badge"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.localNoticeFill)], base: .card, .text, "a local notice's detail"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.tileFill)], base: .card, .text, "text on a tile"),
            ContrastPair(.fixed(.bodyText), on: [.fixed(.glyphTileFill)], base: .card, .glyph, "a glyph tile's symbol"),
            ContrastPair(.fixed(.bodyText), on: [.fixed(.bannerWarningFill)], base: .card, .text, "a warning banner's text"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.bannerWarningFill)], base: .card, .text, "a warning banner's quote"),
            ContrastPair(.fixed(.bannerWarningGlyph), on: [.fixed(.bannerWarningFill)], base: .card, .glyph, "a warning banner's glyph"),
            ContrastPair(.fixed(.bodyText), on: [.fixed(.bannerInfoFill)], base: .card, .text, "an information banner's text"),
            ContrastPair(.fixed(.metaText), on: [.fixed(.bannerInfoFill)], base: .card, .text, "an information banner's quote"),
            ContrastPair(.fixed(.bannerInfoGlyph), on: [.fixed(.bannerInfoFill)], base: .card, .glyph, "an information banner's glyph"),
            ContrastPair(.fixed(.accent), base: .card, .glyph, "an accent mark"),
            ContrastPair(.fixed(.prefsNavFocusRing), base: .card, .glyph, "the keyboard's ring on Add Account…"),
            ContrastPair(.fixed(.prefsNavFocusRing), on: [.fixed(.prefsNavHover)], base: .card, .glyph, "the keyboard's ring on Add Account… under the pointer"),
            ContrastPair(.fixed(.securityMark), base: .card, .glyph, "the verified seal and the unverified-Mac dot"),
            ContrastPair(.fixed(.spinnerArc), base: .card, .glyph, "Slack's spinner"),
            ContrastPair(.fixed(.favouriteStar), base: .card, .glyph, "the favourite star"),
            ContrastPair(.theme(.tabUnderline), base: .card, .glyph, "the selected tab's underline"),
            ContrastPair(.fixed(.tabUnderlineNotKey), base: .card, .glyph, "the underline while the window is not key"),
            ContrastPair(.fixed(.pinnedGlyph), on: [.fixed(.pinnedTint)], base: .card, .glyph, "the pin on a pinned row"),
            ContrastPair(.fixed(.presenceOnline), base: .card, .glyph, "presence on a card"),
            ContrastPair(.fixed(.presenceOnline), on: [.fixed(.rowHover)], base: .card, .glyph, "presence on a hovered row"),
            ContrastPair(.fixed(.presenceOnline), on: [.fixed(.tileFill)], base: .card, .glyph, "presence on a tile"),
            ContrastPair(.fixed(.presenceAway), base: .card, .glyph, "the away ring on a card"),
            ContrastPair(.fixed(.presenceAway), on: [.fixed(.rowHover)], base: .card, .glyph, "the away ring on a hovered row"),
            ContrastPair(.fixed(.headerSecondary), base: .card, .text, "the header's topic and the thread's room name"),
        ]
        return pairs
    }

    /// Text and marks on the list pane, its hover pill and its selected pill.
    private static let listPairs: [ContrastPair] = [
        ContrastPair(.theme(.listTextUnread), base: .pane, .body, "an unread row"),
        ContrastPair(.theme(.listTextUnread), on: [.theme(.listHover)], base: .pane, .body, "an unread row under the pointer"),
        ContrastPair(.theme(.listText), base: .pane, .body, "a read row"),
        ContrastPair(.theme(.listText), on: [.theme(.listHover)], base: .pane, .body, "a read row under the pointer"),
        ContrastPair(.theme(.listText), on: [.theme(.listTile)], base: .pane, .text, "the count tile's digits"),
        ContrastPair(.theme(.listMeta), base: .pane, .text, "a section label"),
        ContrastPair(.theme(.listMeta), on: [.theme(.listHover)], base: .pane, .text, "a section label under the pointer"),
        ContrastPair(.theme(.listText), base: .pane, .muted, "a muted row"),
        ContrastPair(.theme(.listSelectedText), on: [.theme(.listSelected)], base: .pane, .text, "the selected row"),
        ContrastPair(.theme(.listSelectedText), on: [.theme(.listSelected)], base: .pane, .glyph, "the focus ring on the selected row"),
        ContrastPair(.theme(.listSelectedInactiveText), on: [.theme(.listSelectedInactive)], base: .pane, .text, "the selected row, window not key"),
        ContrastPair(.theme(.listCountText), on: [.theme(.listCountPill)], base: .pane, .text, "a count pill's digits"),
        ContrastPair(.theme(.listCountPill), base: .pane, .glyph, "a count pill on the pane"),
        ContrastPair(.theme(.listCountPill), on: [.theme(.listHover)], base: .pane, .glyph, "a count pill under the pointer"),
        ContrastPair(.theme(.listMentionText), on: [.theme(.listMentionPill)], base: .pane, .text, "a Mentions row's pill"),
        ContrastPair(.theme(.listPresence), base: .pane, .glyph, "presence in a row"),
        ContrastPair(.theme(.listPresence), on: [.theme(.listHover)], base: .pane, .glyph, "presence under the pointer"),
        ContrastPair(.theme(.listPresenceOnSelected), on: [.theme(.listSelected)], base: .pane, .glyph, "presence on the selected row"),
        ContrastPair(.theme(.listFailure), base: .pane, .glyph, "Not delivered in a row"),
        ContrastPair(.theme(.listFailure), on: [.theme(.listHover)], base: .pane, .glyph, "Not delivered under the pointer"),
        ContrastPair(.theme(.listFailureOnSelected), on: [.theme(.listSelected)], base: .pane, .glyph, "Not delivered on the selected row"),
        ContrastPair(.theme(.listFocusRing), base: .pane, .glyph, "the list focus ring"),
        ContrastPair(.theme(.listFocusRing), on: [.theme(.listHover)], base: .pane, .glyph, "the list focus ring under the pointer"),
        ContrastPair(.theme(.listTextUnread), base: .pane, .glyph, "the unread dot"),
        ContrastPair(.theme(.listMeta), base: .pane, .glyph, "the hollow dot and trailing glyphs"),
    ]

    /// Text and marks on the field: the rail.
    private static let railPairs: [ContrastPair] = [
        ContrastPair(.theme(.railLabel), base: .field, .text, "a rail tab's label"),
        ContrastPair(.theme(.railGlyph), base: .field, .glyph, "a rail symbol"),
        ContrastPair(.theme(.railGlyph), on: [.theme(.railTileSelected)], base: .field, .glyph, "the selected tab's symbol"),
        ContrastPair(.theme(.railGlyph), on: [.theme(.railTileHover)], base: .field, .glyph, "a hovered tab's symbol"),
        ContrastPair(.theme(.railGlyph), on: [.theme(.railCreateFill)], base: .field, .glyph, "the + symbol"),
        ContrastPair(.theme(.railBadgeText), on: [.theme(.railBadge)], base: .field, .text, "a rail badge's digits"),
        ContrastPair(.theme(.railBadge), base: .field, .glyph, "a rail badge on the field"),
        ContrastPair(.theme(.railDot), base: .field, .glyph, "a rail dot"),
        ContrastPair(.theme(.railDot), base: .fieldUnderOwnAvatar, .glyph, "a rail dot by the own avatar"),
        ContrastPair(.theme(.railRing), base: .field, .glyph, "the chosen space's ring"),
        ContrastPair(.theme(.accountTileText), on: [.theme(.accountTile)], base: .field, .text, "the account tile's letter"),
        ContrastPair(.theme(.presenceOnTheme), base: .fieldUnderOwnAvatar, .glyph, "presence on the own avatar"),
    ]

    /// The call window's marks.
    private static let callPairs: [ContrastPair] = [
        ContrastPair(.fixed(.callControlOnGlyph), on: [.fixed(.callControlOn)], base: .callStage, .glyph, "a call control that is on")
    ]

    /// The contrast of `pair` in `appearance` with `theme`: the layers composited over the base, the text over them.
    package static func ratio(of pair: ContrastPair, in appearance: DesignAppearance, theme: FabricTheme = .current) -> CGFloat {
        ratio(
            of: pair, resolve: { resolve($0, appearance, theme) }, base: { baseColour($0, in: appearance, theme: theme) },
            muted: CGFloat(theme.listMuted.value(in: appearance)))
    }

    /// The contrast of `pair` with its roles' colours from `resolve` and its base's from `base`, a muted row's text at
    /// `muted` of its alpha: the same composition as for a built-in theme, for a theme a person brought in (2.7.6).
    package static func ratio(
        of pair: ContrastPair, resolve: (PaintRole) -> SRGBValue, base: (ContrastBase) -> SRGBValue, muted: CGFloat
    ) -> CGFloat {
        let background = pair.layers.reversed().reduce(base(pair.base)) { below, layer in resolve(layer).over(below) }
        var text = resolve(pair.text)
        if pair.kind == .muted {
            text = text.withAlpha(text.alpha * muted)
        }
        return text.over(background).contrast(with: background)
    }

    /// Whether `pair` meets its ratio in `appearance`.
    package static func meets(_ pair: ContrastPair, in appearance: DesignAppearance, theme: FabricTheme = .current) -> Bool {
        ratio(of: pair, in: appearance, theme: theme) >= pair.kind.required(in: appearance)
    }

    /// The opaque colour of a base: the card's value, or the lightest pixel of the pane or field by `FieldPainter` at the
    /// 1440 x 900 reference geometry of 2.5 (key window).
    package static func baseColour(_ base: ContrastBase, in appearance: DesignAppearance, theme: FabricTheme = .current) -> SRGBValue {
        switch base {
        case .card: return FabricColor.resolved(.cardBackground, in: appearance)
        case .callStage: return FabricColor.resolved(.callStage, in: appearance)
        case .pane, .field, .fieldUnderOwnAvatar:
            let painter = FieldPainter(theme: theme, size: FieldPainter.referenceSize, conditions: FieldConditions(appearance: appearance))
            return lightest(base, painter)
        }
    }

    /// The lightest sampled pixel of the region a base names.
    private static func lightest(_ base: ContrastBase, _ painter: FieldPainter) -> SRGBValue {
        var best = SRGBValue(red: 0, green: 0, blue: 0)
        let pane = ReferenceGeometry.listPane
        for row in 0...20 {
            for column in 0...8 {
                let colour: SRGBValue
                switch base {
                case .pane:
                    let point = CGPoint(
                        x: pane.minX + 2 + (pane.width - 4) * CGFloat(column) / 8, y: pane.minY + 2 + (pane.height - 4) * CGFloat(row) / 20)
                    colour = painter.paneColour(at: point, paneTop: pane.minY, paneHeight: pane.height)
                case .field:
                    let rail = ReferenceGeometry.railTiles
                    colour = painter.colour(at: CGPoint(x: rail.minX + rail.width * CGFloat(column) / 8, y: rail.minY + rail.height * CGFloat(row) / 20))
                case .fieldUnderOwnAvatar:
                    colour = painter.colour(at: CGPoint(x: ReferenceGeometry.ownAvatar.midX, y: ReferenceGeometry.ownAvatar.midY))
                case .card, .callStage:
                    colour = best
                }
                if colour.relativeLuminance > best.relativeLuminance {
                    best = colour
                }
            }
        }
        return best
    }

    /// A role's value in `appearance` with `theme`.
    private static func resolve(_ role: PaintRole, _ appearance: DesignAppearance, _ theme: FabricTheme) -> SRGBValue {
        switch role {
        case .fixed(let fixed): FabricColor.resolved(fixed, in: appearance, theme: theme)
        case .theme(let themed): FabricColor.resolved(themed, in: appearance, theme: theme)
        }
    }
}

/// The S1 geometry of 2.5's layout rules at 1440 x 900, in window points from the top leading corner, where the contrast
/// rules and the drift check sample the field and the pane.
nonisolated package enum ReferenceGeometry {
    /// The list pane: x 72 to 332, y 40 to 892.
    package static let listPane = CGRect(x: 72, y: 40, width: 260, height: 852)
    /// The rail's tiles and labels: the 36 pt column centred on x 36, from the account tile (y 50) to the own avatar's
    /// top (y 840).
    package static let railTiles = CGRect(x: 18, y: 50, width: 36, height: 790)
    /// The own avatar: y 840 to 876.
    package static let ownAvatar = CGRect(x: 18, y: 840, width: 36, height: 36)
    /// The band: the window's top 40 pt.
    package static let band = CGRect(x: 0, y: 0, width: 1440, height: 40)
    /// The conversation card: x 340 to 1432, y 40 to 892.
    package static let conversationCard = CGRect(x: 340, y: 40, width: 1092, height: 852)
}
