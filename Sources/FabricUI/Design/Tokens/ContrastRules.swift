package import CoreGraphics

/// The text and background pairs Fabric draws, and the contrast each needs (DESIGN.md 2.6 contrast rules, D24).
///
/// Text under 18 pt regular or 14 pt bold needs 4.5:1; larger text and glyphs that carry meaning need 3:1.
///
/// - In standard contrast a pair marked `messagesParity` may fall below: D24's white on the sent and plain stops and on
///   `pollTint`, and the pairs DESIGN.md 2.6 lists after it, where Messages' own system and ChatKit colours (which light
///   mode must use, D34) are below the ratio. The list is closed: the test asserts it equals 2.6's.
/// - Under Increase Contrast no pair that involves a colour Fabric defines (a ChatKit copy, a measured value, a
///   high-contrast value of Fabric's own) may fall below. A pair made only of AppKit system colours follows the
///   system's own Increase Contrast, which a forced appearance cannot show offscreen (DESIGN.md 5.4); it is reported,
///   not gated (a weaker oracle).
///
/// A background may sit over another (a code background over its bubble, a card over the transcript), so a pair names
/// the layers from the top down; the lowest sits on the window's opaque background.
///
/// ```swift
/// for pair in ContrastRules.pairs where !ContrastRules.meets(pair, in: .dark) { ... }
/// ```
nonisolated package enum ContrastRules {
    /// The pairs: each text or glyph role on the background it sits on.
    package static let pairs: [ContrastPair] = [
        ContrastPair(.bubbleTextSent, on: [.bubbleSentTop], .small, "message text in a sent bubble", .messagesParity),
        ContrastPair(.bubbleTextSent, on: [.bubbleSentBottom], .small, "message text in a sent bubble", .messagesParity),
        ContrastPair(.bubbleTextSent, on: [.bubblePlainTop], .small, "message text in a plain bubble", .messagesParity),
        ContrastPair(.bubbleTextSent, on: [.bubblePlainBottom], .small, "message text in a plain bubble", .messagesParity),
        ContrastPair(.bubbleLinkSent, on: [.bubbleSentBottom], .small, "a link in a sent bubble", .messagesParity),
        ContrastPair(.bubbleTextSent, on: [.codeBackgroundSent, .bubbleSentBottom], .small, "code in a sent bubble", .messagesParity),
        ContrastPair(.pollVotedText, on: [.pollTint], .small, "a voted poll option", .messagesParity),
        ContrastPair(.bubbleTextReceived, on: [.bubbleReceived], .small, "message text in a received bubble", .required),
        ContrastPair(.bubbleLinkReceived, on: [.bubbleReceived], .small, "a link in a received bubble", .messagesParity),
        ContrastPair(.bubbleTextReceived, on: [.codeBackgroundReceived, .bubbleReceived], .small, "code in a received bubble", .required),
        ContrastPair(.replyQuoteTextOwn, on: [.transcriptBackground], .small, "the quote of a reply to one's own message", .messagesParity),
        ContrastPair(.replyQuoteTextOther, on: [.transcriptBackground], .small, "the quote of a reply to another's message", .messagesParity),
        ContrastPair(.secondaryLabel, on: [.transcriptBackground], .small, "sender names, date lines, the header, system events", .messagesParity),
        ContrastPair(.statusText, on: [.transcriptBackground], .small, "status lines", .messagesParity),
        ContrastPair(.statusInteractive, on: [.transcriptBackground], .small, "Edited, Read by…, N Replies, N Photos", .messagesParity),
        ContrastPair(.failure, on: [.transcriptBackground], .small, "Not Delivered", .messagesParity),
        ContrastPair(.label, on: [.transcriptBackground], .large, "the room intro's name", .required),
        ContrastPair(.secondaryLabel, on: [.transcriptBackground], .large, "an empty state's title", .required),
        ContrastPair(.pollUnvotedText, on: [.pollUnvotedFill, .transcriptBackground], .small, "an unvoted poll option", .messagesParity),
        ContrastPair(.label, on: [.contentCardFill, .transcriptBackground], .small, "a content card's title", .required),
        ContrastPair(.secondaryLabel, on: [.contentCardFill, .transcriptBackground], .small, "a content card's body", .messagesParity),
        ContrastPair(.label, on: [.overlayOpaque], .small, "a conversation row's name", .required),
        ContrastPair(.secondaryLabel, on: [.overlayOpaque], .small, "a conversation row's preview and time", .messagesParity),
        ContrastPair(.unread, on: [.overlayOpaque], .glyph, "the unread mark", .required),
        ContrastPair(.white, on: [.tapbackOwn], .glyph, "a glyph on one's own tapback badge", .required),
        ContrastPair(.tapbackHeart, on: [.tapbackOther], .glyph, "the heart on another's tapback badge", .messagesParity),
    ]

    /// Whether `pair` meets its ratio in `appearance`, or is allowed not to there.
    package static func meets(_ pair: ContrastPair, in appearance: DesignAppearance) -> Bool {
        if ratio(of: pair, in: appearance) >= pair.required {
            return true
        }
        switch ContrastLevel(appearance) {
        case .standard: return pair.standard == .messagesParity
        case .high: return pair.isSystemOnly
        }
    }

    /// The contrast of `pair` in `appearance`: the text composited over its layers, the layers over each other, the
    /// lowest one over the window's opaque background.
    package static func ratio(of pair: ContrastPair, in appearance: DesignAppearance) -> CGFloat {
        let base = FabricColor.resolved(.overlayOpaque, in: appearance)
        let background = pair.layers.reversed().reduce(base) { below, layer in FabricColor.resolved(layer, in: appearance).over(below) }
        let text = FabricColor.resolved(pair.text, in: appearance).over(background)
        return text.contrast(with: background)
    }
}

/// One text or glyph role on its background layers (top first), with what it is and its standard-contrast rule.
nonisolated package struct ContrastPair: Sendable, Hashable {
    /// The text's or glyph's colour role.
    package let text: ColourRole
    /// The background layers, top first.
    package let layers: [ColourRole]
    /// What the text is, which decides its ratio.
    package let kind: TextKind
    /// Where the pair appears.
    package let use: String
    /// Whether standard contrast may fall below the ratio for Messages' colours.
    package let standard: StandardContrastRule

    /// A pair.
    package init(_ text: ColourRole, on layers: [ColourRole], _ kind: TextKind, _ use: String, _ standard: StandardContrastRule) {
        self.text = text
        self.layers = layers
        self.kind = kind
        self.use = use
        self.standard = standard
    }

    /// The ratio the pair needs.
    package var required: CGFloat {
        switch kind {
        case .small: 4.5
        case .large, .glyph: 3
        }
    }

    /// Whether every colour of the pair is an AppKit system colour in all four appearances, so Increase Contrast is
    /// the system's to apply.
    package var isSystemOnly: Bool {
        ([text] + layers).allSatisfy { role in
            let definition = role.definition
            return [definition.light, definition.dark, definition.highContrastLight, definition.highContrastDark].allSatisfy { value in
                switch value {
                case .appKit, .appKitAlpha: true
                case .chatKit, .measured, .fabric, .white, .black, .clear, .blendTowardWhite, .role: false
                }
            }
        }
    }
}

/// What standard contrast asks of a pair.
nonisolated package enum StandardContrastRule: Sendable, Hashable, CaseIterable {
    /// The ratio holds.
    case required
    /// Messages' colours may fall below the ratio (D24 and the pairs DESIGN.md 2.6 lists after it).
    case messagesParity
}

/// The kinds of text the contrast rules tell apart.
nonisolated package enum TextKind: Sendable, Hashable, CaseIterable {
    /// Text under 18 pt regular or 14 pt bold: 4.5:1.
    case small
    /// Larger text: 3:1.
    case large
    /// A glyph that carries meaning (unread dot, "@", status symbols, toolbar symbols) or a focus ring: 3:1.
    case glyph
}
