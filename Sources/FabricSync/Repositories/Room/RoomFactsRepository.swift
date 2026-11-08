package import FabricCore
internal import FabricE2EE
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// The facts of one room an agent may read (agent access 6.0; DC 9.1, 9.7): its encryption, history visibility, the
/// user's own membership, its version, its members and what the user may do in it (`RoomCapabilities`), read through
/// `RoomFacts` as Room Settings and the composer read them, for the room the grant's resolver returned.
///
/// `RoomFacts` reads as the account's own user, which the store's binding row names (`IdentityBindingStore.user`).
///
/// ```swift
/// let facts = account.room(RoomFactsRepository.self, in: visible)
/// if case .allowed = try await facts.capabilities().sendState(EventType("m.room.name"), stateKey: "") { ... }
/// ```
package struct RoomFactsRepository: AgentRoomReadable {
    /// The room.
    package let room: VisibleRoom
    /// The account's readers.
    private let readers: ReaderPool

    /// The facts of `room` over `scope`'s readers.
    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.room = room
        readers = scope.readers
    }

    /// The room's encryption as its current state records it.
    package func encryption() async throws(StoreFailure) -> RoomEncryption {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.encryption(of: room, in: snapshot) }
    }

    /// The room's history visibility.
    package func historyVisibility() async throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.historyVisibility(of: room, in: snapshot) }
    }

    /// The user's own membership of the room.
    package func ownMembership() async throws(StoreFailure) -> Knowledge<OwnMembershipFact> {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.ownMembership(of: room, in: snapshot) }
    }

    /// The room's version.
    package func roomVersion() async throws(StoreFailure) -> Knowledge<RoomVersion> {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.roomVersion(of: room, in: snapshot) }
    }

    /// The room's members, with how complete the stored list is.
    package func members() async throws(StoreFailure) -> MemberSet {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.members(of: room, in: snapshot) }
    }

    /// How many members the room has joined (agent access 15.3): counted from the member list when the store holds all
    /// of it, else the server's `m.joined_member_count`, which a lazy-loading room's partial list undercounts, else the
    /// joined members the store holds.
    package func joinedMemberCount() async throws(StoreFailure) -> Int64 {
        try await read { facts, room, snapshot throws(StoreFailure) in
            let members = try facts.members(of: room, in: snapshot)
            let held = Int64(members.members.filter { $0.membership == .join }.count)
            guard case .partial = members.completeness, case .interned(let nid) = try snapshot.lookup(room),
                let hinted = try snapshot.query(UnreadServerHintQuery.ofRoom, nid).first?.joined
            else {
                return held
            }
            return hinted
        }
    }

    /// The room's counts as the room list shows them (DC 10.6, 11.3); `notCounted` for a room the user is not joined to
    /// or the store has not counted.
    package func unread() async throws(StoreFailure) -> RoomCountsReading {
        let room = room.id
        return try await readers.read { snapshot throws(StoreFailure) -> RoomCountsReading in
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                return .notCounted
            }
            return try UnreadRead.counts(of: room, account: user, in: snapshot)
        }.value
    }

    /// Which of `people` the room's member index shows joined or invited: one point read of each, so the cost follows
    /// `people` (the IDs a message writes), never the room's size.
    package func presentMembers(among people: Set<UserId>) async throws(StoreFailure) -> Set<UserId> {
        guard !people.isEmpty else {
            return []
        }
        return try await readers.read { [room] snapshot throws(StoreFailure) -> Set<UserId> in
            guard case .interned(let nid) = try snapshot.lookup(room.id) else {
                return []
            }
            var present: Set<UserId> = []
            for person in people {
                guard case .interned(let user) = try snapshot.lookup(person),
                    let membership = try snapshot.query(MemberRowQuery.byUser, Parameters(nid, user)).first?.membership,
                    membership == .join || membership == .invite
                else {
                    continue
                }
                present.insert(person)
            }
            return present
        }.value
    }

    /// What the user may do in the room (DC 9.7).
    package func capabilities() async throws(StoreFailure) -> RoomCapabilities {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.capabilities(of: room, in: snapshot) }
    }

    /// The content of the room's current state event of `type` at `stateKey` as the store holds it (agent access 7.9,
    /// CR-W12-112): `known` with the content, `confirmedAbsent` when the room's state coverage proves no such event, and
    /// `unknown` when the store has not loaded that type, so a tool that would set the state decides "already done" only
    /// from content it read, never from an absence it cannot vouch for.
    package func stateContent(of type: EventType, at stateKey: StateKey) async throws(StoreFailure) -> Knowledge<JSONValue> {
        try await readers.read { [room] snapshot throws(StoreFailure) in
            guard case .interned(let nid) = try snapshot.lookup(room.id) else {
                return .unknown(.notYetLoaded)
            }
            if let content = try RoomSettingsReading.stateContent(room: nid, type: type.rawValue, stateKey: stateKey.rawValue, in: snapshot) {
                guard let value = try? content.value() else {
                    throw .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON))
                }
                return .known(value)
            }
            switch try RoomSettingsReading.absence(of: type.rawValue, in: nid, in: snapshot) {
            case .confirmed: return .confirmedAbsent
            case .unknown(let reason): return .unknown(reason)
            }
        }.value
    }

    /// Runs `body` with the account's `RoomFacts` on one snapshot; a store bound to no user is a broken invariant.
    private func read<Value: Sendable>(
        _ body: @escaping @Sendable (RoomFacts, RoomId, borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Value {
        let room = room.id
        return try await readers.read { snapshot throws(StoreFailure) in
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row; room facts name no user"))
            }
            return try body(RoomFacts(account: user), room, snapshot)
        }.value
    }
}
