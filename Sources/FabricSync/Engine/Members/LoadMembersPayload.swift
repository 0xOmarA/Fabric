package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The persisted state of one `sync.loadMembers` intent: its own ID (which names its spill file), the room and where
/// the loading stands.
///
/// JSON form `{"intent", "room", "progress"}`.
package struct LoadMembersPayload: IntentPayload {
    /// The intent's own ID, which names its spill file.
    package let intent: IntentID
    /// The room.
    package let room: RoomId
    /// Where the loading stands.
    package let progress: MemberLoadProgress

    /// A payload from its parts.
    package init(intent: IntentID, room: RoomId, progress: MemberLoadProgress) {
        self.intent = intent
        self.room = room
        self.progress = progress
    }

    /// Decodes `{intent, room, progress}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(
            intent: try IntentIDText.decode(json.member("intent")), room: try json.decode(RoomId.self, at: "room"),
            progress: try json.decode(MemberLoadProgress.self, at: "progress"))
    }

    /// Encodes `{intent, room, progress}`.
    package func jsonValue() -> JSONValue {
        ["intent": .string(intent.description), "room": room.jsonValue(), "progress": progress.jsonValue()]
    }

    /// The same loading at another point.
    func at(_ progress: MemberLoadProgress) -> LoadMembersPayload {
        LoadMembersPayload(intent: intent, room: room, progress: progress)
    }
}

/// Where a member list loading stands.
///
/// JSON form: a tagged array, `["planning"]`, `["fetching", plan]`, `["applying", plan, offset]` or `["finished"]`.
package enum MemberLoadProgress: Sendable, Hashable, JSONCodable {
    /// `plan` comes next.
    case planning
    /// `fetchMembers` comes next, as planned.
    case fetching(MemberFetchPlan)
    /// `applyMembers` comes next, from this byte offset of the spill file.
    case applying(MemberFetchPlan, offset: UInt64)
    /// The list is complete; only the spill file remains to delete.
    case finished

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "memberLoadProgress")
        switch (tagged.tag, tagged.parts.count) {
        case ("planning", 0): self = .planning
        case ("fetching", 1): self = .fetching(try MemberFetchPlan(json: tagged.parts[0]))
        case ("applying", 2):
            let offset = try tagged.parts[1].decode(Int64.self)
            guard offset >= 0 else {
                throw tagged.unknown()
            }
            self = .applying(try MemberFetchPlan(json: tagged.parts[0]), offset: UInt64(offset))
        case ("finished", 0): self = .finished
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .planning: ["planning"]
        case .fetching(let plan): ["fetching", plan.jsonValue()]
        case .applying(let plan, let offset): ["applying", plan.jsonValue(), .number(JSONNumber(Int64(clamping: offset)))]
        case .finished: ["finished"]
        }
    }
}

/// The command that asks for a room's whole member list (DC 9.3 "fetch on open"): the window submits it when a
/// lazily loaded room's member list opens or a mention completion starts in its composer, and the owner's import
/// queues `sync.loadMembers` unless the list is already complete or a loading is live.
///
/// JSON form `{"room"}`.
///
/// ```swift
/// _ = try await commands.submit(try Command(LoadMembersCommand(room: room), lane: .independent, origin: .ui))
/// ```
package struct LoadMembersCommand: CommandPayload {
    /// `sync.loadMembers`.
    package static let kind = CommandKindID("sync.loadMembers")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room whose members are wanted.
    package let room: RoomId

    /// A request for `room`'s members.
    package init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{room}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{room}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

/// Imports `LoadMembersCommand`: queues `sync.loadMembers` for a room whose member list is partial, reusing a live one
/// (idempotency key `members:<room>`); a complete list or an unknown room needs nothing.
///
/// ```swift
/// try handlers.register(LoadMembersCommandHandler(creator: IntentCreator(kinds: kinds)))
/// ```
package struct LoadMembersCommandHandler: CommandHandler {
    /// The command.
    package typealias Payload = LoadMembersCommand

    /// Creates the intent; its registry holds `LoadMembersKind`.
    private let creator: IntentCreator

    /// A handler creating intents through `creator`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Queues the loading when the room's list is partial.
    package func handle(_ command: ImportedCommand<LoadMembersCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let room = command.payload.room
        guard case .interned(let nid) = try txn.lookup(room), try LoadMembersKind.isPartial(nid, in: txn) else {
            return
        }
        try LoadMembersKind.enqueue(room, source: .command(command.context.origin), trace: command.context.trace, creator: creator, in: &txn)
    }
}
