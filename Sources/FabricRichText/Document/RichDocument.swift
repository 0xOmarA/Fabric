package import FabricCore
package import FabricProtocol

/// Sanitised rich content: the only representation of message text any surface consumes (ES 1.7.2).
///
/// Every received message becomes one of these through `RichContent` (HTML through the tokenizer, tree
/// builder and sanitiser; plain bodies through `PlainBodyParser`), and every outgoing message is serialised
/// from one by `HTMLSerializer` and `PlainProjection`. No surface parses HTML or interprets text itself
/// (Law 18, RENDER-06), so the timeline, notifications, previews, search and accessibility all read the
/// same tree.
///
/// ```swift
/// let document = RichContent.document(html: "<b>Hello</b> world")
/// let preview = PlainProjection.text(of: document, for: .searchIndex, names: NoMentionNames())
/// ```
package struct RichDocument: Sendable, Hashable {
    /// Top-level blocks.
    package let blocks: [RichBlock]

    /// A document of `blocks`.
    package init(blocks: [RichBlock]) {
        self.blocks = blocks
    }

    /// The document with no content, which a body or formatted body of only whitespace or dropped markup
    /// produces.
    package static let empty = RichDocument(blocks: [])
}

/// Block content.
package indirect enum RichBlock: Sendable, Hashable {
    /// A paragraph.
    case paragraph([RichInline])
    /// `h1` to `h6`.
    case heading(HeadingLevel, [RichInline])
    /// `blockquote`.
    case quote([RichBlock])
    /// `pre`/`code`; language from `class="language-*"`.
    case codeBlock(CodeLanguage, UserText)
    /// `ul` or `ol` with `start`; each item is its own list of blocks.
    case list(ListStyle, items: [[RichBlock]])
    /// `table` with optional caption, header and body rows.
    case table(RichTable)
    /// `details`/`summary`, collapsed by default.
    case details(summary: [RichInline], body: [RichBlock])
    /// `hr`.
    case rule
    /// `div data-mx-maths`: the LaTeX source and the sender's HTML fallback; the timeline typesets the source, or,
    /// when the typesetter cannot set it, shows the fallback, or the source in monospace when the fallback shows
    /// nothing (`MathsDisplay`).
    case maths(source: UserText, fallback: [RichBlock])
}

/// Inline content.
package indirect enum RichInline: Sendable, Hashable {
    /// Text, entities already decoded exactly once.
    case text(UserText)
    /// Bold, italic, underline, strike, superscript, subscript, inline code.
    case styled(InlineStyle, [RichInline])
    /// A web link (allowlisted schemes only).
    case link(LinkTarget, [RichInline])
    /// A user, room or event mention (matrix.to or `matrix:` target), or `@room`; shown as a pill. `action` is what a
    /// `matrix:` URI asked for (`MatrixLink`, applicable actions only), kept so a click can carry the intent; Fabric's
    /// own pills have none and serialise as matrix.to links.
    case mention(MentionTarget, [RichInline], action: MatrixURIAction? = nil)
    /// `data-mx-color` / `data-mx-bg-color` (`#RRGGBB` only).
    case colored(TextColors, [RichInline])
    /// `data-mx-spoiler` with its optional reason.
    case spoiler(SpoilerReason, [RichInline])
    /// `img` with an `mxc` source: drawn at most two line heights tall. `kind` says whether it is a picture, with the
    /// size it declares, or a custom emote (`data-mx-emoticon`, `image_packs.md`), whose size is the specification's.
    case inlineImage(MxcUri, alt: UserText, kind: InlineImageKind)
    /// `span data-mx-maths`: shown like the block form (`MathsDisplay`).
    case maths(source: UserText, fallback: [RichInline])
    /// `br`.
    case lineBreak
}

/// What an `img` stands for (`image_packs.md`): a client MUST treat it as a custom emote if and only if the
/// `data-mx-emoticon` attribute is present, and MUST ignore the attribute's value.
///
/// Only a picture keeps the size it declares: an emote is always sent with the height the specification asks for and
/// no width, so a declared size could not survive a round trip and is not part of the emote.
package enum InlineImageKind: Sendable, Hashable {
    /// A picture in the text, with the size its `width` and `height` declare.
    case picture(DeclaredSize)
    /// A custom emote, with its `title` (the pack shortcode, shown as a tooltip) when the sender gave a non-empty one.
    case customEmote(title: UserText?)
}

/// Construction helpers that keep derived values consistent.
extension RichInline {
    /// Whether the final rendered inline is a hard line break, including through inline styles.
    var endsInLineBreak: Bool {
        switch self {
        case .lineBreak: true
        case .styled(_, let children), .colored(_, let children), .spoiler(_, let children), .link(_, let children):
            children.last?.endsInLineBreak == true
        case .text(let text): text.revealForDisplay().hasSuffix("\n")
        case .mention, .maths, .inlineImage: false
        }
    }

    /// Text from a plain string.
    package static func text(_ string: String) -> RichInline {
        .text(UserText(string))
    }

    /// A link to `url` showing `children`, with its disclosure derived from the children's visible text, so
    /// a parsed link and a composed one with the same parts are equal.
    package static func link(_ url: LinkURL, _ children: [RichInline]) -> RichInline {
        .link(LinkTarget(url: url, visibleText: VisibleText.of(children)), children)
    }
}

/// Custom emotes from image packs (`image_packs.md`).
extension RichInline {
    /// The custom emote of a pack image, as the composer inserts it: `alt` is the image's `body`, or its shortcode
    /// when the body is absent or empty, and `title` is the shortcode.
    package static func customEmote(_ image: ImagePackImage) -> RichInline {
        let alt = image.body.flatMap { $0.isEmpty ? nil : $0 } ?? image.shortcode
        return .inlineImage(image.url, alt: UserText(alt), kind: .customEmote(title: UserText(image.shortcode)))
    }
}
