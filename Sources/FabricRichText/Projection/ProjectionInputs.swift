package import FabricCore

/// Synchronous lookup of the names pills show, answered from DC's member and room store without network
/// (`MentionNames`, ES 1.7.4).
///
/// FabricRichText sits below the stores, so the lookup is a protocol the caller implements over its read
/// model; a missing name falls back to the pill's link text.
package protocol MentionNameLookup: Sendable {
    /// The display name of a mentioned user or room.
    func name(for target: MentionTarget) -> MentionName
}

/// What a name lookup knows about a mention.
package enum MentionName: Sendable, Hashable {
    /// The display name, plain text (a name that looks like a pill or HTML is shown literally, RENDER-11).
    case known(UserText)
    /// No name is known; the pill shows its link text.
    case unknown
}

/// A lookup that knows no names: every pill shows its link text. For surfaces without a member store, and for
/// tests.
package struct NoMentionNames: MentionNameLookup {
    /// A lookup without names.
    package init() {}

    /// Always `.unknown`.
    package func name(for target: MentionTarget) -> MentionName {
        .unknown
    }
}

/// How a projection reads a formula (`data-mx-maths`): as its LaTeX source, or as the timeline draws it, which only
/// the typesetter (FabricTextLayout, above this layer) can say.
package enum ProjectedMaths: Sendable {
    /// Every formula as its LaTeX source: what search, export, the outgoing body and notifications read.
    case source
    /// As drawn (DESIGN C41): a formula `typesetter` sets reads as its source; one it cannot set reads as the fallback
    /// the row draws in its place, or the source where that fallback shows nothing (`MathsDisplay`). VoiceOver's label
    /// of a message.
    case asDrawn(any MathsTypesetting)
}

/// Whether the typesetter sets a formula, the one decision the text layout draws by (`MathsFormula.typesets`).
package protocol MathsTypesetting: Sendable {
    /// Whether the formula of `source` is typeset rather than shown as its fallback.
    func typesets(_ source: UserText) -> Bool
}

/// The localised words some projections insert, supplied by the caller from FabricStrings (which sits at the
/// same layer, so it cannot be imported here).
package struct ProjectionVocabulary: Sendable, Hashable {
    /// Replaces a spoiler's content in notifications and previews, such as "spoiler".
    package let spoiler: String
    /// Announces a hidden spoiler to accessibility, such as "spoiler, hidden".
    package let hiddenSpoiler: String
    /// Announces a quote, such as "quote".
    package let quote: String
    /// Announces a code block, such as "code block".
    package let codeBlock: String
    /// Announces a list item, such as "list item".
    package let listItem: String
    /// Compact wording for a bare event link in a preview that knows no local room name.
    package let messageLink: String?
    /// Whether an accessibility projection reads the spoilers' words (the person revealed every spoiler of the message)
    /// or announces each as hidden.
    package let spoilers: SpoilerSpeech

    package init(
        spoiler: String, hiddenSpoiler: String, quote: String, codeBlock: String, listItem: String,
        messageLink: String? = nil, spoilers: SpoilerSpeech = .hidden
    ) {
        self.spoiler = spoiler
        self.hiddenSpoiler = hiddenSpoiler
        self.quote = quote
        self.codeBlock = codeBlock
        self.listItem = listItem
        self.messageLink = messageLink
        self.spoilers = spoilers
    }

    /// The same words, reading the spoilers as `spoilers` says.
    package func reading(_ spoilers: SpoilerSpeech) -> ProjectionVocabulary {
        ProjectionVocabulary(
            spoiler: spoiler, hiddenSpoiler: hiddenSpoiler, quote: quote, codeBlock: codeBlock, listItem: listItem,
            messageLink: messageLink, spoilers: spoilers)
    }
}

/// How an accessibility projection reads a message's spoilers.
package enum SpoilerSpeech: Sendable, Hashable {
    /// Each spoiler as the hidden-spoiler words, never its own words.
    case hidden
    /// Each spoiler as the spoiler word and then its words: the person revealed every spoiler of the message.
    case revealed
}

/// Which surface a plain projection is for, carrying the words the surface inserts (ES 1.7.5).
package enum ProjectionPurpose: Sendable, Hashable {
    /// One line of at most `PlainProjection.notificationLimit` grapheme clusters; mentions as display names,
    /// spoilers as the vocabulary's word, images as their alt text.
    case notification(ProjectionVocabulary)
    /// The first two lines joined, at most `PlainProjection.previewLimit` grapheme clusters.
    case preview(ProjectionVocabulary)
    /// Full text with structure words (quote, code block, list item) and spoilers announced as hidden.
    case accessibility(ProjectionVocabulary)
    /// Full text including spoiler text and code; mentions as name and ID.
    case searchIndex
    /// A search result's text: what the index holds, its spoiler text and code included, with each mention as the
    /// drawn pill reads it (the name this Mac knows, else its identifier), never its link text.
    case searchResult
    /// Full text with block structure: quotes prefixed `> `, list items `- ` or `1. `, fenced code blocks; what
    /// Copy puts on the pasteboard, spoiler text included.
    case export
    /// Authored lines, with no extra blank between blocks. Uses export markers, with every spoiler as the spec's fallback, `[Spoiler]` or `[Spoiler for <reason>]`, never its
    /// text: the `body` of outgoing messages (`instant_messaging.md` 339 to 343; ES 1.7.5, 1.7.6). The fallback is
    /// the spec's English wire form and is not localised.
    case outgoingBody

    /// Whether the purpose writes block structure: export and the outgoing body.
    var writesStructure: Bool {
        switch self {
        case .export, .outgoingBody: true
        case .notification, .preview, .accessibility, .searchIndex, .searchResult: false
        }
    }

    /// Whether the purpose reads what the row draws: the label for assistive tools, and the notification and the
    /// preview, its lines shortened.
    var readsAsDrawn: Bool {
        switch self {
        case .accessibility, .notification, .preview, .searchResult: true
        case .searchIndex, .export, .outgoingBody: false
        }
    }

    /// Whether the purpose is the body of a message Fabric sends.
    var isOutgoingBody: Bool {
        if case .outgoingBody = self { true } else { false }
    }
}
