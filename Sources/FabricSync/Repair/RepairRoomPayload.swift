package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The persisted state of one `sync.repairRoom` intent (DC 6.9): the room, the anomaly that asked for the
/// repair, which pass of the intent runs, and where the repair stands, with everything a resumed step needs
/// (the capture it checks, the snapshot's issuing commit and cursor, the projection being rebuilt and its
/// rebuild cursor).
///
/// ```swift
/// let payload = RepairRoomPayload(intent: id, room: room, reason: .quarantined)
/// ```
package struct RepairRoomPayload: IntentPayload {
    /// The intent's own ID, which names its spill file (a kind is never told the ID of the intent it runs).
    package let intent: IntentID
    /// The room.
    package let room: RoomId
    /// The anomaly that asked for the repair.
    package let reason: RoomAnomaly
    /// The intent's pass: a pass that ends with the room still degraded may be followed by one more.
    package let pass: RepairPass
    /// Where the repair stands.
    package let progress: RepairProgress

    /// A new repair of `room` for `reason`.
    package init(intent: IntentID, room: RoomId, reason: RoomAnomaly) {
        self.init(intent: intent, room: room, reason: reason, pass: .first, progress: .capturing)
    }

    /// A payload from its parts.
    init(intent: IntentID, room: RoomId, reason: RoomAnomaly, pass: RepairPass, progress: RepairProgress) {
        self.intent = intent
        self.room = room
        self.reason = reason
        self.pass = pass
        self.progress = progress
    }

    /// Decodes `{intent, room, reason, pass, progress}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let code = try json.decode(Int64.self, at: "reason")
        guard let reason = RoomAnomaly(rawValue: code) else {
            throw TaggedJSON.violation("repairReason")
        }
        guard let pass = RepairPass(rawValue: try json.decode(String.self, at: "pass")) else {
            throw TaggedJSON.violation("repairPass")
        }
        self.init(
            intent: try IntentIDText.decode(json.member("intent")), room: try json.decode(RoomId.self, at: "room"), reason: reason,
            pass: pass, progress: try json.decode(RepairProgress.self, at: "progress"))
    }

    /// Encodes `{intent, room, reason, pass, progress}`.
    package func jsonValue() -> JSONValue {
        [
            "intent": .string(intent.description), "room": room.jsonValue(), "reason": .number(JSONNumber(reason.rawValue)),
            "pass": .string(pass.rawValue), "progress": progress.jsonValue(),
        ]
    }

    /// The same repair at another point.
    func at(_ progress: RepairProgress) -> RepairRoomPayload {
        RepairRoomPayload(intent: intent, room: room, reason: reason, pass: pass, progress: progress)
    }

    /// The intent's next pass, starting at `capture`.
    func repeated() -> RepairRoomPayload {
        RepairRoomPayload(intent: intent, room: room, reason: reason, pass: .again, progress: .capturing)
    }
}

/// Which pass of its intent a repair runs (DC 6.9 `verify`): the first pass may be followed by one more when
/// its `verify` finds the room still degraded and automatic repair has not stopped, the second never is, so an
/// intent whose passes keep finding different anomalies still ends.
package enum RepairPass: String, Sendable, Hashable {
    /// The intent's first pass.
    case first
    /// The pass that follows an unsuccessful first pass; it is the intent's last.
    case again
}

/// Where a repair stands; each case belongs to one step (DC 6.9's table).
package enum RepairProgress: Sendable, Hashable, JSONCodable {
    /// `capture` comes next.
    case capturing
    /// `fetchState` comes next.
    case fetching(RepairCapture)
    /// `applyState` comes next, with the snapshot's progress.
    case applying(RepairCapture, SnapshotApplication)
    /// `replay` comes next.
    case replaying(RepairCapture)
    /// `rebuild` comes next, at this projection and position.
    case rebuilding(RepairCapture, RebuildProgress)
    /// `verify` comes next.
    case verifying(RepairCapture)

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "repairProgress")
        switch (tagged.tag, tagged.parts.count) {
        case ("capturing", 0): self = .capturing
        case ("fetching", 1): self = .fetching(try RepairCapture(json: tagged.parts[0]))
        case ("applying", 2): self = .applying(try RepairCapture(json: tagged.parts[0]), try SnapshotApplication(json: tagged.parts[1]))
        case ("replaying", 1): self = .replaying(try RepairCapture(json: tagged.parts[0]))
        case ("rebuilding", 2): self = .rebuilding(try RepairCapture(json: tagged.parts[0]), try RebuildProgress(json: tagged.parts[1]))
        case ("verifying", 1): self = .verifying(try RepairCapture(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .capturing: ["capturing"]
        case .fetching(let capture): ["fetching", capture.jsonValue()]
        case .applying(let capture, let application): ["applying", capture.jsonValue(), application.jsonValue()]
        case .replaying(let capture): ["replaying", capture.jsonValue()]
        case .rebuilding(let capture, let progress): ["rebuilding", capture.jsonValue(), progress.jsonValue()]
        case .verifying(let capture): ["verifying", capture.jsonValue()]
        }
    }
}

/// What a repair's `capture` recorded: the snapshot capture, and the room's recorded anomaly with the
/// consecutive unsuccessful repairs that ended with it, which `verify` counts on.
package struct RepairCapture: Sendable, Hashable, JSONCodable {
    /// The room epoch and commit of the capture.
    package let snapshot: SnapshotCapture
    /// The room's anomaly and its unsuccessful repairs at the capture; `nil` for a room that was healthy.
    package let prior: UnsuccessfulRepairs?

    /// A capture from its parts.
    package init(snapshot: SnapshotCapture, prior: UnsuccessfulRepairs?) {
        self.snapshot = snapshot
        self.prior = prior
    }

    /// Decodes `{snapshot, prior}`, `prior` absent for a healthy room.
    package init(json: JSONView) throws(JSONDecodingError) {
        snapshot = try json.decode(SnapshotCapture.self, at: "snapshot")
        prior = try json.decodeIfPresent(UnsuccessfulRepairs.self, at: "prior")
    }

    /// Encodes `{snapshot, prior}`.
    package func jsonValue() -> JSONValue {
        switch prior {
        case .none: ["snapshot": snapshot.jsonValue()]
        case .some(let prior): ["snapshot": snapshot.jsonValue(), "prior": prior.jsonValue()]
        }
    }

    /// The consecutive unsuccessful repairs once this one ends with `anomaly` still present: one more when the
    /// room's recorded anomaly is the same (DC 6.9 "a second consecutive repair with the same anomaly"), and
    /// this repair alone when the anomaly changed, the way `RoomAnomalies.report` restarts the count for a new
    /// reason.
    func repairs(endingWith anomaly: RoomAnomaly) -> Int64 {
        switch prior {
        case .some(let prior) where prior.anomaly == anomaly:
            let next = prior.count.addingReportingOverflow(1)
            return next.overflow ? prior.count : next.partialValue
        case .some, .none:
            return 1
        }
    }
}

/// A room's recorded anomaly and the consecutive repairs that ended with it still present (`room_health`'s
/// `reason` and `repairs`).
package struct UnsuccessfulRepairs: Sendable, Hashable, JSONCodable {
    /// The recorded anomaly.
    package let anomaly: RoomAnomaly
    /// The consecutive repairs that ended with it.
    package let count: Int64

    /// A record from its parts.
    package init(anomaly: RoomAnomaly, count: Int64) {
        self.anomaly = anomaly
        self.count = count
    }

    /// Decodes `{anomaly, count}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let anomaly = RoomAnomaly(rawValue: try json.decode(Int64.self, at: "anomaly")) else {
            throw TaggedJSON.violation("repairAnomaly")
        }
        self.anomaly = anomaly
        count = try json.decode(Int64.self, at: "count")
    }

    /// Encodes `{anomaly, count}`.
    package func jsonValue() -> JSONValue {
        ["anomaly": .number(JSONNumber(anomaly.rawValue)), "count": .number(JSONNumber(count))]
    }
}

/// How far a repair's `rebuild` step has come: the projection being rebuilt, by its index in the registry's run
/// order, and where its rebuild of the room stands. A `ChunkedRoomRebuild` projection's cursor is kept as the
/// JSON it encodes to, so one payload type holds every projection's cursor; any other projection is rebuilt in
/// one transaction and is always at `.start`.
package struct RebuildProgress: Sendable, Hashable, JSONCodable {
    /// The index of the projection being rebuilt; the count of projections means every rebuild finished.
    package let projection: Int
    /// Where the projection's rebuild of the room stands.
    package let position: RoomRebuildPosition<JSONValue>

    /// The first projection, not started.
    static let first = RebuildProgress(projection: 0, position: .start)

    /// Progress from its parts.
    init(projection: Int, position: RoomRebuildPosition<JSONValue>) {
        self.projection = projection
        self.position = position
    }

    /// Decodes `{projection, position}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let index = try json.decode(Int64.self, at: "projection")
        guard index >= 0, index <= Int64(Int32.max) else {
            throw TaggedJSON.violation("rebuildProgress")
        }
        projection = Int(index)
        position = try json.decode(RoomRebuildPosition<JSONValue>.self, at: "position")
    }

    /// Encodes `{projection, position}`.
    package func jsonValue() -> JSONValue {
        ["projection": .number(JSONNumber(Int64(projection))), "position": position.jsonValue()]
    }

    /// The same projection, resumed at `cursor`.
    func resumed(at cursor: JSONValue) -> RebuildProgress {
        RebuildProgress(projection: projection, position: .resume(cursor))
    }

    /// The next projection, not started; `projection` is below the projection count, so it never overflows.
    func nextProjection() -> RebuildProgress {
        RebuildProgress(projection: projection + 1, position: .start)
    }
}

/// The steps of `sync.repairRoom` (DC 6.9). There is no `fetchLatest`: repair never places events, so no page
/// fetched before interleaved sync commits is ever spliced at the live end (attack R3-INTEGRITY-02).
package enum RepairStep: String, IntentStep {
    /// Records the room's epoch (bumping it) and marks the room `repairing`.
    case capture
    /// `GET /rooms/{roomId}/state` into the spill file.
    case fetchState
    /// One chunk of the snapshot, repeated.
    case applyState
    /// The room's `quarantine_item` rows through their normal paths.
    case replay
    /// One projection's rebuild of the room, repeated.
    case rebuild
    /// The detectors again; the quarantine rows go when none fires.
    case verify
}

/// The responses of the repair's one remote step.
package enum RepairResponse: Sendable, Equatable {
    /// `fetchState` spilled the snapshot.
    case snapshot(SnapshotApplication)
    /// `fetchState` was refused for good.
    case rejected(ErrorCode)
}
