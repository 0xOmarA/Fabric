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
    /// What Fabric knows about the account's homeserver (`ServerFacts`, ES 1.2.5): read by the window's media
    /// repository for the endpoint generation (C92); no projection declares it.
    case serverFacts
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
///
/// The marks are held twice: per kind, which is what consumers read (`marks`, `scopes(of:)`), and per room, so a
/// room's projection run (`ProjectionBacklog`) reads only that room's marks. Without the room index a segment of n
/// rooms would walk every mark of the transaction once per room, quadratic in the segment (DC 4.1, Law 11: the work
/// of a room's run is bounded by its own change). Every mutation keeps both in step, and neither ever holds an empty
/// set or an empty partition, so equality compares the per-kind marks alone.
///
/// Each value also counts its `visits`: the entries the operations that built or changed it handled one at a time.
/// A write transaction adds the visits of the sets its bookkeeping builds (`WriteTransaction.bookkeepingVisits`), so
/// tests can show that a room's run costs its own change without a clock (docs/TESTING.md rule 4); the count decides
/// nothing and takes no part in equality.
package struct DirtySet: Sendable {
    /// Marks per kind.
    package private(set) var marks: [InputKind: Set<DirtyScope>]
    /// The same marks per room the scope lies in, then per kind.
    private var partitions: [ScopeRoom: [InputKind: Set<DirtyScope>]]
    /// The entries handled one at a time while building and changing this value: a mark inserted or removed, a mark
    /// merged or compared, a kind or partition entry walked where whole scope sets are shared. A work count only.
    private(set) var visits: Int64 = 0

    /// An empty set.
    package init() {
        marks = [:]
        partitions = [:]
    }

    /// A set with the given marks; kinds with no scopes are dropped.
    package init(_ marks: [InputKind: Set<DirtyScope>]) {
        self.init()
        for (kind, scopes) in marks {
            for scope in scopes {
                insert(DirtyMark(kind: kind, scope: scope))
            }
        }
    }

    /// A set from both indexes, which the caller has built to hold the same marks with no empty set or partition,
    /// handling `visits` entries to build them.
    private init(
        marks: [InputKind: Set<DirtyScope>], partitions: [ScopeRoom: [InputKind: Set<DirtyScope>]], visits: Int64
    ) {
        self.marks = marks
        self.partitions = partitions
        self.visits = visits
    }

    /// Every input kind at account scope: the coarse record of a commit made by another process (backbone 2.5).
    package static let everything = DirtySet(
        Dictionary(uniqueKeysWithValues: InputKind.allCases.map { ($0, Set([DirtyScope.account])) }))

    /// Records a change.
    package mutating func mark(_ kind: InputKind, _ scope: DirtyScope) {
        insert(DirtyMark(kind: kind, scope: scope))
    }

    /// Records every change of another set; costs the marks of `other`, never a copy of this set.
    package mutating func formUnion(_ other: DirtySet) {
        for (room, kinds) in other.partitions {
            for (kind, scopes) in kinds {
                partitions[room, default: [:]][kind, default: []].formUnion(scopes)
                marks[kind, default: []].formUnion(scopes)
                visits &+= Int64(scopes.count)
            }
        }
    }

    /// Scopes changed for one kind.
    package func scopes(of kind: InputKind) -> Set<DirtyScope> {
        marks[kind] ?? []
    }

    /// Whether nothing is marked.
    package var isEmpty: Bool { marks.isEmpty }

    /// The kinds with at least one mark.
    package var kinds: Set<InputKind> { Set(marks.keys) }

    /// The marks of the given kinds whose scopes pass `filter`. The result shares its scope sets with this set, so
    /// the cost is one step per kind and partition, never per mark; a room or outside-rooms filter reads only its
    /// own partition.
    package func restricted(to kinds: Set<InputKind>, _ filter: ScopeFilter) -> DirtySet {
        switch filter {
        case .everything:
            DirtySet(
                marks: marks.filter { kinds.contains($0.key) },
                partitions: partitions.compactMapValues { partition in
                    let kept = partition.filter { kinds.contains($0.key) }
                    return kept.isEmpty ? nil : kept
                },
                visits: Int64(marks.count) &+ partitions.values.reduce(0) { $0 &+ Int64($1.count) })
        case .room(let room): partition(.inside(room), restrictedTo: kinds)
        case .outsideRooms: partition(.outsideRooms, restrictedTo: kinds)
        }
    }

    /// The marks of this set that `other` does not hold. A kind of a partition that `other` does not touch is taken
    /// whole; otherwise each mark costs one lookup in `other`'s set for that partition and kind, whatever the size of
    /// `other`.
    package func subtracting(_ other: DirtySet) -> DirtySet {
        var result = DirtySet()
        for (room, kinds) in partitions {
            let held = other.partitions[room] ?? [:]
            for (kind, scopes) in kinds {
                let remaining = held[kind].map { heldScopes in scopes.filter { !heldScopes.contains($0) } } ?? scopes
                result.visits &+= held[kind] == nil ? 1 : Int64(scopes.count)
                guard !remaining.isEmpty else {
                    continue
                }
                result.partitions[room, default: [:]][kind] = remaining
                if result.marks[kind] == nil {
                    result.marks[kind] = remaining
                } else {
                    result.marks[kind]?.formUnion(remaining)
                    result.visits &+= Int64(remaining.count)
                }
            }
        }
        return result
    }

    /// Adds one mark to both indexes and reports whether it is new, so a savepoint journals only the marks it
    /// must take back on rollback (a mark held before the savepoint stays).
    @discardableResult
    mutating func insert(_ mark: DirtyMark) -> MarkInsertion {
        visits &+= 1
        guard marks[mark.kind, default: []].insert(mark.scope).inserted else {
            return .alreadyPresent
        }
        partitions[mark.scope.room, default: [:]][mark.kind, default: []].insert(mark.scope)
        return .inserted
    }

    /// Takes one mark out of both indexes, dropping a kind or a partition it leaves empty.
    mutating func remove(_ mark: DirtyMark) {
        visits &+= 1
        guard marks[mark.kind]?.remove(mark.scope) != nil else {
            return
        }
        if marks[mark.kind]?.isEmpty == true {
            marks[mark.kind] = nil
        }
        let room = mark.scope.room
        partitions[room]?[mark.kind]?.remove(mark.scope)
        if partitions[room]?[mark.kind]?.isEmpty == true {
            partitions[room]?[mark.kind] = nil
        }
        if partitions[room]?.isEmpty == true {
            partitions[room] = nil
        }
    }
}

extension DirtySet {
    /// A set of the marks of one partition, sharing the given scope sets; kinds with no scopes are dropped. The caller
    /// guarantees every scope lies in `room`.
    init(partition room: ScopeRoom, _ kinds: [InputKind: Set<DirtyScope>]) {
        let kept = kinds.filter { !$0.value.isEmpty }
        self.init(marks: kept, partitions: kept.isEmpty ? [:] : [room: kept], visits: Int64(kinds.count))
    }

    /// The number of marks: one step per kind, since every mark lies in exactly one kind's scope set.
    var count: Int {
        marks.values.reduce(0) { $0 + $1.count }
    }

    /// The partitions holding at least one mark.
    var rooms: Dictionary<ScopeRoom, [InputKind: Set<DirtyScope>]>.Keys { partitions.keys }

    /// The marks of one partition, sharing its scope sets.
    func marks(in room: ScopeRoom) -> [InputKind: Set<DirtyScope>] {
        partitions[room] ?? [:]
    }

    /// The marks of one partition whose kinds are in `kinds`, sharing its scope sets: one step per kind of the
    /// partition, whatever the size of the rest of the set.
    func marks(in room: ScopeRoom, of kinds: Set<InputKind>) -> [InputKind: Set<DirtyScope>] {
        marks(in: room).filter { kinds.contains($0.key) }
    }

    /// The marks of one partition whose kinds are in `kinds`, sharing its scope sets.
    private func partition(_ room: ScopeRoom, restrictedTo kinds: Set<InputKind>) -> DirtySet {
        DirtySet(partition: room, marks(in: room, of: kinds))
    }
}

extension DirtySet: Equatable {
    /// Equal when the per-kind marks are; the room index is derived from them.
    package static func == (lhs: DirtySet, rhs: DirtySet) -> Bool {
        lhs.marks == rhs.marks
    }
}

/// One input kind changed at one scope: the unit a savepoint journals and takes back.
struct DirtyMark: Hashable {
    /// The input kind.
    let kind: InputKind
    /// The scope it changed at.
    let scope: DirtyScope
}

/// Whether `DirtySet.insert` added a mark.
enum MarkInsertion {
    /// The mark was not held before.
    case inserted
    /// The set already held the mark.
    case alreadyPresent
}
