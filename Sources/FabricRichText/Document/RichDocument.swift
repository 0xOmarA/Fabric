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
    /// `div data-mx-maths`: LaTeX source shown in monospace with the HTML fallback available.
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
    /// A user, room or event mention (matrix.to or `matrix:` target), or `@room`; shown as a pill.
    case mention(MentionTarget, [RichInline])
    /// `data-mx-color` / `data-mx-bg-color` (`#RRGGBB` only).
    case colored(TextColors, [RichInline])
    /// `data-mx-spoiler` with its optional reason.
    case spoiler(SpoilerReason, [RichInline])
    /// `img` with an `mxc` source (custom emoji): drawn at most two line heights tall.
    case inlineImage(MxcUri, alt: UserText, size: DeclaredSize)
    /// `span data-mx-maths`.
    case maths(source: UserText, fallback: [RichInline])
    /// `br`.
    case lineBreak
}

/// Construction helpers that keep derived values consistent.
extension RichInline {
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
