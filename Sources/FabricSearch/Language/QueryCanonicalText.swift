internal import Foundation

/// The way back from a structured query to text (Q9): the one spelling the window writes into the field and a
/// program is echoed.
///
/// Parsing the canonical text of a parsed query gives the same meaning, read in the same date context: modifier
/// names in lowercase, one space between groups, ` OR ` inside a group, a value quoted only when its bare form
/// would read as something else, dates as `2026-11-16`, `2026-11`, `2026`, `today` or an English name.
///
/// ```swift
/// SearchQueryParser.parse(#"FROM:"Ava Chen"  Deploy** during:noviembre"#, dates: spanish).canonicalText
/// // from:"Ava Chen" Deploy* during:november
/// ```
extension ParsedSearchQuery {
    /// The canonical text of the whole query.
    package var canonicalText: String {
        groups.map { group in group.clauses.map(\.meaning.canonicalText).joined(separator: " OR ") }.joined(separator: " ")
    }
}

extension SearchClauseMeaning {
    /// The canonical text of one clause, its `-` included.
    package var canonicalText: String {
        let body: String
        switch self.body {
        case .word(let text): body = text
        case .prefix(let stem): body = stem + "*"
        case .phrase(let text): body = "\"" + text + "\""
        case .filter(let filter): body = filter.canonicalText
        }
        return excluded ? "-" + body : body
    }
}

extension SearchFilter {
    /// `name:value`, the value bare when it reads back as itself and quoted otherwise.
    package var canonicalText: String {
        let name = modifier.rawValue + ":"
        let bare = canonicalValue
        return name + (Self.readsBack(bare, as: self) ? bare : "\"" + bare + "\"")
    }

    /// The value's text, unquoted.
    package var canonicalValue: String {
        switch self {
        case .from(let person), .with(let person), .mentions(let person):
            return Self.text(of: person)
        case .inConversation(let conversation):
            switch conversation {
            case .alias(let text), .roomID(let text), .name(let text): return text
            case .direct(let person): return Self.text(of: person)
            }
        case .date(_, let date):
            return Self.text(of: date.value)
        case .has(let value):
            switch value {
            case .emoji(let emoji): return Self.text(of: emoji)
            case .unreadable(let text): return text
            case .link, .file, .image, .video, .audio, .poll, .location, .pin, .reaction:
                return HasValue.named.first { $0.value == value }?.key ?? ""
            }
        case .hasMine(let value):
            switch value {
            case .emoji(let emoji): return Self.text(of: emoji)
            case .unreadable(let text): return text
            }
        case .state(let value):
            switch value {
            case .thread: return "thread"
            case .dm: return "dm"
            case .unreadable(let text): return text
            }
        case .fileType(let values):
            return values.map { value in
                switch value {
                case .kind(let kind): kind.rawValue
                case .fileExtension(let name): name
                case .unreadable(let text): text
                }
            }.joined(separator: ",")
        }
    }

    /// A person's text: `me`, the user ID, `@local` or the name.
    private static func text(of person: PersonValue) -> String {
        switch person {
        case .me: "me"
        case .userID(let id): id
        case .localpart(let local): "@" + local
        case .name(let name): name
        }
    }

    /// An emoji's text: `:code:` or the character.
    private static func text(of emoji: EmojiValue) -> String {
        switch emoji {
        case .shortcode(let code): ":" + code + ":"
        case .character(let character): character
        }
    }

    /// A date's text.
    static func text(of date: DateValue) -> String {
        switch date {
        case .day(let year, let month, let day): padded(year, 4) + "-" + padded(month, 2) + "-" + padded(day, 2)
        case .month(let year, let month): padded(year, 4) + "-" + padded(month, 2)
        case .year(let year): padded(year, 4)
        case .today: "today"
        case .yesterday: "yesterday"
        case .weekday(let weekday): QueryDateContext.englishWeekdays[(weekday - 1 + 7) % 7][0]
        case .monthName(let month): QueryDateContext.englishMonths[(month - 1 + 12) % 12][0]
        case .unreadable(let text): text
        }
    }

    /// `number` in decimal with leading zeros to `width` digits.
    private static func padded(_ number: Int, _ width: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    /// Whether `bare`, written without quotes after this filter's name, reads as this filter again.
    private static func readsBack(_ bare: String, as filter: SearchFilter) -> Bool {
        guard let first = bare.unicodeScalars.first, !SearchQueryParsing.isQuote(first),
            !bare.unicodeScalars.contains(where: SearchQueryParsing.isSpace)
        else {
            return false
        }
        switch filter {
        case .date:
            return true
        case .from, .with, .mentions, .inConversation, .has, .hasMine, .state, .fileType:
            let context = QueryDateContext.unused
            return QueryValues.filter(filter.modifier, value: bare, quoted: false, dates: context) == .filter(filter)
        }
    }
}

extension QueryDateContext {
    /// A context for reading values that are not dates.
    static let unused = QueryDateContext(now: .init(timeIntervalSince1970: 0), timeZone: .gmt)
}
