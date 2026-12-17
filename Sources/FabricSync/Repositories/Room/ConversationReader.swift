package import FabricCore
internal import FabricE2EE
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// Reads only the conversation the grant resolved. The account and room cannot change between reads.
package struct ConversationReader: Sendable {
    let scope: AccountReadScope
    let room: VisibleRoom

    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.scope = scope
        self.room = room
    }

    package func summary() async throws(StoreFailure) -> RoomSummaryLookup {
        try await scope.readers.read { snapshot throws(StoreFailure) in
            try RoomSummaryRead.summary(of: room.id, in: snapshot)
        }.value
    }

    package func ownMembership() async throws(StoreFailure) -> Knowledge<OwnMembershipFact> {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.ownMembership(of: room, in: snapshot) }
    }

    /// Member roles, names, permissions, counts and state must describe a single commit.
    package func details() async throws(StoreFailure) -> ConversationDetails? {
        let filter = scope.rooms
        return try await read { facts, room, snapshot throws(StoreFailure) in
            guard case .interned(let nid) = try snapshot.lookup(room),
                case .known(let membership) = try facts.ownMembership(of: room, in: snapshot)
            else { return nil }
            let invited: Bool
            switch membership {
            case .joined, .left: invited = false
            case .invited: invited = true
            case .banned, .knocked, .outsider: return nil
            }
            let encrypted = if case .encrypted = try facts.encryption(of: room, in: snapshot) { true } else { false }
            if filter == .unencryptedOnly {
                guard !encrypted, try !facts.strippedStateShowsEncryption(of: room, in: snapshot) else { return nil }
            }
            guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else { return nil }
            let permissions = try facts.capabilities(of: room, in: snapshot)
            let members = try facts.members(of: room, in: snapshot)
            let joined = members.members.compactMap { $0.membership == .join ? $0.user : nil }
            let partial = if case .partial = members.completeness { true } else { false }
            var count = Int64(joined.count)
            var listed: [ConversationDetails.Member] = []
            if !invited {
                if partial, let hinted = try snapshot.query(unreadServerHintQuery, nid).first?.joined {
                    count = hinted
                }
                let recent = try Self.recentSenders(rows: 200, room: room, in: snapshot)
                let order = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($1, $0) })
                let ranked = Self.ordered(joined.map { ($0, permissions.listedRole(of: $0)) }, recency: order)
                for (user, role) in ranked.prefix(20) {
                    let label = try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot)
                    let name: UserText? = if case .named(let name) = label { name } else { nil }
                    listed.append(.init(user: user, name: name, role: role))
                }
            }
            return ConversationDetails(
                summary: summary, membership: membership, permissions: permissions, members: listed,
                count: count, partial: invited || partial || joined.count > listed.count,
                encrypted: encrypted || summary.encryption == .encrypted || summary.encryption == .encryptedDowngradeWarning,
                version: try facts.roomVersion(of: room, in: snapshot),
                history: try facts.historyVisibility(of: room, in: snapshot),
                unread: try UnreadRead.counts(of: room, account: facts.account, in: snapshot),
                joinRule: try Self.word("m.room.join_rules", member: "join_rule", room: nid, in: snapshot),
                topic: try Self.word("m.room.topic", member: "topic", room: nid, in: snapshot),
                alias: try Self.word("m.room.canonical_alias", member: "alias", room: nid, in: snapshot))
        }
    }

    private static func word(_ type: String, member: JSONKey, room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        let content = try RoomSettingsReading.stateContent(room: room, type: type, stateKey: "", in: snapshot)
        return try? content?[member]?.string()
    }

    /// Group by role, then by most recent message. Stable IDs break ties.
    static func ordered(_ members: [(UserId, RoomRole)], recency: [UserId: Int]) -> [(UserId, RoomRole)] {
        func rank(_ role: RoomRole) -> Int {
            switch role {
            case .creator, .admin: 0
            case .moderator: 1
            case .member: 2
            }
        }
        return members.sorted { lhs, rhs in
            if rank(lhs.1) != rank(rhs.1) { return rank(lhs.1) < rank(rhs.1) }
            let left = recency[lhs.0] ?? Int.max
            let right = recency[rhs.0] ?? Int.max
            return left != right ? left < right : lhs.0.rawValue < rhs.0.rawValue
        }
    }

    /// Which of `people` the room's member index shows joined or invited: one point read of each, so the cost follows
    /// `people` (the IDs a message writes), never the room's size.
    package func presentMembers(among people: Set<UserId>) async throws(StoreFailure) -> Set<UserId> {
        guard !people.isEmpty else {
            return []
        }
        return try await scope.readers.read { [room] snapshot throws(StoreFailure) -> Set<UserId> in
            guard case .interned(let nid) = try snapshot.lookup(room.id) else {
                return []
            }
            var present: Set<UserId> = []
            for person in people {
                guard case .interned(let user) = try snapshot.lookup(person),
                    let membership = try snapshot.query(RoomStateSQL.memberByUser, Parameters(nid, user)).first?.membership,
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
        try await scope.readers.read { [room] snapshot throws(StoreFailure) in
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
        return try await scope.readers.read { snapshot throws(StoreFailure) in
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row; room facts name no user"))
            }
            return try body(RoomFacts(account: user), room, snapshot)
        }.value
    }
}

package struct ConversationDetails: Sendable {
    package struct Member: Sendable {
        package let user: UserId
        package let name: UserText?
        package let role: RoomRole
    }

    package let summary: RoomSummaryRecord
    package let membership: OwnMembershipFact
    package let permissions: RoomCapabilities
    package let members: [Member]
    package let count: Int64
    package let partial: Bool
    package let encrypted: Bool
    package let version: Knowledge<RoomVersion>
    package let history: Knowledge<HistoryVisibility>
    package let unread: RoomCountsReading
    package let joinRule: String?
    package let topic: String?
    package let alias: String?
}

extension RoomCapabilities {
    package func listedRole(of user: UserId) -> RoomRole {
        if case .known(let role) = role(of: user) { return role }
        return .member
    }
}
