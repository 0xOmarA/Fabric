/// The store-wide commit counter: +1 in every write transaction, monotonic across ownership generations
/// (backbone 2.3, 3.2). Logged `.public` (7.2).
package struct CommitSeq: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The counter value.
    package let value: Int64

    /// Validates a counter read from storage; negative values are refused.
    package init(_ value: Int64) throws(CounterError) {
        guard value >= 0 else {
            throw .negative(value)
        }
        self.value = value
    }

    /// The counter after one more commit.
    package func next() throws(CounterError) -> CommitSeq {
        guard value < Int64.max else {
            throw .exhausted
        }
        return CommitSeq(validated: value + 1)
    }

    /// Orders by value.
    package static func < (lhs: CommitSeq, rhs: CommitSeq) -> Bool { lhs.value < rhs.value }

    /// The decimal value.
    package var description: String { String(value) }

    /// Wraps a value known to be valid.
    private init(validated value: Int64) {
        self.value = value
    }
}

/// The fencing generation of one account store: bumped by every ownership acquisition and checked by
/// every write transaction (backbone 3.2). Logged `.public` (7.2).
package struct OwnershipGeneration: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The generation value.
    package let value: Int64

    /// Validates a generation read from storage; negative values are refused.
    package init(_ value: Int64) throws(CounterError) {
        guard value >= 0 else {
            throw .negative(value)
        }
        self.value = value
    }

    /// The generation the next acquisition writes.
    package func next() throws(CounterError) -> OwnershipGeneration {
        guard value < Int64.max else {
            throw .exhausted
        }
        return OwnershipGeneration(validated: value + 1)
    }

    /// Orders by value.
    package static func < (lhs: OwnershipGeneration, rhs: OwnershipGeneration) -> Bool { lhs.value < rhs.value }

    /// The decimal value.
    package var description: String { String(value) }

    /// Wraps a value known to be valid.
    private init(validated value: Int64) {
        self.value = value
    }
}

/// The correlation ID of one sync request, command or job (backbone 7.4): 16 random bytes, logged
/// `.public` as 32 hex digits because it is Fabric-generated and carries no user data (7.2).
package struct TraceID: Sendable, Hashable, CustomStringConvertible {
    /// The 16 bytes.
    package let bytes: [UInt8]

    /// Validates 16 bytes read from storage.
    package init(bytes: [UInt8]) throws(CounterError) {
        guard bytes.count == 16 else {
            throw .wrongLength(bytes.count)
        }
        self.bytes = bytes
    }

    /// A new random trace ID.
    package static func random() -> TraceID {
        var generator = SystemRandomNumberGenerator()
        return TraceID(validated: (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// The 32 lower-case hex digits.
    package var description: String { Hex.encode(bytes) }

    /// Wraps bytes known to be valid.
    private init(validated bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// Lower-case hexadecimal text.
enum Hex {
    /// The digits.
    private static let digits = Array("0123456789abcdef".utf8)

    /// Two lower-case hex digits per byte.
    static func encode(_ bytes: [UInt8]) -> String {
        String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }, as: UTF8.self)
    }
}

/// Why a counter or random ID value was refused.
package enum CounterError: Error, Sendable, Equatable {
    /// A counter below zero.
    case negative(Int64)
    /// A value that must be at least one, such as a build number, was zero or below. Added after the
    /// freeze as an additive change request (backbone 10.5), so zero is no longer reported as negative.
    case notPositive(Int64)
    /// A counter at its maximum cannot advance.
    case exhausted
    /// An ID with the wrong number of bytes.
    case wrongLength(Int)
}
