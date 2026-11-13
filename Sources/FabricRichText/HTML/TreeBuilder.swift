/// Builds the element tree of message HTML from tokens with an open-element stack (ES 1.7.3).
///
/// Message HTML is a fragment, so this is a reduced form of the WHATWG tree construction: start tags of
/// blocks close an open `p`; `li`, `td`, `th`, `tr`, `thead`, `tbody` and `tfoot` close their open sibling;
/// a heading closes an open heading; an end tag closes the nearest open element of its name, never past a
/// block for inline elements and never past a table for table parts, and is ignored when nothing matches;
/// void elements never take children. No search for an open element passes the standard's scope boundaries
/// `template`, `object`, `marquee`, `applet` and the integration points of SVG and MathML, and `</template>` always
/// closes an open template. Inside `svg` and `math` the rules of foreign content apply: a self-closing tag closes,
/// no tag closes anything implicitly, an end tag closes the nearest foreign element of its name, and the HTML tags
/// that break out of foreign content (`p`, `div`, `b`, `table` and the others the standard lists) close the foreign
/// elements first, so text after them shows as it does in a browser. Text and elements met directly in a table, a
/// row group or a row are foster-parented before the table, as the standard does, so they read in the order a
/// browser shows them. Formatting elements (`a`, `b`, `i`, `font` and the others the standard lists) are kept in the
/// standard's list of active formatting elements: a misnested end tag runs the adoption agency algorithm and a
/// formatting element a block closed is reopened before the next text, so a link covers the text a browser links.
/// Elements nested deeper than `maximumDepth`
/// are unwrapped into their text (the spec's nesting limit), which also bounds every recursion over the tree.
/// Web-platform-tests' tree construction cases check it (`ParserConformanceTests`).
enum TreeBuilder {
    /// The deepest nesting kept (spec `instant_messaging.md`: tags must not be nested more than 100 levels).
    static let maximumDepth = 100

    /// The top-level nodes of `html`.
    static func build(_ html: String) -> [HTMLNode] {
        var builder = Builder()
        var tokenizer = HTMLTokenizer(html)
        while let token = tokenizer.next() {
            builder.apply(token)
            tokenizer.inForeignContent = builder.inForeignContent
            tokenizer.allowsCDATA = builder.inForeignNamespace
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
        /// HTML, or the foreign namespace of an element inside `svg` or `math`.
        var namespace = Namespace.html
        /// For an element foster-parented out of a table, the stack index of the element it goes into when it closes
        /// (-1 for the fragment), which is the table's parent, so it lands before the table.
        var fosterParent: Int?
        /// The element's number within this tree construction, which the list of active formatting elements refers to.
        let id: Int
        /// Whether the standard has taken the element off the stack while it still holds open elements (an `a`
        /// that a later `a` ended inside a table): searches pass over it, and it closes as soon as it is the current
        /// node.
        var detached = false
        /// The children collected so far.
        var children: [HTMLNode] = []
        /// Whether searches in the default scope stop here, worked out once when the element opens.
        private let limitsGeneralScope: Bool
        /// Whether searches in table scope stop here.
        private let limitsTableScope: Bool
        /// Whether the element is foreign content whose own rules apply to the tokens inside it.
        let isForeign: Bool
        /// Whether the element is an HTML table, row group or row, where content is foster-parented.
        let isTableContext: Bool

        /// An open element of `namespace`, foster-parented into `fosterParent` when that is not nil.
        init(
            id: Int, name: String, kind: HTMLElementKind, attributes: [HTMLAttribute], namespace: Namespace = .html,
            fosterParent: Int? = nil
        ) {
            self.id = id
            self.name = name
            self.kind = kind
            self.attributes = attributes
            self.namespace = namespace
            self.fosterParent = fosterParent
            switch namespace {
            case .html:
                limitsTableScope = name == "template"
                limitsGeneralScope = limitsTableScope || name == "object" || name == "marquee" || name == "applet" || name == "select"
                isForeign = false
                isTableContext = Builder.isTableContext(kind)
            case .svg, .math:
                limitsTableScope = false
                limitsGeneralScope = Self.isIntegrationPoint(name: name, attributes: attributes, namespace: namespace)
                isForeign = !limitsGeneralScope
                isTableContext = false
            }
        }

        /// Whether the element's content is HTML although the element is foreign: SVG's `foreignObject`, `desc` and
        /// `title`, MathML's text integration points and an `annotation-xml` that declares HTML.
        var isIntegrationPoint: Bool {
            namespace != .html && limitsGeneralScope
        }

        /// Whether an element of `namespace` named `name` with `attributes` is an integration point.
        private static func isIntegrationPoint(name: String, attributes: [HTMLAttribute], namespace: Namespace) -> Bool {
            switch namespace {
            case .html:
                false
            case .svg:
                name == "foreignobject" || name == "desc" || name == "title"
            case .math:
                ["mi", "mo", "mn", "ms", "mtext"].contains(name)
                    || (name == "annotation-xml"
                        && attributes.contains {
                            $0.name == "encoding"
                                && ["text/html", "application/xhtml+xml"].contains(String(decoding: $0.value.utf8.map(HTMLBytes.asciiLowercased), as: UTF8.self))
                        })
            }
        }

        /// Whether a search for an open element in `scope` stops here: the scope boundaries of the standard that tree
        /// construction for message HTML keeps. Only `template` limits table scope.
        func limits(_ scope: Scope) -> Bool {
            switch scope {
            case .general: limitsGeneralScope
            case .table: limitsTableScope
            }
        }

    }

    /// Which of the standard's scopes a search for an open element uses.
    enum Scope {
        /// The default scope, which `template`, `object`, `marquee`, `applet`, `select` and integration points limit.
        case general
        /// Table scope, for table parts, which only `template` limits.
        case table
    }

    /// The namespace of an element.
    enum Namespace {
        /// HTML.
        case html
        /// SVG, from an `svg` element down.
        case svg
        /// MathML, from a `math` element down.
        case math
    }

    /// HTML start tags that end foreign content (the standard's breakout list); `font` breaks out only with a
    /// `color`, `face` or `size` attribute.
    private static let breakoutTags: Set<String> = [
        "b", "big", "blockquote", "body", "br", "center", "code", "dd", "div", "dl", "dt", "em", "embed", "h1", "h2",
        "h3", "h4", "h5", "h6", "head", "hr", "i", "img", "li", "listing", "menu", "meta", "nobr", "ol", "p", "pre",
        "ruby", "s", "small", "span", "strong", "strike", "sub", "sup", "table", "tt", "u", "ul", "var",
    ]

    /// Whether the current node is foreign content, where the tokenizer reads no raw text.
    var inForeignContent: Bool {
        !stack.isEmpty && stack[stack.count - 1].isForeign
    }

    /// Whether the current node is an SVG or MathML element, integration points included, where CDATA is text.
    var inForeignNamespace: Bool {
        !stack.isEmpty && stack[stack.count - 1].namespace != .html
    }

    /// Where content met directly in a table, a row group or a row goes: the stack index of the innermost open
    /// table's parent, -1 for the fragment; nil when the current node is not one of those.
    private var fosterTarget: Int? {
        guard !stack.isEmpty, stack[stack.count - 1].isTableContext,
            let table = stack.lastIndex(where: { $0.kind == .table && $0.namespace == .html })
        else { return nil }
        return table - 1
    }

    /// The children of the fragment.
    private var root: [HTMLNode] = []
    /// The open elements, innermost last.
    private var stack: [OpenElement] = []
    /// Names of start tags past the depth limit that were unwrapped, innermost last, so their end tags do
    /// not close a kept element of the same name.
    private var unwrapped: [String] = []
    /// The standard's list of active formatting elements, most recent last.
    private var formatting: [FormattingEntry] = []
    /// The number the next open element gets.
    private var nextID = 0

    /// One entry of the list of active formatting elements.
    enum FormattingEntry {
        /// A scope marker, put down by a cell, a caption, `object`, `marquee`, `applet` or `template`.
        case marker
        /// A formatting element, by the number of its open element and what a reopened copy needs.
        case element(id: Int, name: String, kind: HTMLElementKind, attributes: [HTMLAttribute])

        /// The open element's number, nil for a marker.
        var id: Int? {
            switch self {
            case .marker: nil
            case .element(let id, _, _, _): id
            }
        }
    }

    /// The formatting elements of the standard.
    private static let formattingNames: Set<String> = [
        "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike", "strong", "tt", "u",
    ]

    /// The elements that put a marker on the list of active formatting elements.
    private static let markerNames: Set<String> = ["applet", "object", "marquee", "template", "td", "th", "caption"]

    /// The elements of the standard's special category that can be open (void ones never are).
    private static let specialNames: Set<String> = [
        "address", "applet", "article", "aside", "blockquote", "body", "button", "caption", "center", "colgroup", "dd",
        "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frameset",
        "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hgroup", "html", "iframe", "li", "listing", "main",
        "marquee", "menu", "nav", "noembed", "noframes", "noscript", "object", "ol", "p", "plaintext", "pre", "script",
        "search", "section", "select", "style", "summary", "table", "tbody", "td", "template", "textarea", "tfoot",
        "th", "thead", "title", "tr", "ul", "xmp",
    ]

    /// The most entries the list of active formatting elements keeps; the oldest goes first. The standard has no
    /// limit, but reopening a list that grows with the input would make construction quadratic, so this bounds it
    /// for inputs no message writes.
    private static let maximumFormattingEntries = 64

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
        if inForeignContent {
            guard Self.breaksOut(tag) else {
                let namespace = tag.name == "svg" ? .svg : tag.name == "math" ? .math : stack[stack.count - 1].namespace
                startForeign(tag, kind: .other(tag.name), namespace: namespace)
                return
            }
            closeForeignContent()
        }
        let kind = HTMLElementKind(name: tag.name)
        if case .document = kind {
            return
        }
        if Self.isTablePart(kind, name: tag.name), !stack.isEmpty, !stack[stack.count - 1].isTableContext {
            clearBackToTableContext()
        }
        closeImplicitly(before: kind)
        if tag.name == "a" {
            endActiveAnchor()
        }
        if Self.reconstructs(before: kind, name: tag.name), !(fosterTarget != nil && Self.staysInTable(kind, name: tag.name)) {
            reconstructFormatting()
        }
        if tag.name == "nobr", openIndex(of: "nobr", stoppingAt: { $0.isTableBoundary || Self.isCell($0) || $0 == .caption }) != nil {
            _ = adoptionAgency("nobr")
            reconstructFormatting()
        }
        let fosterParent = fosterTarget.flatMap { Self.staysInTable(kind, name: tag.name) ? nil : $0 }
        if tag.name == "svg" || tag.name == "math" {
            startForeign(tag, kind: kind, namespace: tag.name == "svg" ? .svg : .math, fosterParent: fosterParent)
            return
        }
        if kind.isVoid {
            append(.element(HTMLElement(kind: kind, attributes: tag.attributes, children: [])), into: fosterParent)
            return
        }
        guard stack.count < TreeBuilder.maximumDepth else {
            unwrapped.append(tag.name)
            return
        }
        push(name: tag.name, kind: kind, attributes: tag.attributes, fosterParent: fosterParent)
    }

    /// Opens an HTML element, with its entry or marker on the list of active formatting elements.
    private mutating func push(name: String, kind: HTMLElementKind, attributes: [HTMLAttribute], fosterParent: Int?) {
        let element = makeElement(name: name, kind: kind, attributes: attributes, fosterParent: fosterParent)
        stack.append(element)
        if Self.markerNames.contains(name) {
            formatting.append(.marker)
        } else if Self.formattingNames.contains(name) {
            addFormatting(element)
        }
    }

    /// A new open element with the next number.
    private mutating func makeElement(
        name: String, kind: HTMLElementKind, attributes: [HTMLAttribute], namespace: Namespace = .html, fosterParent: Int? = nil
    ) -> OpenElement {
        nextID += 1
        return OpenElement(id: nextID, name: name, kind: kind, attributes: attributes, namespace: namespace, fosterParent: fosterParent)
    }

    /// Puts `element` on the list of active formatting elements, after removing the earliest of three equal ones
    /// since the last marker (the standard's Noah's Ark clause) and the oldest entry beyond the list's bound.
    private mutating func addFormatting(_ element: OpenElement) {
        let sinceMarker = (formatting.lastIndex { $0.id == nil }.map { $0 + 1 }) ?? 0
        let equal = formatting.indices.dropFirst(sinceMarker).filter { index in
            guard case .element(_, let name, _, let attributes) = formatting[index] else { return false }
            return name == element.name && Set(attributes) == Set(element.attributes)
        }
        if equal.count >= 3, let earliest = equal.first {
            formatting.remove(at: earliest)
        }
        if formatting.count >= Self.maximumFormattingEntries, let oldest = formatting.firstIndex(where: { $0.id != nil }) {
            formatting.remove(at: oldest)
        }
        formatting.append(.element(id: element.id, name: element.name, kind: element.kind, attributes: element.attributes))
    }

    /// Removes the entries after the last marker, and the marker, from the list of active formatting elements.
    private mutating func clearFormattingToLastMarker() {
        let marker = formatting.lastIndex { $0.id == nil } ?? 0
        formatting.removeSubrange(marker...)
    }

    /// The stack index of the open element numbered `id`, nil when it is not on the stack.
    private func stackIndex(of id: Int) -> Int? {
        stack.lastIndex { $0.id == id && !$0.detached }
    }

    /// The standard's "reconstruct the active formatting elements": reopens, in order, the formatting elements a
    /// block or a cell closed before their end tag, so the next text or inline element sits inside them again.
    private mutating func reconstructFormatting() {
        guard let last = formatting.last, let lastID = last.id, stackIndex(of: lastID) == nil else { return }
        var first = formatting.count - 1
        while first > 0, let id = formatting[first - 1].id, stackIndex(of: id) == nil {
            first -= 1
        }
        for index in first..<formatting.count {
            guard stack.count < TreeBuilder.maximumDepth,
                case .element(_, let name, let kind, let attributes) = formatting[index]
            else { return }
            let element = makeElement(name: name, kind: kind, attributes: attributes, fosterParent: fosterTarget)
            stack.append(element)
            formatting[index] = .element(id: element.id, name: name, kind: kind, attributes: attributes)
        }
    }

    /// Whether a start tag of `kind` reopens the active formatting elements first: inline and unknown elements do,
    /// blocks, lists, tables and the elements of the head do not.
    private static func reconstructs(before kind: HTMLElementKind, name: String) -> Bool {
        switch kind {
        case .anchor, .styled, .lineBreak, .span, .font, .image, .replyFallback: true
        case .otherVoid(let void): ["area", "input", "keygen", "wbr"].contains(void)
        case .dropped(let dropped): ["svg", "math", "object", "embed", "xmp"].contains(dropped)
        case .other(let other): !kind.closesParagraph && !["form", "plaintext", "textarea", "dd", "dt", "frameset"].contains(other)
        case .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .listItem, .rule, .division, .preformatted,
            .table, .tableSection, .tableRow, .tableCell, .caption, .details, .summary, .document:
            false
        }
    }

    /// The standard's adoption agency algorithm for the end tag `subject` of a formatting element; false when no
    /// formatting element of that name is active, and the end tag is handled like any other.
    private mutating func adoptionAgency(_ subject: String) -> Bool {
        if let current = stack.last, current.namespace == .html, current.name == subject,
            !formatting.contains(where: { $0.id == current.id })
        {
            close(downTo: stack.count - 1)
            return true
        }
        for _ in 0..<8 {
            let sinceMarker = (formatting.lastIndex { $0.id == nil }.map { $0 + 1 }) ?? 0
            guard
                let entry = formatting.indices.dropFirst(sinceMarker).last(where: { index in
                    guard case .element(_, let name, _, _) = formatting[index] else { return false }
                    return name == subject
                }), let id = formatting[entry].id
            else { return false }
            guard let element = stackIndex(of: id) else {
                formatting.remove(at: entry)
                return true
            }
            guard isInScope(element) else {
                return true
            }
            guard let block = ((element + 1)..<stack.count).first(where: { Self.isSpecial(stack[$0]) && !stack[$0].detached }),
                stack.count < TreeBuilder.maximumDepth
            else {
                close(downTo: element)
                formatting.removeAll { $0.id == id }
                return true
            }
            adopt(formattingElement: element, furthestBlock: block)
        }
        return true
    }

    /// Whether the open element at `index` is in the standard's default scope: no table, cell, caption or other
    /// scope boundary between it and the current node.
    private func isInScope(_ index: Int) -> Bool {
        !stack[(index + 1)...].contains { element in
            !element.detached
                && (element.limits(.general) || element.kind.isTableBoundary || Self.isCell(element.kind) || element.kind == .caption)
        }
    }

    /// Whether an open element is in the standard's special category.
    private static func isSpecial(_ element: OpenElement) -> Bool {
        element.namespace == .html ? specialNames.contains(element.name) : element.isIntegrationPoint
    }

    /// One pass of the adoption agency's outer loop for the formatting element at stack index `formattingIndex` and
    /// the furthest block above it at `blockIndex`. The elements between them close where they are, except that the
    /// formatting ones nearest the block (at most three) are copied around the block; the block moves to the common
    /// ancestor (or the innermost copy), its content moves into a new copy of the formatting element inside it, and
    /// that copy takes the formatting element's place on the list and on the stack, just above the block.
    private mutating func adopt(formattingElement formattingIndex: Int, furthestBlock blockIndex: Int) {
        let formattingElement = stack[formattingIndex]
        var bookmarkAfter: Int?
        var copies: [OpenElement] = []
        var counter = 0
        for index in stride(from: blockIndex - 1, to: formattingIndex, by: -1) {
            counter += 1
            let node = stack[index]
            guard let listIndex = formatting.firstIndex(where: { $0.id == node.id }) else { continue }
            guard counter <= 3 else {
                formatting.remove(at: listIndex)
                continue
            }
            let copy = makeElement(name: node.name, kind: node.kind, attributes: node.attributes)
            formatting[listIndex] = .element(id: copy.id, name: copy.name, kind: copy.kind, attributes: copy.attributes)
            if copies.isEmpty {
                bookmarkAfter = copy.id
            }
            copies.append(copy)
        }
        for index in stride(from: blockIndex - 1, through: formattingIndex, by: -1) {
            let node = stack[index]
            append(.element(HTMLElement(kind: node.kind, attributes: node.attributes, children: node.children)), into: node.fosterParent ?? index - 1)
        }
        var block = stack[blockIndex]
        let blockChildren = block.children
        block.children = []
        var replacement = makeElement(name: formattingElement.name, kind: formattingElement.kind, attributes: formattingElement.attributes)
        replacement.children = blockChildren
        var segment = Array(copies.reversed())
        if segment.isEmpty {
            block.fosterParent = formattingElement.fosterParent
        } else {
            segment[0].fosterParent = formattingElement.fosterParent
            block.fosterParent = nil
        }
        segment.append(block)
        segment.append(replacement)
        let blockParent = formattingIndex + copies.count - 1
        let replacementIndex = formattingIndex + copies.count + 1
        let shift = segment.count - (blockIndex - formattingIndex + 1)
        let above = stack[(blockIndex + 1)...].map { element -> OpenElement in
            var element = element
            element.fosterParent = element.fosterParent.map { parent in
                switch parent {
                case ..<formattingIndex: parent
                case formattingIndex..<blockIndex: blockParent
                case blockIndex: replacementIndex
                default: parent + shift
                }
            }
            return element
        }
        stack = Array(stack[..<formattingIndex]) + segment + above
        let replacementEntry = FormattingEntry.element(
            id: replacement.id, name: replacement.name, kind: replacement.kind, attributes: replacement.attributes)
        let formattingEntry = formatting.firstIndex { $0.id == formattingElement.id }
        if let formattingEntry {
            formatting.remove(at: formattingEntry)
        }
        if let bookmarkAfter, let after = formatting.firstIndex(where: { $0.id == bookmarkAfter }) {
            formatting.insert(replacementEntry, at: after + 1)
        } else {
            formatting.insert(replacementEntry, at: Swift.min(formattingEntry ?? formatting.count, formatting.count))
        }
    }

    /// An `a` start tag while an `a` is active ends that one first, through the adoption agency, and takes it off
    /// the list and the stack if the algorithm left it there.
    private mutating func endActiveAnchor() {
        let sinceMarker = (formatting.lastIndex { $0.id == nil }.map { $0 + 1 }) ?? 0
        guard
            let entry = formatting.indices.dropFirst(sinceMarker).last(where: { index in
                guard case .element(_, "a", _, _) = formatting[index] else { return false }
                return true
            }), let id = formatting[entry].id
        else { return }
        _ = adoptionAgency("a")
        formatting.removeAll { $0.id == id }
        if let index = stackIndex(of: id) {
            if index == stack.count - 1 {
                close(downTo: index)
            } else {
                stack[index].detached = true
            }
        }
    }

    /// Whether a start tag met directly in a table stays there rather than being foster-parented: table parts and
    /// the elements the standard keeps in a table (`style`, `script`, `template`, `input`, `form`).
    private static func staysInTable(_ kind: HTMLElementKind, name: String) -> Bool {
        switch kind {
        case .table, .tableSection, .tableRow, .tableCell, .caption: true
        default: ["colgroup", "col", "style", "script", "template", "input", "form"].contains(name)
        }
    }

    /// Whether a start tag is a part of a table: a row group, a row, a cell, a caption or a column.
    private static func isTablePart(_ kind: HTMLElementKind, name: String) -> Bool {
        switch kind {
        case .tableSection, .tableRow, .tableCell, .caption: true
        default: name == "colgroup" || name == "col"
        }
    }

    /// Closes the elements foster-parented out of the innermost open table, when the current insertion point is that
    /// table and not one of its cells or its caption, as the standard clears the stack back to a table context
    /// before a table part.
    private mutating func clearBackToTableContext() {
        guard let table = stack.lastIndex(where: { $0.kind == .table && $0.namespace == .html }),
            !stack[(table + 1)...].contains(where: { Self.isCell($0.kind) || $0.kind == .caption }),
            let context = stack.lastIndex(where: { $0.namespace == .html && Self.isTableContext($0.kind) })
        else { return }
        close(downTo: context + 1)
    }

    /// Whether `kind` is a table, a row group or a row, where text and other elements are foster-parented.
    fileprivate static func isTableContext(_ kind: HTMLElementKind) -> Bool {
        switch kind {
        case .table, .tableSection, .tableRow: true
        default: false
        }
    }

    /// Opens a foreign element, or adds it closed when its tag is self-closing.
    private mutating func startForeign(
        _ tag: HTMLStartTag, kind: HTMLElementKind, namespace: Namespace, fosterParent: Int? = nil
    ) {
        if tag.selfClosing {
            append(.element(HTMLElement(kind: kind, attributes: tag.attributes, children: [])), into: fosterParent)
            return
        }
        guard stack.count < TreeBuilder.maximumDepth else {
            unwrapped.append(tag.name)
            return
        }
        stack.append(makeElement(name: tag.name, kind: kind, attributes: tag.attributes, namespace: namespace, fosterParent: fosterParent))
    }

    /// Whether `tag` ends foreign content.
    private static func breaksOut(_ tag: HTMLStartTag) -> Bool {
        breakoutTags.contains(tag.name)
            || (tag.name == "font" && tag.attributes.contains { ["color", "face", "size"].contains($0.name) })
    }

    /// Closes foreign elements until the current node is HTML or an integration point.
    private mutating func closeForeignContent() {
        while inForeignContent {
            close(downTo: stack.count - 1)
        }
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
            if let cell = openIndex(
                where: { Self.isCell($0.kind) && $0.namespace == .html }, stoppingAt: { $0.isTableBoundary || $0 == .tableRow },
                scope: .table)
            {
                close(downTo: cell)
            }
        case .tableRow:
            if let row = openIndex(of: "tr", stoppingAt: { $0.isTableBoundary }, scope: .table) {
                close(downTo: row)
            }
        case .tableSection:
            if let section = openIndex(
                where: { Self.isSection($0.kind) && $0.namespace == .html }, stoppingAt: { $0.isTableBoundary }, scope: .table)
            {
                close(downTo: section)
            }
        case .styled, .paragraph, .blockquote, .unorderedList, .orderedList, .rule, .lineBreak, .division, .span,
            .font, .image, .preformatted, .table, .caption, .details, .summary, .replyFallback, .document, .dropped,
            .otherVoid, .other, .anchor:
            break
        }
    }

    /// Handles an end tag.
    private mutating func end(_ name: String) {
        if inForeignNamespace {
            if name == "br" || name == "p" {
                closeForeignContent()
            } else {
                var index = stack.count - 1
                while index >= 0, stack[index].namespace != .html {
                    if stack[index].name == name {
                        close(downTo: index)
                        return
                    }
                    index -= 1
                }
            }
        }
        if name == "template" {
            if let template = stack.lastIndex(where: { $0.name == "template" && $0.namespace == .html }) {
                close(downTo: template)
            }
            return
        }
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
        if Self.formattingNames.contains(name), adoptionAgency(name) {
            return
        }
        if let index = openIndex(of: name, stoppingAt: Self.endTagBoundary(for: kind), scope: Self.scope(ofEndTag: kind)) {
            close(downTo: index)
        }
    }

    /// The scope an end tag of `kind` searches: table scope for a table and its parts.
    private static func scope(ofEndTag kind: HTMLElementKind) -> Scope {
        switch kind {
        case .table, .tableSection, .tableRow, .tableCell, .caption: .table
        default: .general
        }
    }

    /// Appends text to the innermost open element, merging it with a preceding text node; text other than
    /// whitespace met directly in a table goes before the table.
    private mutating func append(text: String) {
        let visible = text.contains { !HTMLBytes.isWhitespace($0) }
        if !inForeignNamespace, visible || fosterTarget == nil {
            reconstructFormatting()
        }
        append(.text(text), into: visible ? fosterTarget : nil)
    }

    /// Appends a node to the innermost open element or the fragment.
    private mutating func append(_ node: HTMLNode) {
        append(node, into: nil)
    }

    /// Appends a node to the open element at stack index `parent` (-1 for the fragment), or to the innermost open
    /// element when `parent` is nil.
    private mutating func append(_ node: HTMLNode, into parent: Int?) {
        let index = parent ?? stack.count - 1
        if index < 0 {
            Self.append(node, to: &root)
        } else {
            Self.append(node, to: &stack[index].children)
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
        while stack.count > index || stack.last?.detached == true, let open = stack.popLast() {
            append(.element(HTMLElement(kind: open.kind, attributes: open.attributes, children: open.children)), into: open.fosterParent)
            if open.namespace == .html, Self.markerNames.contains(open.name) {
                clearFormattingToLastMarker()
            }
        }
    }

    /// The stack index of the innermost open HTML element named `name`, searching outwards until an element for
    /// which `boundary` holds or that limits `scope`.
    private func openIndex(of name: String, stoppingAt boundary: (HTMLElementKind) -> Bool, scope: Scope = .general) -> Int? {
        openIndex(where: { $0.name == name && $0.namespace == .html }, stoppingAt: boundary, scope: scope)
    }

    /// The stack index of the innermost open element matching `predicate`, searching outwards until an
    /// element for which `boundary` holds or that limits `scope` (a matching element is found before its own
    /// boundary test).
    private func openIndex(
        where predicate: (OpenElement) -> Bool, stoppingAt boundary: (HTMLElementKind) -> Bool, scope: Scope = .general
    ) -> Int? {
        for index in stack.indices.reversed() where !stack[index].detached {
            if predicate(stack[index]) {
                return index
            }
            if boundary(stack[index].kind) || stack[index].limits(scope) {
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
        case .table: { _ in false }
        case .paragraph, .heading, .blockquote, .unorderedList, .orderedList, .division, .preformatted,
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
