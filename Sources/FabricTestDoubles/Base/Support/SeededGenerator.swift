/// A deterministic random source for synthetic data (SplitMix64).
///
/// Synthetic sync bodies and timelines must be the same bytes on every run and on every machine, so nothing
/// here uses the system generator: the same seed always yields the same sequence. SplitMix64 advances its
/// state by a constant, so two generators started a constant apart would produce the same numbers a few
/// draws out of step; the initialisers therefore run the seed through the generator's finaliser first, which
/// makes seeds one apart, and streams of one seed, start from unrelated states.
package struct SeededGenerator: RandomNumberGenerator, Sendable {
    /// The generator's position.
    private var state: UInt64

    /// A generator at the start of the sequence of `seed`.
    package init(seed: UInt64) {
        state = Self.finalise(seed)
    }

    /// A generator at the start of stream `stream` of `seed`, such as the stream of one room of a timeline.
    package init(seed: UInt64, stream: UInt64) {
        state = Self.finalise(seed) ^ Self.finalise(stream &+ 0x9E37_79B9_7F4A_7C15)
    }

    /// The next 64 bits.
    package mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        return Self.finalise(state)
    }

    /// The next `count` bytes.
    package mutating func bytes(count: Int) -> [UInt8] {
        (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &self) }
    }

    /// SplitMix64's output function: a bijection that spreads nearby inputs across all 64 bits.
    private static func finalise(_ value: UInt64) -> UInt64 {
        var mixed = value
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
