internal import Foundation

/// What the suggestions panel may offer for the text in the field and the caret (search spec 2.4, S2 to S9),
/// as data: the panel's words, its rows' order and the directories' lookups are the window's.
///
/// ```swift
/// let offers = QueryTypingOffers.at(caret: field.caret, in: field.text, dates: context)
/// if let values = offers.values { /* S5: only that modifier's values */ }
/// ```
package struct QueryTypingOffers: Sendable, Hashable {
    /// Q17, S2: the modifier hints for a focused field that holds nothing but white space; empty otherwise.
    package let hints: [SearchModifier]
    /// Q16, S6: modifiers whose name begins with the word the caret ends (two letters or more, no colon yet).
    package let modifierNames: [ModifierNameOffer]
    /// Q15, S5: the clause at the caret is a modifier and its colon: its value is being typed.
    package let values: ModifierValueOffer?
    /// Q13, S8, S9: one sentence the panel shows for the clause at the caret.
    package let note: TypingNote?
    /// S3: the word at the caret, which the panel turns into a filter or searches as typed.
    package let term: TermAtCaret?

    /// Offers.
    package init(
        hints: [SearchModifier], modifierNames: [ModifierNameOffer], values: ModifierValueOffer?, note: TypingNote?,
        term: TermAtCaret?
    ) {
        self.hints = hints
        self.modifierNames = modifierNames
        self.values = values
        self.note = note
        self.term = term
    }

    /// Q17's hints, in the spec's order.
    package static let emptyFieldHints: [SearchModifier] = [.from, .in, .has, .before, .mentions]
}

/// A change the panel applies when a row is chosen: replace `replacing` in the field's text by `text`.
package struct TextCompletion: Sendable, Hashable {
    /// The stretch of the current text replaced.
    package let replacing: QueryTextSpan
    /// What is written there.
    package let text: String

    /// A completion.
    package init(replacing: QueryTextSpan, text: String) {
        self.replacing = replacing
        self.text = text
    }

    /// The text after the completion, and the caret, at the end of what was written.
    package func applied(to text: String) -> (text: String, caret: Int) {
        let units = Array(text.utf16)
        let start = min(replacing.start, units.count)
        let end = min(max(replacing.end, start), units.count)
        let result = Array(units[..<start]) + Array(self.text.utf16) + Array(units[end...])
        return (String(decoding: result, as: UTF16.self), start + self.text.utf16.count)
    }
}

/// One modifier offered by its name's beginning.
package struct ModifierNameOffer: Sendable, Hashable {
    /// The modifier.
    package let modifier: SearchModifier
    /// Writes `name:` over what was typed of the name (a `-` kept), the caret after the colon so its values show.
    package let completion: TextCompletion

    /// An offer.
    package init(modifier: SearchModifier, completion: TextCompletion) {
        self.modifier = modifier
        self.completion = completion
    }
}

/// A modifier whose value is being typed.
package struct ModifierValueOffer: Sendable, Hashable {
    /// The modifier.
    package let modifier: SearchModifier
    /// Whether the clause is excluded.
    package let excluded: Bool
    /// The value typed so far, unquoted, up to the caret: what the panel filters people, conversations and the
    /// choices below by (M26's rules for names are the directories').
    package let typed: String
    /// The value's stretch, from after the colon to the clause's end: what a chosen value replaces.
    package let valueSpan: QueryTextSpan
    /// For modifiers with fixed values (dates, `has:`, `is:`, `type:`), those whose text begins with `typed`;
    /// empty for people and conversations, which come from the directories.
    package let choices: [ValueChoice]

    /// An offer.
    package init(modifier: SearchModifier, excluded: Bool, typed: String, valueSpan: QueryTextSpan, choices: [ValueChoice]) {
        self.modifier = modifier
        self.excluded = excluded
        self.typed = typed
        self.valueSpan = valueSpan
        self.choices = choices
    }

    /// The completion that writes `value` (a user ID, `#alias:server`, a name) as this modifier's value, quoted
    /// when it must be, followed by a space (S5); nil when `value` cannot be written as this modifier's value.
    package func completion(writingPerson value: PersonValue) -> TextCompletion? {
        switch modifier {
        case .from: completion(of: .from(value))
        case .with: completion(of: .with(value))
        case .mentions: completion(of: .mentions(value))
        case .in, .before, .after, .on, .during, .has, .hasmy, .is, .type: nil
        }
    }

    /// The completion that writes `value` as `in:`'s value; nil for another modifier.
    package func completion(writingConversation value: ConversationValue) -> TextCompletion? {
        modifier == .in ? completion(of: .inConversation(value)) : nil
    }

    /// The completion writing `filter`'s value over the value typed, and a space.
    func completion(of filter: SearchFilter) -> TextCompletion {
        let canonical = filter.canonicalText
        let value = String(canonical.dropFirst(modifier.rawValue.count + 1))
        return TextCompletion(replacing: valueSpan, text: value + " ")
    }
}

/// A fixed value offered for a modifier.
package struct ValueChoice: Sendable, Hashable {
    /// What the choice is, for the panel's words.
    package let kind: ValueChoiceKind
    /// What choosing it writes.
    package let completion: TextCompletion

    /// A choice.
    package init(kind: ValueChoiceKind, completion: TextCompletion) {
        self.kind = kind
        self.completion = completion
    }
}

/// The fixed values (Q15).
package enum ValueChoiceKind: Sendable, Hashable {
    /// "Today".
    case today
    /// "Yesterday".
    case yesterday
    /// "Last 7 days": rewrites the clause as `after:` the day seven days ago, which keeps today and the six days
    /// before it (O2).
    case lastSevenDays
    /// One of the last six months, this one first.
    case month(year: Int, month: Int)
    /// A `has:` value.
    case has(HasValue)
    /// An `is:` value.
    case state(StateValue)
    /// A `type:` kind.
    case fileKind(FileKind)
}

/// A sentence the panel shows once for the clause at the caret.
package enum TypingNote: Sendable, Hashable {
    /// Q13, S8: a modifier Fabric does not have.
    case unsupported(UnsupportedModifier)
    /// M15, S9: `bu*`, too few letters before the star.
    case prefixTooShort
}

/// The word at the caret (S3).
package struct TermAtCaret: Sendable, Hashable {
    /// The word as typed, without its `-`.
    package let text: String
    /// Whether it is excluded.
    package let excluded: Bool
    /// The clause's stretch, `-` included: what a filter made of the word replaces (S3 (3)).
    package let span: QueryTextSpan
    /// M16: the last word of the field, the caret at its end with nothing after it, of three scalars or more
    /// (one in CJK): the panel's messages also match it as a word's beginning.
    package let matchesBeginnings: Bool

    /// A word at the caret.
    package init(text: String, excluded: Bool, span: QueryTextSpan, matchesBeginnings: Bool) {
        self.text = text
        self.excluded = excluded
        self.span = span
        self.matchesBeginnings = matchesBeginnings
    }
}

extension QueryTypingOffers {
    /// The offers for `text` with the caret at UTF-16 offset `caret`, dates read in `dates`.
    package static func at(caret: Int, in text: String, dates: QueryDateContext) -> QueryTypingOffers {
        let query = SearchQueryParser.parse(text, dates: dates)
        let caret = min(max(caret, 0), text.utf16.count)
        if text.unicodeScalars.allSatisfy(SearchQueryParsing.isSpace) {
            return QueryTypingOffers(hints: emptyFieldHints, modifierNames: [], values: nil, note: nil, term: nil)
        }
        guard let (index, clause) = query.indexedClauses.first(where: { $0.clause.span.start < caret && caret <= $0.clause.span.end })
        else {
            return QueryTypingOffers(hints: [], modifierNames: [], values: nil, note: nil, term: nil)
        }
        let typedSpan = QueryTextSpan(start: clause.span.start + (clause.excluded ? 1 : 0), end: caret)
        let typed = typedSpan.slice(of: text)
        let note = note(for: clause, in: query)
        if let colon = typed.firstIndex(of: ":"), let modifier = SearchModifier(name: String(typed[..<colon])) {
            let nameLength = typed[..<colon].utf16.count + 1
            let valueSpan = QueryTextSpan(start: typedSpan.start + nameLength, end: clause.span.end)
            var value = String(typed[typed.index(after: colon)...])
            if let first = value.unicodeScalars.first, SearchQueryParsing.isQuote(first) {
                value = String(value.unicodeScalars.dropFirst())
            }
            let offer = ModifierValueOffer(
                modifier: modifier, excluded: clause.excluded, typed: value, valueSpan: valueSpan, choices: [])
            let values = ModifierValueOffer(
                modifier: modifier, excluded: clause.excluded, typed: value, valueSpan: valueSpan,
                choices: choices(for: offer, clause: clause, dates: dates))
            return QueryTypingOffers(hints: [], modifierNames: [], values: values, note: note, term: nil)
        }
        guard case .word(let word) = clause.body else {
            return QueryTypingOffers(hints: [], modifierNames: [], values: nil, note: note, term: nil)
        }
        var names: [ModifierNameOffer] = []
        if caret == clause.span.end, !typed.contains(":"), typed.unicodeScalars.count >= 2 {
            let folded = QueryFolding.asciiLowercased(typed)
            let nameSpan = QueryTextSpan(start: typedSpan.start, end: clause.span.end)
            names = SearchModifier.allCases.filter { $0.rawValue.hasPrefix(folded) }.map { modifier in
                ModifierNameOffer(modifier: modifier, completion: TextCompletion(replacing: nameSpan, text: modifier.rawValue + ":"))
            }
        }
        let last = index.group == query.groups.count - 1 && index.position == query.groups[index.group].clauses.count - 1
        let atEnd = caret == clause.span.end && caret == text.utf16.count
        let scalars = word.unicodeScalars
        let longEnough = scalars.count >= 3 || (!scalars.isEmpty && scalars.allSatisfy { ScalarClass($0) == .cjk })
        let term = TermAtCaret(
            text: word, excluded: clause.excluded, span: clause.span, matchesBeginnings: last && atEnd && longEnough && note == nil)
        return QueryTypingOffers(hints: [], modifierNames: names, values: nil, note: note, term: term)
    }

    /// The note for `clause`, from the parser's diagnostics over its span.
    private static func note(for clause: SearchClause, in query: ParsedSearchQuery) -> TypingNote? {
        for diagnostic in query.diagnostics where diagnostic.span == clause.span {
            switch diagnostic.kind {
            case .unsupportedModifier(let unsupported): return .unsupported(unsupported)
            case .prefixTooShort: return .prefixTooShort
            case .unclosedQuote, .emptyPhrase, .loneMinus, .danglingOr, .repeatedOr, .modifierWithoutValue,
                .unreadableValue:
                continue
            }
        }
        return nil
    }

    /// The fixed values of `offer`'s modifier whose text begins with what was typed (without case).
    private static func choices(for offer: ModifierValueOffer, clause: SearchClause, dates: QueryDateContext) -> [ValueChoice] {
        let typed = QueryFolding.asciiLowercased(offer.typed)
        let candidates: [(ValueChoiceKind, SearchFilter)]
        switch offer.modifier {
        case .from, .with, .mentions, .in, .hasmy:
            return []
        case .before, .after, .on, .during:
            guard let bound = DateBound(offer.modifier) else {
                return []
            }
            var dated: [(ValueChoiceKind, SearchFilter)] = [
                (.today, .date(bound, SearchDate(value: .today, interval: nil))),
                (.yesterday, .date(bound, SearchDate(value: .yesterday, interval: nil))),
            ]
            dated += lastMonths(6, dates: dates).map { year, month in
                (.month(year: year, month: month), .date(bound, SearchDate(value: .monthName(month), interval: nil)))
            }
            candidates = dated
        case .has:
            candidates = [.link, .file, .image, .video, .audio, .poll, .location, .pin, .reaction].map { (.has($0), .has($0)) }
        case .is:
            candidates = [(.state(.thread), .state(.thread)), (.state(.dm), .state(.dm))]
        case .type:
            candidates = FileKind.allCases.map { (.fileKind($0), .fileType([.kind($0)])) }
        }
        var result = candidates.filter { $0.1.canonicalValue.hasPrefix(typed) }.map { kind, filter in
            ValueChoice(kind: kind, completion: offer.completion(of: filter))
        }
        if DateBound(offer.modifier) != nil, typed.isEmpty, let week = lastSevenDays(dates: dates) {
            let start = clause.span.start + (clause.excluded ? 1 : 0)
            let written = SearchFilter.date(.after, SearchDate(value: week, interval: nil)).canonicalText + " "
            let choice = ValueChoice(
                kind: .lastSevenDays, completion: TextCompletion(replacing: QueryTextSpan(start: start, end: clause.span.end), text: written))
            result.insert(choice, at: min(2, result.count))
        }
        return result
    }

    /// This month and the `count - 1` before it, newest first.
    private static func lastMonths(_ count: Int, dates: QueryDateContext) -> [(Int, Int)] {
        let today = dates.calendar.dateComponents([.year, .month], from: dates.now)
        guard let year = today.year, let month = today.month else {
            return []
        }
        return (0..<count).map { back in
            let index = year * 12 + (month - 1) - back
            return (index / 12, index % 12 + 1)
        }
    }

    /// The day seven days before today: `after:` it keeps today and the six days before.
    private static func lastSevenDays(dates: QueryDateContext) -> DateValue? {
        let calendar = dates.calendar
        guard let then = calendar.date(byAdding: .day, value: -7, to: dates.now) else {
            return nil
        }
        let parts = calendar.dateComponents([.year, .month, .day], from: then)
        guard let year = parts.year, let month = parts.month, let day = parts.day else {
            return nil
        }
        return .day(year: year, month: month, day: day)
    }
}
