@testable import FabricPush
import Synchronization
import Testing

/// The glob matcher's cost as counted work (PN 1.6.2 "Globs"; docs/TESTING.md rule 4): the bit-parallel automaton
/// advances every partial match by one character per step, so a match costs a fixed number of position-set
/// operations per character of the value, whatever the pattern. The patterns that make a backtracking matcher
/// explode, `*a*a*a*a*a*a*b` over a run of `a` and the word-bounded `content.body` search over a long run of words,
/// are run over a position-set conformance that counts every operation.
struct GlobMatcherWorkTests {
    /// The pattern that makes a backtracking matcher explode on a run of `a`.
    static let adversarial = GlobPattern("*a*a*a*a*a*a*b")
    /// A keyword with wildcards, searched word by word through a body.
    static let keyword = GlobPattern("ex*ple?")

    /// `*a*a*a*a*a*a*b` matches no run of 25,000 or 100,000 `a`, and `ex*ple?` no word of a 25,000- or
    /// 100,000-character body in word-bounded mode, through the production program.
    @Test func pathologicalPatternsMatchNoLongValue() {
        // Arrange
        let runs = [25_000, 100_000].map { String(repeating: "a", count: $0) }
        let bodies = [25_000, 100_000].map(Self.body)

        // Act
        let wholeMatches = runs.map { Self.adversarial.matches($0, mode: .wholeValue) }
        let bodyMatches = bodies.map { Self.keyword.matches($0, mode: .wordBounded) }

        // Assert
        #expect(wholeMatches == [false, false])
        #expect(bodyMatches == [false, false])
    }

    /// Over four times the value both patterns take at most four times the position-set operations, and each costs
    /// at most 11 operations per character: one step of the automaton per character, never a rescan. The bodies hold
    /// 2,778 and 11,112 words of nine characters (25,002 and 100,008 characters), exactly four times apart.
    @Test func positionSetOperationsGrowLinearlyWithTheValue() {
        // Arrange
        let short = 25_000
        let long = 100_000
        let bodySizes = [25_002, 100_008]

        // Act
        let whole = [short, long].map { size in
            Self.operations { Self.adversarial.matches(String(repeating: "a", count: size), mode: .wholeValue, positions: CountingBits.self) }
        }
        let body = bodySizes.map { size in
            Self.operations { Self.keyword.matches(Self.body(size), mode: .wordBounded, positions: CountingBits.self) }
        }

        // Assert
        #expect(whole[1] <= 4 * whole[0] + 16, "\(whole)")
        #expect(body[1] <= 4 * body[0] + 16, "\(body)")
        #expect(zip([short, long], whole).allSatisfy { size, work in work > 0 && work <= 11 * Int64(size) + 16 }, "\(whole)")
        #expect(zip(bodySizes, body).allSatisfy { size, work in work > 0 && work <= 11 * Int64(size) + 16 }, "\(body)")
    }

    /// A body of about `characters` characters of the words `word` and `exa`, none of which `ex*ple?` matches.
    static func body(_ characters: Int) -> String {
        String(repeating: "word exa ", count: characters / 9)
    }

    /// The position-set operations `match` performed.
    static func operations(_ match: () -> Bool) -> Int64 {
        let counter = GlobOperationCounter()
        _ = GlobOperationCounter.$current.withValue(counter) { match() }
        return counter.count
    }
}

/// Counts the position-set operations of the matches run while it is `current`.
final class GlobOperationCounter: Sendable {
    /// The counter the position sets made while it is bound count into; outside a binding, a counter nobody reads.
    @TaskLocal static var current = GlobOperationCounter()

    /// Operations so far.
    private let total = Mutex<Int64>(0)

    /// A counter at zero.
    init() {}

    /// The operations counted so far.
    var count: Int64 {
        total.withLock { $0 }
    }

    /// Counts one operation.
    func tick() {
        total.withLock { $0 += 1 }
    }
}

/// Up to 64 automaton positions in one word, as `UInt64`'s conformance, counting every operation on the counter that
/// was current when the empty set was made (each match compiles its automaton from empty sets).
struct CountingBits: GlobStateBits {
    /// The positions.
    let word: UInt64
    /// Where operations are counted.
    let counter: GlobOperationCounter

    /// An empty set counting on the current counter.
    init(width: Int) {
        word = 0
        counter = GlobOperationCounter.current
    }

    /// A set of `word` counting on `counter`.
    private init(word: UInt64, counter: GlobOperationCounter) {
        self.word = word
        self.counter = counter
    }

    /// Whether no position is set; one operation.
    var isEmpty: Bool {
        counter.tick()
        return word.isEmpty
    }

    /// Whether `position` is set; one operation.
    func contains(_ position: Int) -> Bool {
        counter.tick()
        return word.contains(position)
    }

    /// The set with `position` added; one operation.
    func setting(_ position: Int) -> CountingBits {
        counter.tick()
        return CountingBits(word: word.setting(position), counter: counter)
    }

    /// The empty set; one operation.
    func cleared() -> CountingBits {
        counter.tick()
        return CountingBits(word: 0, counter: counter)
    }

    /// Every position moved up; one operation.
    func shiftedUp() -> CountingBits {
        counter.tick()
        return CountingBits(word: word.shiftedUp(), counter: counter)
    }

    /// Intersection; one operation.
    static func & (lhs: CountingBits, rhs: CountingBits) -> CountingBits {
        lhs.counter.tick()
        return CountingBits(word: lhs.word & rhs.word, counter: lhs.counter)
    }

    /// Union; one operation.
    static func | (lhs: CountingBits, rhs: CountingBits) -> CountingBits {
        lhs.counter.tick()
        return CountingBits(word: lhs.word | rhs.word, counter: lhs.counter)
    }
}
