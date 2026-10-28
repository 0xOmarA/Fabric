package import FabricSync
internal import FabricJSON

/// Where a pin goes in the pinned grid, as the `order` of its `m.favourite` tag (spec `tags.md`, `tag.yaml`: "a
/// number in a range [0,1] describing a relative position of the room under the given tag"; DESIGN [C2]).
///
/// Context-menu Pin places the room after the last ordered pin (`appending`); a drop places it between the ordered
/// tiles on either side of the drop point (`between`). Each answer lies strictly between its neighbours and inside
/// [0, 1], so the rooms beside it keep their orders. When no such number exists (another client wrote 1 or more,
/// two neighbours share an order, or the gap is narrower than a `Double` can split) the answer is `renumber`, and
/// W14.4's `spread` gives the ordered pins fresh orders instead.
///
/// The neighbours are orders as received, so they may lie outside [0, 1] (Fabric shows what other clients wrote);
/// only what Fabric writes is held to the range.
///
/// ```swift
/// if case .order(let order) = PinOrder.appending(after: orderedPins) { try await actions.pin(room, order: order) }
/// ```
nonisolated package enum PinOrder {
    /// The order after every pin of `orders`: 0.5 when there is none, otherwise midway between the highest and 1.
    package static func appending(after orders: [Double]) -> PinPlacement {
        guard orders.allSatisfy(\.isFinite) else {
            return .renumber
        }
        return between(orders.max(), nil)
    }

    /// The order between the tile `before` the drop point and the tile `after` it; no tile before stands for the
    /// grid's start (0), none after for its end (1).
    package static func between(_ before: Double?, _ after: Double?) -> PinPlacement {
        let low = before ?? 0
        let high = after ?? 1
        guard low.isFinite, high.isFinite, low < high else {
            return .renumber
        }
        let middle = low + (high - low) / 2
        guard middle > low, middle < high, middle >= 0, middle <= 1 else {
            return .renumber
        }
        do {
            return .order(try TagOrder(try JSONNumber("\(middle)")))
        } catch {
            return .renumber
        }
    }
}

/// What a pin's place comes to.
nonisolated package enum PinPlacement: Sendable, Equatable {
    /// Write the pin with this order.
    case order(TagOrder)
    /// No number fits between the neighbours inside [0, 1]: the ordered pins need new orders.
    case renumber
}
