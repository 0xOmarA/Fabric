package import FabricRichText

/// A link a person pasted or typed into Fabric (Open Link…, the search field), read as what it points at: a message, a
/// conversation or a person. The ordinary matrix.to form (with `via`) and `matrix:` URIs read the same way
/// (`MatrixLink.parse`, the one parser of these forms); anything else is not a link Fabric opens. A link read here goes
/// to the same entry a `matrix:` URI opened from another app goes to, so where it lands is the same.
///
/// ```swift
/// PastedLink("https://matrix.to/#/!plans:example.org/$launch?via=example.org")   // .message(…)
/// ```
nonisolated package enum PastedLink: Sendable, Hashable {
    /// A link to one message of a conversation.
    case message(MatrixLink)
    /// A link to a conversation.
    case conversation(MatrixLink)
    /// A link to a person.
    case person(MatrixLink)

    /// The longest text, in UTF-8 bytes, that can be a link to a message: a link names a conversation (an id or an
    /// address of at most 255 bytes), a message (an id of at most 255 bytes) and a few servers, so a text longer than
    /// this is not one, and it is refused as malformed text is, before anything reads it.
    package static let maximumLength = 4096

    /// Whether `text` is longer than any link to a message (`maximumLength`): a length check that reads nothing of it.
    package static func isTooLong(_ text: String) -> Bool {
        text.utf8.count > maximumLength
    }

    /// What `text` links to, or nil when it is not a link to a message, a conversation or a person (a text longer than
    /// `maximumLength` is not one, and is not read).
    package init?(_ text: String) {
        guard !Self.isTooLong(text), let link = MatrixLink.parse(text) else {
            return nil
        }
        switch link.target {
        case .event: self = .message(link)
        case .room: self = .conversation(link)
        case .user: self = .person(link)
        case .roomNotification: return nil
        }
    }

    /// The link as read.
    package var link: MatrixLink {
        switch self {
        case .message(let link), .conversation(let link), .person(let link): link
        }
    }
}
