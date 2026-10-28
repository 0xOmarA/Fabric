package import FabricCore
package import FabricCrypto
package import FabricJSON
package import FabricProtocol
package import FabricWork

/// The terminal result of a verification flow shown to the user (EI 1.24, E6, E7); the UI switches over it
/// exhaustively.
package enum VerificationResult: Sendable, Equatable {
    /// Keys verified, signatures visible in `/keys/query`, secrets validated and this device self-signed
    /// (self-verification).
    case verified(VerifiedSubjects)
    /// The peer is verified but the secrets did not arrive; "retry transfer" needs no new SAS (C68).
    case verifiedWithoutSecrets(missing: Set<SecretName>)
    /// Cancelled by either side with the spec code.
    case cancelled(by: CancelParty, code: VerificationCancelCode)
    /// No progress within 10 minutes (S9).
    case timedOut
    /// A typed failure (signature rejected, keys not usable, no verifier).
    case failed(VerificationFailure)

    /// The persisted code of the case (`verification_flow.outcome`).
    var code: OutcomeCode {
        switch self {
        case .verified: .verified
        case .verifiedWithoutSecrets: .verifiedWithoutSecrets
        case .cancelled: .cancelled
        case .timedOut: .timedOut
        case .failed: .failed
        }
    }
}

/// What a successful verification verified: the peer's device and, when the peer MACed or showed it, the peer
/// user's master key (fixed at the start, C70).
package struct VerifiedSubjects: Sendable, Equatable {
    /// The peer user.
    package let user: UserId
    /// The peer device whose key was verified, when the method verified a device key.
    package let device: DeviceId?
    /// The peer user's master key, when it was verified.
    package let masterKey: Ed25519PublicKey?

    /// Subjects from their parts.
    package init(user: UserId, device: DeviceId?, masterKey: Ed25519PublicKey?) {
        self.user = user
        self.device = device
        self.masterKey = masterKey
    }
}

/// Who cancelled a flow.
///
/// A cancellation by this device carries why it was made: the wire code alone cannot tell the user's Cancel from a
/// detected mismatch (both a scanned code with the wrong keys and a reciprocate with the wrong secret go out as
/// `m.key_mismatch`), and the sheet must never say "You cancelled" after a suspected attack (EI 1.24).
package enum CancelParty: Sendable, Equatable {
    /// This device, for this reason.
    case local(LocalCancelCause)
    /// The peer device.
    case peer
}

/// Why this device cancelled a flow (EI 1.24). The wire code sent stays the spec's; the cause is what the user is told.
package enum LocalCancelCause: Sendable, Equatable, CaseIterable {
    /// The user cancelled, declined or ignored the request.
    case user
    /// The user said the compared emoji or numbers differ (`m.mismatched_sas`).
    case codesDiffer
    /// The scanned QR code is not the other device's code for this flow, or its keys are not the stored ones (spec
    /// "QR codes": "an error message indicating that the code is incorrect").
    case scannedCodeIncorrect
    /// The other device scanned our code but answered with another shared secret: an attack was attempted (spec "QR
    /// codes": "an error message indicating that an attack was attempted").
    case reciprocateSecretMismatch
    /// The other device's SAS MAC does not match the keys stored for it.
    case sasMacMismatch
    /// The other device's SAS key does not match the commitment it made in its accept.
    case commitmentMismatch
    /// The same device started another verification while this one was open; the spec has every attempt with that
    /// device cancelled.
    case repeatedAttempt
    /// The other device sent a message the flow cannot take (unexpected, malformed, an unknown method, an unusable key).
    case protocolViolation
}

/// Why a flow failed without a cancellation code of its own.
package enum VerificationFailure: Sendable, Equatable {
    /// The server refused a signature upload (`failures` or a rejection), with its error code when it gave one.
    case signatureRejected(ErrorCode?)
    /// The uploaded signature never appeared in `/keys/query` after the bounded re-uploads.
    case signatureNotVisible
    /// The signature could not be made: the signing private key is no longer held, or the key to sign changed
    /// since the flow fixed it (C70: a changed key is never signed).
    case signingFailed
    /// No own device can act as verifier: neither this device nor the peer is cross-signed or holds the
    /// self-signing key (element-web#25720).
    case noVerifierAvailable
    /// The peer user has a device whose ID equals one of its cross-signing keys (spec "Key and signature
    /// security"): verification refused with a warning.
    case crossSigningKeyCollision
    /// The peer device's keys are not in the store, so nothing could be fixed to verify.
    case peerDeviceUnknown
    /// The homeserver's time is not known yet, so no deadline could be stored (EI E9).
    case homeserverTimeUnknown
    /// Verification with another user needs DC's room transport, which this composition lacks.
    case inRoomUnavailable
    /// The store holds no Olm account (before device bootstrap).
    case accountMissing
    /// An in-room event of the flow (or its request) failed for good in DC's send pipeline (the user left the
    /// chat, the server refused it), with the send's reason; the peer is not told, since the chat cannot carry
    /// the cancellation either (EI 1.24, CR-W7-9).
    case notSent(TerminalReason)
    /// The direct chat a request to another user needed could not be created (`sync.openDM` failed for good: the
    /// server refused the invite, the user does not exist), with the creation's reason; nothing was sent, and
    /// there is no chat to name (EI 1.24, CR-W7-10).
    case chatNotCreated(TerminalReason)
}

/// `verification_flow.outcome`: the terminal case of a flow.
enum OutcomeCode: Int64, Sendable, CaseIterable {
    /// `verified`.
    case verified = 1
    /// `verifiedWithoutSecrets`.
    case verifiedWithoutSecrets = 2
    /// `cancelled`.
    case cancelled = 3
    /// `timedOut`.
    case timedOut = 4
    /// `failed`.
    case failed = 5
}

/// The identity of a verification flow: the to-device `transaction_id` or the in-room request's event ID.
package struct FlowID: Sendable, Hashable, JSONCodable, CustomStringConvertible {
    /// The ID as sent on the wire.
    package let rawValue: String

    /// Validates an ID: non-empty, without NUL, at most 255 bytes (what the QR code's two-byte length and the
    /// `flow_id` key comfortably hold).
    package init(_ rawValue: String) throws(FlowIDError) {
        guard !rawValue.isEmpty, rawValue.utf8.count <= 255, !rawValue.utf8.contains(0) else {
            throw .invalid
        }
        self.rawValue = rawValue
    }

    /// A fresh random to-device transaction ID.
    package static func generate() -> FlowID {
        FlowID(validated: TransactionId.generate().rawValue)
    }

    /// The event ID of an in-room request as a flow ID.
    package init(event: EventId) {
        rawValue = event.rawValue
    }

    /// Decodes a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        do {
            try self.init(try json.string())
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.flowId")))
        }
    }

    /// The JSON string.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }

    /// Flow IDs are random protocol identifiers, not user content; logs still hash-mask them (EI 1.32).
    package var description: String { rawValue }

    /// Wraps a generated ID.
    private init(validated: String) {
        rawValue = validated
    }
}

/// Why a flow ID is not valid.
package enum FlowIDError: Error, Sendable, Equatable {
    /// Empty, too long or containing NUL.
    case invalid
}
