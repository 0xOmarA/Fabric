package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The persisted state of one `e2ee.sendToDevice` intent (EI 1.15, 1.34): the message to send and, once
/// `freeze` ran, the exact request every attempt repeats.
///
/// JSON form `{"batch": hex, "trace": hex, "message": {...}, "stage": "planned"}` or the same with
/// `"stage": "frozen", "frozen": {...}`. `batch` is the intent's own ID: `key_share.batch_id` names it, and
/// the recording transaction marks the shares it carried as sent.
package struct SendToDevicePayload: IntentPayload {
    /// The intent's ID, which `key_share.batch_id` names.
    package let batch: IntentID
    /// The trace carried inside every encrypted payload (`app.fabric.trace`, backbone 7.4).
    package let trace: TraceID
    /// What is sent.
    package let message: ToDeviceMessage
    /// Whether the request is frozen.
    package let stage: ToDeviceStage

    /// A payload from its parts.
    package init(batch: IntentID, trace: TraceID, message: ToDeviceMessage, stage: ToDeviceStage) {
        self.batch = batch
        self.trace = trace
        self.message = message
        self.stage = stage
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        batch = try PayloadIDs.intent(try json.decode(String.self, at: "batch"))
        trace = try PayloadIDs.trace(try json.decode(String.self, at: "trace"))
        message = try json.decode(ToDeviceMessage.self, at: "message")
        switch try json.decode(String.self, at: "stage") {
        case "planned": stage = .planned
        case "frozen": stage = .frozen(try json.decode(FrozenToDevice.self, at: "frozen"))
        default: throw PayloadIDs.violation("e2ee.sendToDevice.stage")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [
            JSONObject.Member(key: "batch", value: .string(batch.description)),
            JSONObject.Member(key: "trace", value: .string(trace.description)),
            JSONObject.Member(key: "message", value: message.jsonValue()),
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
}

/// What an `e2ee.sendToDevice` intent sends.
package enum ToDeviceMessage: Sendable, Hashable, JSONCodable {
    /// One event Olm-encrypted for each recipient (room keys, forwards, secrets, dummies): `type` and `content`
    /// are the inner event's.
    case encrypted(type: EventType, content: JSONValue, recipients: [ToDeviceRecipient])
    /// Plaintext events (withheld notices, key and secret requests, verification messages), each with its
    /// own content per device (`*` addresses every device of a user).
    case plaintext(type: EventType, messages: [PlaintextToDevice])

    /// Decodes `{"kind": "olm", ...}` or `{"kind": "plain", ...}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let type = try json.decode(EventType.self, at: "type")
        switch try json.decode(String.self, at: "kind") {
        case "olm":
            self = .encrypted(
                type: type, content: try json.member("content").value(),
                recipients: try json.member("recipients").elements().map { view throws(JSONDecodingError) in
                    try ToDeviceRecipient(json: view)
                })
        case "plain":
            self = .plaintext(
                type: type,
                messages: try json.member("messages").elements().map { view throws(JSONDecodingError) in
                    try PlaintextToDevice(json: view)
                })
        default:
            throw PayloadIDs.violation("e2ee.sendToDevice.kind")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .encrypted(let type, let content, let recipients):
            ["kind": "olm", "type": type.jsonValue(), "content": content, "recipients": .array(recipients.map { $0.jsonValue() })]
        case .plaintext(let type, let messages):
            ["kind": "plain", "type": type.jsonValue(), "messages": .array(messages.map { $0.jsonValue() })]
        }
    }
}

/// One plaintext to-device event for one device, or for every device of a user.
package struct PlaintextToDevice: Sendable, Hashable, JSONCodable {
    /// The user.
    package let user: UserId
    /// The device.
    package let target: DeviceTarget
    /// The event content.
    package let content: JSONValue

    /// A message from its parts.
    package init(user: UserId, target: DeviceTarget, content: JSONValue) {
        self.user = user
        self.target = target
        self.content = content
    }

    /// Decodes `{"user": id, "device": id or "*", "content": {...}}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        user = try json.decode(UserId.self, at: "user")
        target = try DeviceTarget(wire: try json.decode(String.self, at: "device"))
        content = try json.member("content").value()
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["user": user.jsonValue(), "device": .string(target.wire), "content": content]
    }
}

/// The device part of a to-device address.
package enum DeviceTarget: Sendable, Hashable {
    /// One device.
    case device(DeviceId)
    /// Every device of the user (`*`).
    case allDevices

    /// Parses the wire form.
    init(wire: String) throws(JSONDecodingError) {
        if wire == "*" {
            self = .allDevices
            return
        }
        guard let device = try? DeviceId(wire) else {
            throw PayloadIDs.violation("e2ee.sendToDevice.device")
        }
        self = .device(device)
    }

    /// The wire form.
    var wire: String {
        switch self {
        case .device(let device): device.rawValue
        case .allDevices: "*"
        }
    }
}

/// Whether a to-device request is frozen.
package enum ToDeviceStage: Sendable, Hashable {
    /// `freeze` has not run.
    case planned
    /// The request every attempt repeats.
    case frozen(FrozenToDevice)
}

/// A frozen `PUT /sendToDevice` request.
package struct FrozenToDevice: Sendable, Hashable, JSONCodable {
    /// The wire event type: `m.room.encrypted` for Olm messages, the event's own type for plaintext.
    package let eventType: EventType
    /// The transaction ID the server deduplicates by.
    package let transaction: TransactionId
    /// The exact body `{"messages": {...}}`.
    package let body: JSONValue
    /// The custody watermark the request waits for when it carries Olm output.
    package let output: OutputWatermark

    /// A frozen request from its parts.
    package init(eventType: EventType, transaction: TransactionId, body: JSONValue, output: OutputWatermark) {
        self.eventType = eventType
        self.transaction = transaction
        self.body = body
        self.output = output
    }

    /// Decodes `{"type": t, "txn": id, "body": {...}, "w": n?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        eventType = try json.decode(EventType.self, at: "type")
        transaction = try json.decode(TransactionId.self, at: "txn")
        body = try json.member("body").value()
        output =
            switch json["w"] {
            case .some(let view): .committed(try CustodyWatermark(payload: view))
            case .none: .noOutboundOutput
            }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [
            JSONObject.Member(key: "type", value: eventType.jsonValue()),
            JSONObject.Member(key: "txn", value: transaction.jsonValue()),
            JSONObject.Member(key: "body", value: body),
        ])
        if case .committed(let watermark) = output {
            object["w"] = watermark.json
        }
        return .object(object)
    }
}

/// The steps of `e2ee.sendToDevice`.
package enum SendToDeviceStep: String, IntentStep {
    /// Encrypts (or takes the plaintext) and freezes the request (local, freezing).
    case freeze
    /// `PUT /sendToDevice` with the frozen request (remote).
    case send
}

/// Identifier text inside E2EE payloads: 32 lowercase hex digits, the form `IntentID` and `TraceID` print.
enum PayloadIDs {
    /// An intent ID from its hex text.
    static func intent(_ text: String) throws(JSONDecodingError) -> IntentID {
        let decoded = try bytes(text, rule: "e2ee.payload.intentID")
        do {
            return try IntentID(bytes: decoded)
        } catch {
            throw violation("e2ee.payload.intentID")
        }
    }

    /// A trace ID from its hex text.
    static func trace(_ text: String) throws(JSONDecodingError) -> TraceID {
        let decoded = try bytes(text, rule: "e2ee.payload.traceID")
        do {
            return try TraceID(bytes: decoded)
        } catch {
            throw violation("e2ee.payload.traceID")
        }
    }

    /// A constraint violation named `rule`.
    static func violation(_ rule: String) -> JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: rule)))
    }

    /// The 16 bytes of 32 hex digits.
    private static func bytes(_ text: String, rule: String) throws(JSONDecodingError) -> [UInt8] {
        let digits = Array(text.utf8)
        guard digits.count == 32 else {
            throw violation(rule)
        }
        let bytes = stride(from: 0, to: 32, by: 2).compactMap { offset in
            UInt8(String(decoding: digits[offset..<offset + 2], as: UTF8.self), radix: 16)
        }
        guard bytes.count == 16 else {
            throw violation(rule)
        }
        return bytes
    }
}
