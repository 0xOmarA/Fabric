package import FabricCore

/// Which derived values an input change can invalidate. Closed set; additions via backbone 10.5.
package enum InputKind: Sendable, Hashable, CaseIterable {
    /// Room current-state map (DC).
    case roomState
    /// Own and others' membership, member-list completeness (DC).
    case membership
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
    /// Room-list order (derived, DC).
    case roomListOrder
    /// Space graph (derived, DC).
    case spaceGraph
    /// Search coverage marks (derived, DC).
    case searchCoverage
    /// Store health records (storage, room health, quarantine).
    case health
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

/// Which scopes a projection run covers (DC 4.1: per-room runs inside a room's savepoint, the rest after).
package enum ScopeFilter: Sendable, Hashable {
    /// Every scope.
    case everything
    /// Scopes inside one room.
    case room(RoomId)
    /// Account and user scopes only.
    case outsideRooms

    /// Whether `scope` passes the filter.
    package func admits(_ scope: DirtyScope) -> Bool {
        switch (self, scope.room) {
        case (.everything, _): true
        case (.room(let wanted), .inside(let room)): wanted == room
        case (.room, .outsideRooms): false
        case (.outsideRooms, .outsideRooms): true
        case (.outsideRooms, .inside): false
        }
    }
}

/// Inputs changed inside one transaction; also the published change set.
package struct DirtySet: Sendable, Equatable {
    /// Marks per kind.
    package private(set) var marks: [InputKind: Set<DirtyScope>]

    /// An empty set.
    package init() {
        marks = [:]
    }

    /// A set with the given marks; kinds with no scopes are dropped.
    package init(_ marks: [InputKind: Set<DirtyScope>]) {
        self.marks = marks.filter { !$0.value.isEmpty }
    }

    /// Every input kind at account scope: the coarse record of a commit made by another process (backbone 2.5).
    package static let everything = DirtySet(
        Dictionary(uniqueKeysWithValues: InputKind.allCases.map { ($0, Set([DirtyScope.account])) }))

    /// Records a change.
    package mutating func mark(_ kind: InputKind, _ scope: DirtyScope) {
        marks[kind, default: []].insert(scope)
    }

    /// Records every change of another set.
    package mutating func formUnion(_ other: DirtySet) {
        marks.merge(other.marks) { $0.union($1) }
    }

    /// Scopes changed for one kind.
    package func scopes(of kind: InputKind) -> Set<DirtyScope> {
        marks[kind] ?? []
    }

    /// Whether nothing is marked.
    package var isEmpty: Bool { marks.isEmpty }

    /// The kinds with at least one mark.
    package var kinds: Set<InputKind> { Set(marks.keys) }

    /// The marks of the given kinds whose scopes pass `filter`.
    package func restricted(to kinds: Set<InputKind>, _ filter: ScopeFilter) -> DirtySet {
        DirtySet(
            marks.filter { kinds.contains($0.key) }.mapValues { scopes in scopes.filter(filter.admits) })
    }

    /// The marks of this set that `other` does not hold.
    package func subtracting(_ other: DirtySet) -> DirtySet {
        DirtySet(
            marks.reduce(into: [InputKind: Set<DirtyScope>]()) { result, entry in
                result[entry.key] = entry.value.subtracting(other.scopes(of: entry.key))
            })
    }
}
