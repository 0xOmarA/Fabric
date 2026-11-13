@testable import FabricRichText

/// A parsed tree reduced to what Fabric's tree keeps, so the standard's tree and Fabric's can be compared.
///
/// Both sides go through the same reduction: comments, doctypes and processing instructions go; elements Fabric
/// removes with their content (`head`, `script`, `style`, `template`, `title`, `svg`, `math` and the other dropped
/// kinds, and everything in the SVG and MathML namespaces) go with their content; `html` and `body` are unwrapped;
/// void elements outside the allowlist (`meta`, `input`, `wbr`), which never hold content, go; elements are compared by
/// their `HTMLElementKind`, which is what Fabric's tree keeps of a name (`b` and `strong` are both bold); attributes
/// are compared as a set; adjacent text is merged.
indirect enum ConformanceNode: Equatable, CustomStringConvertible {
    /// An element.
    case element(HTMLElementKind, [String: String], [ConformanceNode])
    /// Text.
    case text(String)

    var description: String {
        switch self {
        case .element(let kind, let attributes, let children):
            let attributeText = attributes.sorted { $0.key < $1.key }.map { " \($0.key)=\"\($0.value)\"" }.joined()
            return "<\(kind)\(attributeText)>\(children.map(\.description).joined())</>"
        case .text(let text):
            return text
        }
    }

    /// The reduction of the standard's tree.
    static func reduced(_ nodes: [RawNode]) -> [ConformanceNode] {
        merged(
            nodes.flatMap { node -> [ConformanceNode] in
                switch node {
                case .text(let text):
                    return [.text(text)]
                case .other, .templateContents:
                    return []
                case .element(let namespace?, _, _, _) where !namespace.isEmpty:
                    return []
                case .element(_, let name, let attributes, let children):
                    return element(HTMLElementKind(name: name), attributes, reduced(children))
                }
            })
    }

    /// The reduction of Fabric's tree.
    static func reduced(_ nodes: [HTMLNode]) -> [ConformanceNode] {
        merged(
            nodes.flatMap { node -> [ConformanceNode] in
                switch node {
                case .text(let text):
                    return [.text(text)]
                case .element(let element):
                    let attributes = Dictionary(element.attributes.map { ($0.name, $0.value) }) { first, _ in first }
                    return Self.element(element.kind, attributes, reduced(element.children))
                }
            })
    }

    /// An element of `kind` after the reduction: removed, unwrapped or kept.
    private static func element(_ kind: HTMLElementKind, _ attributes: [String: String], _ children: [ConformanceNode]) -> [ConformanceNode] {
        switch kind {
        case .dropped, .otherVoid: []
        case .document: children
        default: [.element(kind, attributes, children)]
        }
    }

    /// `nodes` with adjacent text merged and empty text removed.
    private static func merged(_ nodes: [ConformanceNode]) -> [ConformanceNode] {
        nodes.reduce(into: []) { result, node in
            switch (node, result.last) {
            case (.text(let text), _) where text.isEmpty:
                break
            case (.text(let text), .text(let previous)?):
                result[result.count - 1] = .text(previous + text)
            default:
                result.append(node)
            }
        }
    }
}

/// What a reader of the message sees of a tree, for telling a harmless difference from one that matters: every
/// visible character other than whitespace in order, each with the link it is inside (the `href` of the nearest `a`)
/// and whether it is under a spoiler, and every image with its source and alternative text.
struct VisibleProjection: Equatable, CustomStringConvertible {
    /// One visible item.
    enum Item: Equatable {
        /// A character with its link target, nil outside a link, and whether a spoiler covers it.
        case character(Character, link: String?, spoiler: Bool)
        /// An image.
        case image(source: String?, alternative: String?)
    }

    /// The items in order.
    let items: [Item]

    /// The characters alone, which differ only when one tree shows text the other does not.
    var text: String {
        String(
            items.compactMap { item in
                guard case .character(let character, _, _) = item else { return nil }
                return character
            })
    }

    /// The items with every character's link and spoiler removed: what is shown, wherever it sits.
    var withoutContext: [Item] {
        items.map { item in
            switch item {
            case .character(let character, _, _): .character(character, link: nil, spoiler: false)
            case .image: item
            }
        }
    }

    var description: String {
        var output = ""
        var context: (link: String?, spoiler: Bool) = (nil, false)
        for item in items {
            switch item {
            case .character(let character, let link, let spoiler):
                if link != context.link || spoiler != context.spoiler {
                    output += "[\(link.map { "link:\($0)" } ?? "-")\(spoiler ? " spoiler" : "")]"
                    context = (link, spoiler)
                }
                output.append(character)
            case .image(let source, let alternative):
                output += "[img \(source ?? "-") \(alternative ?? "-")]"
            }
        }
        return output
    }

    /// The projection of a reduced tree.
    init(_ nodes: [ConformanceNode]) {
        var items: [Item] = []
        Self.collect(nodes, link: nil, spoiler: false, into: &items)
        self.items = items
    }

    private static func collect(_ nodes: [ConformanceNode], link: String?, spoiler: Bool, into items: inout [Item]) {
        for node in nodes {
            switch node {
            case .text(let text):
                items += text.filter { !HTMLBytes.isWhitespace($0) }.map { .character($0, link: link, spoiler: spoiler) }
            case .element(.image, let attributes, _):
                items.append(.image(source: attributes["src"], alternative: attributes["alt"]))
            case .element(let kind, let attributes, let children):
                let inner = kind == .anchor ? attributes["href"] ?? "" : link
                collect(children, link: inner, spoiler: spoiler || attributes["data-mx-spoiler"] != nil, into: &items)
            }
        }
    }
}

/// How close Fabric's result for one case is to the standard's.
enum ConformanceOutcome: String, CaseIterable, Comparable {
    /// The reduced trees, or the token streams, are equal.
    case exact
    /// The trees differ in structure (nesting, paragraphs, whitespace), but every visible character, link and image is
    /// the same: a difference in layout, not in what the message says or where its links go.
    case layout
    /// The same characters are visible, but some sit inside a different link or spoiler: link text could be spoofed.
    case scope
    /// One tree shows text or an image the other does not.
    case content
    /// The tokenizer gives different tokens.
    case tokens

    /// Whether a sanitiser reading Fabric's tree could be led to show something other than the standard's tree.
    var mattersForSafety: Bool {
        switch self {
        case .exact, .layout: false
        case .scope, .content, .tokens: true
        }
    }

    private var rank: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rank < rhs.rank
    }

    /// The outcome of comparing Fabric's reduced tree with the standard's.
    static func comparing(fabric: [ConformanceNode], standard: [ConformanceNode]) -> ConformanceOutcome {
        if fabric == standard {
            return .exact
        }
        let fabricView = VisibleProjection(fabric)
        let standardView = VisibleProjection(standard)
        if fabricView == standardView {
            return .layout
        }
        return fabricView.withoutContext == standardView.withoutContext ? .scope : .content
    }
}
