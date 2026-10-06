/// A deterministic random number generator (SplitMix64) for property tests: one seed, one sequence.
struct SeededGenerator: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator seeded with `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next value.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Random splits of a list into consecutive chunks.
extension Array {
    /// Consecutive non-empty chunks of `self`, cut at random points.
    func randomChunks(using generator: inout SeededGenerator, maximum: Int) -> [[Element]] {
        var chunks: [[Element]] = []
        var start = startIndex
        while start < endIndex {
            let size = Int.random(in: 1...Swift.max(1, maximum), using: &generator)
            let end = Swift.min(start + size, endIndex)
            chunks.append(Array(self[start..<end]))
            start = end
        }
        return chunks
    }
}
