internal import Foundation

/// The one source of chance of the corpus generator: SplitMix64 from a seed, so the same seed writes the same company on
/// every machine and every run. Swift's own generators are seeded from the system and are never used here.
///
/// ```swift
/// var random = SeededRandom(seed: 7)
/// let word = random.pick(["a", "b"])
/// ```
package struct SeededRandom: Sendable {
    /// The generator's state.
    private var state: UInt64

    /// A generator starting at `seed`.
    package init(seed: UInt64) {
        state = seed
    }

    /// A generator for one named part of the corpus, so adding draws to one part never moves another part's draws.
    package init(seed: UInt64, stream: String) {
        var mixed = seed ^ 0x9E37_79B9_7F4A_7C15
        for byte in stream.utf8 {
            mixed = (mixed ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
        }
        state = mixed
    }

    /// The next 64 random bits.
    package mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A uniform integer in `0..<bound`, or 0 when `bound` is not positive.
    package mutating func below(_ bound: Int) -> Int {
        guard bound > 0 else {
            return 0
        }
        return Int(next() % UInt64(bound))
    }

    /// A uniform integer in `range`.
    package mutating func within(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + below(range.count)
    }

    /// Whether an event of probability `chance` (0...1) happens.
    package mutating func chance(_ chance: Double) -> Bool {
        Double(next() >> 11) / Double(1 << 53) < chance
    }

    /// One element of a non-empty array, uniformly.
    package mutating func pick<Element>(_ elements: [Element]) -> Element {
        elements[below(elements.count)]
    }
}

/// Draws ranks with Zipf's law (`P(rank r) ∝ 1 / r^s`), the shape word frequencies of natural text have: the first
/// entries of a list come up often, the last ones rarely. Built once per list length; a draw is a binary search.
package struct ZipfTable: Sendable {
    /// Cumulative weights, the last one 1.
    private let cumulative: [Double]

    /// A table over `count` ranks (one at least) with exponent `exponent`.
    package init(count: Int, exponent: Double = 1.07) {
        /// The running sums of the weights of ranks 1 to `count` (one rank at least).
        let running = (1...max(1, count)).reduce(into: [Double]()) { sums, rank in
            sums.append((sums.last ?? 0) + 1.0 / pow(Double(rank), exponent))
        }
        /// Their total.
        let total = running.last ?? 1
        cumulative = running.map { $0 / total }
    }

    /// A rank in `0..<count`.
    package func draw(_ random: inout SeededRandom) -> Int {
        let target = Double(random.next() >> 11) / Double(1 << 53)
        var low = 0
        var high = cumulative.count - 1
        while low < high {
            let middle = (low + high) / 2
            if cumulative[middle] < target {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}
