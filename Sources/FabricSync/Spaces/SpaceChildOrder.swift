package import FabricCore

/// A space child's `order` string that the spec lets order children: printable ASCII (0x20 to 0x7E), at most
/// 50 characters (spec "Spaces", DC 9.6). Any other value is treated as if `order` were absent.
///
/// ```swift
/// let order = SpaceOrderString("a")      // valid
/// let ignored = SpaceOrderString("é")    // nil: not printable ASCII
/// ```
package struct SpaceOrderString: Sendable, Hashable {
    /// The longest valid order string.
    package static let maximumLength = 50

    /// The validated string.
    package let rawValue: String

    /// Validates `text`; nil for an empty, too long or non-printable-ASCII string.
    package init?(_ text: String) {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty, bytes.count <= Self.maximumLength, bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else {
            return nil
        }
        rawValue = text
    }
}

/// The ordering key of one child within a space (DC 9.6, spec "Spaces"): children with a valid `order`
/// first, by byte comparison of the order strings; then children without one; then the `m.space.child`
/// event's `origin_server_ts` (spec-mandated, Law 14's exception); then the room ID by bytes.
///
/// Every step compares with a total order and the room ID differs between children, so the order is total
/// (`spaceOrderIsTotal`).
///
/// ```swift
/// let sorted = children.sorted { $0.order < $1.order }
/// ```
package struct SpaceChildOrder: Sendable, Hashable, Comparable {
    /// The valid `order`, when present.
    package let order: SpaceOrderString?
    /// `origin_server_ts` of the `m.space.child` event.
    package let timestamp: Int64
    /// The child room.
    package let room: RoomId

    /// An ordering key from its parts.
    package init(order: SpaceOrderString?, timestamp: Int64, room: RoomId) {
        self.order = order
        self.timestamp = timestamp
        self.room = room
    }

    /// The spec order.
    package static func < (lhs: SpaceChildOrder, rhs: SpaceChildOrder) -> Bool {
        switch (lhs.order, rhs.order) {
        case (.some(let left), .some(let right)) where left != right:
            return left.rawValue.utf8.lexicographicallyPrecedes(right.rawValue.utf8)
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        case (.some, .some), (.none, .none):
            return lhs.timestamp != rhs.timestamp ? lhs.timestamp < rhs.timestamp : lhs.room < rhs.room
        }
    }
}
