package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricWork

/// The persisted state of one `e2ee.backupFetch` intent (EI 1.27): the session, its room, the version it is
/// fetched from and, once answered, what the backup held.
///
/// JSON form `{"session": id, "room": id, "version": v, "stage": "planned"}`, or with `"stage": "answered"`
/// and `"answer": {"copy": {...key backup data...}}` or `"answer": {"absent": true}`.
package struct BackupFetchPayload: IntentPayload {
    /// The session.
    package let session: MegolmSessionId
    /// Its room.
    package let room: RoomId
    /// The version fetched from.
    package let version: BackupVersion
    /// Whether the backup answered.
    package let stage: BackupFetchStage

    /// A payload from its parts.
    package init(session: MegolmSessionId, room: RoomId, version: BackupVersion, stage: BackupFetchStage) {
        self.session = session
        self.room = room
        self.version = version
        self.stage = stage
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        session = try json.decode(MegolmSessionId.self, at: "session")
        room = try json.decode(RoomId.self, at: "room")
        version = try BackupVersion(try json.decode(String.self, at: "version"))
        switch try json.decode(String.self, at: "stage") {
        case "planned":
            stage = .planned
        case "answered":
            let answer = try json.member("answer")
            stage = .answered(answer["copy"] == nil ? .notInBackup : .copy(try answer.decode(KeyBackupData.self, at: "copy")))
        default:
            throw PayloadIDs.violation("e2ee.backupFetch.stage")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [
            JSONObject.Member(key: "session", value: session.jsonValue()), JSONObject.Member(key: "room", value: room.jsonValue()),
            JSONObject.Member(key: "version", value: .string(version.rawValue)),
        ])
        switch stage {
        case .planned:
            object["stage"] = "planned"
        case .answered(.copy(let data)):
            object["stage"] = "answered"
            object["answer"] = ["copy": data.jsonValue()]
        case .answered(.notInBackup):
            object["stage"] = "answered"
            object["answer"] = ["absent": true]
        }
        return .object(object)
    }

    /// The same fetch at `stage`.
    func at(_ stage: BackupFetchStage) -> BackupFetchPayload {
        BackupFetchPayload(session: session, room: room, version: version, stage: stage)
    }
}

/// Whether a fetch was answered.
package enum BackupFetchStage: Sendable, Equatable {
    /// Not yet.
    case planned
    /// The backup answered this.
    case answered(BackupFetchAnswer)
}

/// What the backup held for one session.
package enum BackupFetchAnswer: Sendable, Equatable {
    /// The encrypted copy.
    case copy(KeyBackupData)
    /// No copy (`M_NOT_FOUND`, or the version is no longer current).
    case notInBackup
}

/// The steps of `e2ee.backupFetch`.
package enum BackupFetchStep: String, IntentStep {
    /// `GET /room_keys/keys/{roomId}/{sessionId}` (remote).
    case fetch
    /// Merges the copy or classifies the waiting events again (local).
    case settle
}
