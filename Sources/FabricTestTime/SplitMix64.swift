/// Repeatable random input for tests, simulations and benchmarks. Draw order is part of a fixture.
package struct SplitMix64: RandomNumberGenerator, Sendable {
    /// Distance between consecutive states.
    private static let step: UInt64 = 0x9E37_79B9_7F4A_7C15
    /// Position before the next draw.
    private var state: UInt64

    /// Start at the supplied state.
    package init(seed: UInt64) {
        state = seed
    }

    /// Start an independent corpus item at the indexed output of the seed's sequence.
    /// Shard boundaries and generation order then have no effect on an item's contents.
    package init(seed: UInt64, item index: Int) {
        var base = SplitMix64(seed: seed &+ UInt64(truncatingIfNeeded: index) &* Self.step)
        state = base.next()
    }

    /// Synthetic accounts first mix the seed and optional room number so adjacent streams
    /// do not repeat each other's values a few draws apart.
    package init(mixing seed: UInt64, stream: UInt64? = nil) {
        state = Self.mix(seed)
        if let stream { state ^= Self.mix(stream &+ Self.step) }
    }

    /// The next 64 bits.
    package mutating func next() -> UInt64 {
        state &+= Self.step
        return Self.mix(state)
    }

    /// The SplitMix64 output permutation.
    private static func mix(_ value: UInt64) -> UInt64 {
        var mixed = value
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    /// The next bytes of a synthetic fixture.
    package mutating func bytes(count: Int) -> [UInt8] {
        (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &self) }
    }

    /// One draw reduced modulo the bound, as used by the timeline and malformed event corpora.
    package mutating func below(_ bound: Int) -> Int {
        Int(next() % UInt64(max(bound, 1)))
    }

    /// A percentage using the same single-draw convention as `below`.
    package mutating func chance(_ percent: Int) -> Bool {
        below(100) < percent
    }

    /// A uniform draw from a non-empty array.
    package mutating func pick<Element>(_ elements: [Element]) -> Element {
        elements[Int.random(in: 0..<elements.count, using: &self)]
    }

    /// Sample a fraction using Swift's uniform integer distribution.
    package mutating func chance(_ numerator: Int, in denominator: Int) -> Bool {
        Int.random(in: 0..<denominator, using: &self) < numerator
    }
}
