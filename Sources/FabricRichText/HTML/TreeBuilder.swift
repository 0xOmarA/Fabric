/// Builds the element tree of message HTML from tokens with an open-element stack (ES 1.7.3).
///
/// Message HTML is a fragment, so this is a reduced form of the WHATWG tree construction: start tags of
/// blocks close an open `p`; `li`, `td`, `th`, `tr`, `thead`, `tbody` and `tfoot` close their open sibling;
/// a heading closes an open heading; an end tag closes the nearest open element of its name, never past a
/// block for inline elements and never past a table for table parts, and is ignored when nothing matches;
/// void elements never take children. Elements nested deeper than `maximumDepth` are unwrapped into their
/// text (the spec's nesting limit), which also bounds every recursion over the tree.
enum TreeBuilder {
    /// The deepest nesting kept (spec `instant_messaging.md`: tags must not be nested more than 100 levels).
    static let maximumDepth = 100

    /// The top-level nodes of `html`.
    static func build(_ html: String) -> [HTMLNode] {
        var builder = Builder()
        for token in HTMLTokenizer(html) {
            builder.apply(token)
        }
        return builder.finish()
    }
}

/// A node of the parsed tree.
enum HTMLNode: Sendable, Hashable {
    /// An element with its children.
    case element(HTMLElement)
    /// Text with references decoded.
    case text(String)
}

/// An element of the parsed tree.
struct HTMLElement: Sendable, Hashable {
    /// What the element is.
    let kind: HTMLElementKind
    /// The attributes in source order.
    let attributes: [HTMLAttribute]
    /// The children in source order; adjacent text is merged.
    let children: [HTMLNode]

    /// The value of the attribute `name`, when present.
    func attribute(_ name: String) -> String? {
        attributes.first { $0.name == name }?.value
    }
}

/// The mutable state of one tree construction.
private struct Builder {
    /// One open element.
    struct OpenElement {
        /// The tag name, which end tags match.
        let name: String
        /// What the element is.
        let kind: HTMLElementKind
        /// The attributes.
        let attributes: [HTMLAttribute]
        /// The children collected so far.
        var children: [HTMLNode] = []
    }

    /// The children of the fragment.
    private var root: [HTMLNode] = []
    /// The open elements, innermost last.
    private var stack: [OpenElement] = []
    /// Names of start tags past the depth limit that were unwrapped, innermost last, so their end tags do
    /// not close a kept element of the same name.
    private var unwrapped: [String] = []

    /// Applies one token.
    mutating func apply(_ token: HTMLToken) {
        switch token {
        case .startTag(let tag): start(tag)
        case .endTag(let name): end(name)
        case .text(let text): append(text: text)
        }
    }

    /// Closes every open element and returns the fragment.
    mutating func finish() -> [HTMLNode] {
        close(downTo: 0)
        return root
    }

    /// Handles a start tag.
    private mutating func start(_ tag: HTMLStartTag) {
        let kind = HTMLElementKind(name: tag.name)
        if case .document = kind {
            if tag.name == "body", let head = openIndex(of: "head", stoppingAt: { _ in false }) {
                close(downTo: head)
            }
            return
        }
        closeImplicitly(before: kind)
        if kind.isVoid {
            append(.element(HTMLElement(kind: kind, attributes: tag.attributes, children: [])))
            return
        }
        guard stack.count < TreeBuilder.maximumDepth else {
            unwrapped.append(tag.name)
            return
        }
        stack.append(OpenElement(name: tag.name, kind: kind, attributes: tag.attributes))
    }

    /// Closes what a start tag of `kind` implicitly ends.
    private mutating func closeImplicitly(before kind: HTMLElementKind) {
        if kind.closesParagraph, let paragraph = openIndex(of: "p", stoppingAt: { $0.isTableBoundary || Self.isCell($0) }) {
            close(downTo: paragraph)
        }
        switch kind {
        case .heading:
            if let last = stack.last, case .heading = last.kind {
                close(downTo: stack.count - 1)
            }
        case .listItem:
            if let item = openIndex(of: "li", stoppingAt: Self.endsListItemSearch) {
                close(downTo: item)
            }
        case .tableCell:
            if let cell = openIndex(where: { Self.isCell($0.kind) }, stoppingAt: { $0.isTableBoundary || $0 == .tableRow }) {
                close(downTo: cell)
            }
        case .tableRow:
            if let row = openIndex(of: "tr", stoppingAt: { $0.isTableBoundary }) {
                close(downTo: row)
            }
        case .tableSection:
            if let section = openIndex(where: { Self.isSection($0.kind) }, stoppingAt: { $0.isTableBoundary }) {
                close(downTo: section)
            }
        case .anchor:
            if let anchor = openIndex(of: "a", stoppingAt: { $0.isBlockBoundary }) {
                close(downTo: anchor)
            }
        case .styled, .paragraph, .blockquote, .unorderedList, .orderedList, .rule, .lineBreak, .division, .span,
            .font, .image, .preformatted, .table, .caption, .details, .summary, .replyFallback, .document, .dropped,
            .otherVoid, .other:
            break
        }
    }

    /// Handles an end tag.
    private mutating func end(_ name: String) {
        let kind = HTMLElementKind(name: name)
        switch kind {
        case .lineBreak:
            append(.element(HTMLElement(kind: .lineBreak, attributes: [], children: [])))
            return
        case .document:
            return
        case .anchor, .styled, .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .listItem, .rule,
            .division, .span, .font, .image, .preformatted, .table, .tableSection, .tableRow, .tableCell, .caption,
            .details, .summary, .replyFallback, .dropped, .otherVoid, .other:
            break
        }
        if kind.isVoid {
            return
        }
        if unwrapped.last == name {
            unwrapped.removeLast()
            return
        }
        if let index = openIndex(of: name, stoppingAt: Self.endTagBoundary(for: kind)) {
            close(downTo: index)
        }
    }

    /// Appends text to the innermost open element, merging it with a preceding text node.
    private mutating func append(text: String) {
        append(.text(text))
    }

    /// Appends a node to the innermost open element or the fragment.
    private mutating func append(_ node: HTMLNode) {
        if stack.isEmpty {
            Self.append(node, to: &root)
        } else {
            Self.append(node, to: &stack[stack.count - 1].children)
        }
    }

    /// Appends `node` to `children`, merging adjacent text.
    private static func append(_ node: HTMLNode, to children: inout [HTMLNode]) {
        if case .text(let text) = node, case .text(let previous) = children.last {
            children[children.count - 1] = .text(previous + text)
        } else {
            children.append(node)
        }
    }

    /// Pops open elements until the one at `index` is closed, attaching each to its parent.
    private mutating func close(downTo index: Int) {
        while stack.count > index, let open = stack.popLast() {
            append(.element(HTMLElement(kind: open.kind, attributes: open.attributes, children: open.children)))
        }
    }

    /// The stack index of the innermost open element named `name`, searching outwards until an element for
    /// which `boundary` holds.
    private func openIndex(of name: String, stoppingAt boundary: (HTMLElementKind) -> Bool) -> Int? {
        openIndex(where: { $0.name == name }, stoppingAt: boundary)
    }

    /// The stack index of the innermost open element matching `predicate`, searching outwards until an
    /// element for which `boundary` holds (a matching element is found before its own boundary test).
    private func openIndex(where predicate: (OpenElement) -> Bool, stoppingAt boundary: (HTMLElementKind) -> Bool) -> Int? {
        for index in stack.indices.reversed() {
            if predicate(stack[index]) {
                return index
            }
            if boundary(stack[index].kind) {
                return nil
            }
        }
        return nil
    }

    /// Where the search for the element an end tag closes stops.
    private static func endTagBoundary(for kind: HTMLElementKind) -> (HTMLElementKind) -> Bool {
        switch kind {
        case .listItem: { $0 == .unorderedList || $0 == .orderedList || $0.isTableBoundary }
        case .tableCell, .tableRow, .tableSection, .caption: { $0.isTableBoundary }
        case .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .division, .preformatted, .table,
            .details, .summary, .replyFallback, .dropped:
            { $0.isTableBoundary || isCell($0) || $0 == .caption }
        case .other where kind.isBlockBoundary:
            { $0.isTableBoundary || isCell($0) || $0 == .caption }
        case .anchor, .styled, .rule, .lineBreak, .span, .font, .image, .document, .otherVoid, .other:
            { $0.isBlockBoundary }
        }
    }

    /// Where the search for an open `li` stops: any block except `p`, `div` and `address`.
    private static func endsListItemSearch(_ kind: HTMLElementKind) -> Bool {
        switch kind {
        case .paragraph, .division, .other("address"): false
        default: kind.isBlockBoundary
        }
    }

    /// Whether `kind` is `td` or `th`.
    private static func isCell(_ kind: HTMLElementKind) -> Bool {
        if case .tableCell = kind {
            return true
        }
        return false
    }

    /// Whether `kind` is `thead`, `tbody` or `tfoot`.
    private static func isSection(_ kind: HTMLElementKind) -> Bool {
        if case .tableSection = kind {
            return true
        }
        return false
    }
}
