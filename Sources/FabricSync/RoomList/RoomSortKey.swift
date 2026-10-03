package import FabricStore

/// A room's position in the room list (`room_list_entry.sort_key`, DC 10.5): section, then most recent
/// activity first, then the room's integer, as 25 bytes compared with `memcmp`.
///
/// The bytes are the section code (1 byte), `UInt64.max - bump_commit` (8 bytes big-endian),
/// `UInt64.max - bump_ts` (8 bytes) and `room_nid` (8 bytes). Byte comparison is a total order by
/// construction, the room's integer makes keys of different rooms distinct (the table's unique index holds
/// it as a constraint), and no comparison can throw on room data (R3, R4, C88).
///
/// ```swift
/// let key = RoomSortKey(section: .rooms, activity: ActivityKey(commit: 42, timestamp: ts), room: nid)
/// key < other   // memcmp of the stored bytes
/// ```
package struct RoomSortKey: Sendable, Hashable, Comparable {
    /// The stored bytes.
    package let bytes: [UInt8]

    /// The key of `room` in `section` with `activity`.
    package init(section: ListSection, activity: ActivityKey, room: RoomNid) {
        bytes =
            [UInt8(truncatingIfNeeded: section.rawValue)] + Self.bigEndian(UInt64.max - UInt64(bitPattern: activity.commit))
            + Self.bigEndian(UInt64.max - UInt64(bitPattern: activity.timestamp)) + Self.bigEndian(UInt64(bitPattern: room.value))
    }

    /// Wraps stored bytes.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// `memcmp` order.
    package static func < (lhs: RoomSortKey, rhs: RoomSortKey) -> Bool {
        lhs.bytes.lexicographicallyPrecedes(rhs.bytes)
    }

    /// The eight big-endian bytes of `value`.
    private static func bigEndian(_ value: UInt64) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) }
    }
}
