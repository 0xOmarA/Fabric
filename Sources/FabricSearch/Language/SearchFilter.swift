package import Foundation

/// The modifiers of the search language (spec 2.3). A name is matched without regard to case (2.1).
package enum SearchModifier: String, Sendable, Hashable, CaseIterable {
    /// `from:P`: sent by P.
    case from
    /// `in:C`: in conversation C, or in the conversations of space C.
    case `in`
    /// `with:P`: in a direct conversation with P, or in a thread P wrote in.
    case with
    /// `mentions:P`: mentions P.
    case mentions
    /// `before:D`: sent before day D began (O2).
    case before
    /// `after:D`: sent after day D ended (O2).
    case after
    /// `on:D`: sent on day D.
    case on
    /// `during:M`: sent during month or year M.
    case during
    /// `has:K`: holds a link, is a file, has a reaction, and so on.
    case has
    /// `hasmy:E`: the person reacted with E.
    case hasmy
    /// `is:thread`, `is:dm`.
    case `is`
    /// `type:K`: a file of kind K, or of one of the extensions listed.
    case type

    /// The modifier named `name`, compared without case; nil for any other text.
    package init?(name: String) {
        self.init(rawValue: QueryFolding.asciiLowercased(name))
    }

    package static func beginning(with prefix: String) -> [Self] {
        let folded = QueryFolding.asciiLowercased(prefix)
        return allCases.filter { $0.rawValue.hasPrefix(folded) }
    }

    /// A partially typed filter may not yet be a valid clause. Ignore its opening quote for suggestions.
    package static func typedValue(in text: String) -> (name: Self, value: String)? {
        guard let colon = text.firstIndex(of: ":"), let name = Self(name: String(text[..<colon])) else { return nil }
        let value = text[text.index(after: colon)...].unicodeScalars
        if let first = value.first, SearchQueryParsing.isQuote(first) { return (name, String(value.dropFirst())) }
        return (name, String(value))
    }
}

/// A modifier with its read value. A value the modifier cannot use is kept as `unreadable`, an unresolved filter
/// (Q6, Q12): the search then returns no messages and the window says why.
package enum SearchFilter: Sendable, Hashable {
    /// `from:P`.
    case from(PersonValue)
    /// `with:P`.
    case with(PersonValue)
    /// `mentions:P`.
    case mentions(PersonValue)
    /// `in:C`.
    case inConversation(ConversationValue)
    /// `before:`, `after:`, `on:` or `during:` with its date.
    case date(DateBound, SearchDate)
    /// `has:K`.
    case has(HasValue)
    /// `hasmy:E`.
    case hasMine(ReactionValue)
    /// `is:K`.
    case state(StateValue)
    /// `type:K` or `type:ext,ext`: any of the listed kinds (the list ORs).
    case fileType([FileTypeValue])

    /// The modifier that wrote the filter.
    package var modifier: SearchModifier {
        switch self {
        case .from: .from
        case .with: .with
        case .mentions: .mentions
        case .inConversation: .in
        case .date(let bound, _): bound.modifier
        case .has: .has
        case .hasMine: .hasmy
        case .state: .is
        case .fileType: .type
        }
    }

    /// Whether the value is none of the forms the modifier takes: an unresolved filter whatever the directories
    /// hold. People and conversations are resolved later (`SearchValueResolver`).
    package var isUnreadable: Bool {
        switch self {
        case .from, .with, .mentions, .inConversation:
            false
        case .date(_, let date):
            date.interval == nil
        case .has(let value):
            if case .unreadable = value { true } else { false }
        case .hasMine(let value):
            if case .unreadable = value { true } else { false }
        case .state(let value):
            if case .unreadable = value { true } else { false }
        case .fileType(let values):
            values.contains { if case .unreadable = $0 { true } else { false } }
        }
    }
}

/// A person as a modifier's value (Q10).
package enum PersonValue: Sendable, Hashable {
    /// `me`: the account's own user.
    case me
    /// A full user ID, `@alice:example.org`.
    case userID(String)
    /// `@alice`: the local part, on any server; it resolves when it names exactly one person this account knows.
    case localpart(String)
    /// A display name (quoted when it holds spaces); it resolves when it names exactly one person this account
    /// shares a conversation with.
    case name(String)
}

/// A conversation or space as `in:`'s value (Q11).
package enum ConversationValue: Sendable, Hashable {
    /// `#alias` or `#alias:server`, with its `#`.
    case alias(String)
    /// A room ID, `!abc:server` (or `!abc` for room versions whose IDs carry no server).
    case roomID(String)
    /// `@person`: the direct conversations with that person.
    case direct(PersonValue)
    /// A conversation's or space's name (quoted when it holds spaces).
    case name(String)
}

/// Which side of a date a date modifier keeps (Q12, O2).
package enum DateBound: Sendable, Hashable, CaseIterable {
    /// Messages sent before the date's first instant (the date itself left out).
    case before
    /// Messages sent at or after the instant the date ended (the date itself left out).
    case after
    /// Messages sent within the date.
    case on
    /// Messages sent within the date (a month or a year, usually).
    case during

    /// The modifier of the bound.
    package var modifier: SearchModifier {
        switch self {
        case .before: .before
        case .after: .after
        case .on: .on
        case .during: .during
        }
    }

    /// The bound of a date modifier; nil for the others.
    package init?(_ modifier: SearchModifier) {
        switch modifier {
        case .before: self = .before
        case .after: self = .after
        case .on: self = .on
        case .during: self = .during
        case .from, .in, .with, .mentions, .has, .hasmy, .is, .type: return nil
        }
    }
}

/// A date value as read, and the stretch of time it names in the person's time zone.
package struct SearchDate: Sendable, Hashable {
    /// The form that was typed.
    package let value: DateValue
    /// The local days it covers, midnight to midnight; nil when the value cannot be read (`someday`, `2026-02-30`).
    package let interval: DateInterval?

    /// A read date.
    package init(value: DateValue, interval: DateInterval?) {
        self.value = value
        self.interval = interval
    }
}

/// The forms a date takes (Q12).
package enum DateValue: Sendable, Hashable {
    /// `2026-11-16`.
    case day(year: Int, month: Int, day: Int)
    /// `2026-11`.
    case month(year: Int, month: Int)
    /// `2026`.
    case year(Int)
    /// `today`.
    case today
    /// `yesterday`.
    case yesterday
    /// A weekday's name (`monday`, `mon`, or the person's language): the most recent such day, today included.
    /// 1 is Sunday through 7 Saturday, as `Calendar` counts.
    case weekday(Int)
    /// A month's name (`november`, `nov`, or the person's language): the most recent such month that has begun.
    case monthName(Int)
    /// Text that is none of these, as typed.
    case unreadable(String)
}

/// `has:`'s values (2.3).
package enum HasValue: Sendable, Hashable {
    /// `has:link`.
    case link
    /// `has:file`: a file, image, video or audio message.
    case file
    /// `has:image`.
    case image
    /// `has:video`.
    case video
    /// `has:audio`.
    case audio
    /// `has:poll`.
    case poll
    /// `has:location`.
    case location
    /// `has:pin`: pinned in its conversation now.
    case pin
    /// `has:reaction`: any reaction.
    case reaction
    /// `has::eyes:` or `has:👍`: that reaction from anyone.
    case emoji(EmojiValue)
    /// Anything else, as typed.
    case unreadable(String)

    /// The values written as one word, by the word.
    package static let named: [String: HasValue] = [
        "link": .link, "file": .file, "image": .image, "video": .video, "audio": .audio, "poll": .poll,
        "location": .location, "pin": .pin, "reaction": .reaction,
    ]
}

/// An emoji as a value: a shortcode Fabric's picker may know, or the character itself (M6).
package enum EmojiValue: Sendable, Hashable {
    /// `:eyes:`, stored without its colons.
    case shortcode(String)
    /// The emoji character as typed, skin tone and presentation selector included (the engine folds them, M6).
    case character(String)
}

/// `hasmy:`'s value.
package enum ReactionValue: Sendable, Hashable {
    /// An emoji.
    case emoji(EmojiValue)
    /// Anything else, as typed.
    case unreadable(String)
}

/// `is:`'s values (2.3).
package enum StateValue: Sendable, Hashable {
    /// `is:thread`: replies in a thread, and roots that have replies.
    case thread
    /// `is:dm`: in a direct conversation.
    case dm
    /// Anything else, as typed.
    case unreadable(String)
}

/// One entry of `type:`'s list (2.3).
package enum FileTypeValue: Sendable, Hashable {
    /// A kind of file.
    case kind(FileKind)
    /// A file name extension, lowercase, without its dot.
    case fileExtension(String)
    /// Anything else, as typed.
    case unreadable(String)
}

/// The file kinds `type:` names (2.3).
package enum FileKind: String, Sendable, Hashable, CaseIterable {
    /// `type:images`.
    case images
    /// `type:videos`.
    case videos
    /// `type:audio`.
    case audio
    /// `type:documents`.
    case documents
    /// `type:pdfs`.
    case pdfs
    /// `type:spreadsheets`.
    case spreadsheets
    /// `type:presentations`.
    case presentations
    /// `type:archives`.
    case archives
    /// `type:code`.
    case code
}
