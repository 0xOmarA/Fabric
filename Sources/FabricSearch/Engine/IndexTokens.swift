package import FabricCore

/// The contract between the analyser (`search-analyzer`), the FTS5 bridge (`search-store-v3`), the writer and the
/// reader: which tokens a message becomes and how a query term matches them (search engine options 3.3, 4.7).

/// Which analysis cut a record's tokens: Fabric's own rules and the system build whose word data gave the forms.
/// A change of either re-analyses stored records in the background (search engine options 4.6).
package struct AnalyzerRevision: Sendable, Hashable, Codable {
    /// Fabric's analysis rules; raised by every change to them.
    package let fabric: Int64
    /// The system build whose word splitter and word forms were used (`ProcessInfo` operating system build).
    package let systemBuild: String

    /// A revision from its parts.
    package init(fabric: Int64, systemBuild: String) {
        self.fabric = fabric
        self.systemBuild = systemBuild
    }
}

/// What a stored token is relative to the word at its position. Every mark but `word` and `field` sits at the
/// position of the word it belongs to, so positions give closeness (R5) and the mark gives the grade (R4).
package enum TokenMark: UInt8, Sendable, Hashable, CaseIterable {
    /// The word as written, case and accents folded (M1, M9); the token every position has.
    case word = 0
    /// The word with its accents kept, only where folding changed it (M18).
    case accented = 1
    /// A part of a compound or of a camelCase word, marked so a whole word outranks it (M2, M11). Inside a compound
    /// joined by `_ - . / : @ # + '` each part is also the `word` token of its own position, with this mark beside it,
    /// so `PR-1234` matches "PR 1234" as a phrase of words and `1234` alone grades as a part; a camelCase word's parts
    /// carry only this mark, at the word's position.
    case part = 2
    /// The word's form from the system's word data, only where it differs from the word (M12).
    case form = 3
    /// A number's other spelling (`1,000` also as `1000`, M3).
    case number = 4
    /// A pair of adjacent Chinese or Japanese characters (M20); a pair's position is its first character's.
    case cjkPair = 5
    /// One Chinese or Japanese character (M20), at its own position.
    case cjkCharacter = 6

    /// The first scalar of a stored token of this mark: none for `word`, a control scalar otherwise, so a marked token
    /// can never equal a word and a word's prefix query never reaches a marked token.
    package var storagePrefix: String {
        switch self {
        case .word: ""
        case .accented: "\u{1}"
        case .part: "\u{2}"
        case .form: "\u{3}"
        case .number: "\u{4}"
        case .cjkPair: "\u{5}"
        case .cjkCharacter: "\u{6}"
        }
    }
}

/// One token of a message's text as the analyser cuts it.
package struct IndexToken: Sendable, Hashable {
    /// The word position it belongs to (0-based, in the text's order).
    package let position: Int32
    /// What it is relative to the word at `position`.
    package let mark: TokenMark
    /// The token text, normalised, without the mark's prefix.
    package let text: String

    /// A token from its parts.
    package init(position: Int32, mark: TokenMark, text: String) {
        self.position = position
        self.mark = mark
        self.text = text
    }

    /// The token as FTS5 stores it: the mark's prefix and the text.
    package var stored: String { mark.storagePrefix + text }
}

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

/// One way a query term can match a stored token.
package struct TermAlternative: Sendable, Hashable {
    /// The stored token to look for (with its mark).
    package let token: IndexToken
    /// Whether it matches every stored token beginning with `token.stored` (`term*`).
    package let beginning: Bool
    /// The grade a match through this alternative earns.
    package let grade: MatchGrade

    /// An alternative from its parts.
    package init(token: IndexToken, beginning: Bool, grade: MatchGrade) {
        self.token = token
        self.beginning = beginning
        self.grade = grade
    }
}

/// A query term after analysis: any one alternative matches, and the best matching one gives the grade. A compound
/// term (`PR-1234`) also matches its parts in order as a phrase (M9).
package struct AnalyzedTerm: Sendable, Hashable {
    /// The alternatives for the term as one token.
    package let alternatives: [TermAlternative]
    /// For a compound, the alternatives of each part in order; empty otherwise.
    package let parts: [[TermAlternative]]

    /// A term from its parts.
    package init(alternatives: [TermAlternative], parts: [[TermAlternative]]) {
        self.alternatives = alternatives
        self.parts = parts
    }
}

/// The analyser the writer and the reader share (implemented by `search-analyzer`).
package protocol SearchAnalyzing: Sendable {
    /// The revision recorded with every record it cuts.
    var revision: AnalyzerRevision { get }
    /// The tokens of a message's effective text, in position order.
    func document(_ text: UserText) -> [IndexToken]
    /// A typed query term; `beginning` for `term*` and the suggestions' last term.
    func term(_ typed: UserText, beginning: Bool) -> AnalyzedTerm
    /// The tokens of a message's effective text and where the analyser cut it, so the writer can record a message
    /// searchable only in part (`SearchMessageKind.cut`, C4).
    func analyzedDocument(_ text: UserText) -> AnalyzedDocument
}

extension SearchAnalyzing {
    /// A whole message: `document(_:)`'s tokens and no cut, for an analyser that never stops early.
    package func analyzedDocument(_ text: UserText) -> AnalyzedDocument {
        AnalyzedDocument(tokens: document(text), cut: [])
    }
}

/// Why the analyser stopped before the end of a message, or shortened what it made (its limits bound what a hostile
/// or broken message costs).
package enum DocumentCut: Sendable, Hashable, CaseIterable {
    /// The text is longer than the analyser reads; only its beginning was analysed.
    case textTooLong
    /// The text holds more words than the analyser indexes; the rest was left out.
    case tooManyWords
    /// The words gave more tokens than the analyser makes; the rest was left out.
    case tooManyTokens
    /// A word longer than a token holds was kept by its beginning only.
    case tokensShortened
}

/// A message's tokens and where the analyser cut it. A message with any cut is searchable only in the part that was
/// analysed; the writer records it (`SearchMessageKind.cut`) so the coverage note can say so.
package struct AnalyzedDocument: Sendable, Hashable {
    /// The tokens, positions dense from 0.
    package let tokens: [IndexToken]
    /// Where the analysis stopped or shortened; empty for a whole message.
    package let cut: Set<DocumentCut>

    /// A document from its parts.
    package init(tokens: [IndexToken], cut: Set<DocumentCut>) {
        self.tokens = tokens
        self.cut = cut
    }
}

/// A field token: what `in:`, `from:`, `has:`, `is:` and a thread match inside the index (column `f` of
/// `search_text`), so a filter intersects instead of filtering a ranked list.
package enum FieldToken: Sendable, Hashable {
    /// The message's conversation.
    case conversation(RoomId)
    /// The message's sender.
    case sender(UserId)
    /// One of the message's kinds.
    case kind(SearchMessageKind)
    /// The thread the message is in.
    case thread(EventId)

    /// The token as FTS5 stores it in column `f`: a one-letter field name, a colon, the identifier.
    package var stored: String {
        switch self {
        case .conversation(let room): "c:" + room.rawValue
        case .sender(let user): "s:" + user.rawValue
        case .kind(let kind): "k:\(kind.rawValue)"
        case .thread(let root): "t:" + root.rawValue
        }
    }
}
