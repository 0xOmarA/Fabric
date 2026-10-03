package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// One `room_summary` row as the summary projection computes and compares it (DC 3.5, 10.1).
///
/// The incremental `apply`, the `rebuild` and the audit's `digest` all produce this value, and a row is
/// written only when the computed value differs from the stored one, so a `summary` mark always names a real
/// change. The preview holds plaintext; sealing happens only when the row is written.
struct SummaryRowValue: Sendable, Equatable {
    /// The room.
    let room: RoomNid
    /// The display name (DC 10.2).
    let name: ResolvedRoomName
    /// The room's avatar, or the only hero's.
    let avatar: MxcUri?
    /// Room, space, or another type.
    let kind: RoomKind
    /// Whether the room is a direct chat (DC 9.5).
    let directness: Directness
    /// The encryption state as the list shows it (DC 9.4).
    let encryption: EncryptionDisplay
    /// The latest item (DC 10.3).
    let latest: LatestItem
    /// What the preview shows.
    let preview: SummaryPreview
    /// The activity key (DC 10.4).
    let activity: ActivityKey
    /// The room's outgoing state (DC 12.3).
    let sendQueue: SendQueueState
    /// The room's tags from `m.tag`.
    let tags: RoomTags
    /// The room `m.room.create` names as its predecessor.
    let predecessor: RoomReference?
    /// The replacement room of a valid `m.room.tombstone`.
    let successor: RoomReference?
    /// Whether the room is degraded.
    let health: SummaryHealth
}

/// A room's latest item (`latest_kind` with its column, DC 10.3).
enum LatestItem: Sendable, Hashable {
    /// Nothing to show (or a `latestEventScan` mark is still looking).
    case none
    /// A placed event of the main sequence.
    case event(EventNid)
    /// An outgoing item, newer than every placed event.
    case outgoing(TransactionId)

    /// The stored kind.
    var kind: LatestKind {
        switch self {
        case .none: .none
        case .event: .event
        case .outgoing: .outgoing
        }
    }
}

/// The activity key `(bump_commit, bump_ts)` of DC 10.4: commit order first, the clamped server timestamp only
/// as a tie-break inside one commit.
package struct ActivityKey: Sendable, Hashable, Comparable {
    /// The commit that last bumped the room; 0 for a room never bumped.
    package let commit: Int64
    /// The bumping event's `origin_server_ts`, clamped to `[0, timestampLimit]`.
    package let timestamp: Int64

    /// The largest timestamp kept: 2^46 - 1 ms (year 4199), the bound search document keys use (DC 14.3).
    package static let timestampLimit: Int64 = (1 << 46) - 1

    /// The key of a room never bumped.
    package static let neverBumped = ActivityKey(commit: 0, timestamp: 0)

    /// A key; values outside the stored ranges are clamped, so every key has a sort-key encoding.
    package init(commit: Int64, timestamp: Int64) {
        self.commit = max(0, commit)
        self.timestamp = min(max(0, timestamp), Self.timestampLimit)
    }

    /// Orders by commit, then timestamp.
    package static func < (lhs: ActivityKey, rhs: ActivityKey) -> Bool {
        (lhs.commit, lhs.timestamp) < (rhs.commit, rhs.timestamp)
    }
}

/// A room's tags from its `m.tag` account data, in the order the event lists them (`room_summary.tags`).
///
/// Stored as a JSON array of `{"name": ..., "order": ...}` objects; the room-list projection reads the
/// section from it (DC 10.5).
package struct RoomTags: Sendable, Hashable {
    /// The tags.
    package let entries: [RoomTagEntry]

    /// No tags.
    package static let untagged = RoomTags(entries: [])

    /// Tags from their entries.
    package init(entries: [RoomTagEntry]) {
        self.entries = entries
    }

    /// The tags of an `m.tag` content.
    init(_ content: TagContent) {
        entries = (content.tags ?? []).map { RoomTagEntry(name: $0.name, order: $0.order?.text) }
    }

    /// Reads stored bytes; nil when they are not an encoding this build writes.
    init?(encoded bytes: [UInt8]) {
        guard let elements = try? JSONDocument.parse(bytes).root.elements() else {
            return nil
        }
        let entries = elements.compactMap { element -> RoomTagEntry? in
            guard let name = try? element.member("name").string() else {
                return nil
            }
            return RoomTagEntry(name: TagName(wireValue: name), order: (try? element.member("order").number())?.text)
        }
        guard entries.count == elements.count else {
            return nil
        }
        self.entries = entries
    }

    /// The stored bytes.
    var encoded: [UInt8] {
        JSONValue.array(
            entries.map { entry in
                var members = [JSONObject.Member(key: "name", value: .string(entry.name.wireValue))]
                if let order = entry.order, let number = try? JSONNumber(order) {
                    members.append(JSONObject.Member(key: "order", value: .number(number)))
                }
                return .object(JSONObject(members: members))
            }
        ).encoded()
    }

    /// Whether the room carries `name`.
    package func contains(_ name: TagName) -> Bool {
        entries.contains { $0.name == name }
    }
}

/// One tag of a room.
package struct RoomTagEntry: Sendable, Hashable {
    /// The tag.
    package let name: TagName
    /// Its `order` number as written, when given.
    package let order: String?

    /// An entry from its parts.
    package init(name: TagName, order: String?) {
        self.name = name
        self.order = order
    }
}
