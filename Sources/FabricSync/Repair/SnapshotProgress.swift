package import FabricCore
package import FabricJSON
internal import FabricStore

/// What a repair or a state refresh recorded at its `capture` step (DC 6.9), checked by every later local step
/// (backbone 6.3): work for a room whose `room_epoch` moved on is stale.
package struct SnapshotCapture: Sendable, Hashable, JSONCodable {
    /// The room's `room_epoch` after the capture.
    package let roomEpoch: RoomEpoch
    /// The capture's commit; quarantined deltas after it belong to a later repair.
    package let commit: CommitSeq

    /// A capture from its parts.
    package init(roomEpoch: RoomEpoch, commit: CommitSeq) {
        self.roomEpoch = roomEpoch
        self.commit = commit
    }

    /// Decodes `{roomEpoch, commit}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        do {
            roomEpoch = try RoomEpoch(try json.decode(Int64.self, at: "roomEpoch"))
            commit = try CommitSeq(try json.decode(Int64.self, at: "commit"))
        } catch {
            throw TaggedJSON.violation("snapshotCapture")
        }
    }

    /// Encodes `{roomEpoch, commit}`.
    package func jsonValue() -> JSONValue {
        ["roomEpoch": .number(JSONNumber(roomEpoch.value)), "commit": .number(JSONNumber(commit.value))]
    }
}

/// How far the chunks of one fetched snapshot have been applied (DC 6.9 `applyState`).
package struct SnapshotApplication: Sendable, Hashable, JSONCodable {
    /// The commit at which `GET /state` was issued: keys the stream wrote after it keep the stream's value.
    package let issuedAt: CommitSeq
    /// Which chunks have committed.
    package let phase: SnapshotPhase

    /// A snapshot fetched at `issuedAt` with no chunk applied.
    package init(issuedAt: CommitSeq) {
        self.init(issuedAt: issuedAt, phase: .notStarted)
    }

    /// An application from its parts.
    init(issuedAt: CommitSeq, phase: SnapshotPhase) {
        self.issuedAt = issuedAt
        self.phase = phase
    }

    /// Decodes `{issuedAt, phase}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        do {
            issuedAt = try CommitSeq(try json.decode(Int64.self, at: "issuedAt"))
        } catch {
            throw TaggedJSON.violation("snapshotIssuedAt")
        }
        phase = try json.decode(SnapshotPhase.self, at: "phase")
    }

    /// Encodes `{issuedAt, phase}`.
    package func jsonValue() -> JSONValue {
        ["issuedAt": .number(JSONNumber(issuedAt.value)), "phase": phase.jsonValue()]
    }

    /// The cursor of the next chunk.
    var cursor: SpillCursor {
        switch phase {
        case .notStarted: .start
        case .started(_, let offset): SpillCursor(offset: offset)
        }
    }

    /// The position of the next chunk for the state writer.
    var nextChunk: SnapshotChunkPosition {
        switch phase {
        case .notStarted: .first
        case .started: .subsequent
        }
    }

    /// The application after a batch that ended at `end` was written in a transaction whose commit is `commit`: that
    /// commit is the first chunk's when no chunk had committed before.
    func applied(through end: SpillCursor, committing commit: CommitSeq) -> StartedApplication {
        let firstChunk: CommitSeq =
            switch phase {
            case .notStarted: commit
            case .started(let first, _): first
            }
        return StartedApplication(issuedAt: issuedAt, firstChunk: firstChunk, cursor: end)
    }
}

/// A snapshot application with at least one batch written, so its first chunk's commit is known (the finish deletes
/// keys written before it).
struct StartedApplication: Sendable, Hashable {
    /// The commit at which `GET /state` was issued.
    let issuedAt: CommitSeq
    /// The commit of the snapshot's first chunk.
    let firstChunk: CommitSeq
    /// The start of the next record to apply.
    let cursor: SpillCursor

    /// The persisted form.
    var application: SnapshotApplication {
        SnapshotApplication(issuedAt: issuedAt, phase: .started(firstChunk: firstChunk, offset: cursor.offset))
    }
}

/// Whether a snapshot's first chunk has committed.
package enum SnapshotPhase: Sendable, Hashable, JSONCodable {
    /// No chunk yet: the next one is the first.
    case notStarted
    /// The first chunk committed at this commit (the finish deletes keys written before it), and the next
    /// chunk starts at this byte offset of the spill file.
    case started(firstChunk: CommitSeq, offset: UInt64)

    /// Decodes `["notStarted"]` or `["started", commit, offset]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "snapshotPhase")
        switch (tagged.tag, tagged.parts.count) {
        case ("notStarted", 0):
            self = .notStarted
        case ("started", 2):
            let offset = try tagged.parts[1].int64()
            guard offset >= 0 else {
                throw tagged.unknown()
            }
            do {
                self = .started(firstChunk: try CommitSeq(try tagged.parts[0].int64()), offset: UInt64(offset))
            } catch {
                throw tagged.unknown()
            }
        default:
            throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .notStarted: ["notStarted"]
        case .started(let commit, let offset): ["started", .number(JSONNumber(commit.value)), .number(JSONNumber(Int64(clamping: offset)))]
        }
    }
}
