/// What an element is to the tree builder and the sanitiser: the allowlisted elements of the spec
/// (`instant_messaging.md`), the elements whose content is dropped, and everything else.
enum HTMLElementKind: Sendable, Hashable {
    /// `a`.
    case anchor
    /// `b`, `strong`, `i`, `em`, `u`, `s`, `del`, `sup`, `sub`, and `code` outside `pre`.
    case styled(InlineStyle)
    /// `p`.
    case paragraph
    /// `h1` to `h6`.
    case heading(HeadingLevel)
    /// `blockquote`.
    case blockquote
    /// `ul`.
    case unorderedList
    /// `ol`.
    case orderedList
    /// `li`.
    case listItem
    /// `hr`.
    case rule
    /// `br`.
    case lineBreak
    /// `div`.
    case division
    /// `span`.
    case span
    /// `font`, deprecated, read as `span`.
    case font
    /// `img`.
    case image
    /// `pre`.
    case preformatted
    /// `table`.
    case table
    /// `thead`, `tbody`, `tfoot`.
    case tableSection(TableSection)
    /// `tr`.
    case tableRow
    /// `th`, `td`.
    case tableCell(TableCellRole)
    /// `caption`.
    case caption
    /// `details`.
    case details
    /// `summary`.
    case summary
    /// `mx-reply`, removed with its content.
    case replyFallback
    /// `html`, `head`, `body`: unwrapped. Message HTML is a fragment, and fragment parsing ignores these tags, so text
    /// after a `head` tag shows as browsers show it.
    case document
    /// An element removed with its content: `template`, `script`, `style`, `noscript`, `title` and the embedding
    /// elements.
    case dropped(String)
    /// A void element outside the allowlist, such as `input` or `wbr`.
    case otherVoid(String)
    /// Any other element: unwrapped, its text kept.
    case other(String)

    /// The kind of a lower-cased tag name.
    init(name: String) {
        self = Self.known[name] ?? .other(name)
    }

    /// Every named kind, found by hashing the name instead of comparing it with each case in turn, which
    /// keeps tree construction within the ES-B7 budget.
    private static let known: [String: HTMLElementKind] =
        allowlisted
        .merging(droppedNames.map { name in (name, HTMLElementKind.dropped(name)) }) { first, _ in first }
        .merging(otherVoidNames.map { name in (name, HTMLElementKind.otherVoid(name)) }) { first, _ in first }

    /// The kinds of the allowlisted elements, `font`, `mx-reply` and the document elements.
    private static let allowlisted: [String: HTMLElementKind] = [
        "a": .anchor, "b": .styled(.bold), "strong": .styled(.bold), "i": .styled(.italic), "em": .styled(.italic),
        "u": .styled(.underline), "s": .styled(.strikethrough), "del": .styled(.strikethrough),
        "sup": .styled(.superscript), "sub": .styled(.subscript), "code": .styled(.code), "p": .paragraph,
        "h1": .heading(.one), "h2": .heading(.two), "h3": .heading(.three), "h4": .heading(.four),
        "h5": .heading(.five), "h6": .heading(.six), "blockquote": .blockquote, "ul": .unorderedList,
        "ol": .orderedList, "li": .listItem, "hr": .rule, "br": .lineBreak, "div": .division, "span": .span,
        "font": .font, "img": .image, "pre": .preformatted, "table": .table, "thead": .tableSection(.head),
        "tbody": .tableSection(.body), "tfoot": .tableSection(.foot), "tr": .tableRow, "th": .tableCell(.header),
        "td": .tableCell(.data), "caption": .caption, "details": .details, "summary": .summary,
        "mx-reply": .replyFallback, "html": .document, "head": .document, "body": .document,
        // Tree construction reads an `image` start tag as `img`.
        "image": .image,
    ]

    /// Elements removed with their content: metadata, scripts and styles, and embedded content whose text is
    /// only a fallback.
    private static let droppedNames = [
        "template", "script", "style", "noscript", "title", "iframe", "object", "embed", "xmp", "noembed",
        "noframes", "frameset", "frame", "svg", "math", "canvas", "audio", "video", "picture", "map",
    ]

    /// Void elements outside the allowlist.
    private static let otherVoidNames = [
        "area", "base", "basefont", "bgsound", "col", "input", "keygen", "link", "meta", "param", "source", "track", "wbr",
    ]

    /// Whether the element never has children (HTML void elements); `embed` is void and dropped.
    var isVoid: Bool {
        switch self {
        case .rule, .lineBreak, .image, .otherVoid: true
        case .dropped(let name): name == "embed" || name == "frame"
        case .anchor, .styled, .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .listItem, .division,
            .span, .font, .preformatted, .table, .tableSection, .tableRow, .tableCell, .caption, .details, .summary,
            .replyFallback, .document, .other:
            false
        }
    }

    /// Whether a start tag of this element closes an open `p` (HTML's block-level start tags).
    var closesParagraph: Bool {
        switch self {
        case .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .rule, .division, .preformatted, .table,
            .details, .summary:
            true
        case .other(let name): Self.otherBlockNames.contains(name)
        case .anchor, .styled, .listItem, .lineBreak, .span, .font, .image, .tableSection, .tableRow, .tableCell,
            .caption, .replyFallback, .document, .dropped, .otherVoid:
            false
        }
    }

    /// Whether the element is a block for scoping: an end tag of an inline element never closes past one.
    var isBlockBoundary: Bool {
        switch self {
        case .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .listItem, .division, .preformatted,
            .table, .tableSection, .tableRow, .tableCell, .caption, .details, .summary, .replyFallback, .dropped:
            true
        case .other(let name): Self.otherBlockNames.contains(name)
        case .anchor, .styled, .rule, .lineBreak, .span, .font, .image, .document, .otherVoid:
            false
        }
    }

    /// Whether the element limits the scope of table-structure tags (`td`, `tr` and sections close only up to
    /// the nearest table).
    var isTableBoundary: Bool {
        switch self {
        case .table: true
        case .anchor, .styled, .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .listItem, .rule,
            .lineBreak, .division, .span, .font, .image, .preformatted, .tableSection, .tableRow, .tableCell, .caption,
            .details, .summary, .replyFallback, .document, .dropped, .otherVoid, .other:
            false
        }
    }

    /// Block-level elements outside the allowlist that HTML still treats as blocks.
    private static let otherBlockNames: Set<String> = [
        "address", "article", "aside", "center", "dd", "dir", "dl", "dt", "fieldset", "figcaption", "figure",
        "footer", "form", "header", "hgroup", "main", "menu", "nav", "section", "search",
    ]
}

/// The section of a table a row group belongs to.
enum TableSection: Sendable, Hashable {
    /// `thead`.
    case head
    /// `tbody`.
    case body
    /// `tfoot`.
    case foot
}
