/// A monotonic count of the transactions that advanced outbound crypto state (EI 1.7), persisted as
/// `identity_binding.watermark` and mirrored into the account's Keychain item.
///
/// EI 1.7 places this type in FabricAccount. It lives in FabricCore instead, as a change under backbone 10.5,
/// because three targets that share no higher common dependency need the one type: FabricE2EE's
/// `CryptoState/` repositories advance it inside every outbound-crypto write, FabricAccount's custody check
/// and Keychain mirror compare and record it, and FabricSync's send kind persists it with each frozen
/// ciphertext and awaits the mirror. The store increments it in SQL, so this type has no successor function.
/// The value is a count, not a secret, and logs `.public`.
package struct CustodyWatermark: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The count; 0 when the store is created, never decreasing.
    package let value: UInt64

    /// A watermark of `value`.
    package init(_ value: UInt64) {
        self.value = value
    }

    /// Validates a watermark read from an SQLite integer column; a negative value is refused.
    package init(stored value: Int64) throws(CounterError) {
        guard let unsigned = UInt64(exactly: value) else {
            throw .negative(value)
        }
        self.value = unsigned
    }

    /// The watermark of a newly created store.
    package static let initial = CustodyWatermark(0)

    /// Orders by value.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }

    /// The decimal value.
    package var description: String { String(value) }
}
