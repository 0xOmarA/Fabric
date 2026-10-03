/// A compiled glob of a push condition (spec appendix "Glob-style matching", PN 1.6.2 "Globs").
///
/// `*` matches zero or more characters and `?` exactly one; every other character matches itself.
/// Matching is case-insensitive through Swift's `lowercased()` of both sides, which is locale-independent
/// and the same mapping ruma uses (F-PN10), and runs over `Character`s. The pattern is compiled once into a
/// bit-parallel automaton (`GlobProgram`) that tracks every partial match at once and advances them all by
/// one character per step, so it never backtracks: a match costs one pass over the value, each step a few
/// word operations per 64 pattern positions (O(n·m) at worst, linear in the value for a given pattern), and
/// the word-bounded search of `content.body` costs the same single pass.
///
/// ```swift
/// GlobPattern("lunc?*").matches("Lunch plans", mode: .wholeValue)                  // true
/// GlobPattern("ex*ple").matches("An exciting triple-whammy", mode: .wordBounded)   // true
/// ```
package struct GlobPattern: Sendable, Hashable {
    /// The pattern as written.
    package let source: String
    /// The lowercased pattern, runs of `*` collapsed into one.
    let tokens: [GlobToken]
    /// The automaton of `tokens`.
    private let program: GlobProgram

    /// Compiles a glob: `*` and `?` are wildcards.
    package init(_ source: String) {
        let tokens = source.lowercased().reduce(into: [GlobToken]()) { tokens, character in
            switch (character, tokens.last) {
            case ("*", .anyRun?): break
            case ("*", _): tokens.append(.anyRun)
            case ("?", _): tokens.append(.anyOne)
            default: tokens.append(.literal(character))
            }
        }
        self.init(source: source, tokens: tokens)
    }

    /// A pattern that matches `text` literally, wildcard characters included (the display name of
    /// `contains_display_name` is text, not a glob).
    package init(literal text: String) {
        self.init(source: text, tokens: text.lowercased().map(GlobToken.literal))
    }

    /// A pattern of compiled tokens.
    private init(source: String, tokens: [GlobToken]) {
        self.source = source
        self.tokens = tokens
        program = GlobProgram(tokens: tokens)
    }

    /// Whether `value` matches: the whole value, or (for `content.body`) any substring that starts and ends
    /// at a word boundary. An empty pattern matches only an empty value in both modes.
    package func matches(_ value: String, mode: GlobMatchMode) -> Bool {
        let characters = Array(value.lowercased())
        switch (mode, tokens.isEmpty) {
        case (.wholeValue, _): return program.accepts(characters)
        case (.wordBounded, true): return characters.isEmpty
        case (.wordBounded, false): return program.findsWordBoundedSubstring(in: characters)
        }
    }

    /// Patterns compare by their text and tokens (a literal `*` and a wildcard `*` differ).
    package static func == (lhs: GlobPattern, rhs: GlobPattern) -> Bool {
        lhs.source.utf8.elementsEqual(rhs.source.utf8) && lhs.tokens == rhs.tokens
    }

    /// Hashes the text, consistently with `==`.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(source)
    }
}

/// How much of a value a glob must cover.
package enum GlobMatchMode: Sendable, Equatable {
    /// The entire value (every `event_match` key except `content.body`).
    case wholeValue
    /// Any substring starting and ending at a word boundary: the start or end of the value or a character
    /// outside `[A-Za-z0-9_]` (`content.body`, content rules and `contains_display_name`).
    case wordBounded
}

/// One element of a compiled glob.
enum GlobToken: Sendable, Equatable {
    /// One specific character.
    case literal(Character)
    /// `?`: any one character.
    case anyOne
    /// `*`: any run of characters, possibly empty.
    case anyRun
}

/// The automaton of a glob, in one machine word when the pattern has fewer than 64 tokens (nearly every
/// rule) and in a word array otherwise.
private enum GlobProgram: Sendable {
    /// A pattern of up to 63 tokens.
    case narrow(GlobAutomaton<UInt64>)
    /// A longer pattern.
    case wide(GlobAutomaton<WideBits>)

    /// Compiles `tokens`.
    init(tokens: [GlobToken]) {
        self = tokens.count < UInt64.bitWidth ? .narrow(GlobAutomaton(tokens: tokens)) : .wide(GlobAutomaton(tokens: tokens))
    }

    /// Whether the whole of `characters` matches.
    func accepts(_ characters: [Character]) -> Bool {
        switch self {
        case .narrow(let automaton): automaton.accepts(characters)
        case .wide(let automaton): automaton.accepts(characters)
        }
    }

    /// Whether some substring between two word boundaries matches.
    func findsWordBoundedSubstring(in characters: [Character]) -> Bool {
        switch self {
        case .narrow(let automaton): automaton.findsWordBoundedSubstring(in: characters)
        case .wide(let automaton): automaton.findsWordBoundedSubstring(in: characters)
        }
    }
}

/// The position-set simulation of a glob (bit-parallel "shift-and").
///
/// Bit `k` set means "the first `k` tokens have matched"; bit `tokens.count` accepts. A step keeps the
/// positions before a `*` (which may swallow the character), moves the positions before a matching literal
/// or `?` one up, and then closes the set over `*` matching nothing. Runs of `*` are collapsed when
/// compiling, so one closing shift suffices.
private struct GlobAutomaton<Bits: GlobStateBits>: Sendable {
    /// Per literal character, the positions whose next token is that character.
    let literals: [Character: Bits]
    /// The positions whose next token is `?`.
    let anyOne: Bits
    /// The positions whose next token is `*`.
    let anyRun: Bits
    /// The accepting position.
    let accept: Int
    /// The closed start set.
    let start: Bits

    /// Compiles `tokens` into masks.
    init(tokens: [GlobToken]) {
        let width = tokens.count + 1
        let empty = Bits(width: width)
        let masks = tokens.enumerated().reduce(into: TokenMasks(literals: [:], anyOne: empty, anyRun: empty)) { masks, entry in
            switch entry.element {
            case .literal(let character): masks.literals[character] = (masks.literals[character] ?? empty).setting(entry.offset)
            case .anyOne: masks.anyOne = masks.anyOne.setting(entry.offset)
            case .anyRun: masks.anyRun = masks.anyRun.setting(entry.offset)
            }
        }
        literals = masks.literals
        anyOne = masks.anyOne
        anyRun = masks.anyRun
        accept = tokens.count
        start = empty.setting(0) | (empty.setting(0) & masks.anyRun).shiftedUp()
    }

    /// Whether the whole of `characters` matches.
    func accepts(_ characters: [Character]) -> Bool {
        var current = start
        for character in characters {
            current = step(current, over: character)
            guard !current.isEmpty else {
                return false
            }
        }
        return current.contains(accept)
    }

    /// Whether some substring of `characters` between two word boundaries matches. A match may start at
    /// every boundary, so the start set joins there; it is accepted at any later boundary.
    func findsWordBoundedSubstring(in characters: [Character]) -> Bool {
        let isWord = characters.map(WordBoundary.isWordCharacter)
        let previousIsWord = [WordBefore.valueStart] + isWord.map { $0 ? WordBefore.word : .nonWord }
        var current = start.cleared()
        for (character, flags) in zip(characters, zip(previousIsWord, isWord)) {
            if WordBoundary.isBoundary(after: flags.0, before: flags.1) {
                current = current | start
                if current.contains(accept) {
                    return true
                }
            }
            current = step(current, over: character)
        }
        return (current | start).contains(accept)
    }

    /// The positions reachable from `current` by consuming `character`.
    private func step(_ current: Bits, over character: Character) -> Bits {
        let consuming = literals[character].map { $0 | anyOne } ?? anyOne
        return closed((current & consuming).shiftedUp() | (current & anyRun))
    }

    /// Adds the positions reachable by letting a `*` match nothing.
    private func closed(_ bits: Bits) -> Bits {
        bits | (bits & anyRun).shiftedUp()
    }
}

/// Masks being built from a token list.
private struct TokenMasks<Bits: GlobStateBits> {
    /// Literal positions per character.
    var literals: [Character: Bits]
    /// `?` positions.
    var anyOne: Bits
    /// `*` positions.
    var anyRun: Bits
}

/// What precedes a position in a value, for the word-boundary test.
enum WordBefore {
    /// The position is the start of the value.
    case valueStart
    /// A word character.
    case word
    /// Any other character.
    case nonWord
}

/// The spec's word boundaries in a lowercased value.
enum WordBoundary {
    /// Whether a substring may start or end at a position: at the start or end of the value, or where the
    /// character before or the character after it is not a word character. A substring that begins or ends
    /// with a non-word character therefore begins or ends at a boundary, as in ruma (F-PN10).
    static func isBoundary(after previous: WordBefore, before nextIsWord: Bool) -> Bool {
        switch previous {
        case .valueStart, .nonWord: true
        case .word: !nextIsWord
        }
    }

    /// Whether `character` is one of `[A-Za-z0-9_]`.
    static func isWordCharacter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let ascii = character.asciiValue else {
            return false
        }
        return ascii == UInt8(ascii: "_") || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(ascii)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(ascii) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(ascii)
    }
}

/// A set of automaton positions.
private protocol GlobStateBits: Sendable {
    /// An empty set able to hold positions `0..<width`.
    init(width: Int)
    /// Whether no position is set.
    var isEmpty: Bool { get }
    /// Whether `position` is set.
    func contains(_ position: Int) -> Bool
    /// The set with `position` added.
    func setting(_ position: Int) -> Self
    /// The empty set of the same width.
    func cleared() -> Self
    /// Every position moved one up.
    func shiftedUp() -> Self
    /// Intersection.
    static func & (lhs: Self, rhs: Self) -> Self
    /// Union.
    static func | (lhs: Self, rhs: Self) -> Self
}

/// Up to 64 positions in one word.
extension UInt64: GlobStateBits {
    /// An empty word; the width fits by construction (`GlobProgram`).
    fileprivate init(width: Int) {
        self = 0
    }

    /// Whether no bit is set.
    fileprivate var isEmpty: Bool { self == 0 }

    /// Whether bit `position` is set.
    fileprivate func contains(_ position: Int) -> Bool {
        self & (1 << UInt64(truncatingIfNeeded: position)) != 0
    }

    /// The word with bit `position` set.
    fileprivate func setting(_ position: Int) -> UInt64 {
        self | (1 << UInt64(truncatingIfNeeded: position))
    }

    /// Zero.
    fileprivate func cleared() -> UInt64 { 0 }

    /// The word shifted one bit up.
    fileprivate func shiftedUp() -> UInt64 { self << 1 }
}

/// Any number of positions in a word array, least significant word first.
private struct WideBits: GlobStateBits {
    /// The words.
    let words: [UInt64]

    /// An empty set of `width` positions.
    init(width: Int) {
        words = Array(repeating: 0, count: width / UInt64.bitWidth + 1)
    }

    /// A set of the given words.
    private init(words: [UInt64]) {
        self.words = words
    }

    /// Whether no bit is set.
    var isEmpty: Bool { words.allSatisfy { $0 == 0 } }

    /// Whether bit `position` is set.
    func contains(_ position: Int) -> Bool {
        let word = position / UInt64.bitWidth
        return words.indices.contains(word) && words[word].contains(position % UInt64.bitWidth)
    }

    /// The set with bit `position` added (positions beyond the width are ignored).
    func setting(_ position: Int) -> WideBits {
        let word = position / UInt64.bitWidth
        return WideBits(words: words.enumerated().map { $0.offset == word ? $0.element.setting(position % UInt64.bitWidth) : $0.element })
    }

    /// The empty set of the same width.
    func cleared() -> WideBits {
        WideBits(words: words.map { _ in 0 })
    }

    /// Every bit moved one up, carrying across words.
    func shiftedUp() -> WideBits {
        WideBits(words: zip(words, [0] + words.dropLast()).map { word, lower in (word << 1) | (lower >> 63) })
    }

    /// Word-wise intersection.
    static func & (lhs: WideBits, rhs: WideBits) -> WideBits {
        WideBits(words: zip(lhs.words, rhs.words).map { $0 & $1 })
    }

    /// Word-wise union.
    static func | (lhs: WideBits, rhs: WideBits) -> WideBits {
        WideBits(words: zip(lhs.words, rhs.words).map { $0 | $1 })
    }
}
