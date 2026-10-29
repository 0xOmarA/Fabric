package import FabricCore
package import FabricRichText
package import FabricStore

/// The latest-event selection as one call (DC 20.5 `LatestEvent.select`), for consumers that need a room's
/// latest item from primary data rather than from its summary row: the projection audit's own checks and
/// diagnostics. It runs the same pointer formula the summary's rebuild runs, so it can never disagree with a
/// rebuilt row.
extension LatestEvent {
    /// The latest item of `room` and its preview, computed in `snapshot` for `ownUser`.
    package static func select(
        room: RoomId, ownUser: UserId, plaintext: any RelationPlaintextSource, words: ProjectionVocabulary,
        in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> LatestSelection {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return LatestSelection(latest: .none, preview: .none)
        }
        let pointer = LatestEventPointer(reading: LatestEventReading(ownUser: ownUser, plaintext: plaintext, words: words), limits: .standard)
        let resolution = try pointer.select(room: nid, in: snapshot)
        switch resolution.item {
        case .none:
            return LatestSelection(latest: .none, preview: resolution.preview)
        case .outgoing(let transaction):
            return LatestSelection(latest: .outgoing(transaction), preview: resolution.preview)
        case .event(let event):
            guard case .interned(let id) = try snapshot.identifier(of: event) else {
                throw .corruptRow(RowLocation(module: .sync, column: "event_ref.event_id", defect: .missingColumn))
            }
            return LatestSelection(latest: .event(id), preview: resolution.preview)
        }
    }
}

/// A room's latest item with its preview.
package struct LatestSelection: Sendable, Equatable {
    /// The latest item.
    package let latest: LatestItemRecord
    /// Its preview.
    package let preview: SummaryPreview
}
