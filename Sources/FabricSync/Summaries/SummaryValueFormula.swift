internal import FabricCore
internal import FabricStore

/// Assembles a room's summary row from its description, latest item and activity key, and the degraded row of
/// a room whose inputs are damaged (DC 10.1, C88).
enum SummaryValueFormula {
    static func value<Store: SummaryReading & ~Copyable>(
        _ room: SummaryRoom, names: MemberNameSource, latest: LatestResolution, activity: ActivityKey, in store: borrowing Store
    ) throws(StoreFailure) -> SummaryRowValue {
        let description = try RoomDescription.read(room: room, names: names, in: store)
        return SummaryRowValue(
            room: room.nid, name: description.name, avatar: description.avatar, kind: description.kind,
            directness: description.directness, encryption: description.encryption, latest: latest.item, preview: latest.preview,
            activity: activity, sendQueue: description.sendQueue, tags: description.tags, predecessor: description.predecessor,
            successor: description.successor, health: description.health)
    }

    /// The fallback row of a room whose summary could not be computed: named by its ID, no preview, marked
    /// degraded, keeping the previous activity key and tags so the room stays where the user expects it.
    static func degraded(_ room: SummaryRoom, keeping old: SummaryRowValue?) -> SummaryRowValue {
        SummaryRowValue(
            room: room.nid, name: .roomId(room.id), avatar: nil, kind: old?.kind ?? .room, directness: old?.directness ?? .notDirect,
            encryption: old?.encryption ?? .unknown, latest: .none, preview: .none, activity: old?.activity ?? .neverBumped,
            sendQueue: old?.sendQueue ?? .empty, tags: old?.tags ?? .untagged, predecessor: nil, successor: nil, health: .degraded)
    }
}

/// The write of a summary row (only the summary projection and its scan job run it, backbone 2.3).
enum RoomSummaryWrite {
    /// Writes `value`, sealing its preview as the room's encryption requires, and marks `summary`.
    static func put(_ value: SummaryRowValue, scopes: Set<DirtyScope>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let preview = try PreviewSealing.stored(value.preview, room: value.room, sealing: PreviewProtection(value.encryption), in: txn)
        let (latestEvent, latestTransaction): (EventNid?, String?) =
            switch value.latest {
            case .none: (nil, nil)
            case .event(let event): (event, nil)
            case .outgoing(let transaction): (nil, transaction.rawValue)
            }
        try txn.execute(
            RoomSummarySQL.upsert,
            Parameters(
                value.room, value.name.encoded.bytes, value.name.source, value.avatar?.rawValue, value.kind, value.directness,
                value.encryption, value.latest.kind, latestEvent, latestTransaction, preview, value.preview.state,
                value.activity.commit, value.activity.timestamp, value.sendQueue, value.tags.encoded, try written(value.predecessor),
                try written(value.successor), value.health),
            effect: .changes([.summary: scopes]))
    }

    /// The integer a written row stores; a write path always interns the rooms it names.
    private static func written(_ reference: RoomReference?) throws(StoreFailure) -> RoomNid? {
        switch reference {
        case .interned(let nid)?: return nid
        case .none: return nil
        case .notInterned?:
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "summary: a written room link is not interned"))
        }
    }
}
