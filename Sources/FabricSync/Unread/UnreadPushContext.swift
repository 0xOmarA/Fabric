internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricPush
internal import FabricStore

/// The room facts push conditions read, gathered once per counted room (PN 1.6.2, DC 21.2): the user's display
/// name, the joined member count, and the room's power levels with its creators.
///
/// Every fact keeps unknown apart from absent (backbone 5.5): a fact the store cannot prove is `unknown`, so a
/// condition that needs it leaves the decision `undetermined` and counting uses its provisional decision
/// (PN 1.6.3), never a silent guess (C4). Recording the state fetch an undetermined evaluation lacks is the
/// ledger's job (`PushContextSource.enqueueStateFetch`), not the counts'.
struct UnreadPushContext: Sendable {
    /// The account's user.
    let account: UserId
    /// The user's display name in the room.
    let ownDisplayName: Knowledge<UserText>
    /// Joined members.
    let joinedMemberCount: Knowledge<Int>
    /// The room's power levels under its version's rules.
    let levels: Knowledge<RoomPowerLevels>
    /// The room's creators, when the create event is known.
    let creators: Knowledge<RoomCreators>

    /// Reads the facts of `room` for `account`, whose metadata the caller read as `presence`.
    static func read<Store: UnreadReading & ~Copyable>(
        room: RoomNid, account: UserId, own: UserNid?, presence: RoomPresence, in store: borrowing Store
    ) throws(StoreFailure) -> UnreadPushContext {
        let coverage: Completeness =
            switch presence {
            case .known(let meta): meta.memberCoverage
            case .unseen: .partial(.notYetLoaded)
            }
        let creation = try creation(room: room, in: store)
        return UnreadPushContext(
            account: account, ownDisplayName: try displayName(room: room, own: own, coverage: coverage, in: store),
            joinedMemberCount: try joinedCount(room: room, coverage: coverage, in: store),
            levels: try levels(room: room, presence: presence, creation: creation, in: store), creators: creation.map(\.creators))
    }

    /// The evaluation context of an event sent by `sender`.
    func context(sender: UserId) -> PushEvaluationContext {
        let power: Knowledge<EffectivePower> =
            switch (levels, creators) {
            case (.known(let levels), .known(let creators)): .known(levels.effectivePower(of: sender, creators: creators))
            case (.known, _): .unknown(.partialData)
            case (.confirmedAbsent, _): .unknown(.partialData)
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

    /// The user's display name: the member row's name, confirmed absent when the row has none or the
    /// complete member list has no row.
    private static func displayName<Store: UnreadReading & ~Copyable>(
        room: RoomNid, own: UserNid?, coverage: Completeness, in store: borrowing Store
    ) throws(StoreFailure) -> Knowledge<UserText> {
        let row = try own.flatMap { user throws(StoreFailure) in try store.query(OwnMemberNameQuery.ofMember, Parameters(room, user)).first }
        switch (row?.name, row, coverage) {
        case (.some(let name), _, _): return .known(UserText(name))
        case (.none, .some, _), (.none, .none, .complete): return .confirmedAbsent
        case (.none, .none, .partial(let reason)): return .unknown(reason)
        }
    }

    /// The joined member count: counted from a complete member list, else the server's
    /// `m.joined_member_count`.
    private static func joinedCount<Store: UnreadReading & ~Copyable>(
        room: RoomNid, coverage: Completeness, in store: borrowing Store
    ) throws(StoreFailure) -> Knowledge<Int> {
        switch coverage {
        case .complete:
            return .known(Int(try store.query(JoinedMemberCountQuery.ofRoom, room).first ?? 0))
        case .partial(let reason):
            guard let hinted = try store.query(UnreadServerHintQuery.ofRoom, room).first?.joined else {
                return .unknown(reason)
            }
            return .known(Int(hinted))
        }
    }

    /// The version rules and creators of the room's create event, read from its stored bytes in one parse.
    private static func creation<Store: UnreadReading & ~Copyable>(room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> Knowledge<RoomCreation>
    {
        guard let event = try StoredStateEvent.read(StateTypes.create, room: room, in: store),
            case .some(.known(let known)) = StateValidationRules.version(of: event.content)
        else {
            return .unknown(.partialData)
        }
        let rules = known.rules
        guard let sender = try? event.root.decode(UserId.self, at: "sender"),
            let creators = try? rules.creators(createSender: sender, content: event.content)
        else {
            return .unknown(.partialData)
        }
        return .known(RoomCreation(rules: rules, creators: creators))
    }

    /// The power levels of the room, or the defaults of a room whose state coverage proves it has none
    /// (the rule of `RoomFacts.state`, read without looking the room up again).
    private static func levels<Store: UnreadReading & ~Copyable>(
        room: RoomNid, presence: RoomPresence, creation: Knowledge<RoomCreation>, in store: borrowing Store
    ) throws(StoreFailure) -> Knowledge<RoomPowerLevels> {
        guard case .known(let creation) = creation else {
            return .unknown(.partialData)
        }
        if let event = try StoredStateEvent.read(StateTypes.powerLevels, room: room, in: store) {
            return (try? creation.rules.powerLevels(from: event.content, creators: creation.creators)).map(Knowledge.known) ?? .unknown(.partialData)
        }
        guard case .known(let meta) = presence, let type = try? EventType(StateTypes.powerLevels) else {
            return .unknown(.notYetLoaded)
        }
        switch meta.stateCoverage.absence(of: type) {
        case .confirmed: return .known(creation.rules.powerLevelsWithoutEvent())
        case .unknown(let reason): return .unknown(reason)
        }
    }
}

/// A valid state event of a room with its parsed bytes.
struct StoredStateEvent {
    /// The whole event.
    let root: JSONView
    /// Its `content` object.
    let content: JSONView

    /// The room's state event of `type` with an empty state key, when its content is valid; stored bytes that
    /// no longer parse are `corruptRow` (as `StateContentRow` reads them).
    static func read<Store: UnreadReading & ~Copyable>(_ type: String, room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> StoredStateEvent?
    {
        guard let row = try store.query(StateContentQuery.byKey, Parameters(room, type, "")).first, row.validity == .valid else {
            return nil
        }
        let root: JSONView
        do {
            root = try RawJSON(bytes: row.raw).document().root
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON))
        }
        guard let content = root["content"], content.kind == .object else {
            return nil
        }
        return StoredStateEvent(root: root, content: content)
    }
}

/// The parts of a room's create event push context needs.
struct RoomCreation: Sendable {
    /// The version's rules.
    let rules: RoomVersionRules
    /// The creators.
    let creators: RoomCreators
}

/// Knowledge mapped through a function, keeping the other cases.
extension Knowledge {
    /// The known value transformed; the other cases unchanged.
    func map<Other: Sendable>(_ transform: (Value) -> Other) -> Knowledge<Other> {
        switch self {
        case .known(let value): .known(transform(value))
        case .confirmedAbsent: .confirmedAbsent
        case .unknown(let reason): .unknown(reason)
        case .unavailable(let reason): .unavailable(reason)
        }
    }
}

/// Reads the user's member row name.
enum OwnMemberNameQuery: StoreQuery {
    /// By room and user.
    case ofMember

    /// The room and the user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The name column.
    typealias Row = MemberNameRow

    /// The SQL.
    var sql: StaticString { "SELECT display_name FROM room_member WHERE room_nid = ?1 AND user_nid = ?2" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per counted room.
    var heat: StatementHeat { .hot }
}

/// Counts the joined members of a room.
enum JoinedMemberCountQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The count.
    typealias Row = Int64

    /// The SQL; served by the covering index `room_member_by_membership`.
    var sql: StaticString { "SELECT count(*) FROM room_member WHERE room_nid = ?1 AND membership = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per counted room with a complete member list.
    var heat: StatementHeat { .hot }
}

/// Reads a room's server hints.
enum UnreadServerHintQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The hints.
    typealias Row = UnreadServerHintRow

    /// The SQL.
    var sql: StaticString { "SELECT joined_count, notification_count, highlight_count FROM server_hint WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per counted room.
    var heat: StatementHeat { .hot }
}

/// A member row's name.
struct MemberNameRow: Sendable, SQLRowDecodable {
    /// The display name, when the member event states one.
    let name: String?

    /// Decodes `display_name`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        name = try row.optionalText(0)
    }
}

/// A room's server hints (Law 17: hints only).
struct UnreadServerHintRow: Sendable, SQLRowDecodable {
    /// `m.joined_member_count`, when sent.
    let joined: Int64?
    /// `notification_count`, when sent.
    let notifications: Int64?
    /// `highlight_count`, when sent.
    let highlights: Int64?

    /// Decodes `joined_count, notification_count, highlight_count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        joined = try row.optionalInt64(0)
        notifications = try row.optionalInt64(1)
        highlights = try row.optionalInt64(2)
    }

    /// The counts as a floor (absent counts are no floor), in `WireNumber.count`'s range: a store written before the
    /// counts were bounded where they are decoded may hold any `Int64` a server sent.
    var floor: ServerCountHint {
        ServerCountHint(
            notifications: Int(WireNumber.count(notifications ?? 0)), highlights: Int(WireNumber.count(highlights ?? 0)))
    }
}
