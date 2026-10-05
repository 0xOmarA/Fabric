package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The persisted state of one `sync.repairRoom` intent (DC 6.9): the room, the anomaly that asked for the
/// repair, and where the repair stands, with everything a resumed step needs (the capture it checks, the
/// snapshot's issuing commit and cursor, the next projection to rebuild).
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
    /// Where the repair stands.
    package let progress: RepairProgress

    /// A new repair of `room` for `reason`.
    package init(intent: IntentID, room: RoomId, reason: RoomAnomaly) {
        self.init(intent: intent, room: room, reason: reason, progress: .capturing)
    }

    /// A payload from its parts.
    init(intent: IntentID, room: RoomId, reason: RoomAnomaly, progress: RepairProgress) {
        self.intent = intent
        self.room = room
        self.reason = reason
        self.progress = progress
    }

    /// Decodes `{intent, room, reason, progress}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let code = try json.decode(Int64.self, at: "reason")
        guard let reason = RoomAnomaly(rawValue: code) else {
            throw TaggedJSON.violation("repairReason")
        }
        self.init(
            intent: try IntentIDText.decode(json.member("intent")), room: try json.decode(RoomId.self, at: "room"), reason: reason,
            progress: try json.decode(RepairProgress.self, at: "progress"))
    }

    /// Encodes `{intent, room, reason, progress}`.
    package func jsonValue() -> JSONValue {
        [
            "intent": .string(intent.description), "room": room.jsonValue(), "reason": .number(JSONNumber(reason.rawValue)),
            "progress": progress.jsonValue(),
        ]
    }

    /// The same repair at another point.
    func at(_ progress: RepairProgress) -> RepairRoomPayload {
        RepairRoomPayload(intent: intent, room: room, reason: reason, progress: progress)
    }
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
    /// `rebuild` comes next, for the projection at this index of the registry's run order.
    case rebuilding(RepairCapture, next: Int)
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
        case ("rebuilding", 2):
            let next = try tagged.parts[1].int64()
            guard next >= 0, next <= Int64(Int32.max) else {
                throw tagged.unknown()
            }
            self = .rebuilding(try RepairCapture(json: tagged.parts[0]), next: Int(next))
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
        case .rebuilding(let capture, let next): ["rebuilding", capture.jsonValue(), .number(JSONNumber(Int64(next)))]
        case .verifying(let capture): ["verifying", capture.jsonValue()]
        }
    }
}

/// What a repair's `capture` recorded: the snapshot capture, and the consecutive unsuccessful repairs before
/// this one, which `verify` counts on.
package struct RepairCapture: Sendable, Hashable, JSONCodable {
    /// The room epoch and commit of the capture.
    package let snapshot: SnapshotCapture
    /// Consecutive repairs before this one that ended with the room still degraded.
    package let priorRepairs: Int64

    /// A capture from its parts.
    package init(snapshot: SnapshotCapture, priorRepairs: Int64) {
        self.snapshot = snapshot
        self.priorRepairs = priorRepairs
    }

    /// Decodes `{snapshot, priorRepairs}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        snapshot = try json.decode(SnapshotCapture.self, at: "snapshot")
        priorRepairs = try json.decode(Int64.self, at: "priorRepairs")
    }

    /// Encodes `{snapshot, priorRepairs}`.
    package func jsonValue() -> JSONValue {
        ["snapshot": snapshot.jsonValue(), "priorRepairs": .number(JSONNumber(priorRepairs))]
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
