/// One token.
enum HTMLToken: Sendable, Hashable {
    /// A start tag.
    case startTag(HTMLStartTag)
    /// An end tag with its lower-cased name.
    case endTag(String)
    /// Text with references decoded.
    case text(String)
}

/// A start tag with its lower-cased name and its attributes in source order.
struct HTMLStartTag: Sendable, Hashable {
    /// The tag name.
    let name: String
    /// The attributes, without duplicates.
    let attributes: [HTMLAttribute]
    /// Whether the tag ended with `/>`, which only foreign content (`svg`, `math`) honours.
    var selfClosing = false
}

/// One attribute.
struct HTMLAttribute: Sendable, Hashable {
    /// The lower-cased name.
    let name: String
    /// The value with references decoded; empty when the attribute has no value.
    let value: String
}

