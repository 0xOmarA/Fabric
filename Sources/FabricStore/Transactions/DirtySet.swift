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
/// A write transaction's set carries the transaction's `BookkeepingTally`, and so does every set built from it
/// (restricted, subtracted, merged or partitioned): each operation adds the entries it handles one at a time to that
/// one tally, whatever value it returns, so tests can show that a room's run costs its own change without a clock
/// (`WriteTransaction.bookkeepingVisits`, docs/TESTING.md rule 4). The count decides nothing and takes no part in
/// equality; a set built outside a transaction, and the change set a commit publishes, count nothing.
package struct DirtySet: Sendable {
    /// Marks per kind.
    private var byKind: [InputKind: Set<DirtyScope>]
    /// The same marks per room the scope lies in, then per kind.
    private var partitions: [ScopeRoom: [InputKind: Set<DirtyScope>]]
    /// Where the operations on this set count the entries they handle: the tally of the transaction whose marks it
    /// holds or was built from, or nowhere.
    private(set) var counting: VisitCounting

    /// An empty set that counts nothing.
    package init() {
        self.init(counting: .uncounted)
    }

    /// An empty set whose operations count into `counting`: a write transaction's, with its tally.
    init(counting: VisitCounting) {
        byKind = [:]
        partitions = [:]
        self.counting = counting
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
    /// counting into `counting`.
    private init(
        marks: [InputKind: Set<DirtyScope>], partitions: [ScopeRoom: [InputKind: Set<DirtyScope>]], counting: VisitCounting
    ) {
        byKind = marks
        self.partitions = partitions
        self.counting = counting
    }

    /// Every input kind at account scope: the coarse record of a commit made by another process (backbone 2.5).
    package static let everything = DirtySet(
        Dictionary(uniqueKeysWithValues: InputKind.allCases.map { ($0, Set([DirtyScope.account])) }))

    /// Marks per kind. Handing them out counts one visit per mark, since a caller that reads them walks them.
    package var marks: [InputKind: Set<DirtyScope>] {
        counting.add(count)
        return byKind
    }

    /// The same marks counting nothing: the change set a commit publishes, which outlives the transaction and its
    /// tally, so a consumer's work on it never adds to a finished transaction's count.
    var published: DirtySet {
        DirtySet(marks: byKind, partitions: partitions, counting: .uncounted)
    }

    /// Records a change.
    package mutating func mark(_ kind: InputKind, _ scope: DirtyScope) {
        insert(DirtyMark(kind: kind, scope: scope))
    }

    /// Records every change of another set; costs the marks of `other`, never a copy of this set. A set that counted
    /// nothing counts from now on into `other`'s tally, since it now holds marks built from them.
    package mutating func formUnion(_ other: DirtySet) {
        counting = counting.joined(other.counting)
        var handled = 0
        for (room, kinds) in other.partitions {
            for (kind, scopes) in kinds {
                partitions[room, default: [:]][kind, default: []].formUnion(scopes)
                byKind[kind, default: []].formUnion(scopes)
                handled &+= scopes.count
            }
        }
        counting.add(handled)
    }

    /// Scopes changed for one kind. Handing them out counts one visit per scope, since a caller that reads them
    /// walks them.
    package func scopes(of kind: InputKind) -> Set<DirtyScope> {
        let scopes = byKind[kind] ?? []
        counting.add(scopes.count)
        return scopes
    }

    /// Whether nothing is marked.
    package var isEmpty: Bool { byKind.isEmpty }

    /// The kinds with at least one mark: one visit per kind.
    package var kinds: Set<InputKind> {
        counting.add(byKind.count)
        return Set(byKind.keys)
    }

    /// The marks of the given kinds whose scopes pass `filter`. The result shares its scope sets with this set and
    /// counts into the same tally, so the cost is one visit per kind and partition, never per mark; a room or
    /// outside-rooms filter reads only its own partition.
    package func restricted(to kinds: Set<InputKind>, _ filter: ScopeFilter) -> DirtySet {
        switch filter {
        case .everything:
            counting.add(partitions.values.reduce(byKind.count) { $0 &+ $1.count })
            return DirtySet(
                marks: byKind.filter { kinds.contains($0.key) },
                partitions: partitions.compactMapValues { partition in
                    let kept = partition.filter { kinds.contains($0.key) }
                    return kept.isEmpty ? nil : kept
                },
                counting: counting)
        case .room(let room): return partition(.inside(room), restrictedTo: kinds)
        case .outsideRooms: return partition(.outsideRooms, restrictedTo: kinds)
        }
    }

    /// The marks of this set that `other` does not hold. A kind of a partition that `other` does not touch is taken
    /// whole; otherwise each mark costs one lookup in `other`'s set for that partition and kind, whatever the size of
    /// `other`. The walk over this set's partitions counts into its tally (`other`'s when this one counts nothing),
    /// which the result carries.
    package func subtracting(_ other: DirtySet) -> DirtySet {
        var result = DirtySet(counting: counting.joined(other.counting))
        var handled = 0
        for (room, kinds) in partitions {
            let held = other.partitions[room] ?? [:]
            for (kind, scopes) in kinds {
                let remaining = held[kind].map { heldScopes in scopes.filter { !heldScopes.contains($0) } } ?? scopes
                handled &+= held[kind] == nil ? 1 : scopes.count
                guard !remaining.isEmpty else {
                    continue
                }
                result.partitions[room, default: [:]][kind] = remaining
                if result.byKind[kind] == nil {
                    result.byKind[kind] = remaining
                } else {
                    result.byKind[kind]?.formUnion(remaining)
                    handled &+= remaining.count
                }
            }
        }
        result.counting.add(handled)
        return result
    }

    /// Adds one mark to both indexes and reports whether it is new, so a savepoint journals only the marks it
    /// must take back on rollback (a mark held before the savepoint stays).
    @discardableResult
    mutating func insert(_ mark: DirtyMark) -> MarkInsertion {
        counting.add(1)
        guard byKind[mark.kind, default: []].insert(mark.scope).inserted else {
            return .alreadyPresent
        }
        partitions[mark.scope.room, default: [:]][mark.kind, default: []].insert(mark.scope)
        return .inserted
    }

    /// Takes one mark out of both indexes, dropping a kind or a partition it leaves empty.
    mutating func remove(_ mark: DirtyMark) {
        counting.add(1)
        guard byKind[mark.kind]?.remove(mark.scope) != nil else {
            return
        }
        if byKind[mark.kind]?.isEmpty == true {
            byKind[mark.kind] = nil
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
    /// A set of the marks of one partition, sharing the given scope sets and counting into `counting`; kinds with no
    /// scopes are dropped, one visit per kind. The caller guarantees every scope lies in `room`.
    init(partition room: ScopeRoom, _ kinds: [InputKind: Set<DirtyScope>], counting: VisitCounting) {
        let kept = kinds.filter { !$0.value.isEmpty }
        counting.add(kinds.count)
        self.init(marks: kept, partitions: kept.isEmpty ? [:] : [room: kept], counting: counting)
    }

    /// The number of marks: one step per kind, since every mark lies in exactly one kind's scope set. Counts nothing.
    var count: Int {
        byKind.values.reduce(0) { $0 &+ $1.count }
    }

    /// The partitions holding at least one mark: one visit per partition, since a caller that reads them walks them.
    var rooms: Dictionary<ScopeRoom, [InputKind: Set<DirtyScope>]>.Keys {
        counting.add(partitions.count)
        return partitions.keys
    }

    /// The marks of one partition, sharing its scope sets: one visit per kind of the partition.
    func marks(in room: ScopeRoom) -> [InputKind: Set<DirtyScope>] {
        let partition = partitions[room] ?? [:]
        counting.add(partition.count)
        return partition
    }

    /// The marks of one partition whose kinds are in `kinds`, sharing its scope sets: one visit per kind of the
    /// partition, whatever the size of the rest of the set.
    func marks(in room: ScopeRoom, of kinds: Set<InputKind>) -> [InputKind: Set<DirtyScope>] {
        let partition = partitions[room] ?? [:]
        counting.add(partition.count)
        return partition.filter { kinds.contains($0.key) }
    }

    /// The marks of one partition whose kinds are in `kinds`, sharing its scope sets and this set's tally.
    private func partition(_ room: ScopeRoom, restrictedTo kinds: Set<InputKind>) -> DirtySet {
        DirtySet(partition: room, marks(in: room, of: kinds), counting: counting)
    }
}

extension DirtySet: Equatable {
    /// Equal when the per-kind marks are; the room index is derived from them, and the tally is a work count only.
    package static func == (lhs: DirtySet, rhs: DirtySet) -> Bool {
        lhs.byKind == rhs.byKind
    }
}

/// One input kind changed at one scope: the unit a savepoint journals and takes back.
struct DirtyMark: Hashable {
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
