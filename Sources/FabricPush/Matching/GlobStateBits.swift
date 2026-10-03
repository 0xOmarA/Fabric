/// A set of automaton positions.
protocol GlobStateBits: Sendable {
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
    init(width: Int) {
        self = 0
    }

    /// Whether no bit is set.
    var isEmpty: Bool { self == 0 }

    /// Whether bit `position` is set.
    func contains(_ position: Int) -> Bool {
        self & (1 << UInt64(truncatingIfNeeded: position)) != 0
    }

    /// The word with bit `position` set.
    func setting(_ position: Int) -> UInt64 {
        self | (1 << UInt64(truncatingIfNeeded: position))
    }

    /// Zero.
    func cleared() -> UInt64 { 0 }

    /// The word shifted one bit up.
    func shiftedUp() -> UInt64 { self << 1 }
}

/// Any number of positions in a word array, least significant word first.
struct WideBits: GlobStateBits {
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
