internal import FabricCore
internal import FabricStore

/// The ledger's view of a transaction's dirty set: which rooms to visit and, per room, which events were placed,
/// decrypted or redacted and which inputs changed.
struct LedgerMarks {
    /// Every room any input marked, in room-ID order.
    let rooms: [RoomId]
    /// Events marked `timeline` per room (placements and stored rows).
    let timelineEvents: [RoomId: Set<EventId>]
    /// Rooms with any `timeline` mark (structure: gaps, sequences).
    let timelineRooms: Set<RoomId>
    /// Events marked `decryption` per room.
    let decryptedEvents: [RoomId: Set<EventId>]
    /// Rooms whose state or membership changed (push context, sender labels).
    let contextRooms: Set<RoomId>
    /// Rooms whose health records changed (quarantine).
    let healthRooms: Set<RoomId>
    /// Whether the account-wide account data changed (the ignored-user list and the invite permission among it).
    let ignoredUsersChanged: Bool

    /// Reads `dirty`.
    init(_ dirty: DirtySet) {
        var rooms = Set<RoomId>()
        var events: [RoomId: Set<EventId>] = [:]
        var timelineRooms = Set<RoomId>()
        for scope in dirty.scopes(of: .timeline) {
            if case .event(let room, let event) = scope {
                events[room, default: []].insert(event)
            }
            if case .inside(let room) = scope.room {
                timelineRooms.insert(room)
            }
        }
        var decrypted: [RoomId: Set<EventId>] = [:]
        for case .event(let room, let event) in dirty.scopes(of: .decryption) {
            decrypted[room, default: []].insert(event)
        }
        let context = Self.rooms(dirty, [.roomState, .membership])
        let health = Self.rooms(dirty, [.health])
        for kind in NotificationLedger.inputs {
            rooms.formUnion(Self.rooms(dirty, [kind]))
        }
        self.rooms = rooms.sorted { $0.rawValue < $1.rawValue }
        timelineEvents = events
        self.timelineRooms = timelineRooms
        decryptedEvents = decrypted
        contextRooms = context
        healthRooms = health
        ignoredUsersChanged = dirty.scopes(of: .accountData).contains(.account)
    }

    /// The rooms the scopes of `kinds` lie in.
    private static func rooms(_ dirty: DirtySet, _ kinds: [InputKind]) -> Set<RoomId> {
        Set(
            kinds.flatMap { kind in
                dirty.scopes(of: kind).compactMap { scope -> RoomId? in
                    guard case .inside(let room) = scope.room else {
                        return nil
                    }
                    return room
                }
            })
    }
}
