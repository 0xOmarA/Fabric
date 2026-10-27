internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricPush
internal import FabricStore
internal import FabricSync

/// The account-wide inputs of push evaluation, read once per ledger transaction: the user's rules (the spec
/// defaults while `m.push_rules` is absent or undecodable) and the ignored users (PN 1.6).
///
/// They are read with the same rules as DC's counts (`AccountCountingFacts`), so the ledger's decision for an
/// event and the count's are one evaluation (PN-D8, attack R1-B12).
struct AccountPushFacts: Sendable {
    /// The push rules.
    let rules: PushRuleset
    /// The ignored users.
    let ignored: IgnoredUsers
    /// The ignored users by integer.
    let ignoredNids: Set<UserNid>

    /// Reads the facts for `account`.
    static func read(account: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> AccountPushFacts {
        let rules = try txn.query(GlobalAccountDataQuery.ofType, "m.push_rules").first
            .flatMap { bytes in
                (try? RawJSON(bytes: bytes).document().root).flatMap { try? EventContentView($0) }
                    .flatMap { try? PushRulesetDefinition.global(of: $0) }
            }
            .map { PushRuleset($0, ownUserId: account) } ?? PushRuleset.specDefaults(for: account)
        let ignored = try txn.query(LedgerIgnoredUsersQuery.all, NoBindings())
        return AccountPushFacts(rules: rules, ignored: IgnoredUsers(users: Set(ignored.map(\.user))), ignoredNids: Set(ignored.map(\.nid)))
    }
}

/// The room facts push conditions read, gathered once per evaluated room (PN 1.6.2): the user's display name,
/// the joined member count and the room's power levels with its creators, each keeping unknown apart from
/// absent, with the same rules as DC's counts (`UnreadPushContext`).
struct RoomPushFacts: Sendable {
    /// The account's user.
    let account: UserId
    /// The user's display name in the room.
    let ownDisplayName: Knowledge<UserText>
    /// Joined members.
    let joinedMemberCount: Knowledge<Int>
    /// The power levels under the room's version rules.
    let levels: Knowledge<RoomPowerLevels>
    /// The room's creators.
    let creators: Knowledge<RoomCreators>
    /// Whether the room is the server-notices room: an `m.server_notice` message anywhere else is ignored (DC 9.9).
    let serverNotices: ServerNoticeRoom

    /// Reads the facts of `room`.
    static func read(room: RoomNid, account: UserId, own: UserNid?, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomPushFacts {
        let presence = try RoomMetaStore.presence(of: room, in: txn)
        let coverage: Completeness =
            switch presence {
            case .known(let meta): meta.memberCoverage
            case .unseen: .partial(.notYetLoaded)
            }
        let creation = try creation(room: room, in: txn)
        return RoomPushFacts(
            account: account, ownDisplayName: try displayName(room: room, own: own, coverage: coverage, in: txn),
            joinedMemberCount: try joinedCount(room: room, coverage: coverage, in: txn),
            levels: try levels(room: room, presence: presence, creation: creation, in: txn), creators: creation.map(\.creators),
            serverNotices: try ServerNoticeRoom.of(room, in: txn))
    }

    /// The evaluation context of an event sent by `sender`.
    func context(sender: UserId) -> PushEvaluationContext {
        let power: Knowledge<EffectivePower> =
            switch (levels, creators) {
            case (.known(let levels), .known(let creators)): .known(levels.effectivePower(of: sender, creators: creators))
            case (.known, _), (.confirmedAbsent, _): .unknown(.partialData)
            case (.unknown(let reason), _): .unknown(reason)
            case (.unavailable(let reason), _): .unavailable(reason)
            }
        let notifications: Knowledge<NotificationPowers> =
            switch levels {
            case .known(let levels): .known(NotificationPowers(levels))
            case .confirmedAbsent: .unknown(.partialData)
            case .unknown(let reason): .unknown(reason)
            case .unavailable(let reason): .unavailable(reason)
            }
        return PushEvaluationContext(
            ownUserId: account, ownDisplayName: ownDisplayName, joinedMemberCount: joinedMemberCount, senderPower: power,
            notificationPowers: notifications)
    }

    /// Whether the room has exactly two joined members, for ranking.
    var roomSize: RoomSize {
        joinedMemberCount == .known(2) ? .twoMembers : .other
    }

    /// The user's display name from the member row.
    private static func displayName(room: RoomNid, own: UserNid?, coverage: Completeness, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Knowledge<UserText>
    {
        let row = try own.flatMap { user throws(StoreFailure) in try txn.query(OwnMemberRowQuery.ofMember, Parameters(room, user)).first }
        switch (row?.name, row, coverage) {
        case (.some(let name), _, _): return .known(UserText(name))
        case (.none, .some, _), (.none, .none, .complete): return .confirmedAbsent
        case (.none, .none, .partial(let reason)): return .unknown(reason)
        }
    }

    /// The joined member count: counted from a complete member list, else the server's `m.joined_member_count`. Generic
    /// over the store, so a reader snapshot (the window's per-room notification read, `NotificationRulesReading.room`)
    /// counts exactly as the ledger does.
    static func joinedCount<Store: RoomStateQuerying & ~Copyable>(room: RoomNid, coverage: Completeness, in txn: borrowing Store)
        throws(StoreFailure) -> Knowledge<Int>
    {
        switch coverage {
        case .complete:
            return .known(Int(try txn.query(LedgerJoinedCountQuery.ofRoom, room).first ?? 0))
        case .partial(let reason):
            guard let hinted = try txn.query(JoinedHintQuery.ofRoom, room).first?.joined else {
                return .unknown(reason)
            }
            return .known(Int(clamping: hinted))
        }
    }

    /// The version rules and creators of the room's create event.
    private static func creation(room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<LedgerRoomCreation> {
        guard let event = try EventReads.stateContent(room: room, type: "m.room.create", key: "", in: txn), let content = event.root["content"],
            content.kind == .object
        else {
            return .unknown(.partialData)
        }
        let versionText = (try? content.decodeIfPresent(String.self, at: "room_version")) ?? "1"
        guard let version = KnownRoomVersion(rawValue: versionText), let sender = try? event.root.decode(UserId.self, at: "sender"),
            let creators = try? version.rules.creators(createSender: sender, content: content)
        else {
            return .unknown(.partialData)
        }
        return .known(LedgerRoomCreation(rules: version.rules, creators: creators))
    }

    /// The power levels, or the version's defaults when state coverage proves the room has none.
    private static func levels(
        room: RoomNid, presence: RoomPresence, creation: Knowledge<LedgerRoomCreation>, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> Knowledge<RoomPowerLevels> {
        guard case .known(let creation) = creation else {
            return .unknown(.partialData)
        }
        if let event = try EventReads.stateContent(room: room, type: "m.room.power_levels", key: "", in: txn) {
            guard let content = event.root["content"], content.kind == .object else {
                return .unknown(.partialData)
            }
            return (try? creation.rules.powerLevels(from: content, creators: creation.creators)).map(Knowledge.known) ?? .unknown(.partialData)
        }
        guard case .known(let meta) = presence, let type = try? EventType("m.room.power_levels") else {
            return .unknown(.notYetLoaded)
        }
        switch meta.stateCoverage.absence(of: type) {
        case .confirmed: return .known(creation.rules.powerLevelsWithoutEvent())
        case .unknown(let reason): return .unknown(reason)
        }
    }
}

/// The parts of a create event the push context needs.
struct LedgerRoomCreation: Sendable {
    /// The version's rules.
    let rules: RoomVersionRules
    /// The creators.
    let creators: RoomCreators
}

/// Reads one global account-data document's content.
enum GlobalAccountDataQuery: StoreQuery {
    /// By type.
    case ofType

    /// The type.
    typealias Bindings = String
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Once per ledger transaction.
    var heat: StatementHeat { .hot }
}

/// One ignored user.
struct LedgerIgnoredUser: Sendable, SQLRowDecodable {
    /// The integer.
    let nid: UserNid
    /// The user.
    let user: UserId

    /// Decodes `user_nid, user_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.userNid(0)
        do {
            user = try UserId(try row.text(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
    }
}

/// Reads the ignored users.
enum LedgerIgnoredUsersQuery: StoreQuery {
    /// Every ignored user.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One user.
    typealias Row = LedgerIgnoredUser

    /// The SQL.
    var sql: StaticString { "SELECT i.user_nid, u.user_id FROM ignored_user AS i JOIN user_ref AS u ON u.user_nid = i.user_nid" }
    /// `notify`, reading DC's tables.
    var module: SchemaModuleID { .notify }
}

/// A member row's name.
struct OwnMemberRow: Sendable, SQLRowDecodable {
    /// The display name, when the member event states one.
    let name: String?

    /// Decodes `display_name`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        name = try row.optionalText(0)
    }
}

/// Reads a member row's name.
enum OwnMemberRowQuery: StoreQuery {
    /// By room and user.
    case ofMember

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The row.
    typealias Row = OwnMemberRow

    /// The SQL.
    var sql: StaticString { "SELECT display_name FROM room_member WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per evaluated room.
    var heat: StatementHeat { .hot }
}

/// Counts a room's joined members.
enum LedgerJoinedCountQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The count.
    typealias Row = Int64

    /// The SQL; served by `room_member_by_membership`.
    var sql: StaticString { "SELECT count(*) FROM room_member WHERE room_nid = ?1 AND membership = 1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per evaluated room with a complete member list.
    var heat: StatementHeat { .hot }
}

/// The server's joined-count hint.
struct JoinedHintRow: Sendable, SQLRowDecodable {
    /// `m.joined_member_count`, when sent.
    let joined: Int64?

    /// Decodes `joined_count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        joined = try row.optionalInt64(0)
    }
}

/// Reads a room's joined-count hint.
enum JoinedHintQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = JoinedHintRow

    /// The SQL.
    var sql: StaticString { "SELECT joined_count FROM server_hint WHERE room_nid = ?1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per evaluated room with a partial member list.
    var heat: StatementHeat { .hot }
}
