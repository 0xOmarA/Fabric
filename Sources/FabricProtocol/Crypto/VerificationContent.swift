package import FabricCore
package import FabricJSON

/// The content of an `m.key.verification.*` event, sent to a device or in a room (spec
/// `end_to_end_encryption.md`, EI 1.4).
///
/// The event type decides the body, so decoding takes the type: `init(type:json:)`. Every event is tied to
/// its verification by a `route`, and a content that names neither a transaction nor a request event does
/// not decode, because the state machine could not place it.
package struct VerificationContent: Sendable, Hashable {
    /// How the event is tied to its verification flow.
    package var route: VerificationRoute
    /// What the event says.
    package var body: VerificationBody
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A verification content.
    package init(route: VerificationRoute, body: VerificationBody, extensions: JSONObject = JSONObject()) {
        self.route = route
        self.body = body
        self.extensions = extensions
    }

    /// Decodes the content of an event of `type`.
    package init(type: VerificationEventType, json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        route = try VerificationRoute.read(from: &fields)
        body = try VerificationBody.read(type: type, from: &fields)
        extensions = try fields.extensions()
    }

    /// The event type this content belongs to.
    package var type: VerificationEventType {
        body.type
    }

    /// Encodes the content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        route.write(into: &writer)
        body.write(into: &writer)
        return writer.finish(extensions: extensions)
    }
}

/// How a verification event names its flow: a transaction ID for to-device events, or the request event
/// for in-room events.
package enum VerificationRoute: Sendable, Hashable {
    /// A to-device flow, named by `transaction_id`.
    case toDevice(transactionId: String)
    /// An in-room flow, named by the `m.reference` relation to the request event.
    case inRoom(requestEventId: EventId)

    /// Reads the route; `transaction_id` wins when both are present, and the unused one stays in the
    /// extensions.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> VerificationRoute {
        if let transactionId = fields.lenient("transaction_id", as: String.self) {
            return .toDevice(transactionId: transactionId)
        }
        guard let relation = fields.peek("m.relates_to", as: RelatesToContent.self),
            relation.relationType == .reference, let requestEventId = relation.eventId
        else {
            throw JSONDecodingError(.missingKey("transaction_id"))
        }
        fields.take("m.relates_to")
        return .inRoom(requestEventId: requestEventId)
    }

    /// Writes the route member.
    fileprivate func write(into writer: inout ContentWriter) {
        switch self {
        case .toDevice(let transactionId):
            writer.write("transaction_id", transactionId)
        case .inRoom(let requestEventId):
            writer.write("m.relates_to", RelatesToContent(relationType: .reference, eventId: requestEventId))
        }
    }
}

/// The type of a verification event.
package enum VerificationEventType: Sendable, Hashable, CaseIterable {
    /// `m.key.verification.request`.
    case request
    /// `m.key.verification.ready`.
    case ready
    /// `m.key.verification.start`.
    case start
    /// `m.key.verification.accept`.
    case accept
    /// `m.key.verification.key`.
    case key
    /// `m.key.verification.mac`.
    case mac
    /// `m.key.verification.done`.
    case done
    /// `m.key.verification.cancel`.
    case cancel

    /// The event type string.
    package var wireValue: String {
        switch self {
        case .request: "m.key.verification.request"
        case .ready: "m.key.verification.ready"
        case .start: "m.key.verification.start"
        case .accept: "m.key.verification.accept"
        case .key: "m.key.verification.key"
        case .mac: "m.key.verification.mac"
        case .done: "m.key.verification.done"
        case .cancel: "m.key.verification.cancel"
        }
    }

    /// The type named by an event type string, or `nil` when it is not a verification event.
    package init?(wireValue: String) {
        guard let match = Self.allCases.first(where: { $0.wireValue == wireValue }) else {
            return nil
        }
        self = match
    }
}

/// What a verification event says.
package enum VerificationBody: Sendable, Hashable {
    /// A request to verify.
    case request(VerificationRequest)
    /// Agreement to verify, with the methods both sides support.
    case ready(VerificationReady)
    /// Start of one method.
    case start(VerificationStart)
    /// SAS: the accepting side's choices and commitment.
    case accept(SasAccept)
    /// SAS: an ephemeral public key.
    case key(SasKey)
    /// SAS: the MACs over the keys.
    case mac(SasMac)
    /// The sender finished.
    case done
    /// The sender cancelled.
    case cancel(VerificationCancel)

    /// The event type of the body.
    package var type: VerificationEventType {
        switch self {
        case .request: .request
        case .ready: .ready
        case .start: .start
        case .accept: .accept
        case .key: .key
        case .mac: .mac
        case .done: .done
        case .cancel: .cancel
        }
    }

    /// Reads the body of an event of `type`.
    fileprivate static func read(
        type: VerificationEventType, from fields: inout ContentFields
    ) throws(JSONDecodingError) -> VerificationBody {
        switch type {
        case .request: .request(try VerificationRequest.read(from: &fields))
        case .ready: .ready(try VerificationReady.read(from: &fields))
        case .start: .start(try VerificationStart.read(from: &fields))
        case .accept: .accept(try SasAccept.read(from: &fields))
        case .key: .key(SasKey(key: try fields.required("key", as: String.self)))
        case .mac: .mac(try SasMac.read(from: &fields))
        case .done: .done
        case .cancel: .cancel(VerificationCancel.read(from: &fields))
        }
    }

    /// Writes the body's members.
    fileprivate func write(into writer: inout ContentWriter) {
        switch self {
        case .request(let request): request.write(into: &writer)
        case .ready(let ready): ready.write(into: &writer)
        case .start(let start): start.write(into: &writer)
        case .accept(let accept): accept.write(into: &writer)
        case .key(let key): writer.write("key", key.key)
        case .mac(let mac): mac.write(into: &writer)
        case .done: break
        case .cancel(let cancel): cancel.write(into: &writer)
        }
    }
}
