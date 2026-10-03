/// The rotation limits of an outbound Megolm session, snapshotted from `m.room.encryption` when the session
/// is created (`outbound_megolm.rotation`, EI 1.19).
///
/// The snapshot keeps a session's limits fixed even when the room's encryption event changes later; the
/// encryption service applies the spec defaults (one week, 100 messages) before storing it. Persisted as
/// `01 | period ms (8, big-endian) | messages (8, big-endian)`, where the leading byte versions the layout.
package struct RotationSettings: Sendable, Hashable {
    /// Rotate once the session is this many milliseconds old on the server's clock.
    package let periodMilliseconds: Int64
    /// Rotate once the session encrypted this many messages.
    package let messageLimit: Int64

    /// Validates positive limits.
    package init(periodMilliseconds: Int64, messageLimit: Int64) throws(RotationSettingsError) {
        guard periodMilliseconds > 0, messageLimit > 0 else {
            throw .notPositive
        }
        self.periodMilliseconds = periodMilliseconds
        self.messageLimit = messageLimit
    }

    /// The layout version this build writes.
    static let layoutVersion: UInt8 = 1

    /// The stored bytes.
    var encoded: [UInt8] {
        [Self.layoutVersion] + Self.bigEndian(periodMilliseconds) + Self.bigEndian(messageLimit)
    }

    /// Decodes stored bytes; any other length, version or a non-positive limit is refused.
    init(encoded bytes: [UInt8]) throws(RotationSettingsError) {
        guard bytes.count == 17, bytes.first == Self.layoutVersion else {
            throw .malformed
        }
        try self.init(
            periodMilliseconds: Self.integer(bytes[1..<9]), messageLimit: Self.integer(bytes[9..<17]))
    }

    /// Eight big-endian bytes.
    private static func bigEndian(_ value: Int64) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }

    /// The integer eight big-endian bytes encode.
    private static func integer(_ bytes: ArraySlice<UInt8>) -> Int64 {
        Int64(bitPattern: bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) })
    }
}

/// Why rotation settings were refused.
package enum RotationSettingsError: Error, Sendable, Equatable {
    /// Both limits must be positive.
    case notPositive
    /// Stored bytes of another length or layout version.
    case malformed
}
