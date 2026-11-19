package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The persisted state of one `sync.resolveSenders` intent: the room and where the resolution stands.
package struct ResolveSendersPayload: IntentPayload {
    /// The room.
    package let room: RoomId
    /// Where the resolution stands.
    package let progress: SenderProgress

    /// A payload from its parts.
    package init(room: RoomId, progress: SenderProgress) {
        self.room = room
        self.progress = progress
    }

    /// Decodes `{room, progress}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        progress = try json.decode(SenderProgress.self, at: "progress")
    }

    /// Encodes `{room, progress}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "progress": progress.jsonValue()]
    }

    /// The same resolution at another point.
    func at(_ progress: SenderProgress) -> ResolveSendersPayload {
        ResolveSendersPayload(room: room, progress: progress)
    }
}

/// Where a sender resolution stands.
package enum SenderProgress: Sendable, Hashable, JSONCodable {
    /// `plan` comes next.
    case planning
    /// `fetchMembers` comes next.
    case members(MemberFetchPlan)
    /// `fetchSender` comes next.
    case sender(SenderFetchPlan)
    /// A same-server nonmember mentioned in a synced message.
    case localProfile(UserId)

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "senderProgress")
        switch (tagged.tag, tagged.parts.count) {
        case ("planning", 0): self = .planning
        case ("members", 1): self = .members(try MemberFetchPlan(json: tagged.parts[0]))
        case ("localProfile", 1): self = .localProfile(try UserId(json: tagged.parts[0]))
        case ("sender", 1): self = .sender(try SenderFetchPlan(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .planning: ["planning"]
        case .members(let plan): ["members", plan.jsonValue()]
        case .sender(let plan): ["sender", plan.jsonValue()]
        case .localProfile(let user): ["localProfile", user.jsonValue()]
        }
    }
}

/// A whole member list read: the position it is read at and what the apply checks.
package struct MemberFetchPlan: Sendable, Hashable, JSONCodable {
    /// The stored position token, sent as `at` (absent while the stream awaits its skeleton).
    package let at: SyncToken?
    /// The commit at which the read was planned: stream keys written after it win.
    package let issuedAt: CommitSeq
    /// The room's epochs the apply requires unchanged.
    package let capture: MemberCapture

    /// A plan from its parts.
    package init(at: SyncToken?, issuedAt: CommitSeq, capture: MemberCapture) {
        self.at = at
        self.issuedAt = issuedAt
        self.capture = capture
    }

    /// The plan of a whole member list read of `room` now (DC 9.3, D12): the stored position token as `at` (none while
    /// the stream awaits its skeleton), the pending commit as the stream-wins bound, and the room's epochs; `nil` for a
    /// room without metadata, and while a stream delta of the room is being applied in state parts
    /// (`PartsCoverageStore.holds`): the position is still the one before the delta, so the answer would be older than
    /// the member keys the delta's earlier parts wrote, which a read planned after them does not keep (the stream-wins
    /// rule keeps only keys written after the plan). `sync.resolveSenders` and `sync.loadMembers` plan their reads with
    /// it: the first then reads its sender alone, the second waits for the commit that ends the parts
    /// (`StatePartsWait`) and plans then.
    static func planned(_ room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> MemberFetchPlan? {
        guard let capture = try MemberCapture.read(room, in: txn), try !PartsCoverageStore.holds(nid: room, in: txn) else {
            return nil
        }
        let at: SyncToken? =
            switch try txn.streamPosition() {
            case .stored(let record):
                switch record.phase {
                case .streaming(let token): token
                case .awaitingSkeleton: nil
                }
            case .notStarted: nil
            }
        return MemberFetchPlan(at: at, issuedAt: try PendingCommit.read(in: txn), capture: capture)
    }

    /// Decodes `{at?, issuedAt, roomEpoch, liveGapSeq}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        at = try json.decodeIfPresent(SyncToken.self, at: "at")
        issuedAt = try CommitText.decode(json, at: "issuedAt")
        capture = MemberCapture(roomEpoch: try json.decode(Int64.self, at: "roomEpoch"), liveGapSeq: try json.decode(Int64.self, at: "liveGapSeq"))
    }

    /// Encodes `{at?, issuedAt, roomEpoch, liveGapSeq}`.
    package func jsonValue() -> JSONValue {
        let members: [JSONObject.Member] =
            (at.map { [JSONObject.Member(key: "at", value: $0.jsonValue())] } ?? []) + [
                JSONObject.Member(key: "issuedAt", value: .number(JSONNumber(issuedAt.value))),
                JSONObject.Member(key: "roomEpoch", value: .number(JSONNumber(capture.roomEpoch))),
                JSONObject.Member(key: "liveGapSeq", value: .number(JSONNumber(capture.liveGapSeq))),
            ]
        return .object(JSONObject(members: members))
    }
}

/// One sender read.
package struct SenderFetchPlan: Sendable, Hashable, JSONCodable {
    /// The sender.
    package let user: UserId
    /// The commit at which the read was planned.
    package let issuedAt: CommitSeq

    /// A plan from its parts.
    package init(user: UserId, issuedAt: CommitSeq) {
        self.user = user
        self.issuedAt = issuedAt
    }

    /// Decodes `{user, issuedAt}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        user = try json.decode(UserId.self, at: "user")
        issuedAt = try CommitText.decode(json, at: "issuedAt")
    }

    /// Encodes `{user, issuedAt}`.
    package func jsonValue() -> JSONValue {
        ["user": user.jsonValue(), "issuedAt": .number(JSONNumber(issuedAt.value))]
    }
}

/// A room's `room_epoch` and `live_gap_seq` when a member list was requested (DC 6.7): either moving means a reset or
/// a non-contiguous batch came between, so the answer is stale.
package struct MemberCapture: Sendable, Hashable {
    /// `room_epoch`.
    package let roomEpoch: Int64
    /// `live_gap_seq`.
    package let liveGapSeq: Int64

    /// A capture from its parts.
    package init(roomEpoch: Int64, liveGapSeq: Int64) {
        self.roomEpoch = roomEpoch
        self.liveGapSeq = liveGapSeq
    }

    /// The capture of `room` now; `nil` for a room without metadata.
    static func read(_ room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> MemberCapture? {
        try txn.query(MemberCaptureQuery.ofRoom, room).first
    }

    /// Whether the answer of a whole member list read of `room` planned at `issuedAt` with `capture` may still be written
    /// and complete the list (DC 6.7): the room's epochs are the captured ones, and its member coverage was last written
    /// before the plan. A coverage written since says the store learned more about the list than the answer can hold:
    /// another read completed it, a stream delta marked it partial because its `state_after` lacked a member event of its
    /// own timeline (DC 6.10), or a delta began or finished its state parts (`RoomStateIngest`, `RoomIngest`). The answer
    /// is taken at the position stored when the read was planned, before that delta, so the read plans again. No read is
    /// planned while a delta's parts are applied (`MemberFetchPlan.planned`, `SendGate`).
    static func admits(_ capture: MemberCapture, issuedAt: CommitSeq, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard let current = try txn.query(MemberReadFenceQuery.ofRoom, room).first else {
            return false
        }
        return current.capture == capture && current.coverageCommit <= issuedAt.value
    }

    /// Whether the room's member list was marked partial after `issuedAt`: a snapshot fetched then cannot prove it
    /// complete (DC 6.7), since the stream showed after the fetch that the list misses a member event (DC 6.10), or applied
    /// a delta's state parts. A list marked complete since says nothing against the snapshot.
    static func markedPartial(after issuedAt: CommitSeq, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard let current = try txn.query(MemberReadFenceQuery.ofRoom, room).first else {
            return false
        }
        return current.partial && current.coverageCommit > issuedAt.value
    }
}

/// A room's capture with its member coverage.
private struct MemberReadFence: SQLRowDecodable {
    /// `room_epoch` and `live_gap_seq`.
    let capture: MemberCapture
    /// Whether `member_coverage` is partial.
    let partial: Bool
    /// `member_coverage_commit`.
    let coverageCommit: Int64

    /// Decodes `room_epoch, live_gap_seq, member_coverage, member_coverage_commit`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        capture = MemberCapture(roomEpoch: try row.int64(0), liveGapSeq: try row.int64(1))
        partial = try row.code(MemberCoverage.self, 2) == .partial
        coverageCommit = try row.int64(3)
    }
}

/// Decodes the two columns.
extension MemberCapture: SQLRowDecodable {
    /// Decodes `room_epoch, live_gap_seq`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        roomEpoch = try row.int64(0)
        liveGapSeq = try row.int64(1)
    }
}

/// Commit counters in payloads.
private enum CommitText {
    /// The counter at `key`.
    static func decode(_ json: JSONView, at key: JSONKey) throws(JSONDecodingError) -> CommitSeq {
        do {
            return try CommitSeq(try json.decode(Int64.self, at: key))
        } catch {
            throw TaggedJSON.violation("senderCommit")
        }
    }
}

/// Reads a room's capture with its member coverage.
private enum MemberReadFenceQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The capture and the coverage.
    typealias Row = MemberReadFence

    /// The SQL.
    var sql: StaticString { "SELECT room_epoch, live_gap_seq, member_coverage, member_coverage_commit FROM room_meta WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads a room's capture.
private enum MemberCaptureQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The capture.
    typealias Row = MemberCapture

    /// The SQL.
    var sql: StaticString { "SELECT room_epoch, live_gap_seq FROM room_meta WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
