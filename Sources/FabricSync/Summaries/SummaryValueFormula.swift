internal import FabricCore
internal import FabricStore

/// Assembles a room's summary row from its description, latest item and activity key, and the degraded row of
/// a room whose inputs are damaged (DC 10.1, C88).
enum SummaryValueFormula {
    /// The row of `room`.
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

/// The audit digest of one room's summary outputs: its row and its member names (BB-A9).
enum SummaryDigest {
    /// The digest of `value` (nil for no row) and `names`.
    static func of(_ value: SummaryRowValue?, names: [UserNid: String]) -> ProjectionDigest {
        var digester = ProjectionDigester()
        if let value {
            digester.add(1)
            digester.add(value.room.value)
            digester.add(value.name.encoded.bytes)
            digester.add(value.avatar?.rawValue ?? "")
            digester.add(value.kind.rawValue)
            digester.add(value.directness.rawValue)
            digester.add(value.encryption.rawValue)
            add(value.latest, to: &digester)
            add(value.preview, to: &digester)
            digester.add(value.activity.commit)
            digester.add(value.activity.timestamp)
            digester.add(value.sendQueue.rawValue)
            digester.add(value.tags.encoded)
            add(value.predecessor, to: &digester)
            add(value.successor, to: &digester)
            digester.add(value.health.rawValue)
        } else {
            digester.add(0)
        }
        for (user, name) in names.sorted(by: { $0.key < $1.key }) {
            digester.add(user.value)
            digester.add(name)
        }
        return digester.finish()
    }

    /// Adds the latest item.
    private static func add(_ latest: LatestItem, to digester: inout ProjectionDigester) {
        digester.add(latest.kind.rawValue)
        switch latest {
        case .none: break
        case .event(let event): digester.add(event.value)
        case .outgoing(let transaction): digester.add(transaction.rawValue)
        }
    }

    /// Adds the preview with its plaintext.
    private static func add(_ preview: SummaryPreview, to digester: inout ProjectionDigester) {
        digester.add(preview.state.rawValue)
        if case .text(let text) = preview {
            digester.add(PreviewSealing.plaintext(text))
        }
    }

    /// Adds a room link; a link a snapshot has not interned digests differently from any stored integer.
    private static func add(_ reference: RoomReference?, to digester: inout ProjectionDigester) {
        switch reference {
        case .none: digester.add(0)
        case .interned(let nid)?:
            digester.add(1)
            digester.add(nid.value)
        case .notInterned(let room)?:
            digester.add(2)
            digester.add(room.rawValue)
        }
    }
}
