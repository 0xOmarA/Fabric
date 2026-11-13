package import FabricCore
internal import FabricCrypto
internal import FabricJSON
package import FabricProtocol

/// The inline filters of the acknowledging stream and of bootstrap chunks (DC 6.2; spec `filter.yaml`).
///
/// Filters are sent inline in the `filter` query parameter, never uploaded: an uploaded filter is server-side
/// state a server can lose, and its loss would silently change delivery. No filter restricts timeline or state
/// event types of the acknowledging stream, so a filter change can never hide events from the shared position;
/// incremental requests never lazy-load members (backbone 2.6), so state deltas carry every membership change also
/// across limited timelines (attack R1-P10); only the skeleton and bootstrap chunks lazy-load. The skeleton alone
/// includes left rooms (`room.include_leave`), so a new store, or one after a continuity loss, learns the rooms the
/// user was removed or banned from, which the room list holds (DC 6.5, 10.5); the stream needs no such flag, since an
/// incremental response carries every leave of its window.
///
/// ```swift
/// let request = Sync(filter: SyncFilter.live(.agent).text, since: token, ...)
/// let digest = SyncFilter.live(.app).digest   // equal for both roles: only delivery-relevant fields count
/// ```
package enum SyncFilter: Sendable, Equatable {
    /// The acknowledging stream of one role.
    case live(SyncRole)
    /// The first request of a stream (DC 6.5, 6.8).
    case skeleton(SkeletonKind)
    /// A bootstrap chunk or a multi-room repair: complete state of the listed rooms.
    case snapshot([RoomId])
    /// A bootstrap chunk of more rooms than an address can name (`BootstrapChunk.namedRoomLimit`): the snapshot filter
    /// without a room list, so the server answers every joined room and the job applies only the chunk's.
    case everyRoomSnapshot

    /// The filter's JSON text, as the `filter` query parameter carries it.
    package var text: String {
        String(decoding: json.encoded(), as: UTF8.self)
    }

    /// The timeline limit the filter requests (a positive constant, so the check cannot fail in practice).
    package func timelineLimit() throws(TimelineLimitError) -> TimelineLimit {
        try TimelineLimit(limitCount)
    }

    /// The timeline limit as a count.
    private var limitCount: Int {
        switch self {
        case .live, .snapshot, .everyRoomSnapshot: SyncFilterLimits.liveCount
        case .skeleton: SyncFilterLimits.skeletonCount
        }
    }

    /// What the filter's state blocks are in a response without `since`.
    package var completeSelection: StateTypeSelection {
        switch self {
        case .live: StateTypeSelection(types: .all, members: .complete)
        case .skeleton: StateTypeSelection(types: .listed(SyncFilterLimits.skeletonTypes), members: .lazy)
        case .snapshot, .everyRoomSnapshot: StateTypeSelection(types: .all, members: .lazy)
        }
    }

    /// SHA-256 over the delivery-relevant fields (`rooms`, `not_rooms`, `types`, `not_types`, `senders`,
    /// `not_senders`, `contains_url`, `include_leave` of the timeline and state filters), stored in
    /// `sync_position.filter_digest`; a build whose live digest differs from the stored one resets continuity before
    /// its first request. `limit`, `lazy_load_members`, presence and ephemeral filters do not count, so the app's and
    /// the agent's live filters share one digest.
    package var digest: [UInt8] {
        let relevant: JSONValue = ["state": Self.relevant(of: json, at: "state"), "timeline": Self.relevant(of: json, at: "timeline")]
        return SHA256Digest.hash((try? CanonicalJSON.encode(relevant)) ?? relevant.encoded())
    }

    /// The filter object.
    private var json: JSONValue {
        switch self {
        case .live(let role):
            let presence: JSONValue = role == .agent ? ["types": []] : [:]
            let ephemeral: JSONValue = role == .agent ? ["not_types": ["m.typing"]] : [:]
            return [
                "room": [
                    "timeline": ["limit": .number(JSONNumber(limitCount))], "state": ["lazy_load_members": false],
                    "ephemeral": ephemeral, "account_data": [:],
                ],
                "presence": presence, "account_data": [:],
            ]
        case .skeleton(let kind):
            let receipts: JSONValue =
                switch kind {
                case .initialLogin: []
                case .afterContinuityLoss: ["m.receipt"]
                }
            return [
                "room": [
                    "include_leave": true, "timeline": ["limit": .number(JSONNumber(limitCount))],
                    "state": ["types": .array(SummaryStateTypes.types.map(JSONValue.string)), "lazy_load_members": true],
                    "ephemeral": ["types": receipts], "account_data": [:],
                ],
                "presence": ["types": []], "account_data": [:],
            ]
        case .snapshot(let rooms):
            return [
                "room": [
                    "rooms": .array(rooms.map { .string($0.rawValue) }), "timeline": ["limit": .number(JSONNumber(limitCount))],
                    "state": ["lazy_load_members": true], "ephemeral": ["types": ["m.receipt"]], "account_data": [:],
                ],
                "presence": ["types": []], "account_data": ["types": []],
            ]
        case .everyRoomSnapshot:
            return [
                "room": [
                    "timeline": ["limit": .number(JSONNumber(limitCount))], "state": ["lazy_load_members": true],
                    "ephemeral": ["types": ["m.receipt"]], "account_data": [:],
                ],
                "presence": ["types": []], "account_data": ["types": []],
            ]
        }
    }

    /// The delivery-relevant fields of the room filter's `key` (`state` or `timeline`).
    private static func relevant(of filter: JSONValue, at key: JSONKey) -> JSONValue {
        guard case .object(let root) = filter, case .object(let room)? = root["room"], case .object(let part)? = room[key] else {
            return [:]
        }
        let names: [JSONKey] = ["rooms", "not_rooms", "types", "not_types", "senders", "not_senders", "contains_url", "include_leave"]
        return .object(JSONObject(members: part.members.filter { names.contains($0.key) }))
    }
}

/// Which role's acknowledging stream: the agent's excludes presence and typing, which are ephemeral and never
/// needed later, and never makes the user look online (backbone 2.6).
package enum SyncRole: Sendable, Equatable {
    /// The app.
    case app
    /// The headless agent.
    case agent
}

/// The fixed limits of DC 6.2.
enum SyncFilterLimits {
    /// The live and snapshot timeline limit.
    static let liveCount = 20
    /// The skeleton timeline limit: one latest event per room.
    static let skeletonCount = 1

    /// The skeleton's state types, from the one list the coverage readers share.
    static var skeletonTypes: [EventType] {
        SummaryStateTypes.types.compactMap { try? EventType($0) }
    }
}
