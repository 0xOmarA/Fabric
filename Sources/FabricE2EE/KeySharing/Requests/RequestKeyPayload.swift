package import FabricCore
package import FabricJSON
package import FabricWork

/// The persisted state of one `e2ee.requestKey` intent (EI 1.22, 1.34): the session asked for and, once frozen,
/// the exact request every attempt repeats.
///
/// JSON form `{"session": id, "room": id, "request": id, "stage": "planned"}` or the same with
/// `"stage": "frozen", "frozen": {...}`.
package struct RequestKeyPayload: IntentPayload {
    /// The session asked for.
    package let session: MegolmSessionId
    /// Its room.
    package let room: RoomId
    /// The request ID, which the row and a later cancellation carry.
    package let requestID: String
    /// Whether the request is frozen.
    package let stage: ToDeviceStage

    /// A payload from its parts.
    package init(session: MegolmSessionId, room: RoomId, requestID: String, stage: ToDeviceStage) {
        self.session = session
        self.room = room
        self.requestID = requestID
        self.stage = stage
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        session = try json.decode(MegolmSessionId.self, at: "session")
        room = try json.decode(RoomId.self, at: "room")
        requestID = try json.decode(String.self, at: "request")
        switch try json.decode(String.self, at: "stage") {
        case "planned": stage = .planned
        case "frozen": stage = .frozen(try json.decode(FrozenToDevice.self, at: "frozen"))
        default: throw PayloadIDs.violation("e2ee.requestKey.stage")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [
            JSONObject.Member(key: "session", value: session.jsonValue()), JSONObject.Member(key: "room", value: room.jsonValue()),
            JSONObject.Member(key: "request", value: .string(requestID)),
        ])
        switch stage {
        case .planned:
            object["stage"] = "planned"
        case .frozen(let frozen):
            object["stage"] = "frozen"
            object["frozen"] = frozen.jsonValue()
        }
        return .object(object)
    }

    /// The same request at `stage`.
    func at(_ stage: ToDeviceStage) -> RequestKeyPayload {
        RequestKeyPayload(session: session, room: room, requestID: requestID, stage: stage)
    }
}

/// The steps of `e2ee.requestKey`.
package enum RequestKeyStep: String, IntentStep {
    /// Chooses the own cross-signed devices and freezes the request, then waits for the key (local).
    case freeze
    /// Waits 10 s for the key to arrive by itself, then `PUT /sendToDevice/m.room_key_request/{txnId}` (remote,
    /// observation).
    case send
    /// Waits `RequestKeyKind.answerWait` for the answer, then lets go of the request without sending anything (remote,
    /// observation).
    case answer
}
