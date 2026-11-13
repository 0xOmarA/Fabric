package import FabricCore
package import FabricCrypto
package import FabricProtocol

/// One verification flow's phase (EI 1.24), persisted sealed in `verification_flow.phase`; the ephemeral SAS key
/// and the QR secret are kept beside it in the same sealed blob (`FlowSecrets`), so a flow resumed by another
/// process after a handover computes the same values.
package enum VerificationPhase: Sendable, Equatable {
    /// A request was sent or received; the user has not accepted.
    case requested(RequestInfo)
    /// Both sides are ready; common methods are known.
    case ready(ReadyInfo)
    /// SAS started; the accept commitment is pending or held.
    case sasNegotiating(SasNegotiation)
    /// Both ephemeral keys exchanged; the SAS is shown.
    case sasComparing(SasDisplay)
    /// The user confirmed; our MAC was sent; the peer MAC is pending.
    case sasConfirmed(SasConfirmation)
    /// QR shown and scanned by the peer; the user's confirmation of the scan is pending.
    case qrExchanging(QRExchange)
    /// A QR step that fixes the peer device's keys came before this device listed that device, while a `/keys/query`
    /// due for the peer user may list it: the step is applied once that query is answered (EI 1.24).
    case qrHeld(HeldQR)
    /// MACs or the QR check passed; signature uploads are being confirmed by read-back.
    case confirmingSignatures(PendingSignatures)
    /// Self-verification: secrets were requested from the verified device.
    case awaitingSecrets(PendingSecrets)
    /// Terminal.
    case done(VerificationResult)

    /// Whether the flow can still change by a peer message or a deadline (`done` cannot, except the retry of a
    /// secret transfer, which is a user action).
    package var isOpen: Bool {
        if case .done = self {
            return false
        }
        return true
    }
}

/// A requested flow: what was offered and by whom.
package struct RequestInfo: Sendable, Equatable {
    /// The methods this device supports and advertised (or will advertise in its ready).
    package let ourMethods: [VerificationMethod]
    /// The methods the requester advertised; empty while this device is the initiator.
    package let theirMethods: [VerificationMethod]
    /// The devices a to-device fan-out asked (initiator); empty otherwise.
    package let targets: [DeviceId]
    /// How the request came about.
    package let origin: RequestOrigin
    /// Peer messages of an in-room flow that arrived before this device recorded its own request event (the
    /// fan-out race of the transition table), replayed when the request is recorded.
    package let buffered: [PeerMessage]

    /// Request information from its parts.
    package init(
        ourMethods: [VerificationMethod], theirMethods: [VerificationMethod], targets: [DeviceId], origin: RequestOrigin,
        buffered: [PeerMessage]
    ) {
        self.ourMethods = ourMethods
        self.theirMethods = theirMethods
        self.targets = targets
        self.origin = origin
        self.buffered = buffered
    }

    /// The methods this device's `ready` advertises in answer to the request (spec "Key verification framework" and
    /// "QR codes"): SAS when the requester offers it; showing a code when the requester can scan one, and scanning
    /// when it can show one, each with `m.reciprocate.v1` on both sides; `m.reciprocate.v1` when either QR method is
    /// in. Showing and scanning answer each other, so they are never matched by name: a requester that only shows a
    /// code (Element) gets a ready that scans.
    package var readyMethods: [VerificationMethod] {
        let reciprocates = ourMethods.contains(.reciprocateV1) && theirMethods.contains(.reciprocateV1)
        let shows = reciprocates && ourMethods.contains(.qrCodeShowV1) && theirMethods.contains(.qrCodeScanV1)
        let scans = reciprocates && ourMethods.contains(.qrCodeScanV1) && theirMethods.contains(.qrCodeShowV1)
        return ourMethods.filter { method in
            switch method {
            case .sasV1: theirMethods.contains(.sasV1)
            case .qrCodeShowV1: shows
            case .qrCodeScanV1: scans
            case .reciprocateV1: shows || scans
            case .unknown: false
            }
        }
    }

    /// Whether this device could answer the request with a method both sides run (`readyMethods` is not empty). When it
    /// cannot, the spec has the user told that no supported method was found and left to reject the request by hand:
    /// nothing cancels it, and Accept is neither offered nor applied (`VerificationMachine.accept` and the sheet's
    /// step read this one predicate).
    package var sharesAMethod: Bool {
        !readyMethods.isEmpty
    }
}

/// How a requested flow came about.
package enum RequestOrigin: Sendable, Equatable {
    /// This device sent the request (or a legacy start).
    case sentByUs
    /// The peer requested, at its own `timestamp` (milliseconds since the epoch on the sender's clock).
    case received(requestedAt: Int64)
    /// The peer sent a request-less `m.key.verification.start` (deprecated, accepted from nio, N1); accepting
    /// the flow answers that start.
    case legacyStart(ReceivedStart)
    /// A placeholder for an in-room request this device sent whose event ID is not recorded yet.
    case awaitingOwnRequest
}

/// A received SAS start that still waits for the user, or for the starting device's keys.
package struct ReceivedStart: Sendable, Equatable {
    /// The device that sent it.
    package let fromDevice: DeviceId
    /// The offer.
    package let offer: SasStart
    /// The canonical JSON of the start content exactly as received, which the commitment covers.
    package let canonicalContent: [UInt8]

    /// A received start from its parts.
    package init(fromDevice: DeviceId, offer: SasStart, canonicalContent: [UInt8]) {
        self.fromDevice = fromDevice
        self.offer = offer
        self.canonicalContent = canonicalContent
    }
}

/// A ready flow.
package struct ReadyInfo: Sendable, Equatable {
    /// The methods this device advertised.
    package let ourMethods: [VerificationMethod]
    /// The methods the peer advertised.
    package let theirMethods: [VerificationMethod]
    /// The QR code this device shows, when both sides support showing to a scanner.
    package let shownCode: VerificationQRCode?

    /// Ready information from its parts.
    package init(ourMethods: [VerificationMethod], theirMethods: [VerificationMethod], shownCode: VerificationQRCode?) {
        self.ourMethods = ourMethods
        self.theirMethods = theirMethods
        self.shownCode = shownCode
    }

    /// Whether both sides advertised `method`.
    func common(_ method: VerificationMethod) -> Bool {
        ourMethods.contains(method) && theirMethods.contains(method)
    }
}

/// The SAS key-agreement phase.
package enum SasNegotiation: Sendable, Equatable {
    /// This device sent the start and waits for the accept.
    case startSent(SentStart)
    /// This device accepted the peer's start and waits for the starter's key.
    case acceptSent(SasAgreement)
    /// This device accepts the peer's start (a request-less start the user accepted, or a start received in a ready
    /// flow) but has not listed the starting device's keys, which a `/keys/query` due for the peer user may list: the
    /// accept goes out once that query is answered (EI 1.24).
    case acceptHeld(ReceivedStart)
    /// The user started SAS in a ready flow before this device listed the peer device's keys, which a `/keys/query`
    /// due for the peer user may list: the start goes out once that query is answered (EI 1.24).
    case startHeld
    /// This device started, received the accept (holding its commitment) and sent its key; it waits for the
    /// accepter's key.
    case keySent(SasAgreement)
}

/// A start this device sent.
package struct SentStart: Sendable, Equatable {
    /// The offer.
    package let offer: SasStart
    /// The canonical JSON of the start content as sent, which the accepter's commitment covers.
    package let canonicalContent: [UInt8]

    /// A sent start from its parts.
    package init(offer: SasStart, canonicalContent: [UInt8]) {
        self.offer = offer
        self.canonicalContent = canonicalContent
    }
}

/// The SAS parameters both sides agreed on, with what each side still needs.
package struct SasAgreement: Sendable, Equatable {
    /// Which side this device is; the starter's side carries the accepter's commitment it still has to check.
    package let side: SasSide
    /// The key agreement protocol.
    package let keyAgreement: SasKeyAgreement
    /// The MAC method.
    package let mac: SasMacChoice
    /// The ways of showing the SAS both support.
    package let shortCodes: [SasShortAuthenticationString]
    /// The canonical start content the commitment covers.
    package let canonicalStart: [UInt8]

    /// An agreement from its parts.
    package init(
        side: SasSide, keyAgreement: SasKeyAgreement, mac: SasMacChoice, shortCodes: [SasShortAuthenticationString], canonicalStart: [UInt8]
    ) {
        self.side = side
        self.keyAgreement = keyAgreement
        self.mac = mac
        self.shortCodes = shortCodes
        self.canonicalStart = canonicalStart
    }
}

/// Which side of a SAS exchange this device is.
///
/// Only the starter holds a commitment: it receives the accepter's in the accept and checks it when the
/// accepter's key arrives. The accepter computed and sent its own and holds nothing to check, so the case has no
/// commitment at all rather than an empty one.
package enum SasSide: Sendable, Equatable {
    /// It sent `m.key.verification.start`; `commitment` is the accepter's commitment from the accept, as received.
    case starter(commitment: String)
    /// It sent `m.key.verification.accept`.
    case accepter
}

/// The MAC method agreed in the accept message.
package enum SasMacChoice: Sendable, Equatable {
    /// `hkdf-hmac-sha256.v2`, used whenever both offer it.
    case v2
    /// `hkdf-hmac-sha256`, only with a peer that offers nothing else (nio, N1).
    case legacy

    /// The wire value.
    var wire: SasMessageAuthenticationCode {
        switch self {
        case .v2: .hkdfHmacSha256V2
        case .legacy: .hkdfHmacSha256
        }
    }
}

/// The SAS on screen.
package struct SasDisplay: Sendable, Equatable {
    /// The agreement.
    package let agreement: SasAgreement
    /// The peer's ephemeral key.
    package let theirKey: Curve25519PublicKey
    /// The codes to compare.
    package let codes: SasCodes
    /// A peer MAC that arrived before the user confirmed, checked at the confirmation.
    package let earlyMac: SasMac?

    /// A display from its parts.
    package init(agreement: SasAgreement, theirKey: Curve25519PublicKey, codes: SasCodes, earlyMac: SasMac?) {
        self.agreement = agreement
        self.theirKey = theirKey
        self.codes = codes
        self.earlyMac = earlyMac
    }
}

/// The short authentication strings of one exchange: the methods both sides offered.
package struct SasCodes: Sendable, Equatable {
    /// The seven emoji, when both offered `emoji`.
    package let emoji: SasEmojiCode?
    /// The three numbers, when both offered `decimal`.
    package let decimals: SasDecimalCode?

    /// Codes from their parts.
    package init(emoji: SasEmojiCode?, decimals: SasDecimalCode?) {
        self.emoji = emoji
        self.decimals = decimals
    }
}

/// The user confirmed the SAS; our MAC was sent.
package struct SasConfirmation: Sendable, Equatable {
    /// The agreement.
    package let agreement: SasAgreement
    /// The peer's ephemeral key.
    package let theirKey: Curve25519PublicKey

    /// A confirmation from its parts.
    package init(agreement: SasAgreement, theirKey: Curve25519PublicKey) {
        self.agreement = agreement
        self.theirKey = theirKey
    }
}

/// The peer scanned the code this device shows.
package struct QRExchange: Sendable, Equatable {
    /// The code that was scanned.
    package let shownCode: VerificationQRCode

    /// An exchange from its parts.
    package init(shownCode: VerificationQRCode) {
        self.shownCode = shownCode
    }
}

/// A QR step held for the peer device's keys (`qrHeld`).
package enum HeldQR: Sendable, Equatable {
    /// The user scanned the peer's code, a code of this flow: its keys are checked against the stored ones once the query
    /// is answered, and on a match the reciprocating start goes out.
    case scan(VerificationQRCode)
    /// The peer scanned the code this device shows and its `m.reciprocate.v1` carried the code's secret: the user is asked
    /// to confirm the scan once the query lists the peer device.
    case reciprocate(QRExchange)
}

/// Signature uploads waiting for their read-back.
package struct PendingSignatures: Sendable, Equatable {
    /// What was verified.
    package let subjects: VerifiedSubjects
    /// The uploads not confirmed yet.
    package let pending: [SignatureTarget]
    /// What follows once every upload is confirmed.
    package let next: AfterSignatures

    /// Pending signatures from their parts.
    package init(subjects: VerifiedSubjects, pending: [SignatureTarget], next: AfterSignatures) {
        self.subjects = subjects
        self.pending = pending
        self.next = next
    }
}

/// One signature this device uploads after a verification.
package enum SignatureTarget: Sendable, Hashable, CaseIterable {
    /// The peer own device's key, signed with our self-signing key.
    case peerDevice
    /// The peer user's master key, signed with our user-signing key.
    case peerMaster
    /// This device's own key, signed with the self-signing key received by secret sharing.
    case ownDevice

    /// The persisted name.
    var name: String {
        switch self {
        case .peerDevice: "peerDevice"
        case .peerMaster: "peerMaster"
        case .ownDevice: "ownDevice"
        }
    }

    /// The target with `name`.
    init?(name: String) {
        guard let match = Self.allCases.first(where: { $0.name == name }) else {
            return nil
        }
        self = match
    }
}

/// What a flow does once its signature uploads are confirmed.
package enum AfterSignatures: Sendable, Equatable {
    /// It is verified.
    case finish
    /// This device is new: it requests the secrets from the verified device (self-verification).
    case requestSecrets
}

/// Self-verification waiting for the secrets and this device's self-signature.
package struct PendingSecrets: Sendable, Equatable {
    /// What was verified.
    package let subjects: VerifiedSubjects
    /// The secrets asked for that the flow waits for (a backup key asked for while no backup version was read is not
    /// among them: it may not exist).
    package let requested: [SecretName]
    /// The secrets received, validated and stored.
    package let received: [SecretName]
    /// Where this device's own signature stands.
    package let selfSignature: SelfSignature

    /// Pending secrets from their parts.
    package init(subjects: VerifiedSubjects, requested: [SecretName], received: [SecretName], selfSignature: SelfSignature) {
        self.subjects = subjects
        self.requested = requested
        self.received = received
        self.selfSignature = selfSignature
    }

    /// The requested secrets not received yet.
    var missing: Set<SecretName> {
        Set(requested).subtracting(received)
    }

    /// The missing secrets the flow waits for: the cross-signing keys. The backup key is asked for and kept when it comes,
    /// even after the flow ended (`SecretReceipt` answers outstanding requests, not the flow), but never waited for: a
    /// device that does not hold it never sends it (Element's often does not), and this Mac is verified without it.
    var awaitedMissing: Set<SecretName> {
        missing.subtracting([.megolmBackupV1])
    }

    /// How the flow ends once this device's signature is confirmed and nothing awaited is missing: verified, or, while
    /// the backup key asked for has not come, verified without it, so the sheet can say the recovery key restores the
    /// older messages.
    var finished: VerificationResult {
        missing.isEmpty ? .verified(subjects) : .verifiedWithoutSecrets(missing: missing)
    }
}

/// This device's self-signature during self-verification.
///
/// Self-verification ends `verified` only when the signature is read back and every requested secret arrived
/// (C68, EI 1.24 step 3), and the two finish in either order, so the signature keeps its confirmed state while
/// the flow still waits for the other secrets.
package enum SelfSignature: Sendable, Equatable {
    /// The self-signing key has not arrived.
    case waitingForKey
    /// The signature is being uploaded and read back.
    case uploading
    /// The signature was read back; the flow waits only for the secrets still missing.
    case confirmed
}
