internal import FabricCrypto

/// `olm_account.next_key_counter`: the counter one-time and fallback key IDs are drawn from (EI 1.13).
///
/// Never reused and never decremented, so a retried upload can only resend identical bytes (tuwunel skips a
/// known ID silently, T1); at a boot-session change it jumps to the next multiple of 2^32 (EI 1.7).
package struct KeyCounter: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The counter value, non-negative.
    package let value: Int64

    /// Validates a counter read from storage or parsed from a key ID.
    package init(_ value: Int64) throws(PreKeyIdError) {
        guard value >= 0 else {
            throw .negativeCounter(value)
        }
        self.value = value
    }

    /// The ID of the key drawn at this counter value.
    package var keyId: PreKeyId { PreKeyId(counter: self) }

    /// Orders by value.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }

    /// The decimal value; counters are not secret.
    package var description: String { String(value) }
}

/// The ID of a one-time or fallback key: the unpadded Base64 of its counter as eight big-endian bytes, the
/// 11-character form vodozemac uses (V7).
///
/// ```swift
/// let id = try KeyCounter(1).keyId        // "AAAAAAAAAAE"
/// let parsed = try PreKeyId("AAAAAAAAAAE") // parsed.counter.value == 1
/// ```
package struct PreKeyId: Sendable, Hashable, CustomStringConvertible {
    /// The counter the ID encodes.
    package let counter: KeyCounter

    /// The ID of the key drawn at `counter`.
    package init(counter: KeyCounter) {
        self.counter = counter
    }

    /// Parses an ID; anything but unpadded Base64 of eight bytes encoding a non-negative counter is refused.
    package init(_ text: String) throws(PreKeyIdError) {
        let bytes: [UInt8]
        do {
            bytes = try Base64.decode(text, padding: .forbidden)
        } catch {
            throw .malformed
        }
        guard bytes.count == 8 else {
            throw .malformed
        }
        counter = try KeyCounter(Int64(bitPattern: bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }))
    }

    /// The 11-character text.
    package var text: String {
        Base64.encode((0..<8).reversed().map { UInt8(truncatingIfNeeded: counter.value >> ($0 * 8)) })
    }

    /// The text; key IDs are public.
    package var description: String { text }
}

/// How many key IDs one generation reserves: 1 to 64 (at most 50 one-time keys plus a fallback key, V7).
package struct KeyIdCount: Sendable, Hashable {
    /// The count.
    package let value: Int64

    /// The largest reservation.
    package static let maximum: Int64 = 64

    /// Validates a count.
    package init(_ value: Int64) throws(PreKeyIdError) {
        guard (1...Self.maximum).contains(value) else {
            throw .countOutOfRange(value)
        }
        self.value = value
    }
}

/// Why a key counter, key ID or reservation size was refused.
package enum PreKeyIdError: Error, Sendable, Equatable {
    /// Counters are non-negative.
    case negativeCounter(Int64)
    /// The text is not unpadded Base64 of eight bytes.
    case malformed
    /// A reservation must hold 1 to `KeyIdCount.maximum` IDs.
    case countOutOfRange(Int64)
}
