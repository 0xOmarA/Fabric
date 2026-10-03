/// A user's power in a room: an integer level, or a creator's power above every integer (version 12).
///
/// Comparisons order every `creator` above every `level`, so "the sender's power is at least the required
/// level" is one comparison whatever the version (PN 1.6.2 `senderPower`, DC 9.7).
package enum EffectivePower: Sendable, Hashable, Comparable {
    /// An integer power level.
    case level(Int64)
    /// A version 12 creator: above every integer, never demoted by power levels.
    case creator

    /// Whether this power meets a required integer level.
    package func satisfies(_ required: Int64) -> Bool {
        self >= .level(required)
    }

    /// Integer levels order by value; a creator is above every level and equal to another creator.
    package static func < (lhs: EffectivePower, rhs: EffectivePower) -> Bool {
        switch (lhs, rhs) {
        case (.level(let left), .level(let right)): left < right
        case (.level, .creator): true
        case (.creator, .level), (.creator, .creator): false
        }
    }
}
