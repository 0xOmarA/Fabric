package import FabricCore
package import FabricE2EE
package import FabricJSON
package import FabricStore
package import FabricWork

/// The persisted state of one `sync.sendRoomEvent` intent (DC 12.4, 12.5), sealed with the intent row.
///
/// The plaintext content is not here: it lives in the item's `outgoing` row, the one copy an edit rewrites in
/// place while nothing is frozen (DC 12.7), and the freezing step reads it inside its own transaction. The
/// payload holds what the steps carry between them: the target, the uploads, and the stage of the current step
/// (a readiness gate, a member fetch, the prepared shares, or the frozen request bytes and emoji to count on success).
///
/// JSON form `{"room", "lane", "txn", "type", "target", "media", "stage", "only"?, "seq"?}`; `only` is present for a confined send
/// alone (`SendConfinement`).
package struct SendRoomEventPayload: IntentPayload {
    /// The room, captured in the command at creation (C33), never read from navigation state.
    package let room: RoomId
    /// The room's lane, or a call's signalling lane.
    package let lane: SendLane
    /// The item's identity and the `txnId` of its `PUT` (backbone 4.5).
    package let transaction: TransactionId
    /// The plaintext event type (inside the encrypted payload when the room is encrypted).
    package let eventType: EventType
    /// What the event relates to.
    package let target: SendTarget
    /// The uploads of a media message.
    package let media: SendMedia
    /// The stage of the current step.
    package let stage: SendStage
    /// The rooms the send may go into: any, or only one that is not encrypted (an agent's first message under a grant
    /// that leaves encrypted conversations out, agent access 4.10).
    package let confinement: SendConfinement
    /// Inbox order for sends imported in the same store commit. Internally created and older sends have none.
    let inboxSequence: Int64?

    /// A payload from its parts.
    package init(
        room: RoomId, lane: SendLane, transaction: TransactionId, eventType: EventType, target: SendTarget, media: SendMedia,
        stage: SendStage, confinement: SendConfinement = .anyRoom, inboxSequence: Int64? = nil
    ) {
        self.room = room
        self.lane = lane
        self.transaction = transaction
        self.eventType = eventType
        self.target = target
        self.media = media
        self.stage = stage
        self.confinement = confinement
        self.inboxSequence = inboxSequence
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        lane = try json.decode(SendLane.self, at: "lane")
        transaction = try json.decode(TransactionId.self, at: "txn")
        eventType = try json.decode(EventType.self, at: "type")
        target = try json.decode(SendTarget.self, at: "target")
        media = try json.decode(SendMedia.self, at: "media")
        stage = try json.decode(SendStage.self, at: "stage")
        confinement = try json["only"].map { member throws(JSONDecodingError) in try SendConfinement(json: member) } ?? .anyRoom
        inboxSequence = try json["seq"].map { member throws(JSONDecodingError) in try member.int64() }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = [
            "room": room.jsonValue(), "lane": lane.jsonValue(), "txn": transaction.jsonValue(), "type": eventType.jsonValue(),
            "target": target.jsonValue(), "media": media.jsonValue(), "stage": stage.jsonValue(),
        ]
        if case .unencryptedRooms = confinement {
            object["only"] = confinement.jsonValue()
        }
        if let inboxSequence {
            object["seq"] = .number(JSONNumber(inboxSequence))
        }
        return .object(object)
    }

    /// The same payload at another stage.
    func at(_ stage: SendStage) -> SendRoomEventPayload {
        SendRoomEventPayload(
            room: room, lane: lane, transaction: transaction, eventType: eventType, target: target, media: media, stage: stage,
            confinement: confinement, inboxSequence: inboxSequence)
    }

    /// The same payload with other uploads.
    func with(_ media: SendMedia) -> SendRoomEventPayload {
        SendRoomEventPayload(
            room: room, lane: lane, transaction: transaction, eventType: eventType, target: target, media: media, stage: stage,
            confinement: confinement, inboxSequence: inboxSequence)
    }

    /// The same payload relating to another target (a pending target resolved to its event).
    func targeting(_ target: SendTarget) -> SendRoomEventPayload {
        SendRoomEventPayload(
            room: room, lane: lane, transaction: transaction, eventType: eventType, target: target, media: media, stage: stage,
            confinement: confinement, inboxSequence: inboxSequence)
    }
}

/// Which rooms a send may go into (agent access 4.10, 15.8). An agent's message whose room the grant's resolver showed
/// while its encryption was not known (an invitation whose stripped state said nothing, accepted to send it) is confined
/// to unencrypted rooms when the grant leaves encrypted conversations out: once the room is known encrypted, the send
/// ends without a request and its outgoing row goes (`SendSteps.prerequisites`), so nothing reaches a room the grant
/// hides.
///
/// JSON form `"unencrypted"` for `unencryptedRooms`; `anyRoom` is never written.
package enum SendConfinement: Sendable, Hashable, JSONCodable {
    /// Any room, encrypted or not.
    case anyRoom
    /// Only a room that is not encrypted.
    case unencryptedRooms

    /// Decodes `"unencrypted"`.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard try json.decode(String.self) == "unencrypted" else {
            throw SendText.violation("sync.send.only")
        }
        self = .unencryptedRooms
    }

    /// Encodes `"unencrypted"`, or `"any"` for a value no payload writes.
    package func jsonValue() -> JSONValue {
        switch self {
        case .anyRoom: "any"
        case .unencryptedRooms: "unencrypted"
        }
    }
}

/// What the current step of a send carries (one case per kind of step state).
///
/// JSON form `{"stage": "<case>", ...}`.
package enum SendStage: Sendable, Equatable, JSONCodable {
    /// Nothing yet: the first run of a step.
    case fresh
    /// `awaitPrerequisites` found a prerequisite unmet in the commit `since` and waits for a later commit.
    case waiting(since: CommitSeq)
    /// `fetchEncryptionState` reads the state endpoint, issued at this commit (stream keys written later win).
    case fetchingEncryption(issuedAt: CommitSeq)
    /// `fetchMembers` reads the member list at this token, issued at this commit, for this room capture.
    case fetchingMembers(MemberFetch)
    /// `prepareShares` returned `waiting` in the commit `since`; it runs again after a later relevant commit or
    /// when `recheck` says.
    case sharing(since: CommitSeq, recheck: ShareRecheck)
    /// The shares are prepared: `encrypt` uses exactly this session once these intents settled.
    case prepared(PreparedShares)
    /// The exact request bytes are committed; from here they count as possibly delivered (backbone 4.4).
    case frozen(FrozenEvent)

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "stage") {
        case "fresh": self = .fresh
        case "waiting": self = .waiting(since: try SendCommits.decode(json, at: "since"))
        case "fetchingEncryption": self = .fetchingEncryption(issuedAt: try SendCommits.decode(json, at: "issued"))
        case "fetchingMembers": self = .fetchingMembers(try json.decode(MemberFetch.self, at: "fetch"))
        case "sharing":
            self = .sharing(since: try SendCommits.decode(json, at: "since"), recheck: try ShareRecheckText.decode(try json.member("recheck")))
        case "prepared": self = .prepared(try json.decode(PreparedShares.self, at: "shares"))
        case "frozen": self = .frozen(try json.decode(FrozenEvent.self, at: "frozen"))
        default: throw SendText.violation("sync.send.stage")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .fresh: ["stage": "fresh"]
        case .waiting(let since): ["stage": "waiting", "since": SendCommits.json(since)]
        case .fetchingEncryption(let issued): ["stage": "fetchingEncryption", "issued": SendCommits.json(issued)]
        case .fetchingMembers(let fetch): ["stage": "fetchingMembers", "fetch": fetch.jsonValue()]
        case .sharing(let since, let recheck):
            ["stage": "sharing", "since": SendCommits.json(since), "recheck": ShareRecheckText.json(recheck)]
        case .prepared(let shares): ["stage": "prepared", "shares": shares.jsonValue()]
        case .frozen(let frozen): ["stage": "frozen", "frozen": frozen.jsonValue()]
        }
    }
}

/// A member-list fetch (DC 9.3): the token it reads at, the commit it was issued at (stream keys written later
/// win), and the room's epochs then, so a reset or a non-contiguous batch in between plans the fetch again.
package struct MemberFetch: Sendable, Equatable, JSONCodable {
    /// The stored stream position, when the stream has one.
    package let at: SyncToken?
    /// The pending commit when the fetch was planned.
    package let issuedAt: CommitSeq
    /// `room_epoch` and `live_gap_seq` when the fetch was planned.
    package let capture: MemberCapture

    /// A fetch from its parts.
    package init(at: SyncToken?, issuedAt: CommitSeq, capture: MemberCapture) {
        self.at = at
        self.issuedAt = issuedAt
        self.capture = capture
    }

    /// Decodes `{"at", "issued", "epoch", "gap"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        at = try SendText.nullable(SyncToken.self, at: "at", of: json)
        issuedAt = try SendCommits.decode(json, at: "issued")
        capture = MemberCapture(roomEpoch: try json.decode(Int64.self, at: "epoch"), liveGapSeq: try json.decode(Int64.self, at: "gap"))
    }

    /// Encodes `{"at", "issued", "epoch", "gap"}`.
    package func jsonValue() -> JSONValue {
        [
            "at": at.map { $0.jsonValue() } ?? .null, "issued": SendCommits.json(issuedAt),
            "epoch": .number(JSONNumber(capture.roomEpoch)), "gap": .number(JSONNumber(capture.liveGapSeq)),
        ]
    }
}

/// What `prepareShares` returned `ready` with (EI 1.17): the session `encrypt` must use, and the key-share
/// intents that must have settled before it does.
package struct PreparedShares: Sendable, Equatable, JSONCodable {
    /// The prepared session.
    package let session: OutboundSessionRef
    /// The to-device intents the event waits for (`mustSucceedFirst` in EI's terms).
    package let dependencies: [IntentID]

    /// Prepared shares from their parts.
    package init(session: OutboundSessionRef, dependencies: [IntentID]) {
        self.session = session
        self.dependencies = dependencies
    }

    /// Decodes `{"session", "after": [hex]}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        session = try json.decode(OutboundSessionRef.self, at: "session")
        dependencies = try json.member("after").elements().map { view throws(JSONDecodingError) in try SendIntentText.decode(view) }
    }

    /// Encodes `{"session", "after": [hex]}`.
    package func jsonValue() -> JSONValue {
        ["session": session.jsonValue(), "after": .array(dependencies.map(SendIntentText.json))]
    }
}

/// The committed request of a send: the wire event type and content exactly as the `PUT` carries them, and for an
/// encrypted event the custody watermark of the transaction that encrypted it (EI 1.7, DC 12.2).
package struct FrozenEvent: Sendable, Equatable, JSONCodable {
    /// `m.room.encrypted` for an encrypted room, the plaintext type otherwise.
    package let wireType: EventType
    /// The request body.
    package let content: JSONObject
    /// What the `PUT` waits for before it leaves the process.
    package let custody: FrozenCustody
    /// Emoji to count on success, even if sync reconciles the outgoing row first. Absent in older payloads.
    let emoji: FrozenEmojiUses?

    /// A frozen request from its parts.
    package init(wireType: EventType, content: JSONObject, custody: FrozenCustody) {
        self.init(wireType: wireType, content: content, custody: custody, emoji: nil)
    }

    /// A frozen request with its send order and the emoji to count once it succeeds.
    init(wireType: EventType, content: JSONObject, custody: FrozenCustody, emoji: FrozenEmojiUses?) {
        self.wireType = wireType
        self.content = content
        self.custody = custody
        self.emoji = emoji
    }

    /// Decodes `{"type", "content", "w"?, "emoji"?}` (`w` absent for a plaintext request).
    package init(json: JSONView) throws(JSONDecodingError) {
        wireType = try json.decode(EventType.self, at: "type")
        guard case .object(let object) = try json.member("content").value() else {
            throw SendText.violation("sync.send.frozenContent")
        }
        content = object
        custody = try json["w"].map { view throws(JSONDecodingError) in .watermark(try SendWatermark.decode(view)) } ?? .none
        emoji = try json["emoji"].map { view throws(JSONDecodingError) in try FrozenEmojiUses(json: view) }
    }

    /// Encodes `{"type", "content", "w"?, "emoji"?}`. Only `content` goes to the server.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [
            JSONObject.Member(key: "type", value: wireType.jsonValue()), JSONObject.Member(key: "content", value: .object(content)),
        ])
        if case .watermark(let watermark) = custody {
            object["w"] = SendWatermark.json(watermark)
        }
        if let emoji {
            object["emoji"] = emoji.jsonValue()
        }
        return .object(object)
    }
}

/// The emoji of a frozen send and the store commit that queued it on the user's send action.
struct FrozenEmojiUses: Sendable, Equatable, JSONCodable {
    /// Each distinct emoji in the order it appears in the send.
    let values: [RecentEmoji]
    /// The commit that created the outgoing row, before preparing the send.
    let commit: Int64
    /// The order of sends imported at the same commit.
    let sequence: Int64

    /// The uses captured when freezing a send that was queued at `commit`.
    init(values: [RecentEmoji], commit: Int64, sequence: Int64) {
        self.values = values
        self.commit = commit
        self.sequence = sequence
    }

    /// Decodes the private metadata carried with the request.
    init(json: JSONView) throws(JSONDecodingError) {
        values = try json.member("uses").elements().map { view throws(JSONDecodingError) in try RecentEmoji(json: view) }
        commit = try json.decode(Int64.self, at: "at")
        sequence = try json.decode(Int64.self, at: "seq")
    }

    /// Encodes the uses and their commit, for storage in the sealed intent.
    func jsonValue() -> JSONValue {
        ["uses": .array(values.map { $0.jsonValue() }), "at": .number(JSONNumber(commit)), "seq": .number(JSONNumber(sequence))]
    }
}

/// Whether a frozen request carries outbound crypto output (DC 12.2).
package enum FrozenCustody: Sendable, Equatable {
    /// Plaintext: nothing waits for the custody mirror.
    case none
    /// Ciphertext produced in a transaction with this watermark: the `PUT` waits until the mirror holds it.
    case watermark(CustodyWatermark)
}

