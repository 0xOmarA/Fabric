package import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricPush
package import FabricRichText
package import FabricStore

/// Whether the account's push rules highlight each event of one room, for views that mark mentions of the user
/// (DESIGN C6, owner decision 16, answers 6 and 17; A123).
///
/// It asks the one unread classification (`UnreadRules`, DC 11.2) that the counts and PN's ledger use, with the same
/// push rules, room context and decrypted payloads, so a timeline's mention mark, "mentions you" and the Mentions
/// list's highlight records hold the same messages. The account's own messages, ignored senders, redacted and
/// malformed events never highlight. Prepared once per read: the rules and the room's push context are read once,
/// then each event costs one evaluation.
///
/// ```swift
/// let highlights = try EventHighlights.prepare(room: room, account: me, in: snapshot)
/// let mark = try highlights.highlight(of: event, in: snapshot)
/// ```
package struct EventHighlights: Sendable {
    /// The classification, absent when the store has never seen the room.
    private let rules: UnreadRules?
    /// The account's keyword rules that highlight, whose words a highlighted message's body marks (`keywords`).
    package let keywords: KeywordHighlights

    /// Reads the account's push rules and `room`'s push context for `account`.
    package static func prepare(room: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> EventHighlights {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return EventHighlights(rules: nil, keywords: .none)
        }
        let rules = try readRules(room: room, nid: nid, account: account, in: snapshot)
        return EventHighlights(rules: rules, keywords: KeywordHighlights(rules.account.rules))
    }

    /// Prepare a conversation's New line and row highlights in one snapshot. Both
    /// decisions use the same push context, including the room's server notices.
    package static func timeline(room: RoomId, nid: RoomNid, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> (highlights: EventHighlights, unread: UnreadStartPosition, serverNotices: ServerNoticeRoom)
    {
        let rules = try readRules(room: room, nid: nid, account: account, in: snapshot)
        let unread = try UnreadStart.first(room: nid, roomId: room, account: account, prepared: rules, in: snapshot)
        let highlights = EventHighlights(rules: rules, keywords: KeywordHighlights(rules.account.rules))
        return (highlights, unread, rules.serverNotices)
    }

    /// Assemble an interned room's rules once, regardless of the number of events.
    private static func readRules(room: RoomId, nid: RoomNid, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UnreadRules {
        let own: UserNid? =
            switch try snapshot.lookup(account) {
            case .interned(let user): user
            case .notInterned: nil
            }
        let facts = try AccountCountingFacts.read(account: account, in: snapshot)
        return try UnreadRules.prepare(
            room: nid, roomId: room, account: account, own: own, presence: try RoomMetaStore.presence(of: nid, in: snapshot), facts: facts,
            plaintext: DecryptedRelationPlaintext(), in: snapshot)
    }

    /// Whether the push rules highlight `event`: its decision under the rules notifies with the `highlight` tweak.
    package func highlight(of event: HighlightCandidate, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> EventHighlight {
        guard let rules, case .interned(let sender) = try snapshot.lookup(event.sender) else {
            return .notHighlighted
        }
        let countable = CountableEvent(
            nid: event.nid, sender: sender, type: event.type.rawValue, category: Self.category(of: event.raw), redaction: event.redaction,
            raw: event.raw, decode: event.decode)
        guard case .counted(let counted) = try rules.counts(countable, in: snapshot), counted.highlight == .highlights else {
            return .notHighlighted
        }
        return .highlighted
    }

    /// Prepares the display-name part of the older body rule once per room.
    package var olderDisplayName: OlderMentionName {
        if let rules, case .known(let name) = rules.push.ownDisplayName {
            return OlderMentionName(displayName: DisplayNameMatch(name))
        }
        return OlderMentionName(displayName: nil)
    }

    /// Whether a retained event may use the legacy body rule. Explicit mention metadata wins over its text.
    package func hasLegacyBody(_ event: HighlightCandidate, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard event.decode != .malformed, event.redaction == .none, let envelope = try? JSONDocument.parse(event.raw) else {
            return false
        }
        if event.type.rawValue == EventTypeNames.encrypted {
            guard case .decrypted(let clear) = try DecryptedRelationPlaintext().plaintext(of: event.nid, in: snapshot),
                let payload = try? clear.content.document()
            else {
                return false
            }
            return payload.root["m.mentions"] == nil
        }
        return envelope.root["content"]?["m.mentions"] == nil
    }

    /// Whether an old body names this account. User IDs and room mentions use the conversation's plain-text reader.
    /// A room mention still has to pass the same notification rule as a current room mention.
    package func olderBodyNames(_ account: UserId, sender: UserId, body: String, name: OlderMentionName) -> Bool {
        guard sender != account, let rules, !rules.account.ignored.users.contains(sender) else {
            return false
        }
        if name.matches(body) {
            return true
        }
        guard body.contains(account.rawValue) || body.contains("@room") else {
            return false
        }
        let mentions = MentionExtractor.mentions(in: RichContent.document(plainBody: body))
        return mentions.users.contains(account) || (mentions.room == .present && roomMentionHighlights(from: sender, rules: rules))
    }

    /// Evaluates the legacy room word as a room mention, using the same push rule and sender permission as the
    /// ledger. Only a definite highlight from the available context supports an approximate match.
    private func roomMentionHighlights(from sender: UserId, rules: UnreadRules) -> Bool {
        let raw = JSONValue.object([
            "sender": .string(sender.rawValue), "type": "m.room.message",
            "content": .object(["msgtype": "m.text", "body": "@room", "m.mentions": .object(["room": .bool(true)])]),
        ])
        guard let document = try? JSONDocument.parse(raw.encoded()),
            let event = try? PushableEvent(clear: document.root, room: rules.room),
            case .notify(let matched) = Notability.classify(
                event, state: .intact, rules: rules.account.rules, context: rules.push.context(sender: sender),
                ignored: rules.account.ignored).push
        else {
            return false
        }
        return matched.highlight == .highlight
    }

    /// Whether the stored envelope is a state event (it has a `state_key`).
    private static func category(of raw: [UInt8]) -> StoredEventCategory {
        guard let document = try? JSONDocument.parse(raw), (try? document.root.member("state_key")) != nil else {
            return .message
        }
        return .state
    }
}

/// The words of a message that the account's keyword rules match (`push_rules.md`: a content rule's `pattern` matches
/// `content.body` at word boundaries), which Slack marks pale yellow in the body of a message its keyword alerts
/// highlighted (`messages/025`). Only enabled content rules with the `highlight` tweak count: the words of a rule that
/// does not highlight are not why a message was highlighted. A row marks the words its drawn text holds
/// (`marked(in:)`), never the raw `body`, whose rich-reply fallback the row does not draw.
///
/// ```swift
/// let words = highlights.keywords.matches(in: "the deploy is done") // ["deploy"]
/// let shown = highlights.keywords.marked(in: RichContent.document(for: reply)) // [] when only the fallback says it
/// ```
package struct KeywordHighlights: Sendable, Equatable {
    /// The patterns, in rule order.
    private let patterns: [FabricPush.GlobPattern]

    /// No keyword rules.
    package static let none = KeywordHighlights(patterns: [])

    /// The most words one match may span: a keyword rule of several words still matches, without trying every span of a
    /// long message.
    static let longestSpan = 8

    /// The patterns of `rules`' enabled content rules that highlight.
    init(_ rules: PushRuleset) {
        patterns = rules.content.compactMap { rule -> FabricPush.GlobPattern? in
            guard rule.enablement == .enabled, rule.actions.highlight == .highlight, rule.conditions.count == 1,
                case .eventMatch(let key, let pattern) = rule.conditions[0], key.source == "content.body"
            else {
                return nil
            }
            return pattern
        }
    }

    /// A matcher of `patterns`.
    private init(patterns: [FabricPush.GlobPattern]) {
        self.patterns = patterns
    }

    /// Whether there is no keyword to match.
    package var isEmpty: Bool {
        patterns.isEmpty
    }

    /// The distinct matches of the text a timeline row draws for `document` (`MarkableText`), in the order they occur:
    /// the words its body can mark. A keyword only the reply fallback, a pill or a spoiler holds is not among them.
    package func marked(in document: RichDocument) -> [String] {
        guard !patterns.isEmpty else {
            return []
        }
        return MarkableText.pieces(of: document).flatMap(matches(in:)).reduce(into: [String]()) { found, span in
            if !found.contains(span) {
                found.append(span)
            }
        }
    }

    /// The distinct spans of `body` that a pattern matches whole, each starting and ending at a word boundary (a
    /// character outside `[A-Za-z0-9_]` or the text's end), shortest first at each start, in the order they occur.
    package func matches(in body: String) -> [String] {
        guard !patterns.isEmpty else {
            return []
        }
        let characters = Array(body)
        let words = Self.words(in: characters)
        var found: [String] = []
        for start in words.indices {
            for end in start..<min(start + Self.longestSpan, words.count) {
                let span = String(characters[words[start].lowerBound..<words[end].upperBound])
                if patterns.contains(where: { $0.matches(span, mode: .wholeValue) }) {
                    if !found.contains(span) {
                        found.append(span)
                    }
                    break
                }
            }
        }
        return found
    }

    /// The ranges of `characters`' words: runs of `[A-Za-z0-9_]`.
    private static func words(in characters: [Character]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start: Int?
        for (index, character) in characters.enumerated() {
            let word = MarkableText.isWordCharacter(character)
            switch (word, start) {
            case (true, nil): start = index
            case (false, .some(let open)):
                ranges.append(open..<index)
                start = nil
            default: break
            }
        }
        if let start {
            ranges.append(start..<characters.count)
        }
        return ranges
    }
}

/// The stored columns of an event whose highlight is asked for.
package struct HighlightCandidate: Sendable {
    /// The event's integer.
    package let nid: EventNid
    /// The sender.
    package let sender: UserId
    /// The outer type.
    package let type: EventType
    /// Whether the stored bytes are the redacted form.
    package let redaction: RedactionState
    /// How far the stored envelope decoded.
    package let decode: DecodeOutcome
    /// The stored bytes.
    package let raw: [UInt8]

    /// A candidate from its columns.
    package init(nid: EventNid, sender: UserId, type: EventType, redaction: RedactionState, decode: DecodeOutcome, raw: [UInt8]) {
        self.nid = nid
        self.sender = sender
        self.type = type
        self.redaction = redaction
        self.decode = decode
        self.raw = raw
    }
}

/// Whether the push rules highlight an event.
package enum EventHighlight: Sendable, Hashable {
    /// A rule with the `highlight` tweak matched and the event counts.
    case highlighted
    /// It did not, or the event never counts (the account's own, an ignored sender's, redacted, malformed).
    case notHighlighted
}

/// A room's prepared display-name check for old message bodies.
package struct OlderMentionName: Sendable {
    /// The word-boundary matcher when the room knows the account's nonempty display name.
    let displayName: DisplayNameMatch?

    /// Whether the body includes the name as a complete word or phrase.
    func matches(_ body: String) -> Bool {
        displayName?.matches(body) == true
    }
}
