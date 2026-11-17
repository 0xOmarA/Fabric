// The value types a search answer carries, kept in FabricSearch when the engine moved to FabricSearchEngine (backbone
// G10): the seam (`Seam/`), the window and the tool read them, so they never depend on the engine module.

/// How well a term matched, best last (spec R4, R10's quality points).
package enum MatchGrade: Int, Sendable, Hashable, Comparable, CaseIterable {
    /// A corrected typing mistake (rule 8).
    case corrected = 3
    /// The beginning of a word (`term*`, or the suggestions' last term, M15, M16).
    case beginning = 5
    /// A form of the word, either side (M12; part A's word-form study, finding 4).
    case form = 7
    /// A whole part of a compound (M11).
    case part = 8
    /// The same word folded (M9).
    case folded = 9
    /// The same word with the same accents (M18).
    case accented = 10

    /// Orders by points.
    package static func < (lhs: MatchGrade, rhs: MatchGrade) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Which matches a "Most Relevant" page was ranked among (O9): what the coverage note states.
package enum RankingBound: Sendable, Equatable {
    /// Every match (R11).
    case everyMatch
    /// Only the newest `count` matches; the results page says so.
    case newest(Int)
}

/// A matched span of a hit's text, for marking (S17).
package struct MatchSpan: Sendable, Hashable {
    /// UTF-16 offsets in `SearchRecord.text`.
    package let range: Range<Int>
    /// How the span matched.
    package let grade: MatchGrade

    /// A span from its parts.
    package init(range: Range<Int>, grade: MatchGrade) {
        self.range = range
        self.grade = grade
    }
}

/// What a message is besides its text, for `has:` and `is:` and for ranking's marks (spec Q15, R10; search engine
/// options 4.3). Stored as `search_record.kinds`; each kind is also a field token, so a filter intersects inside the
/// index.
package enum SearchMessageKind: Int64, Sendable, Hashable, CaseIterable {
    /// The text holds a link.
    case link = 0
    /// A file is attached.
    case file = 1
    /// An image is attached.
    case image = 2
    /// Someone reacted to it; changes after indexing.
    case reaction = 3
    /// It is pinned in its conversation; changes after indexing.
    case pin = 4
    /// It is in a thread.
    case thread = 5
    /// Its conversation is a direct conversation.
    case direct = 6
    /// This person saved it; changes after indexing.
    case saved = 7
    /// This person sent it.
    case own = 8
    /// An `m.server_notice` message (DC 14.2).
    case serverNotice = 9
    /// It has an edit, decrypted or not: the conversation marks it edited, and search holds what the conversation
    /// shows (the original's text until the edit decrypts).
    case edited = 10
    /// The analyser stopped before the end of its text or shortened a token (too long, too many words, too many
    /// tokens): the coverage note counts these ("1 message is too long to search to its end.") through the field
    /// token, inside the index; which limit cut it is not kept. A rebuild writes it again from the text.
    case cut = 11

    /// Whether the kind can change after the message is indexed, which rewrites its field tokens (`setKinds`).
    package var changesAfterIndexing: Bool {
        switch self {
        case .reaction, .pin, .saved: true
        case .link, .file, .image, .thread, .direct, .own, .serverNotice, .edited, .cut: false
        }
    }
}

/// A set of `SearchMessageKind`, as `search_record.kinds` stores it (bit `kind.rawValue`).
package struct SearchMessageKinds: OptionSet, Sendable, Hashable {
    /// The stored bits.
    package let rawValue: Int64

    /// Kinds from stored bits.
    package init(rawValue: Int64) {
        self.rawValue = rawValue
    }

    /// The set holding exactly `kinds`.
    package init(_ kinds: [SearchMessageKind]) {
        rawValue = kinds.reduce(0) { $0 | (1 << $1.rawValue) }
    }

    /// Whether `kind` is in the set.
    package func contains(_ kind: SearchMessageKind) -> Bool {
        rawValue & (1 << kind.rawValue) != 0
    }

    /// The kinds in the set, in declaration order.
    package var kinds: [SearchMessageKind] {
        SearchMessageKind.allCases.filter(contains)
    }
}
