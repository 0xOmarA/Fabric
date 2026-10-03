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

/// An `m.key.verification.request` to a device.
package struct VerificationRequest: Sendable, Hashable {
    /// The requesting device.
    package var fromDevice: DeviceId
    /// The methods the requester supports.
    package var methods: [VerificationMethod]
    /// When the request was made, in milliseconds since the epoch; a request that is too old or too far in
    /// the future is ignored.
    package var timestamp: Int64?

    /// A request.
    package init(fromDevice: DeviceId, methods: [VerificationMethod], timestamp: Int64? = nil) {
        self.fromDevice = fromDevice
        self.methods = methods
        self.timestamp = timestamp
    }

    /// Reads the members; the device and methods are required.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> VerificationRequest {
        VerificationRequest(
            fromDevice: try fields.required("from_device", as: DeviceId.self),
            methods: try fields.required("methods", as: [VerificationMethod].self),
            timestamp: fields.lenient("timestamp", as: Int64.self))
    }

    /// Writes the members.
    fileprivate func write(into writer: inout ContentWriter) {
        writer.write("from_device", fromDevice)
        writer.write("methods", methods)
        writer.writeIfPresent("timestamp", timestamp)
    }
}

/// An `m.key.verification.ready`.
package struct VerificationReady: Sendable, Hashable {
    /// The device that is ready.
    package var fromDevice: DeviceId
    /// The methods both sides support, from the sender's side.
    package var methods: [VerificationMethod]

    /// A ready notice.
    package init(fromDevice: DeviceId, methods: [VerificationMethod]) {
        self.fromDevice = fromDevice
        self.methods = methods
    }

    /// Reads the members; both are required.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> VerificationReady {
        VerificationReady(
            fromDevice: try fields.required("from_device", as: DeviceId.self),
            methods: try fields.required("methods", as: [VerificationMethod].self))
    }

    /// Writes the members.
    fileprivate func write(into writer: inout ContentWriter) {
        writer.write("from_device", fromDevice)
        writer.write("methods", methods)
    }
}

/// An `m.key.verification.start`.
package struct VerificationStart: Sendable, Hashable {
    /// The device that starts the method.
    package var fromDevice: DeviceId
    /// The method and its parameters.
    package var method: StartMethod
    /// The method to fall back to, when given.
    package var nextMethod: String?

    /// A start.
    package init(fromDevice: DeviceId, method: StartMethod, nextMethod: String? = nil) {
        self.fromDevice = fromDevice
        self.method = method
        self.nextMethod = nextMethod
    }

    /// Reads the members; the device and method are required.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> VerificationStart {
        let fromDevice = try fields.required("from_device", as: DeviceId.self)
        let method = try StartMethod.read(from: &fields)
        return VerificationStart(
            fromDevice: fromDevice, method: method, nextMethod: fields.lenient("next_method", as: String.self))
    }

    /// Writes the members.
    fileprivate func write(into writer: inout ContentWriter) {
        writer.write("from_device", fromDevice)
        method.write(into: &writer)
        writer.writeIfPresent("next_method", nextMethod)
    }
}

/// The method of a verification start, with the parameters only that method has.
package enum StartMethod: Sendable, Hashable {
    /// `m.sas.v1`.
    case sasV1(SasStart)
    /// `m.reciprocate.v1`: the scanning side of a QR code verification.
    case reciprocateV1(secret: String)
    /// A method Fabric knows whose parameters are missing or malformed; the state machine answers it with
    /// `m.invalid_message`. Its members stay in the content's `extensions`.
    case incomplete(method: String)
    /// A method Fabric does not know; its members stay in the content's `extensions`.
    case unknown(String)

    /// Reads `method` and what the method needs; a known method with unusable parameters is `.incomplete`
    /// and takes none of its members.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> StartMethod {
        let method = try fields.required("method", as: String.self)
        var trial = fields
        switch method {
        case "m.sas.v1":
            guard let start = try? SasStart.read(from: &trial) else {
                return .incomplete(method: method)
            }
            fields = trial
            return .sasV1(start)
        case "m.reciprocate.v1":
            guard let secret = try? trial.required("secret", as: String.self) else {
                return .incomplete(method: method)
            }
            fields = trial
            return .reciprocateV1(secret: secret)
        default:
            return .unknown(method)
        }
    }

    /// Writes `method` and its parameters.
    fileprivate func write(into writer: inout ContentWriter) {
        switch self {
        case .sasV1(let start):
            writer.write("method", "m.sas.v1")
            start.write(into: &writer)
        case .reciprocateV1(let secret):
            writer.write("method", "m.reciprocate.v1")
            writer.write("secret", secret)
        case .incomplete(let method), .unknown(let method):
            writer.write("method", method)
        }
    }
}

/// The parameters of an `m.sas.v1` start: what the starting side offers.
package struct SasStart: Sendable, Hashable {
    /// The key agreement protocols the sender supports.
    package var keyAgreementProtocols: [SasKeyAgreementProtocol]
    /// The hash algorithms the sender supports.
    package var hashes: [SasHash]
    /// The MAC methods the sender supports.
    package var messageAuthenticationCodes: [SasMessageAuthenticationCode]
    /// The ways of showing the short authentication string the sender supports.
    package var shortAuthenticationStrings: [SasShortAuthenticationString]

    /// SAS start parameters.
    package init(
        keyAgreementProtocols: [SasKeyAgreementProtocol], hashes: [SasHash],
        messageAuthenticationCodes: [SasMessageAuthenticationCode],
        shortAuthenticationStrings: [SasShortAuthenticationString]
    ) {
        self.keyAgreementProtocols = keyAgreementProtocols
        self.hashes = hashes
        self.messageAuthenticationCodes = messageAuthenticationCodes
        self.shortAuthenticationStrings = shortAuthenticationStrings
    }

    /// Reads the members; all four lists are required.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> SasStart {
        SasStart(
            keyAgreementProtocols: try fields.required("key_agreement_protocols", as: [SasKeyAgreementProtocol].self),
            hashes: try fields.required("hashes", as: [SasHash].self),
            messageAuthenticationCodes: try fields.required(
                "message_authentication_codes", as: [SasMessageAuthenticationCode].self),
            shortAuthenticationStrings: try fields.required(
                "short_authentication_string", as: [SasShortAuthenticationString].self))
    }

    /// Writes the members.
    fileprivate func write(into writer: inout ContentWriter) {
        writer.write("key_agreement_protocols", keyAgreementProtocols)
        writer.write("hashes", hashes)
        writer.write("message_authentication_codes", messageAuthenticationCodes)
        writer.write("short_authentication_string", shortAuthenticationStrings)
    }
}

/// An `m.key.verification.accept`: the accepting side's choices and its commitment to its key.
package struct SasAccept: Sendable, Hashable {
    /// The chosen key agreement protocol.
    package var keyAgreementProtocol: SasKeyAgreementProtocol
    /// The chosen hash.
    package var hash: SasHash
    /// The chosen MAC method.
    package var messageAuthenticationCode: SasMessageAuthenticationCode
    /// The chosen ways of showing the short authentication string.
    package var shortAuthenticationStrings: [SasShortAuthenticationString]
    /// The hash of the accepting side's ephemeral key and the start event, as unpadded Base64.
    package var commitment: String

    /// An accept.
    package init(
        keyAgreementProtocol: SasKeyAgreementProtocol, hash: SasHash,
        messageAuthenticationCode: SasMessageAuthenticationCode,
        shortAuthenticationStrings: [SasShortAuthenticationString], commitment: String
    ) {
        self.keyAgreementProtocol = keyAgreementProtocol
        self.hash = hash
        self.messageAuthenticationCode = messageAuthenticationCode
        self.shortAuthenticationStrings = shortAuthenticationStrings
        self.commitment = commitment
    }

    /// Reads the members; all five are required.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> SasAccept {
        SasAccept(
            keyAgreementProtocol: try fields.required("key_agreement_protocol", as: SasKeyAgreementProtocol.self),
            hash: try fields.required("hash", as: SasHash.self),
            messageAuthenticationCode: try fields.required(
                "message_authentication_code", as: SasMessageAuthenticationCode.self),
            shortAuthenticationStrings: try fields.required(
                "short_authentication_string", as: [SasShortAuthenticationString].self),
            commitment: try fields.required("commitment", as: String.self))
    }

    /// Writes the members.
    fileprivate func write(into writer: inout ContentWriter) {
        writer.write("key_agreement_protocol", keyAgreementProtocol)
        writer.write("hash", hash)
        writer.write("message_authentication_code", messageAuthenticationCode)
        writer.write("short_authentication_string", shortAuthenticationStrings)
        writer.write("commitment", commitment)
    }
}

/// An `m.key.verification.key`: an ephemeral Curve25519 public key.
package struct SasKey: Sendable, Hashable {
    /// The key as unpadded Base64.
    package var key: String

    /// A key message.
    package init(key: String) {
        self.key = key
    }
}

/// An `m.key.verification.mac`: the MACs over the keys being verified.
package struct SasMac: Sendable, Hashable {
    /// The MAC of each key by key ID.
    package var mac: KeyMap
    /// The MAC of the sorted list of key IDs, as unpadded Base64.
    package var keys: String

    /// A MAC message.
    package init(mac: KeyMap, keys: String) {
        self.mac = mac
        self.keys = keys
    }

    /// Reads the members; both are required.
    fileprivate static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> SasMac {
        SasMac(
            mac: try fields.required("mac", as: KeyMap.self),
            keys: try fields.required("keys", as: String.self))
    }

    /// Writes the members.
    fileprivate func write(into writer: inout ContentWriter) {
        writer.write("mac", mac)
        writer.write("keys", keys)
    }
}

/// An `m.key.verification.cancel`.
package struct VerificationCancel: Sendable, Hashable {
    /// The machine-readable cancellation code.
    package var code: VerificationCancelCode
    /// A human-readable reason.
    package var reason: String?

    /// A cancellation.
    package init(code: VerificationCancelCode, reason: String? = nil) {
        self.code = code
        self.reason = reason
    }

    /// Reads the members; a missing or mistyped code reads as `m.unknown`, so a flow can always be ended.
    fileprivate static func read(from fields: inout ContentFields) -> VerificationCancel {
        VerificationCancel(
            code: fields.lenient("code", as: VerificationCancelCode.self) ?? .unknown("m.unknown"),
            reason: fields.lenient("reason", as: String.self))
    }

    /// Writes the members.
    fileprivate func write(into writer: inout ContentWriter) {
        writer.write("code", code)
        writer.writeIfPresent("reason", reason)
    }
}

/// An `m.key.verification.request` sent as an `m.room.message` in a room.
package struct InRoomVerificationRequest: Sendable, Hashable {
    /// The requesting device.
    package var fromDevice: DeviceId
    /// The methods the requester supports.
    package var methods: [VerificationMethod]
    /// The user the request is for.
    package var to: UserId

    /// A request.
    package init(fromDevice: DeviceId, methods: [VerificationMethod], to: UserId) {
        self.fromDevice = fromDevice
        self.methods = methods
        self.to = to
    }

    /// Reads the members; all three are required.
    package static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> InRoomVerificationRequest {
        InRoomVerificationRequest(
            fromDevice: try fields.required("from_device", as: DeviceId.self),
            methods: try fields.required("methods", as: [VerificationMethod].self),
            to: try fields.required("to", as: UserId.self))
    }

    /// Writes the members.
    package func write(into writer: inout ContentWriter) {
        writer.write("from_device", fromDevice)
        writer.write("methods", methods)
        writer.write("to", to)
    }
}

/// A verification method.
package enum VerificationMethod: OpenStringEnum {
    /// `m.sas.v1`: emoji or decimal comparison.
    case sasV1
    /// `m.qr_code.show.v1`: this side shows a QR code.
    case qrCodeShowV1
    /// `m.qr_code.scan.v1`: this side scans a QR code.
    case qrCodeScanV1
    /// `m.reciprocate.v1`: the answer to a scanned QR code.
    case reciprocateV1
    /// A method Fabric does not know.
    case unknown(String)

    /// The known methods.
    package static var knownCases: [VerificationMethod] { [.sasV1, .qrCodeShowV1, .qrCodeScanV1, .reciprocateV1] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .sasV1: "m.sas.v1"
        case .qrCodeShowV1: "m.qr_code.show.v1"
        case .qrCodeScanV1: "m.qr_code.scan.v1"
        case .reciprocateV1: "m.reciprocate.v1"
        case .unknown(let value): value
        }
    }
}

/// A SAS key agreement protocol.
package enum SasKeyAgreementProtocol: OpenStringEnum {
    /// `curve25519-hkdf-sha256`.
    case curve25519HkdfSha256
    /// `curve25519`, the older protocol.
    case curve25519
    /// A protocol Fabric does not know.
    case unknown(String)

    /// The known protocols.
    package static var knownCases: [SasKeyAgreementProtocol] { [.curve25519HkdfSha256, .curve25519] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .curve25519HkdfSha256: "curve25519-hkdf-sha256"
        case .curve25519: "curve25519"
        case .unknown(let value): value
        }
    }
}

/// A SAS hash algorithm.
package enum SasHash: OpenStringEnum {
    /// `sha256`.
    case sha256
    /// A hash Fabric does not know.
    case unknown(String)

    /// The known hashes.
    package static var knownCases: [SasHash] { [.sha256] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .sha256: "sha256"
        case .unknown(let value): value
        }
    }
}

/// A SAS MAC method.
package enum SasMessageAuthenticationCode: OpenStringEnum {
    /// `hkdf-hmac-sha256.v2`, the current method.
    case hkdfHmacSha256V2
    /// `hkdf-hmac-sha256`, the older method with a known Base64 flaw.
    case hkdfHmacSha256
    /// `hmac-sha256`, the oldest method.
    case hmacSha256
    /// A method Fabric does not know.
    case unknown(String)

    /// The known methods.
    package static var knownCases: [SasMessageAuthenticationCode] { [.hkdfHmacSha256V2, .hkdfHmacSha256, .hmacSha256] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .hkdfHmacSha256V2: "hkdf-hmac-sha256.v2"
        case .hkdfHmacSha256: "hkdf-hmac-sha256"
        case .hmacSha256: "hmac-sha256"
        case .unknown(let value): value
        }
    }
}

/// A way of showing the short authentication string.
package enum SasShortAuthenticationString: OpenStringEnum {
    /// `decimal`: three four-digit numbers.
    case decimal
    /// `emoji`: seven emoji.
    case emoji
    /// A way Fabric does not know.
    case unknown(String)

    /// The known ways.
    package static var knownCases: [SasShortAuthenticationString] { [.decimal, .emoji] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .decimal: "decimal"
        case .emoji: "emoji"
        case .unknown(let value): value
        }
    }
}

/// The `code` of a verification cancellation.
package enum VerificationCancelCode: OpenStringEnum {
    /// `m.user`: the user cancelled.
    case user
    /// `m.timeout`: the flow timed out.
    case timeout
    /// `m.unknown_transaction`: no such flow.
    case unknownTransaction
    /// `m.unknown_method`: the method is not supported.
    case unknownMethod
    /// `m.unexpected_message`: a message arrived out of order.
    case unexpectedMessage
    /// `m.key_mismatch`: a key did not match.
    case keyMismatch
    /// `m.user_mismatch`: the user is not the expected one.
    case userMismatch
    /// `m.invalid_message`: a message was malformed.
    case invalidMessage
    /// `m.accepted`: another device accepted the request.
    case accepted
    /// `m.mismatched_commitment`: the hash commitment did not match.
    case mismatchedCommitment
    /// `m.mismatched_sas`: the short authentication strings did not match.
    case mismatchedSas
    /// A code Fabric does not know.
    case unknown(String)

    /// The known codes.
    package static var knownCases: [VerificationCancelCode] {
        [
            .user, .timeout, .unknownTransaction, .unknownMethod, .unexpectedMessage, .keyMismatch, .userMismatch,
            .invalidMessage, .accepted, .mismatchedCommitment, .mismatchedSas,
        ]
    }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .user: "m.user"
        case .timeout: "m.timeout"
        case .unknownTransaction: "m.unknown_transaction"
        case .unknownMethod: "m.unknown_method"
        case .unexpectedMessage: "m.unexpected_message"
        case .keyMismatch: "m.key_mismatch"
        case .userMismatch: "m.user_mismatch"
        case .invalidMessage: "m.invalid_message"
        case .accepted: "m.accepted"
        case .mismatchedCommitment: "m.mismatched_commitment"
        case .mismatchedSas: "m.mismatched_sas"
        case .unknown(let value): value
        }
    }
}
