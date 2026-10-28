package import FabricStore

/// A room's position in the room list (`room_list_entry.sort_key`, DC 10.5): section, then the `order` of the tag
/// that put the room in that section, then most recent activity first, then the room's integer, as 34 bytes compared
/// with `memcmp`.
///
/// The bytes are the section code (1 byte) followed by the room's `TagOrderKey` (33 bytes: the order, the inverted
/// activity and `room_nid`). Byte comparison is a total order by construction, the room's integer makes keys of
/// different rooms distinct (the table's unique index holds it as a constraint), and no comparison can throw on room
/// data (R3, R4, C88). Rooms in favourites, low priority and server notices follow `m.favourite`'s, `m.lowpriority`'s
/// and `m.server_notice`'s `order` (`tags.md`: 0 first, rooms without an order after those with one); invites and
/// ordinary rooms carry no order and follow activity alone.
///
/// ```swift
/// let key = RoomSortKey(section: .favourites, position: TagOrderKey(order: .ordered(0.2), activity: activity, room: nid))
/// key < other   // memcmp of the stored bytes
/// ```
package struct RoomSortKey: Sendable, Hashable, Comparable {
    /// The stored bytes.
    package let bytes: [UInt8]

    /// The number of bytes of every key this build writes.
    package static let length = 1 + TagOrderKey.length

    /// The key of a room in `section` at `position` inside it.
    package init(section: ListSection, position: TagOrderKey) {
        bytes = [UInt8(truncatingIfNeeded: section.rawValue)] + position.bytes
    }

    /// Wraps stored bytes.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// `memcmp` order.
    package static func < (lhs: RoomSortKey, rhs: RoomSortKey) -> Bool {
        lhs.bytes.lexicographicallyPrecedes(rhs.bytes)
    }
}

/// A room's position among the rooms of one tag (DC 10.5): the tag's `order` (rooms with one first, by order; then
/// rooms without), then most recent activity first, then the room's integer, as 33 bytes compared with `memcmp`.
///
/// It is the tail of `RoomSortKey` after the section byte, and on its own the key of `room_user_tag`, so the rooms
/// under a user tag follow that tag's order as favourites follow `m.favourite`'s. The bytes are a presence byte (0
/// with an order, 1 without), the order in an order-preserving encoding of its IEEE 754 bits (8 bytes, zero without
/// an order), `UInt64.max - bump_commit` (8 bytes big-endian), `UInt64.max - bump_ts` (8 bytes) and `room_nid` (8
/// bytes).
///
/// ```swift
/// let first = TagOrderKey(order: .ordered(0.2), activity: older, room: a)
/// let second = TagOrderKey(order: .ordered(0.7), activity: newer, room: b)
/// first < second   // the order decides before activity
/// ```
package struct TagOrderKey: Sendable, Hashable, Comparable {
    /// The stored bytes.
    package let bytes: [UInt8]

    /// The number of bytes of every key.
    package static let length = 33

    /// The key of `room` with `order` and `activity`.
    package init(order: TagSortOrder, activity: ActivityKey, room: RoomNid) {
        bytes =
            order.bytes + Self.bigEndian(UInt64.max - UInt64(bitPattern: activity.commit))
            + Self.bigEndian(UInt64.max - UInt64(bitPattern: activity.timestamp)) + Self.bigEndian(UInt64(bitPattern: room.value))
    }

    /// Wraps stored bytes.
    package init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// `memcmp` order.
    package static func < (lhs: TagOrderKey, rhs: TagOrderKey) -> Bool {
        lhs.bytes.lexicographicallyPrecedes(rhs.bytes)
    }

    /// The eight big-endian bytes of `value`.
    static func bigEndian(_ value: UInt64) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) }
    }
}

/// A room's `order` under one tag (`tags.md`), as the list sorts it.
///
/// A received order is kept as given, also outside [0, 1]: such an order sorts where its number falls and is never
/// written back (CR-W14-18). An order that is not a finite number (a JSON number too large for a `Double`) counts as
/// no order, as an absent one does; `-0` is `0`.
package enum TagSortOrder: Sendable, Hashable {
    /// The tag carries this finite order.
    case ordered(Double)
    /// The tag carries no usable order, or the room's section is not chosen by a tag.
    case unordered

    /// The order a stored `order` text gives; absent, unreadable or non-finite text is `unordered`.
    init(text: String?) {
        guard let text, let value = Double(text), value.isFinite else {
            self = .unordered
            return
        }
        self = .ordered(value)
    }

    /// The presence byte and the eight order bytes: the IEEE 754 bits with the sign bit set for a positive number and
    /// every bit flipped for a negative one, so unsigned byte order is numeric order.
    var bytes: [UInt8] {
        switch self {
        case .ordered(let value):
            let bits = (value == 0 ? 0.0 : value).bitPattern
            let ordered = value.sign == .minus && value != 0 ? ~bits : bits | (1 << 63)
            return [0] + TagOrderKey.bigEndian(ordered)
        case .unordered:
            return [1] + Array(repeating: 0, count: 8)
        }
    }
}
