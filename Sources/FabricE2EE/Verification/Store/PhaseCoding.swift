internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricWork

/// The JSON form of a flow's machine state inside the sealed `verification_flow.phase` (EI 1.5).
///
/// Every case is a tagged object (`{"phase": "ready", ...}`); wire values (methods, codes, secret names) keep
/// their spec spelling, and SAS messages are stored as the verification content they travel as, so one decoder
/// reads both. The short authentication strings are not stored: they are derived again from the flow's sealed
/// ephemeral key and the stored peer key when the state is read (`derive`), so they cannot disagree with the
/// key they come from. Any defect is a decoding error, which the store reports as a corrupt row.
enum PhaseCoding {
    /// The JSON form of `state`.
    static func encode(_ state: VerificationFlowState) -> JSONValue {
        ["phase": encode(state.phase), "seen": .array(state.seen.map { $0.jsonValue() })]
    }

    /// Decodes a state; `derive` recomputes the codes of a SAS on screen.
    static func decode(_ json: JSONView, derive: (SasAgreement, Curve25519PublicKey) -> SasCodes?) throws(JSONDecodingError)
        -> VerificationFlowState
    {
        VerificationFlowState(
            phase: try decodePhase(try json.member("phase"), derive: derive), seen: try json.decode([MessageDigest].self, at: "seen"))
    }

    /// The JSON form of a phase.
    private static func encode(_ phase: VerificationPhase) -> JSONValue {
        switch phase {
        case .requested(let request):
            return [
                "phase": "requested", "ours": methods(request.ourMethods), "theirs": methods(request.theirMethods),
                "targets": .array(request.targets.map { $0.jsonValue() }), "origin": encode(request.origin),
                "buffered": .array(request.buffered.map(encode)),
            ]
        case .ready(let ready):
            var object = members(["phase": "ready", "ours": methods(ready.ourMethods), "theirs": methods(ready.theirMethods)])
            if let code = ready.shownCode {
                object["qr"] = .string(Base64.encode(code.encoded))
            }
            return .object(object)
        case .sasNegotiating(.startSent(let sent)):
            return ["phase": "startSent", "offer": encode(sent.offer), "canonical": bytes(sent.canonicalContent)]
        case .sasNegotiating(.acceptSent(let agreement)):
            return ["phase": "acceptSent", "agreement": encode(agreement)]
        case .sasNegotiating(.acceptHeld(let start)):
            return ["phase": "acceptHeld", "start": encode(start)]
        case .sasNegotiating(.startHeld):
            return ["phase": "startHeld"]
        case .sasNegotiating(.keySent(let agreement)):
            return ["phase": "keySent", "agreement": encode(agreement)]
        case .sasComparing(let display):
            var object = members(["phase": "comparing", "agreement": encode(display.agreement), "theirKey": .string(display.theirKey.base64)])
            if let mac = display.earlyMac {
                object["earlyMac"] = body(.mac(mac))
            }
            return .object(object)
        case .sasConfirmed(let confirmation):
            return ["phase": "confirmed", "agreement": encode(confirmation.agreement), "theirKey": .string(confirmation.theirKey.base64)]
        case .qrExchanging(let exchange):
            return ["phase": "qrExchanging", "qr": .string(Base64.encode(exchange.shownCode.encoded))]
        case .qrHeld(.scan(let code)):
            return ["phase": "scanHeld", "qr": .string(Base64.encode(code.encoded))]
        case .qrHeld(.reciprocate(let exchange)):
            return ["phase": "reciprocateHeld", "qr": .string(Base64.encode(exchange.shownCode.encoded))]
        case .confirmingSignatures(let pending):
            return [
                "phase": "confirmingSignatures", "subjects": encode(pending.subjects),
                "pending": .array(pending.pending.map { .string($0.name) }),
                "next": .string(pending.next == .finish ? "finish" : "requestSecrets"),
            ]
        case .awaitingSecrets(let pending):
            return [
                "phase": "awaitingSecrets", "subjects": encode(pending.subjects), "requested": secretNames(pending.requested),
                "received": secretNames(pending.received), "selfSignature": .string(selfSignatureName(pending.selfSignature)),
            ]
        case .done(let result):
            return ["phase": "done", "result": encode(result)]
        }
    }

    /// Decodes a phase.
    private static func decodePhase(_ json: JSONView, derive: (SasAgreement, Curve25519PublicKey) -> SasCodes?)
        throws(JSONDecodingError) -> VerificationPhase
    {
        switch try json.decode(String.self, at: "phase") {
        case "requested":
            return .requested(
                RequestInfo(
                    ourMethods: try json.decode([VerificationMethod].self, at: "ours"),
                    theirMethods: try json.decode([VerificationMethod].self, at: "theirs"),
                    targets: try json.decode([DeviceId].self, at: "targets"), origin: try decodeOrigin(try json.member("origin")),
                    buffered: try (try json.member("buffered")).elements().map { view throws(JSONDecodingError) in try decodeMessage(view) }))
        case "ready":
            let code = try json.decodeIfPresent(String.self, at: "qr").map { text throws(JSONDecodingError) in try qrCode(text) }
            return .ready(
                ReadyInfo(
                    ourMethods: try json.decode([VerificationMethod].self, at: "ours"),
                    theirMethods: try json.decode([VerificationMethod].self, at: "theirs"), shownCode: code))
        case "startSent":
            return .sasNegotiating(
                .startSent(SentStart(offer: try decodeOffer(try json.member("offer")), canonicalContent: try decodeBytes(json, "canonical"))))
        case "acceptSent":
            return .sasNegotiating(.acceptSent(try decodeAgreement(try json.member("agreement"))))
        case "acceptHeld":
            return .sasNegotiating(.acceptHeld(try decodeStart(try json.member("start"))))
        case "startHeld":
            return .sasNegotiating(.startHeld)
        case "keySent":
            return .sasNegotiating(.keySent(try decodeAgreement(try json.member("agreement"))))
        case "comparing":
            let agreement = try decodeAgreement(try json.member("agreement"))
            let theirKey = try curveKey(try json.decode(String.self, at: "theirKey"))
            let early: SasMac? = try json["earlyMac"].map { view throws(JSONDecodingError) -> SasMac in
                guard case .mac(let mac) = try decodeBody(view, type: .mac) else {
                    throw violation("earlyMac")
                }
                return mac
            }
            guard let codes = derive(agreement, theirKey) else {
                throw violation("codes")
            }
            return .sasComparing(SasDisplay(agreement: agreement, theirKey: theirKey, codes: codes, earlyMac: early))
        case "confirmed":
            return .sasConfirmed(
                SasConfirmation(
                    agreement: try decodeAgreement(try json.member("agreement")),
                    theirKey: try curveKey(try json.decode(String.self, at: "theirKey"))))
        case "qrExchanging":
            return .qrExchanging(QRExchange(shownCode: try qrCode(try json.decode(String.self, at: "qr"))))
        case "scanHeld":
            return .qrHeld(.scan(try qrCode(try json.decode(String.self, at: "qr"))))
        case "reciprocateHeld":
            return .qrHeld(.reciprocate(QRExchange(shownCode: try qrCode(try json.decode(String.self, at: "qr")))))
        case "confirmingSignatures":
            let next: AfterSignatures =
                switch try json.decode(String.self, at: "next") {
                case "finish": .finish
                case "requestSecrets": .requestSecrets
                default: throw violation("next")
                }
            return .confirmingSignatures(
                PendingSignatures(
                    subjects: try decodeSubjects(try json.member("subjects")),
                    pending: try json.decode([String].self, at: "pending").map { name throws(JSONDecodingError) in
                        guard let target = SignatureTarget(name: name) else {
                            throw violation("target")
                        }
                        return target
                    }, next: next))
        case "awaitingSecrets":
            let selfSignature: SelfSignature =
                switch try json.decode(String.self, at: "selfSignature") {
                case "uploading": .uploading
                case "waiting": .waitingForKey
                case "confirmed": .confirmed
                default: throw violation("selfSignature")
                }
            return .awaitingSecrets(
                PendingSecrets(
                    subjects: try decodeSubjects(try json.member("subjects")), requested: try json.decode([SecretName].self, at: "requested"),
                    received: try json.decode([SecretName].self, at: "received"), selfSignature: selfSignature))
        case "done":
            return .done(try decodeResult(try json.member("result")))
        default:
            throw violation("phase")
        }
    }

    /// The JSON form of a result.
    static func encode(_ result: VerificationResult) -> JSONValue {
        switch result {
        case .verified(let subjects):
            return ["result": "verified", "subjects": encode(subjects)]
        case .verifiedWithoutSecrets(let missing):
            return ["result": "verifiedWithoutSecrets", "missing": secretNames(missing.sorted { $0.wireValue < $1.wireValue })]
        case .cancelled(.local(let cause), let code):
            return ["result": "cancelled", "by": "local", "cause": .string(cause.name), "code": code.jsonValue()]
        case .cancelled(.peer, let code):
            return ["result": "cancelled", "by": "peer", "code": code.jsonValue()]
        case .timedOut:
            return ["result": "timedOut"]
        case .failed(let failure):
            return ["result": "failed", "failure": encode(failure)]
        }
    }

    /// Decodes a result.
    static func decodeResult(_ json: JSONView) throws(JSONDecodingError) -> VerificationResult {
        switch try json.decode(String.self, at: "result") {
        case "verified":
            return .verified(try decodeSubjects(try json.member("subjects")))
        case "verifiedWithoutSecrets":
            return .verifiedWithoutSecrets(missing: Set(try json.decode([SecretName].self, at: "missing")))
        case "cancelled":
            let party: CancelParty
            switch try json.decode(String.self, at: "by") {
            case "local":
                guard let name = try json.decodeIfPresent(String.self, at: "cause") else {
                    party = .local(.user)
                    break
                }
                guard let cause = LocalCancelCause(name: name) else {
                    throw violation("cause")
                }
                party = .local(cause)
            case "peer":
                party = .peer
            default:
                throw violation("by")
            }
            return .cancelled(by: party, code: try json.decode(VerificationCancelCode.self, at: "code"))
        case "timedOut":
            return .timedOut
        case "failed":
            return .failed(try decodeFailure(try json.member("failure")))
        default:
            throw violation("result")
        }
    }

    /// The JSON form of a failure.
    private static func encode(_ failure: VerificationFailure) -> JSONValue {
        switch failure {
        case .signatureRejected(let code):
            var object = members(["failure": "signatureRejected"])
            if let code {
                object["code"] = code.jsonValue()
            }
            return .object(object)
        case .signatureNotVisible: return ["failure": "signatureNotVisible"]
        case .signingFailed: return ["failure": "signingFailed"]
        case .noVerifierAvailable: return ["failure": "noVerifierAvailable"]
        case .crossSigningKeyCollision: return ["failure": "crossSigningKeyCollision"]
        case .peerDeviceUnknown: return ["failure": "peerDeviceUnknown"]
        case .homeserverTimeUnknown: return ["failure": "homeserverTimeUnknown"]
        case .inRoomUnavailable: return ["failure": "inRoomUnavailable"]
        case .accountMissing: return ["failure": "accountMissing"]
        case .notSent(let reason): return ["failure": "notSent", "reason": reason.jsonValue()]
        case .chatNotCreated(let reason): return ["failure": "chatNotCreated", "reason": reason.jsonValue()]
        }
    }

    /// Decodes a failure.
    private static func decodeFailure(_ json: JSONView) throws(JSONDecodingError) -> VerificationFailure {
        switch try json.decode(String.self, at: "failure") {
        case "signatureRejected": return .signatureRejected(try json.decodeIfPresent(ErrorCode.self, at: "code"))
        case "signatureNotVisible": return .signatureNotVisible
        case "signingFailed": return .signingFailed
        case "noVerifierAvailable": return .noVerifierAvailable
        case "crossSigningKeyCollision": return .crossSigningKeyCollision
        case "peerDeviceUnknown": return .peerDeviceUnknown
        case "homeserverTimeUnknown": return .homeserverTimeUnknown
        case "inRoomUnavailable": return .inRoomUnavailable
        case "accountMissing": return .accountMissing
        case "notSent": return .notSent(try json.decode(TerminalReason.self, at: "reason"))
        case "chatNotCreated": return .chatNotCreated(try json.decode(TerminalReason.self, at: "reason"))
        default: throw violation("failure")
        }
    }

    /// The JSON form of verified subjects.
    private static func encode(_ subjects: VerifiedSubjects) -> JSONValue {
        var object = members(["user": subjects.user.jsonValue()])
        if let device = subjects.device {
            object["device"] = device.jsonValue()
        }
        if let master = subjects.masterKey {
            object["master"] = .string(master.base64)
        }
        return .object(object)
    }

    /// Decodes verified subjects.
    private static func decodeSubjects(_ json: JSONView) throws(JSONDecodingError) -> VerifiedSubjects {
        VerifiedSubjects(
            user: try json.decode(UserId.self, at: "user"), device: try json.decodeIfPresent(DeviceId.self, at: "device"),
            masterKey: try json.decodeIfPresent(String.self, at: "master").map { text throws(JSONDecodingError) in try edKey(text) })
    }

    /// The JSON form of a request origin.
    private static func encode(_ origin: RequestOrigin) -> JSONValue {
        switch origin {
        case .sentByUs:
            return ["origin": "sentByUs"]
        case .received(let requestedAt):
            return ["origin": "received", "at": .number(JSONNumber(requestedAt))]
        case .legacyStart(let start):
            return [
                "origin": "legacyStart", "device": start.fromDevice.jsonValue(), "offer": encode(start.offer),
                "canonical": bytes(start.canonicalContent),
            ]
        case .awaitingOwnRequest:
            return ["origin": "awaitingOwnRequest"]
        }
    }

    /// The JSON form of a received start: its device, offer and canonical content.
    private static func encode(_ start: ReceivedStart) -> JSONValue {
        ["device": start.fromDevice.jsonValue(), "offer": encode(start.offer), "canonical": bytes(start.canonicalContent)]
    }

    /// Decodes a received start (also the members of a `legacyStart` origin).
    private static func decodeStart(_ json: JSONView) throws(JSONDecodingError) -> ReceivedStart {
        ReceivedStart(
            fromDevice: try json.decode(DeviceId.self, at: "device"), offer: try decodeOffer(try json.member("offer")),
            canonicalContent: try decodeBytes(json, "canonical"))
    }

    /// Decodes a request origin.
    private static func decodeOrigin(_ json: JSONView) throws(JSONDecodingError) -> RequestOrigin {
        switch try json.decode(String.self, at: "origin") {
        case "sentByUs":
            return .sentByUs
        case "received":
            return .received(requestedAt: try json.decode(Int64.self, at: "at"))
        case "legacyStart":
            return .legacyStart(try decodeStart(json))
        case "awaitingOwnRequest":
            return .awaitingOwnRequest
        default:
            throw violation("origin")
        }
    }

    /// The JSON form of a buffered peer message.
    private static func encode(_ message: PeerMessage) -> JSONValue {
        var object = members([
            "sender": message.sender.jsonValue(), "type": .string(message.body.type.wireValue), "content": bytes(message.canonicalContent),
        ])
        if let device = message.device {
            object["device"] = device.jsonValue()
        }
        return .object(object)
    }

    /// Decodes a buffered peer message from its canonical content.
    private static func decodeMessage(_ json: JSONView) throws(JSONDecodingError) -> PeerMessage {
        guard let type = VerificationEventType(wireValue: try json.decode(String.self, at: "type")) else {
            throw violation("type")
        }
        let content = try decodeBytes(json, "content")
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(content)
        } catch {
            throw violation("content")
        }
        return PeerMessage(
            sender: try json.decode(UserId.self, at: "sender"), device: try json.decodeIfPresent(DeviceId.self, at: "device"),
            body: try VerificationContent(type: type, json: document.root).body, canonicalContent: content)
    }

    /// The persisted name of a self-signature state.
    private static func selfSignatureName(_ state: SelfSignature) -> String {
        switch state {
        case .waitingForKey: "waiting"
        case .uploading: "uploading"
        case .confirmed: "confirmed"
        }
    }

    /// The JSON form of an agreement; `commitment` is written only for the starter, the one side that holds one.
    private static func encode(_ agreement: SasAgreement) -> JSONValue {
        let keyAgreement = agreement.keyAgreement.wire.jsonValue()
        let mac = agreement.mac.wire.jsonValue()
        let codes = JSONValue.array(agreement.shortCodes.map { $0.jsonValue() })
        let start = bytes(agreement.canonicalStart)
        switch agreement.side {
        case .starter(let commitment):
            return [
                "side": "starter", "commitment": .string(commitment), "keyAgreement": keyAgreement, "mac": mac, "codes": codes,
                "canonicalStart": start,
            ]
        case .accepter:
            return ["side": "accepter", "keyAgreement": keyAgreement, "mac": mac, "codes": codes, "canonicalStart": start]
        }
    }

    /// Decodes an agreement: a starter must carry its commitment; an accepter's is not read.
    private static func decodeAgreement(_ json: JSONView) throws(JSONDecodingError) -> SasAgreement {
        let side: SasSide =
            switch try json.decode(String.self, at: "side") {
            case "starter": .starter(commitment: try json.decode(String.self, at: "commitment"))
            case "accepter": .accepter
            default: throw violation("side")
            }
        guard let keyAgreement = SasKeyAgreement(wire: try json.decode(SasKeyAgreementProtocol.self, at: "keyAgreement")),
            let mac = SasMacChoice(wire: try json.decode(SasMessageAuthenticationCode.self, at: "mac"))
        else {
            throw violation("agreement")
        }
        return SasAgreement(
            side: side, keyAgreement: keyAgreement, mac: mac, shortCodes: try json.decode([SasShortAuthenticationString].self, at: "codes"),
            canonicalStart: try decodeBytes(json, "canonicalStart"))
    }

    /// The JSON form of a SAS offer: its four lists in their wire spelling.
    private static func encode(_ offer: SasStart) -> JSONValue {
        [
            "agreements": .array(offer.keyAgreementProtocols.map { $0.jsonValue() }), "hashes": .array(offer.hashes.map { $0.jsonValue() }),
            "macs": .array(offer.messageAuthenticationCodes.map { $0.jsonValue() }),
            "codes": .array(offer.shortAuthenticationStrings.map { $0.jsonValue() }),
        ]
    }

    /// Decodes a SAS offer.
    private static func decodeOffer(_ json: JSONView) throws(JSONDecodingError) -> SasStart {
        SasStart(
            keyAgreementProtocols: try json.decode([SasKeyAgreementProtocol].self, at: "agreements"),
            hashes: try json.decode([SasHash].self, at: "hashes"),
            messageAuthenticationCodes: try json.decode([SasMessageAuthenticationCode].self, at: "macs"),
            shortAuthenticationStrings: try json.decode([SasShortAuthenticationString].self, at: "codes"))
    }

    /// The JSON of a body inside a stored verification content.
    private static func body(_ body: VerificationBody) -> JSONValue {
        VerificationContent(route: .toDevice(transactionId: "stored"), body: body).jsonValue()
    }

    /// Decodes a body stored by `body(_:)`.
    private static func decodeBody(_ json: JSONView, type: VerificationEventType) throws(JSONDecodingError) -> VerificationBody {
        try VerificationContent(type: type, json: json).body
    }

    /// Wire methods as a JSON array.
    private static func methods(_ methods: [VerificationMethod]) -> JSONValue {
        .array(methods.map { $0.jsonValue() })
    }

    /// Secret names as a JSON array.
    private static func secretNames(_ names: [SecretName]) -> JSONValue {
        .array(names.map { $0.jsonValue() })
    }

    /// Bytes as unpadded Base64.
    private static func bytes(_ bytes: [UInt8]) -> JSONValue {
        .string(Base64.encode(bytes))
    }

    /// Decodes Base64 bytes at `key`.
    private static func decodeBytes(_ json: JSONView, _ key: JSONKey) throws(JSONDecodingError) -> [UInt8] {
        guard let decoded = try? Base64.decode(try json.decode(String.self, at: key)) else {
            throw violation("bytes")
        }
        return decoded
    }

    /// Decodes a stored QR code.
    private static func qrCode(_ text: String) throws(JSONDecodingError) -> VerificationQRCode {
        guard let bytes = try? Base64.decode(text), let code = try? VerificationQRCode(decoding: bytes) else {
            throw violation("qr")
        }
        return code
    }

    /// Decodes a Curve25519 key.
    private static func curveKey(_ text: String) throws(JSONDecodingError) -> Curve25519PublicKey {
        guard let key = try? Curve25519PublicKey(base64: text) else {
            throw violation("curveKey")
        }
        return key
    }

    /// Decodes an Ed25519 key.
    private static func edKey(_ text: String) throws(JSONDecodingError) -> Ed25519PublicKey {
        guard let key = try? Ed25519PublicKey(base64: text) else {
            throw violation("edKey")
        }
        return key
    }

    /// The members of a JSON object literal, to add optional members to.
    private static func members(_ value: JSONValue) -> JSONObject {
        guard case .object(let object) = value else {
            return JSONObject()
        }
        return object
    }

    /// A decoding failure naming the member.
    private static func violation(_ member: String) -> JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.verification.\(member)")))
    }
}

/// The persisted names of the local cancel causes.
extension LocalCancelCause {
    /// The name stored in `outcome_detail` and the sealed phase; a cancellation written before causes existed has
    /// none and reads as `.user`, the only cause a local cancel had a sentence for then.
    var name: String {
        switch self {
        case .user: "user"
        case .codesDiffer: "codesDiffer"
        case .scannedCodeIncorrect: "scannedCodeIncorrect"
        case .reciprocateSecretMismatch: "reciprocateSecretMismatch"
        case .sasMacMismatch: "sasMacMismatch"
        case .commitmentMismatch: "commitmentMismatch"
        case .repeatedAttempt: "repeatedAttempt"
        case .protocolViolation: "protocolViolation"
        }
    }

    /// The cause stored under `name`.
    init?(name: String) {
        guard let match = Self.allCases.first(where: { $0.name == name }) else {
            return nil
        }
        self = match
    }
}
