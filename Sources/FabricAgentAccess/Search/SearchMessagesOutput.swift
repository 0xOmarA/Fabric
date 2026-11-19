internal import FabricCore
package import FabricJSON
package import FabricMCP
internal import FabricSearch
internal import FabricStore
internal import FabricSync
internal import Foundation

// Every value `search_messages` reads or writes on the wire, in one file, so the answer's shape changes in one place
// (agent access 15.17; the search spec's "For programs").
//
// One difference from the spec's output, which the framework's pages impose: `total`, `sort`, `understood` and
// `coverage` sit under the page's `summary` member, as every paged tool's page-level fields do (5.10, 7.1), beside
// `results` and `next_cursor`.

/// One result.
struct FoundMessage: PageItem, ToolOutput, Hashable {
    /// The message, its text cut to an excerpt.
    let message: MessageItem
    /// Its conversation.
    let conversation: ConversationLabel
    /// The thread it belongs to.
    let threadRoot: EventId?
    /// Its permalink.
    let link: PermalinkText?
    /// The words in it that matched.
    let matchedWords: [UntrustedText]
    /// The messages around it, when asked.
    let context: ResultContext?

    /// The page member.
    static let pageMember: FieldName = "results"
    /// The shape.
    static let shape = ObjectShape(
        FoundMessage.init(message:conversation:threadRoot:link:matchedWords:context:),
        Field("message", \.message, doc: "The message, its text cut to at most 600 characters around the first match (text_truncated tells)."),
        Field("conversation", \.conversation, doc: "Its conversation."), Field("thread_root", \.threadRoot, doc: "The thread it belongs to."),
        Field("link", \.link, doc: "A matrix.to link to the message, for citing it; Fabric opens it in place."),
        Field("matched_words", \.matchedWords, doc: "The words in the message that matched, at most 10."),
        Field("context", \.context, doc: "The messages around it, when context was asked; from its thread for a thread reply."))
}

/// The messages around a result.
struct ResultContext: ToolOutput, Hashable {
    /// Before it, oldest first.
    let before: [MessageItem]
    /// After it, oldest first.
    let after: [MessageItem]

    /// The shape.
    static let shape = ObjectShape(
        ResultContext.init(before:after:), Field("before", \.before, doc: "Messages before it, oldest first, texts cut at 300 characters."),
        Field("after", \.after, doc: "Messages after it, oldest first, texts cut at 300 characters."))
}

/// The page-level fields.
struct SearchSummary: SchemaObject, Hashable {
    /// How many messages match.
    let total: SearchTotalValue?
    /// The order.
    let sort: SearchSortValue
    /// How the query was read.
    let understood: Understood
    /// What was and was not searched.
    let coverage: CoverageValue

    /// The shape.
    static let shape = ObjectShape(
        SearchSummary.init(total:sort:understood:coverage:), Field("total", \.total, doc: "How many messages match; absent while this Mac's search cannot count them."),
        Field("sort", \.sort, doc: "The order the results are in, which differs from the one asked when this Mac cannot rank yet."),
        Field("understood", \.understood, doc: "How the query was read; check it, and fix the query when it was not read as you meant."),
        Field("coverage", \.coverage, doc: "What was and was not searched; tell the user when complete is false."))
}

/// How many messages match.
struct SearchTotalValue: ToolOutput, Hashable {
    /// The count.
    let count: Int64
    /// False when counting stopped at 1,000.
    let exact: Bool

    /// The shape.
    static let shape = ObjectShape(
        SearchTotalValue.init(count:exact:), Field("count", \.count, doc: "How many messages match."),
        Field("exact", \.exact, doc: "false when counting stopped at 1,000."))
}

/// How the query was read (the search spec's `understood`), from the parser and the resolver, so a model sees its
/// query as Fabric read it. Every part is the model's own text or a name read from the user's data, so all are
/// untrusted text.
struct Understood: ToolOutput, Hashable {
    /// Words and beginnings every result holds.
    let terms: [UntrustedText]
    /// Phrases every result holds.
    let phrases: [UntrustedText]
    /// Words and phrases no result holds.
    let excluded: [UntrustedText]
    /// Filters that resolved.
    let filters: [UnderstoodFilter]
    /// Filters that name nothing usable.
    let unresolved: [UnresolvedFilter]
    /// OR groups.
    let either: [[UntrustedText]]
    /// What the parser ignored or read as text.
    let notes: [QueryNote]
    /// The correction the results are for, when the query as typed found nothing (T4).
    let corrected: CorrectedQuery?

    /// The shape.
    static let shape = ObjectShape(
        Understood.init(terms:phrases:excluded:filters:unresolved:either:notes:corrected:),
        Field("terms", \.terms, doc: "Words every result holds; word* is a beginning."),
        Field("phrases", \.phrases, doc: "Exact phrases every result holds."), Field("excluded", \.excluded, doc: "Words and phrases no result holds."),
        Field("filters", \.filters, doc: "Filters as read and what they resolved to."),
        Field("unresolved", \.unresolved, doc: "Filters that name nothing usable; while any is listed there are no results. Fix the query with a candidate."),
        Field("either", \.either, doc: "OR groups: each result holds at least one of each group."),
        Field("notes", \.notes, doc: "Parts of the query that were ignored or read as plain text."),
        Field(
            "corrected", \.corrected,
            doc: "Present when the query as typed found nothing: the results are for the query with these words corrected. Tell the user, and search again as typed if the correction is wrong."))

    /// The reading `echo` gives.
    init(_ echo: QueryEcho) {
        let text = { (string: String) in UntrustedText(UserText(string)) }
        terms = echo.terms.map(text)
        phrases = echo.phrases.map(text)
        excluded = echo.excluded.map(text)
        filters = echo.filters.map { filter in
            UnderstoodFilter(
                modifier: text(filter.modifier), value: text(filter.value), excluded: filter.excluded ? true : nil,
                resolvedTo: filter.resolvedTo.map { NamedValue(id: text($0.id), name: text($0.name)) },
                from: filter.range?.from.map(InstantValue.init), before: filter.range?.before.map(InstantValue.init))
        }
        unresolved = echo.unresolved.map { filter in
            UnresolvedFilter(
                modifier: text(filter.modifier), value: text(filter.value), reason: text(filter.reason),
                candidates: filter.candidates.map { NamedValue(id: text($0.id), name: text($0.name)) })
        }
        either = echo.either.map { $0.map(text) }
        notes = echo.notes.map { QueryNote(code: text($0.code), text: text($0.text)) }
        corrected = nil
    }

    /// This reading with `clause`, which the answering engine cannot run, as a note naming it (Q6): the query is valid,
    /// a part of it cannot run on this Mac yet, and the search gives no results rather than drop the part.
    func unsupported(_ clause: SearchUnsupported) -> Understood {
        let named: String =
            switch clause {
            case .mentions: "mentions:"
            case .hasVideo: "has:video"
            case .hasAudio: "has:audio"
            case .hasPoll: "has:poll"
            case .hasLocation: "has:location"
            case .emojiReaction: "has: with an emoji"
            case .typeFilter: "type:"
            case .exclusionInsideOr: "an excluded word or phrase inside OR"
            case .nothingToMatch: "a query of only exclusions or dates"
            case .excludedDateRange: "an excluded date range"
            case .dateInsideOr: "a date range inside OR"
            }
        let note = QueryNote(code: UntrustedText(UserText("not_supported_yet")), text: UntrustedText(UserText(named)))
        return Understood(
            terms: terms, phrases: phrases, excluded: excluded, filters: filters, unresolved: unresolved, either: either, notes: notes + [note],
            corrected: corrected)
    }

    /// This reading with `corrections`, when there are any: the words as typed and as searched, each in typed order.
    func correcting(_ corrections: [WordCorrection]) -> Understood {
        let corrected =
            corrections.isEmpty
            ? nil
            : CorrectedQuery(
                from: UntrustedText(UserText(corrections.map(\.from).joined(separator: " "))),
                to: UntrustedText(UserText(corrections.map(\.to).joined(separator: " "))))
        return Understood(
            terms: terms, phrases: phrases, excluded: excluded, filters: filters, unresolved: unresolved, either: either, notes: notes,
            corrected: corrected)
    }

    /// A reading from its parts (the schema's decoder).
    init(
        terms: [UntrustedText], phrases: [UntrustedText], excluded: [UntrustedText], filters: [UnderstoodFilter], unresolved: [UnresolvedFilter],
        either: [[UntrustedText]], notes: [QueryNote], corrected: CorrectedQuery?
    ) {
        self.terms = terms
        self.phrases = phrases
        self.excluded = excluded
        self.filters = filters
        self.unresolved = unresolved
        self.either = either
        self.notes = notes
        self.corrected = corrected
    }
}

/// The corrected words (the spec's `corrected: {from, to}`): every word spelling help corrected (SP7), in typed order.
struct CorrectedQuery: ToolOutput, Hashable {
    /// The words as typed, separated by spaces.
    let from: UntrustedText
    /// The words searched instead, in the same order.
    let to: UntrustedText

    /// The shape.
    static let shape = ObjectShape(
        CorrectedQuery.init(from:to:), Field("from", \.from, doc: "The words as typed, separated by spaces."),
        Field("to", \.to, doc: "The words searched instead, in the same order."))
}

/// A filter as read.
struct UnderstoodFilter: ToolOutput, Hashable {
    /// The modifier's name.
    let modifier: UntrustedText
    /// Its value.
    let value: UntrustedText
    /// True when the filter excludes.
    let excluded: Bool?
    /// The people or conversations it resolved to.
    let resolvedTo: [NamedValue]
    /// For a date, the first instant kept.
    let from: InstantValue?
    /// For a date, the first instant no longer kept.
    let before: InstantValue?

    /// The shape.
    static let shape = ObjectShape(
        UnderstoodFilter.init(modifier:value:excluded:resolvedTo:from:before:), Field("modifier", \.modifier, doc: "The modifier, such as from or in."),
        Field("value", \.value, doc: "Its value as read."), Field("excluded", \.excluded, doc: "true when the filter excludes (-from:...)."),
        Field("resolved_to", \.resolvedTo, doc: "The people or conversations it means; a space means each of its conversations."),
        Field("from", \.from, doc: "For a date filter, the first instant kept (RFC 3339)."),
        Field("before", \.before, doc: "For a date filter, the first instant no longer kept (RFC 3339)."))
}

/// A filter that names nothing usable.
struct UnresolvedFilter: ToolOutput, Hashable {
    /// The modifier's name.
    let modifier: UntrustedText
    /// Its value.
    let value: UntrustedText
    /// not_found, ambiguous or unreadable.
    let reason: UntrustedText
    /// For ambiguous, what it may mean.
    let candidates: [NamedValue]

    /// The shape.
    static let shape = ObjectShape(
        UnresolvedFilter.init(modifier:value:reason:candidates:), Field("modifier", \.modifier, doc: "The modifier."),
        Field("value", \.value, doc: "Its value as typed."), Field("reason", \.reason, doc: "not_found, ambiguous or unreadable."),
        Field("candidates", \.candidates, doc: "For ambiguous, the people or conversations it may mean; use one's id in the query."))
}

/// A person or conversation by ID and name.
struct NamedValue: ToolOutput, Hashable {
    /// The user or room ID.
    let id: UntrustedText
    /// The name.
    let name: UntrustedText

    /// The shape.
    static let shape = ObjectShape(NamedValue.init(id:name:), Field("id", \.id, doc: "The user or room ID."), Field("name", \.name, doc: "The name."))
}

/// A parser note.
struct QueryNote: ToolOutput, Hashable {
    /// A stable code.
    let code: UntrustedText
    /// The part of the query it concerns.
    let text: UntrustedText

    /// The shape.
    static let shape = ObjectShape(
        QueryNote.init(code:text:),
        Field(
            "code", \.code,
            doc: "unclosed_quote, empty_phrase, lone_minus, dangling_or, repeated_or, prefix_too_short, modifier_without_value, unsupported_modifier, unreadable_value, or not_supported_yet (this Mac's search cannot run that part yet, so there are no results: leave it out and search again)."),
        Field("text", \.text, doc: "The part of the query it concerns."))
}

/// What was and was not searched (the spec's `coverage`).
struct CoverageValue: ToolOutput, Hashable {
    /// Whether every conversation in scope was searched to its start.
    let complete: Bool
    /// The conversations searched.
    let conversationsSearched: Int64
    /// The least covered conversations, at most 20.
    let incomplete: [IncompleteConversation]
    /// How many conversations were not completely searched.
    let incompleteCount: Int64
    /// Conversations the grant hides, not searched.
    let excludedEncryptedConversations: Int64
    /// What the server did.
    let server: ServerSearchValue
    /// When ranking was bounded, among how many of the newest matches.
    let rankedAmongNewest: Int64?

    /// The shape.
    static let shape = ObjectShape(
        CoverageValue.init(complete:conversationsSearched:incomplete:incompleteCount:excludedEncryptedConversations:server:rankedAmongNewest:),
        Field("complete", \.complete, doc: "true when every conversation in scope was searched back to its start."),
        Field("conversations_searched", \.conversationsSearched, doc: "How many conversations were searched."),
        Field("incomplete", \.incomplete, doc: "The least covered conversations first, at most 20."),
        Field("incomplete_count", \.incompleteCount, doc: "How many conversations were not completely searched."),
        Field(
            "excluded_encrypted_conversations", \.excludedEncryptedConversations,
            doc: "Encrypted conversations this app may not read, so not searched."),
        Field(
            "server", \.server,
            doc: "searched, not_needed, not_asked (server is never), offline, failed, unsupported, or not_available_to_guest."),
        Field("ranked_among_newest", \.rankedAmongNewest, doc: "When present, results were ranked among only this many of the newest matches."))
}

extension CoverageValue {
    /// The same coverage with the page's ranking bound.
    func ranked(amongNewest bound: Int64?) -> CoverageValue {
        CoverageValue(
            complete: complete, conversationsSearched: conversationsSearched, incomplete: incomplete, incompleteCount: incompleteCount,
            excludedEncryptedConversations: excludedEncryptedConversations, server: server, rankedAmongNewest: bound)
    }
}

/// One conversation that was not completely searched.
struct IncompleteConversation: ToolOutput, Hashable {
    /// The conversation.
    let conversation: ConversationLabel
    /// Searched back to this instant, in milliseconds since 1970.
    let searchedBackTo: Int64?
    /// How much history this Mac holds.
    let history: HistoryValue
    /// Messages that will never be readable.
    let unreadableMessages: Int64
    /// Messages waiting for their keys.
    let waitingForKeys: Int64

    /// The shape.
    static let shape = ObjectShape(
        IncompleteConversation.init(conversation:searchedBackTo:history:unreadableMessages:waitingForKeys:),
        Field("conversation", \.conversation, doc: "The conversation."),
        Field("searched_back_to", \.searchedBackTo, doc: "Messages from this time on were searched, in milliseconds since 1970."),
        Field("history", \.history, doc: "complete, partial or not_downloaded."),
        Field("unreadable_messages", \.unreadableMessages, doc: "Messages that can never be decrypted, so were not searched."),
        Field("waiting_for_keys", \.waitingForKeys, doc: "Messages that cannot be read yet, so were not searched."))
}

/// How much history this Mac holds.
enum HistoryValue: String, SchemaEnumValue {
    /// All of it.
    case complete
    /// Back to a date.
    case partial
    /// Nothing older than what sign-in brought.
    case notDownloaded = "not_downloaded"

    /// The value of how far back a conversation is searched (search coverage 2.4): every message is complete, back to
    /// a date is partial. An account that holds only synced messages or nothing above its newest gap is marked as
    /// not downloaded. When coverage is unknown, it follows whether gaps remain.
    init(_ reach: SearchedHistory?, gapsRemain: Bool) {
        switch reach {
        case .all: self = .complete
        case .back: self = .partial
        case .notDownloaded, .nothing: self = .notDownloaded
        case nil: self = gapsRemain ? .partial : .complete
        }
    }
}

/// What the server did for this search (C2, C3).
enum ServerSearchValue: String, SchemaEnumValue {
    /// It was asked and answered.
    case searched
    /// Nothing in scope needed it.
    case notNeeded = "not_needed"
    /// The call said `server: never`.
    case notAsked = "not_asked"
    /// This Mac is offline.
    case offline
    /// It failed.
    case failed
    /// It does not search.
    case unsupported
    /// A guest account cannot search its server.
    case notAvailableToGuest = "not_available_to_guest"
}

/// The order.
enum SearchSortValue: String, SchemaEnumValue {
    /// Most relevant first.
    case relevance
    /// Newest first.
    case newest
    /// Oldest first.
    case oldest

    /// The value of the engine's order.
    init(_ order: SearchSort) {
        switch order {
        case .relevance: self = .relevance
        case .newest: self = .newest
        case .oldest: self = .oldest
        }
    }

    /// The engine's order.
    var engine: SearchSort {
        switch self {
        case .relevance: .relevance
        case .newest: .newest
        case .oldest: .oldest
        }
    }
}

/// Thread replies in or out.
enum ThreadFilterValue: String, SchemaEnumValue {
    /// Either.
    case any
    /// Only thread messages (`is:thread`).
    case only
    /// No thread replies.
    case exclude
}

/// Whether the server may be asked.
enum ServerUseValue: String, SchemaEnumValue {
    /// When this Mac lacks history of an unencrypted conversation.
    case auto
    /// Never.
    case never
}

/// `has`'s kinds.
enum MessageFeatureValue: String, SchemaEnumValue {
    /// Holds a link.
    case link
    /// Is a file, image, video or audio.
    case file
    /// Is an image.
    case image
    /// Is a video.
    case video
    /// Is audio.
    case audio
    /// Is a poll.
    case poll
    /// Is a location.
    case location
    /// Is pinned.
    case pin
    /// Has a reaction.
    case reaction

    /// The engine's feature.
    var engine: MessageFeature {
        switch self {
        case .link: .link
        case .file: .file
        case .image: .image
        case .video: .video
        case .audio: .audio
        case .poll: .poll
        case .location: .location
        case .pin: .pin
        case .reaction: .reaction
        }
    }
}

/// An exact instant a program gives (RFC 3339, with an offset or `Z`, fractions of a second allowed): no rounding to
/// days, since a program means the instant it gives (15.17).
struct InstantArgument: SchemaValue, Hashable {
    /// The instant in milliseconds since 1970, rounded down.
    let milliseconds: Int64

    /// `string`, `format: date-time`.
    static var schema: JSONSchema {
        JSONSchema(["type": "string", "format": "date-time", "maxLength": 64])
    }

    /// Decodes RFC 3339 text; anything else is a pattern fault.
    init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        let plain = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        guard text.utf8.count <= 64, let date = (try? plain.parse(text)) ?? (try? fractional.parse(text)) else {
            throw .invalid(JSONPointer.root, .pattern)
        }
        milliseconds = Int64((date.timeIntervalSince1970 * 1_000).rounded(.down))
    }

    /// The instant in UTC.
    func schemaJSON() -> JSONValue {
        InstantValue(Date(timeIntervalSince1970: Double(milliseconds) / 1_000)).schemaJSON()
    }
}

/// An instant in a result, RFC 3339 in UTC.
struct InstantValue: SchemaValue, Hashable {
    /// The text.
    let text: String

    /// The instant `date`, to the second.
    init(_ date: Date) {
        text = date.formatted(Date.ISO8601FormatStyle(timeZone: .gmt))
    }

    /// `string`, `format: date-time`.
    static var schema: JSONSchema {
        JSONSchema(["type": "string", "format": "date-time"])
    }

    /// Decodes a string (the kit reads outputs back).
    init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        self.text = text
    }

    /// The text.
    func schemaJSON() -> JSONValue {
        .string(text)
    }
}

/// A matrix.to permalink as Copy Link writes it (DESIGN.md 1.5), built only from IDs and server names.
package struct PermalinkText: SchemaValue, Hashable {
    /// The link.
    package let text: String

    /// A link `Permalink` wrote.
    package init(_ text: String) {
        self.text = text
    }

    /// `string`, `format: matrix-permalink`, with the labelled identifier's sentence (agent access 4.9): a link is made
    /// only of identifiers a server or a person chose, so it is marked as they are, a data field a program passes on as
    /// it is; it holds no text a person wrote, so it is not `UntrustedText`.
    package static var schema: JSONSchema {
        JSONSchema(["type": "string", "format": .string(format), "description": .string(description)])
    }

    /// The format: a matrix.to link, by its own name so a program and the catalog's oracle read it as an identifier.
    package static let format = "matrix-permalink"

    /// The description: what it is, then the labelled identifier's sentence.
    package static let description = "A matrix.to link built from Matrix identifiers. " + LabelledIdentifier.fixedDescription

    /// Decodes a string (the kit reads outputs back).
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        self.text = text
    }

    /// The link.
    package func schemaJSON() -> JSONValue {
        .string(text)
    }
}

/// Where the next page starts, sealed into the cursor with the call's filters, sort, client and account (4.8, 7.1): the
/// seam's own cursor (the engine, the first page's moment and the engine's token), what the server did on the first
/// page, which later pages report without asking it again, and the correction the first page answered with.
struct SearchMessagesPosition: TokenState, Hashable {
    /// The seam's cursor after the last result; nil once the list has ended.
    let cursor: MessagePageCursor?
    /// What the server did on the first page.
    let server: ServerSearchValue
    /// The corrections the first page answered with; none when it answered as typed.
    let correction: [WordCorrection]

    /// A position at `cursor`, carrying `carry`.
    init(cursor: MessagePageCursor?, carry: PositionCarry) {
        self.cursor = cursor
        server = carry.server
        correction = carry.correction
    }

    /// Decodes `{"engine"?, "file"?, "mark"?, "token"?, "server", "from"?, "to"?}`; the byte strings in hex, the
    /// corrections as the words as typed and as searched, each separated by spaces (a corrected word is letters only),
    /// as text (the cursor is sealed).
    init(json: JSONView) throws(JSONDecodingError) {
        let server = try json.decode(String.self, at: "server")
        guard let serverValue = ServerSearchValue(rawValue: server) else {
            throw JSONDecodingError(.unrecognized)
        }
        if let engine = try json.decodeIfPresent(String.self, at: "engine") {
            let file = try json.decode(String.self, at: "file")
            let mark = try json.decode(Int64.self, at: "mark")
            let token = try json.decode(String.self, at: "token")
            guard let choice = SearchEngineChoice(rawValue: engine), let fileBytes = HexBytes.bytes(of: file), let tokenBytes = HexBytes.bytes(of: token)
            else {
                throw JSONDecodingError(.unrecognized)
            }
            cursor = MessagePageCursor(engine: choice, snapshot: MessagePageMoment(file: fileBytes, mark: mark), token: tokenBytes)
        } else {
            cursor = nil
        }
        self.server = serverValue
        let from = try json.decodeIfPresent(String.self, at: "from")
        let to = try json.decodeIfPresent(String.self, at: "to")
        let typed = from.map { $0.split(separator: " ").map(String.init) } ?? []
        let searched = to.map { $0.split(separator: " ").map(String.init) } ?? []
        guard typed.count == searched.count else {
            throw JSONDecodingError(.unrecognized)
        }
        correction = zip(typed, searched).map { WordCorrection(from: $0, to: $1) }
    }

    /// Encodes the position.
    func jsonValue() -> JSONValue {
        var members: [JSONObject.Member] = []
        if let cursor {
            members.append(.init(key: "engine", value: .string(cursor.engine.rawValue)))
            members.append(.init(key: "file", value: .string(HexBytes.text(cursor.snapshot.file))))
            members.append(.init(key: "mark", value: .number(JSONNumber(cursor.snapshot.mark))))
            members.append(.init(key: "token", value: .string(HexBytes.text(cursor.token))))
        }
        members.append(.init(key: "server", value: .string(server.rawValue)))
        if !correction.isEmpty {
            members.append(.init(key: "from", value: .string(correction.map(\.from).joined(separator: " "))))
            members.append(.init(key: "to", value: .string(correction.map(\.to).joined(separator: " "))))
        }
        return .object(JSONObject(members: members))
    }
}

/// A result's and a context's message as `read_messages` shows it (15.4), its text an excerpt.
enum SearchMessageItems {
    /// `message` with its text cut to `limit` grapheme clusters around the first place `word` occurs.
    static func item(
        _ message: ConversationMessage, around word: UserText?, limit: Int, media issue: MediaIssue, link: PermalinkText?
    ) throws(ToolError) -> MessageItem {
        let cut = message.text.map { UntrustedText.excerpt($0, around: word, limit: limit) }
        let media = try message.media.map { attachment throws(ToolError) in try MediaFacts(attachment, of: message.id, issue: issue) }
        return MessageItem(
            id: message.id, sender: message.sender, at: message.at.milliseconds, kind: MessageKindValueWire(message.kind), text: cut?.text,
            textTruncated: cut?.cut == true ? true : nil, media: media, replyTo: message.replyTo, threadRoot: message.threadRoot,
            threadReplyCount: message.threadReplies, edited: message.edited,
            reactions: message.reactions.map { ReactionItem(key: UntrustedText($0.key), count: $0.count, includesYou: $0.includesYou) },
            mentionsYou: message.mentionsYou, decryption: message.decryption.map(DecryptionValue.init), notEncrypted: ReadMessages.notEncrypted(of: message),
            link: link)
    }
}
