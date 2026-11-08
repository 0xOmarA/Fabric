package import FabricCore
package import FabricCrypto
internal import FabricJSON
package import FabricProtocol

/// SAS key agreement (spec "Short Authentication String (SAS) verification"): start, accept with its
/// commitment, the key exchange, the codes, and the tie-break of simultaneous starts.
extension VerificationMachine {
    /// The offer this device makes: both key agreements, SHA-256, the v2 MAC and the legacy one (for nio,
    /// N1), and both ways of showing the SAS.
    package static let offer = SasStart(
        keyAgreementProtocols: [.curve25519HkdfSha256, .curve25519], hashes: [.sha256],
        messageAuthenticationCodes: [.hkdfHmacSha256V2, .hkdfHmacSha256], shortAuthenticationStrings: [.decimal, .emoji])

    /// A peer message while SAS is negotiating.
    static func receiveNegotiating(
        _ message: PeerMessage, negotiation: SasNegotiation, in phase: VerificationPhase, context: VerificationContext
    ) -> VerificationTransition {
        switch (negotiation, message.body) {
        case (.startSent(let sent), .accept(let accept)):
            return accepted(accept, sent: sent, in: phase, context: context)
        case (.startSent, .start(let start)):
            return simultaneousStart(start, message: message, in: phase, context: context)
        case (.acceptSent(let agreement), .key(let key)):
            guard let theirKey = try? Curve25519PublicKey(base64: key.key) else {
                return cancelling(.invalidMessage, cause: .protocolViolation, in: phase, context: context)
            }
            let ours = VerificationBody.key(SasKey(key: context.secrets.ephemeral.publicKey.base64))
            return comparing(agreement: agreement, theirKey: theirKey, sending: [.send(ours, to: .peer)], in: phase, context: context)
        case (.keySent(let agreement), .key(let key)):
            guard let theirKey = try? Curve25519PublicKey(base64: key.key) else {
                return cancelling(.invalidMessage, cause: .protocolViolation, in: phase, context: context)
            }
            guard case .starter(let commitment) = agreement.side,
                commitmentMatches(commitment, key: theirKey, canonicalStart: agreement.canonicalStart, mac: agreement.mac)
            else {
                return cancelling(.mismatchedCommitment, cause: .commitmentMismatch, in: phase, context: context)
            }
            return comparing(agreement: agreement, theirKey: theirKey, sending: [], in: phase, context: context)
        case (.startHeld, .start(let start)):
            guard case .sasV1(let offer) = start.method, let device = context.flow.peerDevice ?? message.device else {
                return unexpected(in: phase, context: context)
            }
            let received = ReceivedStart(fromDevice: device, offer: offer, canonicalContent: message.canonicalContent)
            return acceptOrHold(received, in: phase, context: context)
        case (.startSent, _), (.acceptSent, _), (.keySent, _), (.acceptHeld, _), (.startHeld, _):
            return unexpected(in: phase, context: context)
        }
    }

    /// This device accepts the peer's start: a legacy request-less start the user accepted, a start received in a ready
    /// flow, or the peer's start while the user's own waits (`startHeld`, never sent, so the peer's is the flow's
    /// start). The keys being verified are the starting device's as stored from `/keys/query` (C70), so the accept goes
    /// out at once unless `awaitsKeys`: a query of the starter's list is due (the request or start itself asked for
    /// one, and the start or the user's accept can come before its answer). Then the accept is held, as `acceptHeld`,
    /// until the query is answered (`deviceListAnswered`), instead of failing the flow and telling the starter
    /// `m.key_mismatch`.
    static func acceptOrHold(_ start: ReceivedStart, in phase: VerificationPhase, context: VerificationContext) -> VerificationTransition {
        guard !awaitsKeys(of: start.fromDevice, context: context) else {
            return .moving(to: .sasNegotiating(.acceptHeld(start)))
        }
        return acceptStart(offer: start.offer, canonicalContent: start.canonicalContent, device: start.fromDevice, in: phase, context: context)
    }

    /// Whether the keys of `device` cannot be fixed yet but a due query may list them: the store does not list it and a
    /// `/keys/query` of the peer user's list is due (EI 1.14). Every caller runs before the flow pinned any keys.
    static func awaitsKeys(of device: DeviceId, context: VerificationContext) -> Bool {
        context.peer.devices[device] == nil && context.peer.listing == .queryDue
    }

    /// A query of the peer user's list was answered: a held accept, start, scan or reciprocate goes on now if the answer
    /// lists the device, fails the flow as an unknown device when the list is the server's answer without it, and stays
    /// held while another query is due (the list changed again while the answered one was in flight). A ready flow
    /// without a code to show builds it if the answer brought the keys it needs (`showingAnsweredCode`).
    static func deviceListAnswered(in phase: VerificationPhase, context: VerificationContext) -> VerificationTransition {
        switch phase {
        case .ready(let ready):
            return showingAnsweredCode(ready, context: context)
        case .sasNegotiating(.acceptHeld(let start)):
            guard !awaitsKeys(of: start.fromDevice, context: context) else {
                return .ignoring(phase, .notApplicable)
            }
            return acceptStart(offer: start.offer, canonicalContent: start.canonicalContent, device: start.fromDevice, in: phase, context: context)
        case .sasNegotiating(.startHeld):
            guard let device = context.flow.peerDevice, !awaitsKeys(of: device, context: context) else {
                return .ignoring(phase, .notApplicable)
            }
            return sendingStart(to: device, in: phase, context: context)
        case .qrHeld(.scan(let code)):
            guard let device = context.flow.peerDevice, !awaitsKeys(of: device, context: context) else {
                return .ignoring(phase, .notApplicable)
            }
            return checkingScan(code, device: device, in: phase, context: context)
        case .qrHeld(.reciprocate(let exchange)):
            guard let device = context.flow.peerDevice, !awaitsKeys(of: device, context: context) else {
                return .ignoring(phase, .notApplicable)
            }
            return exchanging(exchange, device: device, in: phase, context: context)
        case .requested, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .confirmingSignatures, .awaitingSecrets:
            return .ignoring(phase, .notApplicable)
        case .done:
            return .ignoring(phase, .flowClosed)
        }
    }

    /// The user starts SAS in a ready flow: the start is sent and the keys being verified are fixed now, or, while
    /// `awaitsKeys` (the request asked for the peer's list and the user can start before its answer), the start is held
    /// as `startHeld` until the query is answered (`deviceListAnswered`).
    static func startSas(_ ready: ReadyInfo, context: VerificationContext) -> VerificationTransition {
        let phase = VerificationPhase.ready(ready)
        guard ready.common(.sasV1), let device = context.flow.peerDevice else {
            return .ignoring(phase, .notApplicable)
        }
        guard !awaitsKeys(of: device, context: context) else {
            return .moving(to: .sasNegotiating(.startHeld))
        }
        return sendingStart(to: device, in: phase, context: context)
    }

    /// Sends this device's start to `device` and fixes the keys; also the first step of a legacy request-less
    /// start this device makes to a peer without request support.
    static func sendingStart(to device: DeviceId, in phase: VerificationPhase, context: VerificationContext) -> VerificationTransition {
        let pinned: PinnedKeys
        switch fixKeys(device: device, context: context) {
        case .failure(let refusal):
            return refusal.transition(in: phase, context: context)
        case .success(let keys):
            pinned = keys
        }
        let body = VerificationBody.start(VerificationStart(fromDevice: context.own.device, method: .sasV1(offer)))
        let canonical = canonicalContent(of: body, context: context)
        return .moving(
            to: .sasNegotiating(.startSent(SentStart(offer: offer, canonicalContent: canonical))), [.send(body, to: .peer)],
            fixing: FixedPeer(device: device, keys: pinned))
    }

    /// A start received in a ready flow, or as a legacy request-less start the user accepted, whose device's keys are
    /// stored or will not be (`acceptOrHold`): the keys are fixed and the parameters chosen; the accept carries our
    /// commitment.
    static func acceptStart(
        offer: SasStart, canonicalContent: [UInt8], device: DeviceId, in phase: VerificationPhase, context: VerificationContext
    ) -> VerificationTransition {
        let pinned: PinnedKeys
        switch fixKeys(device: device, context: context) {
        case .failure(let refusal):
            return refusal.transition(in: phase, context: context)
        case .success(let keys):
            pinned = keys
        }
        guard let keyAgreement = chooseAgreement(offer.keyAgreementProtocols), offer.hashes.contains(.sha256),
            let mac = chooseMac(offer.messageAuthenticationCodes)
        else {
            return cancelling(.unknownMethod, cause: .protocolViolation, in: phase, context: context)
        }
        let codes = [SasShortAuthenticationString.decimal, .emoji].filter { offer.shortAuthenticationStrings.contains($0) }
        guard !codes.isEmpty else {
            return cancelling(.unknownMethod, cause: .protocolViolation, in: phase, context: context)
        }
        let commitment = commitmentText(key: context.secrets.ephemeral.publicKey, canonicalStart: canonicalContent, mac: mac)
        let accept = SasAccept(
            keyAgreementProtocol: keyAgreement.wire, hash: .sha256, messageAuthenticationCode: mac.wire, shortAuthenticationStrings: codes,
            commitment: commitment)
        let agreement = SasAgreement(side: .accepter, keyAgreement: keyAgreement, mac: mac, shortCodes: codes, canonicalStart: canonicalContent)
        return .moving(
            to: .sasNegotiating(.acceptSent(agreement)), [.send(.accept(accept), to: .peer)], fixing: FixedPeer(device: device, keys: pinned))
    }

    /// A start received in a ready flow; a SAS start is accepted at once or held for its device's keys (`acceptOrHold`).
    static func receivedStart(_ start: VerificationStart, message: PeerMessage, in phase: VerificationPhase, context: VerificationContext)
        -> VerificationTransition
    {
        guard let device = context.flow.peerDevice ?? message.device else {
            return unexpected(in: phase, context: context)
        }
        switch start.method {
        case .sasV1(let offer):
            guard case .ready(let ready) = phase, ready.common(.sasV1) else {
                return cancelling(.unknownMethod, cause: .protocolViolation, in: phase, context: context)
            }
            return acceptOrHold(ReceivedStart(fromDevice: device, offer: offer, canonicalContent: message.canonicalContent), in: phase, context: context)
        case .reciprocateV1(let secret):
            return reciprocated(secret: secret, in: phase, context: context)
        case .incomplete:
            return cancelling(.invalidMessage, cause: .protocolViolation, in: phase, context: context)
        case .unknown:
            return cancelling(.unknownMethod, cause: .protocolViolation, in: phase, context: context)
        }
    }

    /// The accept for our start: its choices must be among what we offered; our key goes out and the
    /// commitment is held until the accepter's key arrives.
    private static func accepted(_ accept: SasAccept, sent: SentStart, in phase: VerificationPhase, context: VerificationContext)
        -> VerificationTransition
    {
        guard let keyAgreement = SasKeyAgreement(wire: accept.keyAgreementProtocol), accept.hash == .sha256,
            let mac = SasMacChoice(wire: accept.messageAuthenticationCode),
            !accept.shortAuthenticationStrings.isEmpty,
            accept.shortAuthenticationStrings.allSatisfy({ sent.offer.shortAuthenticationStrings.contains($0) })
        else {
            return cancelling(.unknownMethod, cause: .protocolViolation, in: phase, context: context)
        }
        let agreement = SasAgreement(
            side: .starter(commitment: accept.commitment), keyAgreement: keyAgreement, mac: mac, shortCodes: accept.shortAuthenticationStrings,
            canonicalStart: sent.canonicalContent)
        let ours = VerificationBody.key(SasKey(key: context.secrets.ephemeral.publicKey.base64))
        return .moving(to: .sasNegotiating(.keySent(agreement)), [.send(ours, to: .peer)])
    }

    /// Both devices sent a start. With the same method the start from the lexicographically larger user ID
    /// (then device ID) is ignored: if that is ours, we become the accepter of theirs; otherwise theirs is
    /// ignored and we keep waiting for the accept. Different methods cancel with `m.unexpected_message`.
    private static func simultaneousStart(
        _ start: VerificationStart, message: PeerMessage, in phase: VerificationPhase, context: VerificationContext
    ) -> VerificationTransition {
        guard case .sasV1(let offer) = start.method else {
            return unexpected(in: phase, context: context)
        }
        let device = context.flow.peerDevice ?? start.fromDevice
        let ourStartIsIgnored =
            context.own.user == context.flow.peerUser
            ? isLarger(context.own.device.rawValue, than: device.rawValue)
            : isLarger(context.own.user.rawValue, than: context.flow.peerUser.rawValue)
        guard ourStartIsIgnored else {
            return .ignoring(phase, .notApplicable)
        }
        return acceptStart(offer: offer, canonicalContent: message.canonicalContent, device: device, in: phase, context: context)
    }

    /// The accept commitment this device sends: the spec's unpadded Base64 of SHA-256 over our key and the start
    /// content, or, to a peer that offered only the legacy MAC (nio 0.26, N1), the lowercase hex of the same
    /// digest, which is the form nio computes and checks (its `hexdigest()`); the digest is the same, only its
    /// spelling follows the one peer the legacy method exists for.
    static func commitmentText(key: Curve25519PublicKey, canonicalStart: [UInt8], mac: SasMacChoice) -> String {
        let base64 = Sas.commitment(publicKey: key, canonicalStartContent: canonicalStart)
        switch mac {
        case .v2: return base64
        case .legacy: return (try? Base64.decode(base64)).map(hex) ?? base64
        }
    }

    /// Whether a received commitment is the one `key` and the start produce: in the spec's Base64 always, and in
    /// nio's lowercase hex too when the legacy MAC was agreed.
    static func commitmentMatches(_ received: String, key: Curve25519PublicKey, canonicalStart: [UInt8], mac: SasMacChoice) -> Bool {
        if case .equal = Sas.commitmentMatches(received, publicKey: key, canonicalStartContent: canonicalStart) {
            return true
        }
        guard case .legacy = mac else {
            return false
        }
        let expected = commitmentText(key: key, canonicalStart: canonicalStart, mac: .legacy)
        return ConstantTime.equal(Array(received.utf8), Array(expected.utf8)) == .equal
    }

    /// Lowercase hex of `bytes`.
    private static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }, as: UTF8.self)
    }

    /// Whether `text` sorts after `other` by code point (UTF-8 byte order), the spec's lexicographic order.
    private static func isLarger(_ text: String, than other: String) -> Bool {
        other.utf8.lexicographicallyPrecedes(text.utf8)
    }

    /// Both keys are known: the shared secret gives the codes to compare.
    private static func comparing(
        agreement: SasAgreement, theirKey: Curve25519PublicKey, sending: [VerificationEffect], in phase: VerificationPhase,
        context: VerificationContext
    ) -> VerificationTransition {
        guard
            let codes = codes(
                agreement: agreement, theirKey: theirKey, identity: context.flow, ownUser: context.own.user, ownDevice: context.own.device,
                secrets: context.secrets)
        else {
            return cancelling(.keyMismatch, cause: .protocolViolation, in: phase, context: context)
        }
        return .moving(to: .sasComparing(SasDisplay(agreement: agreement, theirKey: theirKey, codes: codes, earlyMac: nil)), sending)
    }

    /// The codes of an exchange: the shared secret of the flow's ephemeral key and the peer's key, with the
    /// parties in spec order (starter, accepter) and the fixed peer device; `nil` when the peer device is not
    /// fixed or the peer key is non-contributory.
    package static func codes(
        agreement: SasAgreement, theirKey: Curve25519PublicKey, identity: FlowIdentity, ownUser: UserId, ownDevice: DeviceId,
        secrets: FlowSecrets
    ) -> SasCodes? {
        guard let device = identity.pinned?.device ?? identity.peerDevice, let secret = try? Sas.establish(secrets.ephemeral, theirKey) else {
            return nil
        }
        let us = SasParty(userId: ownUser, deviceId: ownDevice, ephemeralKey: secrets.ephemeral.publicKey)
        let them = SasParty(userId: identity.peerUser, deviceId: device, ephemeralKey: theirKey)
        let exchange =
            switch agreement.side {
            case .starter: SasExchange(starter: us, accepter: them, flowId: identity.id.rawValue)
            case .accepter: SasExchange(starter: them, accepter: us, flowId: identity.id.rawValue)
            }
        return SasCodes(
            emoji: agreement.shortCodes.contains(.emoji) ? Sas.emoji(secret, exchange: exchange, agreement: agreement.keyAgreement) : nil,
            decimals: agreement.shortCodes.contains(.decimal)
                ? Sas.decimals(secret, exchange: exchange, agreement: agreement.keyAgreement) : nil)
    }

    /// The canonical JSON of the content of `body` as this device sends it in the flow.
    static func canonicalContent(of body: VerificationBody, context: VerificationContext) -> [UInt8] {
        let content = VerificationContent(route: context.route, body: body).jsonValue()
        return (try? CanonicalJSON.encode(content)) ?? content.encoded()
    }

    /// `curve25519-hkdf-sha256` when offered, else `curve25519` (EI 1.24).
    private static func chooseAgreement(_ offered: [SasKeyAgreementProtocol]) -> SasKeyAgreement? {
        if offered.contains(.curve25519HkdfSha256) {
            return .curve25519HkdfSha256
        }
        return offered.contains(.curve25519) ? .curve25519 : nil
    }

    /// `hkdf-hmac-sha256.v2` whenever offered (the spec forbids the legacy method then), else the legacy
    /// method; `hmac-sha256` is not supported.
    private static func chooseMac(_ offered: [SasMessageAuthenticationCode]) -> SasMacChoice? {
        if offered.contains(.hkdfHmacSha256V2) {
            return .v2
        }
        return offered.contains(.hkdfHmacSha256) ? .legacy : nil
    }

    /// Fixes the keys being verified from the store (C70): the peer device's stored key and the peer user's
    /// valid master key; refuses an unknown device and a device ID equal to a cross-signing key.
    static func fixKeys(device: DeviceId, context: VerificationContext) -> Result<PinnedKeys, KeyRefusal> {
        if let pinned = context.flow.pinned, pinned.device == device {
            return .success(pinned)
        }
        guard !context.peer.hasKeyCollision else {
            return .failure(.collision)
        }
        guard let stored = context.peer.devices[device] else {
            return .failure(.unknownDevice)
        }
        return .success(PinnedKeys(device: device, deviceKey: stored.deviceKey, masterKey: context.peer.masterKey))
    }
}

/// Why the keys could not be fixed.
enum KeyRefusal: Error, Sendable, Equatable {
    /// The peer device's keys are not stored.
    case unknownDevice
    /// A peer device ID equals one of its cross-signing keys.
    case collision

    /// The flow ends failed and the peer is told the keys could not be matched.
    func transition(in phase: VerificationPhase, context: VerificationContext) -> VerificationTransition {
        let failure: VerificationFailure =
            switch self {
            case .unknownDevice: .peerDeviceUnknown
            case .collision: .crossSigningKeyCollision
            }
        let notice = VerificationBody.cancel(VerificationCancel(code: .keyMismatch, reason: "The keys could not be verified"))
        return .moving(to: .done(.failed(failure)), [.send(notice, to: VerificationMachine.recipients(in: phase, context: context))])
    }
}

/// The wire names of the key agreements.
extension SasKeyAgreement {
    /// The key agreement a wire value names, if Fabric runs it.
    init?(wire: SasKeyAgreementProtocol) {
        switch wire {
        case .curve25519HkdfSha256: self = .curve25519HkdfSha256
        case .curve25519: self = .curve25519
        case .unknown: return nil
        }
    }

    /// The wire value.
    var wire: SasKeyAgreementProtocol {
        switch self {
        case .curve25519HkdfSha256: .curve25519HkdfSha256
        case .curve25519: .curve25519
        }
    }
}

/// The wire names of the MAC methods.
extension SasMacChoice {
    /// The MAC method a wire value names, if Fabric runs it.
    init?(wire: SasMessageAuthenticationCode) {
        switch wire {
        case .hkdfHmacSha256V2: self = .v2
        case .hkdfHmacSha256: self = .legacy
        case .hmacSha256, .unknown: return nil
        }
    }
}
