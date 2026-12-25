internal import FabricCore
internal import FabricProtocol

/// Turns the element tree of message HTML into a `RichDocument`, keeping only the spec's allowlist (ES 1.7.3,
/// C61).
///
/// Allowlisted elements map to blocks and inlines with only their permitted attributes: `a href` with an
/// allowlisted scheme (matrix.to and `matrix:` targets become mentions), `ol start`, `code class` of
/// `language-*`, `span` and `font` colours (`#RRGGBB`), spoilers and maths, `img` with an `mxc://` source
/// (any other source keeps only its `alt` text; nothing is ever fetched). `mx-reply`, `head`, `template`,
/// `script`, `style` and the embedding elements are removed with their content; every other element is
/// unwrapped and its text kept. Inline elements that contain blocks are distributed over those blocks.
/// Whitespace follows HTML outside `pre` (`InlineNormalizer`), and text outside links and code is scanned
/// for links and mentions (`LinkScanner`).
struct Sanitizer {
    private let flow: Flow

    /// The document of a parsed fragment.
    static func document(from nodes: [HTMLNode], as flow: Flow = .html) -> RichDocument {
        let sanitizer = Sanitizer(flow: flow)
        return RichDocument(blocks: flow.blocks(sanitizer.convert(nodes, link: .outside)))
    }

    /// The flow of a list of nodes.
    private func convert(_ nodes: [HTMLNode], link: LinkNesting) -> [FlowItem] {
        nodes.flatMap { node -> [FlowItem] in
            switch node {
            case .text(let text): [.inline(.text(UserText(text)))]
            case .element(let element): convert(element, link: link)
            }
        }
    }

    /// The flow of one element.
    private func convert(_ element: HTMLElement, link: LinkNesting) -> [FlowItem] {
        let children = { convert(element.children, link: link) }
        switch element.kind {
        case .dropped, .replyFallback, .otherVoid:
            return []
        case .document, .other:
            return children()
        case .lineBreak:
            return [.inline(.lineBreak)]
        case .rule:
            return [.block(.rule)]
        case .styled(let style):
            return Flow.wrap(children()) { .styled(style, $0) }
        case .anchor:
            return anchor(element, link: link)
        case .span, .font:
            return span(element, children: children())
        case .image:
            return Self.image(element)
        case .paragraph:
            let content = children()
            if content == [.inline(.lineBreak)] { return [.block(.paragraph([]))] }
            return flow.blocks(content).map(FlowItem.block)
        case .listItem, .tableSection, .tableRow, .tableCell, .caption, .summary:
            return flow.blocks(children()).map(FlowItem.block)
        case .heading(let level):
            return [.block(.heading(level, flow.inlines(children())))]
        case .blockquote:
            return [.block(.quote(flow.blocks(children())))]
        case .unorderedList:
            return [.block(.list(.bulleted, items: listItems(element.children, link: link)))]
        case .orderedList:
            let start = element.attribute("start").map(ListStart.fromAttribute) ?? .one
            return [.block(.list(.numbered(start: start), items: listItems(element.children, link: link)))]
        case .division:
            guard let source = element.attribute("data-mx-maths") else {
                return flow.blocks(children()).map(FlowItem.block)
            }
            return [.block(.maths(source: UserText(source), fallback: flow.blocks(children())))]
        case .preformatted:
            return [.block(Self.codeBlock(element))]
        case .table:
            return TableConversion.flow(of: element, using: flow) { convert($0, link: link) }
        case .details:
            return [.block(details(element, link: link))]
        }
    }

    /// An `a`: a mention, a link, or its unwrapped content when the destination is not allowed or the anchor
    /// sits inside another link.
    private func anchor(_ element: HTMLElement, link: LinkNesting) -> [FlowItem] {
        let children = convert(element.children, link: .inside)
        guard case .outside = link, let href = element.attribute("href") else {
            return children
        }
        if let link = MatrixLink.parse(href) {
            guard !children.isEmpty else {
                return [.inline(.mention(link.target, [], action: link.action))]
            }
            return Flow.wrap(children, nested: .unwrap) { .mention(link.target, $0, action: link.action) }
        }
        guard let url = try? LinkURL(href) else {
            return children
        }
        return Flow.wrap(children, nested: .unwrap) { .link(url, $0) }
    }

    /// A `span` or `font`: maths, then colours inside a spoiler, each only when its attribute is valid.
    private func span(_ element: HTMLElement, children: [FlowItem]) -> [FlowItem] {
        if let source = element.attribute("data-mx-maths") {
            return [.inline(.maths(source: UserText(source), fallback: flow.inlines(children)))]
        }
        let foreground = (element.attribute("data-mx-color") ?? Self.legacyFontColor(element)).flatMap { try? RGBColor(hex: $0) }
        let background = element.attribute("data-mx-bg-color").flatMap { try? RGBColor(hex: $0) }
        let colored =
            TextColors.from(foreground: foreground, background: background).map { colors in
                Flow.wrap(children) { .colored(colors, $0) }
            } ?? children
        guard let reason = element.attribute("data-mx-spoiler") else {
            return colored
        }
        return Flow.wrap(colored) { .spoiler(SpoilerReason.fromAttribute(reason), $0) }
    }

    /// The `color` attribute of a deprecated `font` element.
    private static func legacyFontColor(_ element: HTMLElement) -> String? {
        guard case .font = element.kind else {
            return nil
        }
        return element.attribute("color")
    }

    /// An `img`: an inline image for an `mxc://` source, otherwise only its `alt` text. It is a custom emote exactly
    /// when `data-mx-emoticon` is present, whatever its value (`image_packs.md`), keeping its `title` and dropping the
    /// size it declares; a picture keeps its declared size.
    private static func image(_ element: HTMLElement) -> [FlowItem] {
        let title = element.attribute("title")
        let alt = element.attribute("alt") ?? title ?? ""
        guard let source = element.attribute("src").flatMap({ try? MxcUri($0.trimmingASCIIWhitespace()) }) else {
            return alt.isEmpty ? [] : [.inline(.text(UserText(alt)))]
        }
        let kind: InlineImageKind =
            element.attribute("data-mx-emoticon") == nil
            ? .picture(declaredSize(element)) : .customEmote(title: title.flatMap { $0.isEmpty ? nil : UserText($0) })
        return [.inline(.inlineImage(source, alt: UserText(alt), kind: kind))]
    }

    /// The size an `img` declares through `width` and `height`.
    private static func declaredSize(_ element: HTMLElement) -> DeclaredSize {
        let width = element.attribute("width")
        let height = element.attribute("height")
        guard width != nil || height != nil else {
            return .absent
        }
        guard let widthPixels = width.flatMap(dimension), let heightPixels = height.flatMap(dimension),
            let size = try? PixelSize(width: widthPixels, height: heightPixels)
        else {
            return .invalid
        }
        return .valid(size)
    }

    /// The leading decimal digits of a dimension attribute (`120`, `120px`), as HTML reads it.
    private static func dimension(_ text: String) -> Int? {
        let digits = text.trimmingASCIIWhitespace().prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty || digits.count > 6 ? nil : Int(digits)
    }

    /// The items of a list: each `li` is an item; other content between items forms an item of its own.
    private func listItems(_ nodes: [HTMLNode], link: LinkNesting) -> [[RichBlock]] {
        var items: [[RichBlock]] = []
        var stray: [HTMLNode] = []
        let flushStray = { (items: inout [[RichBlock]], stray: inout [HTMLNode]) in
            let blocks = flow.blocks(convert(stray, link: link))
            if !blocks.isEmpty {
                items.append(blocks)
            }
            stray.removeAll()
        }
        for node in nodes {
            guard case .element(let element) = node, case .listItem = element.kind else {
                stray.append(node)
                continue
            }
            flushStray(&items, &stray)
            items.append(flow.blocks(convert(element.children, link: link)))
        }
        flushStray(&items, &stray)
        return items
    }

    /// A `pre`: its text with `br` as a newline, without the newline that directly follows `<pre>` or ends the
    /// block; the language comes from a sole `code` child.
    private static func codeBlock(_ element: HTMLElement) -> RichBlock {
        let significant = element.children.filter { node in
            guard case .text(let text) = node else {
                return true
            }
            return !text.utf8.allSatisfy(HTMLBytes.isWhitespace)
        }
        let language: CodeLanguage =
            if significant.count == 1, case .element(let code) = significant[0], case .styled(.code) = code.kind {
                code.attribute("class").map(CodeLanguage.fromClassAttribute) ?? .unspecified
            } else {
                .unspecified
            }
        var text = Substring(textContent(element.children))
        if text.first == "\n" {
            text = text.dropFirst()
        }
        if text.last == "\n" {
            text = text.dropLast()
        }
        return .codeBlock(language, UserText(String(text)))
    }

    /// The text of nodes as `pre` shows it: text, `br` as a newline, image `alt` text; dropped elements give
    /// nothing.
    private static func textContent(_ nodes: [HTMLNode]) -> String {
        nodes.map { node in
            switch node {
            case .text(let text):
                return text
            case .element(let element):
                switch element.kind {
                case .lineBreak: return "\n"
                case .image: return element.attribute("alt") ?? ""
                case .dropped, .replyFallback, .otherVoid: return ""
                case .anchor, .styled, .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .listItem, .rule,
                    .division, .span, .font, .preformatted, .table, .tableSection, .tableRow, .tableCell, .caption,
                    .details, .summary, .document, .other:
                    return textContent(element.children)
                }
            }
        }.joined()
    }

    /// A `details`: its first `summary` and the rest of its content.
    private func details(_ element: HTMLElement, link: LinkNesting) -> RichBlock {
        let summaryIndex = element.children.firstIndex { node in
            guard case .element(let child) = node, case .summary = child.kind else {
                return false
            }
            return true
        }
        guard let summaryIndex, case .element(let summary) = element.children[summaryIndex] else {
            return .details(summary: [], body: flow.blocks(convert(element.children, link: link)))
        }
        var rest = element.children
        rest.remove(at: summaryIndex)
        return .details(
            summary: flow.inlines(convert(summary.children, link: link)), body: flow.blocks(convert(rest, link: link)))
    }
}

/// Whether conversion is inside a link, where a nested anchor is unwrapped.
enum LinkNesting {
    /// Not inside an anchor.
    case outside
    /// Inside an anchor.
    case inside
}
