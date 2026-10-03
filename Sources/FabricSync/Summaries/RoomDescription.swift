internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// The parts of a room's summary that are pure functions of its current state, membership, account data and
/// outgoing rows: everything except the latest item and the activity key, which carry history (DC 10.1).
///
/// Each part is a handful of point reads, so the summary recomputes all of them whenever any input of the room
/// changes; that keeps one formula for `apply`, `rebuild` and `digest` (DC 4.1).
struct RoomDescription: Sendable, Equatable {
    /// The display name.
    let name: ResolvedRoomName
    /// The avatar.
    let avatar: MxcUri?
    /// Room, space, or another type.
    let kind: RoomKind
    /// Whether the room is direct.
    let directness: Directness
    /// The encryption state.
    let encryption: EncryptionDisplay
    /// The tags.
    let tags: RoomTags
    /// The predecessor room.
    let predecessor: RoomReference?
    /// The successor room.
    let successor: RoomReference?
    /// Whether a health record exists.
    let health: SummaryHealth
    /// The outgoing state.
    let sendQueue: SendQueueState

    /// Reads the description of `room` with `meta`, naming members through `names`.
    static func read<Store: SummaryReading & ~Copyable>(
        room: SummaryRoom, names: MemberNameSource, in store: borrowing Store
    ) throws(StoreFailure) -> RoomDescription {
        let invite = try store.query(InviteRowQuery.byRoom, room.nid).first
        let source = try RoomStateSource.load(room: room, invite: invite, in: store)
        let create = source.content(StateTypes.create).flatMap { try? RoomCreateContent(json: $0) }
        let facts = try RoomNameFacts.read(room: room, source: source, invite: invite, names: names, in: store)
        return RoomDescription(
            name: RoomNaming.resolve(facts), avatar: try avatar(source: source, facts: facts, room: room, in: store),
            kind: kind(create), directness: try directness(room: room, invite: invite, source: source, in: store),
            encryption: try encryption(room: room, source: source, in: store), tags: try tags(room: room, in: store),
            predecessor: try create?.predecessor.map { predecessor throws(StoreFailure) in try store.roomReference(predecessor.roomId) },
            successor: try source.content("m.room.tombstone").flatMap { try? TombstoneContent(json: $0) }
                .map { tombstone throws(StoreFailure) in try store.roomReference(tombstone.replacementRoom) },
            health: try store.query(RoomHealthQuery.state, room.nid).isEmpty ? .healthy : .degraded,
            sendQueue: try sendQueue(room: room, in: store))
    }

    /// The room's avatar, else the avatar of the only hero of an unnamed room.
    private static func avatar<Store: SummaryReading & ~Copyable>(
        source: RoomStateSource, facts: RoomNameFacts, room: SummaryRoom, in store: borrowing Store
    ) throws(StoreFailure) -> MxcUri? {
        if let url = source.content("m.room.avatar").flatMap({ try? RoomAvatarContent(json: $0) })?.url {
            return url
        }
        guard facts.name == nil, facts.alias == nil, case .known(let members) = facts.members, members.othersPresent == 1,
            let hero = members.heroUsers.first,
            let content = try store.query(StateContentQuery.byKey, Parameters(room.nid, StateTypes.member, hero.rawValue)).first?
                .validContent()
        else {
            return nil
        }
        return (try? MemberContent(json: content))?.avatarUrl
    }

    /// The kind `m.room.create` states; a room without a readable create event is an ordinary room.
    private static func kind(_ create: RoomCreateContent?) -> RoomKind {
        switch create?.roomType {
        case .space?: .space
        case .unknown?: .unknown
        case .none: .room
        }
    }

    /// Direct when a valid `m.direct` entry lists the room, or when the user's invite carried `is_direct` and
    /// no `m.direct` entry names the room yet (DC 9.5).
    private static func directness<Store: SummaryReading & ~Copyable>(
        room: SummaryRoom, invite: InviteRecord?, source: RoomStateSource, in store: borrowing Store
    ) throws(StoreFailure) -> Directness {
        let entries = try store.query(DirectEntryQuery.forRoom, room.id.rawValue)
        if entries.contains(where: { $0.validity == .valid }) {
            return .direct
        }
        guard entries.isEmpty, invite != nil,
            let own = source.content(StateTypes.member, stateKey: room.account.rawValue).flatMap({ try? MemberContent(json: $0) }),
            own.isDirect == true
        else {
            return .notDirect
        }
        return .direct
    }

    /// The list's encryption display: the sticky state, or for an invite the stripped `m.room.encryption`.
    private static func encryption<Store: SummaryReading & ~Copyable>(
        room: SummaryRoom, source: RoomStateSource, in store: borrowing Store
    ) throws(StoreFailure) -> EncryptionDisplay {
        switch try RoomEncryptionStore.encryption(of: room.nid, in: store) {
        case .encrypted(_, downgrade: .none): return .encrypted
        case .encrypted(_, downgrade: .encryptionStateMissingOrInvalid): return .encryptedDowngradeWarning
        case .unencrypted: return .unencrypted
        case .unknown:
            guard source.isStripped, source.content(StateTypes.encryption) != nil else {
                return .unknown
            }
            return .encrypted
        }
    }

    /// The tags of the room's `m.tag`; an unreadable document has no tags.
    private static func tags<Store: SummaryReading & ~Copyable>(room: SummaryRoom, in store: borrowing Store) throws(StoreFailure)
        -> RoomTags
    {
        guard let bytes = try store.query(RoomAccountDataQuery.content, Parameters(room.nid, "m.tag")).first,
            let content = try? TagContent(json: JSONDocument.parse(bytes).root)
        else {
            return .untagged
        }
        return RoomTags(content)
    }

    /// `failed` when any outgoing item is blocked or failed, `pending` when any is in another phase (DC 12.3).
    private static func sendQueue<Store: SummaryReading & ~Copyable>(room: SummaryRoom, in store: borrowing Store)
        throws(StoreFailure) -> SendQueueState
    {
        let phases = try store.query(SendQueueQuery.phases, room.nid)
        if phases.contains(OutgoingPhaseCode.blocked.rawValue) || phases.contains(OutgoingPhaseCode.failed.rawValue) {
            return .failed
        }
        return phases.isEmpty ? .empty : .pending
    }
}

/// The room a summary is computed for.
struct SummaryRoom: Sendable {
    /// The room's integer.
    let nid: RoomNid
    /// The room's ID.
    let id: RoomId
    /// The account's user.
    let account: UserId
    /// The account's integer, when interned.
    let accountNid: UserNid?
    /// The room's metadata.
    let meta: RoomMeta
}

/// Where a room's state reads come from: `room_state` for rooms the user is in or left, the stripped state for
/// an invite or knock, which has no `room_state` rows yet (DC 9.2).
struct RoomStateSource {
    /// Which source applies.
    enum Origin {
        /// `room_state`, through the room's reader.
        case stored
        /// The invite's stripped state.
        case stripped(StrippedState)
    }

    /// The source.
    let origin: Origin
    /// The valid stored contents of `keys`, by type and state key.
    private let stored: [StateKeyName: JSONView]

    /// The state keys of a room the summary reads.
    static func keys(account: UserId) -> [StateKeyName] {
        ["m.room.create", "m.room.name", "m.room.canonical_alias", "m.room.avatar", "m.room.tombstone", "m.room.encryption"]
            .map { StateKeyName(type: $0, stateKey: "") } + [StateKeyName(type: StateTypes.member, stateKey: account.rawValue)]
    }

    /// The source of `room`: the stripped state of an invite or knock, else the stored keys; stored bytes that
    /// no longer parse are `corruptRow`.
    static func load<Store: SummaryReading & ~Copyable>(room: SummaryRoom, invite: InviteRecord?, in store: borrowing Store)
        throws(StoreFailure) -> RoomStateSource
    {
        switch (room.meta.ownMembership, invite) {
        case (.invited, .some(let invite)), (.knocked, .some(let invite)):
            return RoomStateSource(origin: .stripped(StrippedState(bytes: invite.stripped)), stored: [:])
        case (.invited, .none), (.knocked, .none), (.joined, _), (.left, _), (.banned, _):
            var stored: [StateKeyName: JSONView] = [:]
            for key in keys(account: room.account) {
                stored[key] = try store.query(StateContentQuery.byKey, Parameters(room.nid, key.type, key.stateKey)).first?.validContent()
            }
            return RoomStateSource(origin: .stored, stored: stored)
        }
    }

    /// The valid content of `type` and `stateKey`.
    func content(_ type: String, stateKey: String = "") -> JSONView? {
        switch origin {
        case .stripped(let stripped): stripped.content(type: type, stateKey: stateKey)
        case .stored: stored[StateKeyName(type: type, stateKey: stateKey)]
        }
    }

    /// Whether the source is an invite's stripped state.
    var isStripped: Bool {
        switch origin {
        case .stripped: true
        case .stored: false
        }
    }
}

/// A state key: its type and state key.
struct StateKeyName: Sendable, Hashable {
    /// The event type.
    let type: String
    /// The state key.
    let stateKey: String
}
