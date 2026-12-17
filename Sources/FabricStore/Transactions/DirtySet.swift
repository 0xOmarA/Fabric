package import FabricCore

/// Which derived values an input change can invalidate. Closed set; additions via backbone 10.5.
package enum InputKind: Sendable, Hashable, CaseIterable {
    /// Room current-state map (DC).
    case roomState
    /// Own and others' membership, member-list completeness (DC).
    case membership
    /// Server notification and highlight floors for a room with unknown read position.
    case unreadHints
    /// Timeline order, chunks and gaps (DC).
    case timeline
    /// The user's own read receipts and read markers (DC). Input of counts and the ledger.
    case receipts
    /// Other users' receipts (DC). Read only by presentation; no projection declares it, so a
    /// busy room's receipt traffic never recomputes counts (attack R1-P5).
    case othersReceipts
    /// Redactions applied (DC).
    case redactions
    /// Relation index rows and effective content (derived, DC).
    case relations
    /// Global and room account data other than push rules (DC).
    case accountData
    /// Push rules (DC).
    case pushRules
    /// Outgoing items: commands imported, intent state of room sends (DC, Work).
    case outgoing
    /// Decryption results and the undecryptable index (EI).
    case decryption
    /// Device lists, cross-signing, trust and verification state (EI).
    case trust
    /// Secret storage and backup configuration (EI).
    case keyBackup
    /// Room summaries: name, avatar, preview, activity key (derived, DC).
    case summary
    /// Unread and highlight counts (derived, DC).
    case unreadCounts
    /// Call state (derived, ES).
    case callState
    /// Notification ledger operations (derived, PN).
    case notificationLedger
    /// Account-scoped Activity occurrences and their local dispositions.
    case activityInbox
    /// Room-list order (derived, DC).
    case roomListOrder
    /// Space graph (derived, DC).
    case spaceGraph
    /// Search coverage marks (derived, DC).
    case searchCoverage
    /// The local directory caught up with membership changes or was rebuilt in the background.
    case peopleDirectory
    /// Store health records (storage, room health, quarantine).
    case health
    /// What Fabric knows about the account's homeserver (`ServerFacts`, ES 1.2.5): read by the window's media
    /// repository for the endpoint generation (C92); no projection declares it.
    case serverFacts
    /// Agent access's arrival journal (derived, agent access 8.2): its projection's output, which no projection reads.
    case arrivalJournal
}

/// The smallest scope a change applies to.
package enum DirtyScope: Sendable, Hashable {
    /// Account-wide.
    case account
    /// One room.
    case room(RoomId)
    /// One event in a room.
    case event(RoomId, EventId)
    /// One thread.
    case thread(RoomId, root: EventId)
    /// One user (device lists, trust).
    case user(UserId)

    /// The room the scope lies in, for scopes inside one room.
    package var room: ScopeRoom {
        switch self {
        case .room(let room), .event(let room, _), .thread(let room, _): .inside(room)
        case .account, .user: .outsideRooms
        }
    }

    /// The persisted text of the scope (`quarantine.scope`, `intent_watch.scope`): `account`, `room:<id>`,
    /// `event:<room>|<event>`, `thread:<room>|<root>` or `user:<id>`. Matrix identifiers never contain `|`
    /// after their sigil-prefixed localpart and server, so the encoding is unambiguous.
    package var encoded: String {
        switch self {
        case .account: "account"
        case .room(let room): "room:\(room.rawValue)"
        case .event(let room, let event): "event:\(room.rawValue)|\(event.rawValue)"
        case .thread(let room, let root): "thread:\(room.rawValue)|\(root.rawValue)"
        case .user(let user): "user:\(user.rawValue)"
        }
    }
}

/// Whether a scope lies inside one room.
package enum ScopeRoom: Sendable, Hashable {
    /// The scope belongs to this room.
    case inside(RoomId)
    /// Account and user scopes.
    case outsideRooms
}

/// The transaction publishes one set per kind. Room filters ask whether a kind changed
/// in that room, never for a second copy of all its events.
package struct DirtySet: Sendable, Equatable {
    package private(set) var marks: [InputKind: Set<DirtyScope>] = [:]
    private var roomCounts: [InputKind: [RoomId: Int]] = [:]

    package init() {}

    package init(_ marks: [InputKind: Set<DirtyScope>]) {
        for (kind, scopes) in marks {
            for scope in scopes { mark(kind, scope) }
        }
    }

    package static let everything = DirtySet(
        Dictionary(uniqueKeysWithValues: InputKind.allCases.map { ($0, Set([DirtyScope.account])) }))

    package var isEmpty: Bool { marks.isEmpty }
    package var kinds: Set<InputKind> { Set(marks.keys) }

    package func scopes(of kind: InputKind) -> Set<DirtyScope> {
        marks[kind] ?? []
    }

    package func touches(_ kinds: Set<InputKind>, in room: RoomId) -> Bool {
        kinds.contains { roomCounts[$0]?[room] != nil }
    }

    package func restricted(to kinds: Set<InputKind>) -> DirtySet {
        var result = DirtySet()
        result.marks = marks.filter { kinds.contains($0.key) }
        result.roomCounts = roomCounts.filter { kinds.contains($0.key) }
        return result
    }

    package mutating func mark(_ kind: InputKind, _ scope: DirtyScope) {
        insert(DirtyMark(kind: kind, scope: scope))
    }

    package mutating func formUnion(_ other: DirtySet) {
        if isEmpty {
            self = other
            return
        }
        for (kind, scopes) in other.marks {
            for scope in scopes { mark(kind, scope) }
        }
    }

    @discardableResult
    mutating func insert(_ mark: DirtyMark) -> Bool {
        guard marks[mark.kind, default: []].insert(mark.scope).inserted else { return false }
        if case .inside(let room) = mark.scope.room {
            roomCounts[mark.kind, default: [:]][room, default: 0] += 1
        }
        return true
    }

    mutating func remove(_ mark: DirtyMark) {
        guard marks[mark.kind]?.remove(mark.scope) != nil else { return }
        if marks[mark.kind]?.isEmpty == true { marks[mark.kind] = nil }
        guard case .inside(let room) = mark.scope.room, let count = roomCounts[mark.kind]?[room] else { return }
        roomCounts[mark.kind]?[room] = count == 1 ? nil : count - 1
        if roomCounts[mark.kind]?.isEmpty == true { roomCounts[mark.kind] = nil }
    }
}

/// One input kind changed at one scope: the unit a savepoint journals and takes back.
struct DirtyMark: Hashable {
    let kind: InputKind
    /// The scope it changed at.
    let scope: DirtyScope
}
