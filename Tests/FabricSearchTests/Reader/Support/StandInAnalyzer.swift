import FabricCore
import Foundation

@testable import FabricSearch
@testable import FabricSearchEngine

/// A small analyser with the shape of `search-analyzer`'s, until it lands: words are runs of letters and digits,
/// folded for case and accents (M1, M9), the accented spelling kept beside the word where folding changed it (M18),
/// and a word's form from a fixed table where it has one (M12). Each grade as search engine options 3.3 gives them.
struct StandInAnalyzer: SearchAnalyzing, SearchWordRanges {
    /// The forms this analyser knows, word to form.
    static let forms: [String: String] = [
        "budgeting": "budget", "budgeted": "budget", "budgets": "budget",
        "deploying": "deploy", "deployed": "deploy", "deploys": "deploy",
        "searches": "search", "searching": "search", "searched": "search",
        "planned": "plan", "planning": "plan", "plans": "plan",
        "releases": "release", "released": "release",
    ]

    /// Not the real analyser.
    var revision: AnalyzerRevision { AnalyzerRevision(fabric: 0, systemBuild: "stand-in") }

    /// The tokens of `text`, position by position.
    func document(_ text: UserText) -> [IndexToken] {
        Self.words(of: text.revealForDisplay()).enumerated().flatMap { position, word in
            Self.tokens(of: word, at: Int32(position))
        }
    }

    /// The alternatives of a typed term; a term of several words (`@alice:fabric.test`, `PR-1234`) is a compound that
    /// matches its words in order (M2, M9), as the analyser's parts.
    func term(_ typed: UserText, beginning: Bool) -> AnalyzedTerm {
        let typedWords = Self.words(of: typed.revealForDisplay())
        if typedWords.count > 1 {
            let parts = typedWords.map { [TermAlternative(token: IndexToken(position: 0, mark: .word, text: Self.fold($0)), beginning: false, grade: .folded)] }
            return AnalyzedTerm(alternatives: [], parts: parts)
        }
        guard let word = typedWords.first else {
            return AnalyzedTerm(alternatives: [], parts: [])
        }
        let folded = Self.fold(word)
        let form = Self.forms[folded] ?? folded
        var alternatives = [TermAlternative(token: IndexToken(position: 0, mark: .word, text: folded), beginning: false, grade: .folded)]
        if word.lowercased() != folded {
            alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .accented, text: word.lowercased()), beginning: false, grade: .accented))
        }
        alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .form, text: folded), beginning: false, grade: .form))
        if form != folded {
            alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .word, text: form), beginning: false, grade: .form))
            alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .form, text: form), beginning: false, grade: .form))
        }
        if beginning {
            alternatives.append(TermAlternative(token: IndexToken(position: 0, mark: .word, text: folded), beginning: true, grade: .beginning))
        }
        return AnalyzedTerm(alternatives: alternatives, parts: [])
    }

    /// The UTF-16 range of each word, in position order.
    func wordRanges(of text: UserText) -> [Range<Int>] {
        let string = text.revealForDisplay()
        var ranges: [Range<Int>] = []
        var start: String.Index?
        var index = string.startIndex
        while index <= string.endIndex {
            let isWord = index < string.endIndex && (string[index].isLetter || string[index].isNumber)
            if isWord, start == nil {
                start = index
            } else if !isWord, let begun = start {
                let lower = string.utf16.distance(from: string.startIndex, to: begun)
                ranges.append(lower..<(lower + string.utf16.distance(from: begun, to: index)))
                start = nil
            }
            guard index < string.endIndex else {
                break
            }
            index = string.index(after: index)
        }
        return ranges
    }

    /// The runs of letters and digits of `text`.
    static func words(of text: String) -> [String] {
        text.split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    /// The tokens of one word at `position`.
    static func tokens(of word: String, at position: Int32) -> [IndexToken] {
        let folded = fold(word)
        var tokens = [IndexToken(position: position, mark: .word, text: folded)]
        if word.lowercased() != folded {
            tokens.append(IndexToken(position: position, mark: .accented, text: word.lowercased()))
        }
        if let form = forms[folded] {
            tokens.append(IndexToken(position: position, mark: .form, text: form))
        }
        return tokens
    }

    /// Case and accents folded.
    static func fold(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    }
}

/// `with:` resolved from fixed tables.
struct FixedWith: SearchWithResolving {
    /// Direct conversations by person.
    var direct: [UserId: Set<RoomId>] = [:]
    /// Thread roots by writer.
    var threads: [UserId: Set<EventId>] = [:]

    func directConversations(with person: UserId) -> Set<RoomId> { direct[person] ?? [] }
    func threads(writtenBy person: UserId) -> Set<EventId> { threads[person] ?? [] }
}

/// A receive clock that stands still.
struct StillClock: SearchReceiveClock {
    /// The instant it reads.
    let now: Int64

    func receiveLimit() -> ServerInstant { ServerInstant(milliseconds: now) }
}
