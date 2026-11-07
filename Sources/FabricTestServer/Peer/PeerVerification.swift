package import FabricCore
package import FabricCrypto
import FabricJSON

/// SAS verification of an in-process peer (spec `client-server-api` "Key verification framework" and "Short
/// Authentication String (SAS) verification"), by to-device messages only, so a test can verify the peer with Fabric's
/// production flow (or with another peer) in both directions:
///
/// - the peer requests (`requestVerification(of:device:at:)`), the other device answers `ready`, and either side
///   starts SAS (`startSas(_:)` for the peer);
/// - the other device requests, the peer answers `ready` (`acceptVerification(_:)`), and either side starts; a start
///   without a request (deprecated, still to be handled) waits for `acceptVerification(_:)` too.
///
/// Within a flow the peer answers as a client does without asking its user: it accepts a start in a ready flow, sends
/// its ephemeral key after the accept (as the starter) or after the other key (as the accepter), checks the accepter's
/// commitment, and checks the other device's MAC and sends `done` once its own MAC is out. What a user decides is the
/// test's call: answering a request, starting, confirming that the codes match (`confirmSas(_:)`, which sends the MAC)
/// or cancelling (`cancelVerification(_:code:)`). A tie of two starts is broken as the spec says.
///
/// The peer offers and accepts only `curve25519-hkdf-sha256`, `sha256` and the v2 MAC (`hkdf-hmac-sha256.v2`), with
/// the decimal and emoji codes; another offer is cancelled with `m.unknown_method`. It MACs its device's Ed25519 key and,
/// once it published a cross-signing identity, its master key, so the other device can verify both (spec v1.18: the
/// master key SHOULD be included between two users). It verifies the other device's key and the other user's master key
/// as its `/keys/query` answered them when the flow started (queried again when unknown or changed), and cancels with
/// `m.key_mismatch` a MAC of any other key or one that does not match. The arithmetic is FabricCrypto's `Sas`, which
/// `SasInteropTests` checks against vodozemac; the messages are written from the spec by member name.
///
/// The peer keeps no deadlines (it has no clock): a test that wants a flow to time out cancels it. A message for a
/// flow it does not know is counted and not answered, since a to-device envelope does not name the device that sent it.
extension InProcessPeer {
    /// The event type prefix of the verification framework.
    static let verificationPrefix = "m.key.verification."
    /// The method name of SAS.
    static let sasMethod = "m.sas.v1"
    /// The key agreement protocol the peer runs.
    static let keyAgreement = "curve25519-hkdf-sha256"
    /// The hash the peer runs.
    static let sasHash = "sha256"
    /// The MAC method the peer runs.
    static let macMethod = "hkdf-hmac-sha256.v2"
    /// The codes the peer shows, in the order it lists them.
    static let shortCodes = ["decimal", "emoji"]

    /// The verification flows the peer took part in, in the order they began.
    package var verifications: [PeerVerification] {
        verificationFlows.map(\.summary)
    }

    /// Flow `id` as the peer sees it; absent when it never took part in one.
    package func verification(_ id: String) -> PeerVerification? {
        verificationFlows.first { $0.id == id }?.summary
    }

    /// Requests verification of `user`'s `device` by to-device message, offering `m.sas.v1`, stamped `timestamp` (the
    /// homeserver clock's now: the other device ignores a request older than ten minutes). Returns the flow's ID, its
    /// `transaction_id`.
    @discardableResult
    package func requestVerification(of user: UserId, device: DeviceId, at timestamp: ServerInstant) async throws(PeerError) -> String {
        let id = nextTransaction()
        verificationFlows.append(PeerSasFlow(id: id, otherUser: user, otherDevice: device, ephemeral: try ephemeralKey(), stage: .requestSent))
        try await sendVerification(
            "request", in: id,
            [
                ModelMember("from_device", .string(deviceId.rawValue)), ModelMember("methods", [.string(Self.sasMethod)]),
                ModelMember("timestamp", .number(JSONNumber(timestamp.milliseconds))),
            ])
        return id
    }

    /// Accepts flow `id` as its user would: a request is answered with `ready` offering `m.sas.v1`, a start without a
    /// request with `accept`. A request that does not offer `m.sas.v1` is `noCommonMethod`; a flow in another phase is
    /// `outOfStep`.
    package func acceptVerification(_ id: String) async throws(PeerError) {
        let flow = try verificationFlow(id)
        switch flow.stage {
        case .requestReceived(let methods):
            guard methods.contains(Self.sasMethod) else {
                throw .verification(.noCommonMethod)
            }
            try await sendVerification(
                "ready", in: id, [ModelMember("from_device", .string(deviceId.rawValue)), ModelMember("methods", [.string(Self.sasMethod)])])
            setStage(.ready, of: id)
        case .startReceived(let start):
            try await acceptStart(start, of: flow)
        default:
            throw .verification(.outOfStep(flow.summary.phase))
        }
    }

    /// Starts SAS in ready flow `id` as its user would, offering what the peer runs, and fixes the other device's key
    /// and its user's master key as the peer's `/keys/query` answers them now. A device the answer does not list is
    /// `unknownDevice`; a flow that is not ready is `outOfStep`.
    package func startSas(_ id: String) async throws(PeerError) {
        let flow = try verificationFlow(id)
        guard case .ready = flow.stage else {
            throw .verification(.outOfStep(flow.summary.phase))
        }
        guard let pinned = try await pinnedKeys(of: flow) else {
            throw .verification(.unknownDevice)
        }
        let start = verificationContent(
            in: id,
            [
                ModelMember("from_device", .string(deviceId.rawValue)), ModelMember("method", .string(Self.sasMethod)),
                ModelMember("key_agreement_protocols", [.string(Self.keyAgreement)]), ModelMember("hashes", [.string(Self.sasHash)]),
                ModelMember("message_authentication_codes", [.string(Self.macMethod)]),
                ModelMember("short_authentication_string", .array(Self.shortCodes.map { .string($0) })),
            ])
        let canonical = try canonicalBytes(start)
        try await sendVerificationContent("start", start, to: flow)
        setStage(.startSent(PeerSasStart(canonical: canonical, pinned: pinned)), of: id)
    }

    /// Tells flow `id` that the codes match, as its user would: the peer's MAC goes out, and a MAC of the other device
    /// that came first is checked now. A flow not comparing codes is `outOfStep`.
    package func confirmSas(_ id: String) async throws(PeerError) {
        let flow = try verificationFlow(id)
        guard case .comparing(let session, let early) = flow.stage else {
            throw .verification(.outOfStep(flow.summary.phase))
        }
        try await sendVerificationContent("mac", try ownMac(session, of: flow), to: flow)
        setStage(.macSent(session), of: id)
        if let early {
            try await checkMac(early, session: session, of: flow)
        }
    }

    /// Cancels flow `id` with `code`, as its user would (`m.user`, or `m.mismatched_sas` when the codes differ). A flow
    /// that ended is `outOfStep`.
    package func cancelVerification(_ id: String, code: PeerCancelCode) async throws(PeerError) {
        let flow = try verificationFlow(id)
        switch flow.stage {
        case .verified, .cancelled:
            throw .verification(.outOfStep(flow.summary.phase))
        default:
            try await cancel(flow, code)
        }
    }

    // MARK: Receiving

    /// Handles one `m.key.verification.*` to-device event from `/sync`.
    func receiveVerification(_ event: JSONValue) async throws(PeerError) {
        guard let type = event.field("type")?.textValue, let content = event.field("content"),
            let sender = event.field("sender")?.textValue.flatMap({ try? UserId($0) }), let id = content.field("transaction_id")?.textValue
        else {
            counts.verificationIgnored &+= 1
            return
        }
        let kind = String(type.dropFirst(Self.verificationPrefix.count))
        guard let flow = verificationFlows.first(where: { $0.id == id }) else {
            try opening(kind, content, from: sender, id: id)
            return
        }
        guard flow.otherUser == sender, !flow.stage.hasEnded else {
            counts.verificationIgnored &+= 1
            return
        }
        counts.verificationReceived &+= 1
        try await advance(flow, kind, content)
    }

    /// A message naming no known flow: a request or a start without a request opens one that waits for the test's
    /// `acceptVerification(_:)`; anything else is counted and left.
    private func opening(_ kind: String, _ content: JSONValue, from sender: UserId, id: String) throws(PeerError) {
        guard kind == "request" || kind == "start", let device = content.field("from_device")?.textValue.flatMap({ try? DeviceId($0) })
        else {
            counts.verificationIgnored &+= 1
            return
        }
        let stage: PeerSasStage
        if kind == "request" {
            stage = .requestReceived((content.field("methods")?.arrayElements ?? []).compactMap(\.textValue))
        } else {
            stage = .startReceived(content)
        }
        counts.verificationReceived &+= 1
        verificationFlows.append(PeerSasFlow(id: id, otherUser: sender, otherDevice: device, ephemeral: try ephemeralKey(), stage: stage))
    }

    /// Moves `flow`, which has not ended, on with a message of `kind` the other device sent in it. A message after the
    /// end never comes here: `receiveVerification(_:)` counts it as ignored, and not as handled too.
    private func advance(_ flow: PeerSasFlow, _ kind: String, _ content: JSONValue) async throws(PeerError) {
        switch (flow.stage, kind) {
        case (_, "cancel"):
            let code = content.field("code")?.textValue ?? ""
            setStage(.cancelled(PeerSasCancellation(code: code, by: .other)), of: flow.id)
        case (.requestSent, "ready"):
            let methods = (content.field("methods")?.arrayElements ?? []).compactMap(\.textValue)
            guard methods.contains(Self.sasMethod) else {
                try await cancel(flow, .unknownMethod)
                return
            }
            setStage(.ready, of: flow.id)
        case (.ready, "start"):
            try await acceptStart(content, of: flow)
        case (.startSent(let sent), "start"):
            try await simultaneousStart(content, ours: sent, of: flow)
        case (.startSent(let sent), "accept"):
            try await accepted(content, start: sent, of: flow)
        case (.acceptSent(let agreement), "key"):
            guard let theirKey = content.field("key")?.textValue.flatMap({ try? Curve25519PublicKey(base64: $0) }) else {
                try await cancel(flow, .invalidMessage)
                return
            }
            try await sendVerificationContent(
                "key", verificationContent(in: flow.id, [ModelMember("key", .string(flow.ephemeral.publicKey.base64))]), to: flow)
            try await comparing(agreement, theirKey: theirKey, of: flow)
        case (.keySent(let agreement, let commitment), "key"):
            guard let theirKey = content.field("key")?.textValue.flatMap({ try? Curve25519PublicKey(base64: $0) }) else {
                try await cancel(flow, .invalidMessage)
                return
            }
            guard Sas.commitmentMatches(commitment, publicKey: theirKey, canonicalStartContent: agreement.canonicalStart) == .equal else {
                try await cancel(flow, .mismatchedCommitment)
                return
            }
            try await comparing(agreement, theirKey: theirKey, of: flow)
        case (.comparing(let session, _), "mac"):
            setStage(.comparing(session, earlyMac: content), of: flow.id)
        case (.macSent(let session), "mac"):
            try await checkMac(content, session: session, of: flow)
        case (.awaitingDone(let verified), "done"):
            setStage(.verified(verified), of: flow.id)
        default:
            try await cancel(flow, .unexpectedMessage)
        }
    }

    /// Accepts the other device's SAS `start` content in `flow`: the peer's choices out of its offer, the other device's
    /// key and its user's master key fixed, and the accept with the commitment to the peer's ephemeral key.
    private func acceptStart(_ start: JSONValue, of flow: PeerSasFlow) async throws(PeerError) {
        let offered = { (name: String) in (start.field(name)?.arrayElements ?? []).compactMap(\.textValue) }
        let codes = Self.shortCodes.filter(offered("short_authentication_string").contains)
        guard start.field("method")?.textValue == Self.sasMethod, offered("key_agreement_protocols").contains(Self.keyAgreement),
            offered("hashes").contains(Self.sasHash), offered("message_authentication_codes").contains(Self.macMethod), codes.contains("decimal")
        else {
            try await cancel(flow, .unknownMethod)
            return
        }
        guard let pinned = try await pinnedKeys(of: flow) else {
            try await cancel(flow, .keyMismatch)
            return
        }
        let canonical = try canonicalBytes(start)
        let commitment = Sas.commitment(publicKey: flow.ephemeral.publicKey, canonicalStartContent: canonical)
        let accept = verificationContent(
            in: flow.id,
            [
                ModelMember("method", .string(Self.sasMethod)), ModelMember("key_agreement_protocol", .string(Self.keyAgreement)),
                ModelMember("hash", .string(Self.sasHash)), ModelMember("message_authentication_code", .string(Self.macMethod)),
                ModelMember("short_authentication_string", .array(codes.map { .string($0) })), ModelMember("commitment", .string(commitment)),
            ])
        try await sendVerificationContent("accept", accept, to: flow)
        setStage(.acceptSent(PeerSasAgreement(side: .accepter, codes: codes, pinned: pinned, canonicalStart: canonical)), of: flow.id)
    }

    /// The other device started too while the peer's start waits: the start of the larger user ID (the larger device ID
    /// between two devices of one user), by UTF-8 bytes, is ignored. When that is the peer's, it accepts the other one.
    private func simultaneousStart(_ start: JSONValue, ours: PeerSasStart, of flow: PeerSasFlow) async throws(PeerError) {
        guard start.field("method")?.textValue == Self.sasMethod else {
            try await cancel(flow, .unexpectedMessage)
            return
        }
        let ourStartIsIgnored =
            flow.otherUser == userId
            ? flow.otherDevice.rawValue.utf8.lexicographicallyPrecedes(deviceId.rawValue.utf8)
            : flow.otherUser.rawValue.utf8.lexicographicallyPrecedes(userId.rawValue.utf8)
        guard ourStartIsIgnored else {
            return
        }
        setStage(.ready, of: flow.id)
        try await acceptStart(start, of: flow)
    }

    /// The accept of the peer's start: its choices must be the peer's offer; the peer's key goes out and the commitment
    /// waits for the accepter's key.
    private func accepted(_ accept: JSONValue, start: PeerSasStart, of flow: PeerSasFlow) async throws(PeerError) {
        let codes = (accept.field("short_authentication_string")?.arrayElements ?? []).compactMap(\.textValue)
        guard accept.field("key_agreement_protocol")?.textValue == Self.keyAgreement, accept.field("hash")?.textValue == Self.sasHash,
            accept.field("message_authentication_code")?.textValue == Self.macMethod, !codes.isEmpty, codes.allSatisfy(Self.shortCodes.contains),
            let commitment = accept.field("commitment")?.textValue
        else {
            try await cancel(flow, .unknownMethod)
            return
        }
        try await sendVerificationContent(
            "key", verificationContent(in: flow.id, [ModelMember("key", .string(flow.ephemeral.publicKey.base64))]), to: flow)
        let agreement = PeerSasAgreement(side: .starter, codes: codes, pinned: start.pinned, canonicalStart: start.canonical)
        setStage(.keySent(agreement, commitment: commitment), of: flow.id)
    }

    /// Both ephemeral keys are known: the shared secret gives the codes the users compare.
    private func comparing(_ agreement: PeerSasAgreement, theirKey: Curve25519PublicKey, of flow: PeerSasFlow) async throws(PeerError) {
        guard let secret = try? Sas.establish(flow.ephemeral, theirKey) else {
            try await cancel(flow, .keyMismatch)
            return
        }
        let us = SasParty(userId: userId, deviceId: deviceId, ephemeralKey: flow.ephemeral.publicKey)
        let them = SasParty(userId: flow.otherUser, deviceId: flow.otherDevice, ephemeralKey: theirKey)
        let exchange =
            switch agreement.side {
            case .starter: SasExchange(starter: us, accepter: them, flowId: flow.id)
            case .accepter: SasExchange(starter: them, accepter: us, flowId: flow.id)
            }
        let codes = PeerSasCodes(
            decimals: agreement.codes.contains("decimal") ? Sas.decimals(secret, exchange: exchange, agreement: .curve25519HkdfSha256) : nil,
            emoji: agreement.codes.contains("emoji") ? Sas.emoji(secret, exchange: exchange, agreement: .curve25519HkdfSha256) : nil)
        setStage(.comparing(PeerSasSession(agreement: agreement, secret: secret, codes: codes), earlyMac: nil), of: flow.id)
    }

    /// The peer's `m.key.verification.mac` content: the v2 MAC of its device key and, once published, its master key,
    /// and of their key IDs.
    private func ownMac(_ session: PeerSasSession, of flow: PeerSasFlow) throws(PeerError) -> JSONValue {
        let context = SasMacContext(
            senderUser: userId, senderDevice: deviceId, receiverUser: flow.otherUser, receiverDevice: flow.otherDevice, flowId: flow.id)
        var keys = [ModelMember("ed25519:" + deviceId.rawValue, .string(signingKey))]
        if let masterKey {
            keys.append(ModelMember("ed25519:" + masterKey, .string(masterKey)))
        }
        let macs = keys.map { key in
            let mac = Sas.mac(session.secret, method: .hkdfHmacSha256V2, context: context, keyId: key.key, key: key.value.textValue ?? "")
            return ModelMember(key.key, .string(mac))
        }
        let list = Sas.keyListMac(session.secret, method: .hkdfHmacSha256V2, context: context, keyIds: keys.map(\.key))
        return verificationContent(in: flow.id, [ModelMember("keys", .string(list)), ModelMember("mac", .members(macs))])
    }

    /// Checks the other device's MAC once the peer's is out: the MAC of the key IDs, then each key, which must be the
    /// other device's key (always present) or its user's master key as fixed at the start. A match sends `done` and the
    /// flow waits for the other `done`; anything else cancels with `m.key_mismatch`.
    private func checkMac(_ content: JSONValue, session: PeerSasSession, of flow: PeerSasFlow) async throws(PeerError) {
        let context = SasMacContext(
            senderUser: flow.otherUser, senderDevice: flow.otherDevice, receiverUser: userId, receiverDevice: deviceId, flowId: flow.id)
        let macs = content.field("mac")?.objectMembers ?? []
        let ids = macs.map(\.key.rawValue)
        let deviceKeyId = "ed25519:" + flow.otherDevice.rawValue
        var allowed = [deviceKeyId: session.agreement.pinned.deviceKey]
        if let master = session.agreement.pinned.masterKey {
            allowed["ed25519:" + master] = master
        }
        let listMatches = content.field("keys")?.textValue.map {
            Sas.verifyKeyListMac($0, session.secret, method: .hkdfHmacSha256V2, context: context, keyIds: ids) == .equal
        }
        let keysMatch = macs.allSatisfy { mac in
            guard let key = allowed[mac.key.rawValue], let value = mac.value.textValue else {
                return false
            }
            return Sas.verifyMac(value, session.secret, method: .hkdfHmacSha256V2, context: context, keyId: mac.key.rawValue, key: key) == .equal
        }
        guard listMatches == true, ids.contains(deviceKeyId), Set(ids).count == ids.count, keysMatch else {
            try await cancel(flow, .keyMismatch)
            return
        }
        let master = session.agreement.pinned.masterKey.flatMap { ids.contains("ed25519:" + $0) ? $0 : nil }
        try await sendVerificationContent("done", verificationContent(in: flow.id, []), to: flow)
        setStage(.awaitingDone(PeerSasVerified(deviceKey: session.agreement.pinned.deviceKey, masterKey: master)), of: flow.id)
    }

    // MARK: Parts

    /// The other device's Ed25519 key and its user's master key as the peer's `/keys/query` answers them, queried again
    /// when the device is not listed or the user's list changed; absent when the answer does not list the device.
    private func pinnedKeys(of flow: PeerSasFlow) async throws(PeerError) -> PeerSasPinned? {
        let user = flow.otherUser.rawValue
        if devices[user]?[flow.otherDevice.rawValue] == nil || staleUsers.contains(user) {
            try await queryDevices([user])
        }
        guard let device = devices[user]?[flow.otherDevice.rawValue] else {
            return nil
        }
        return PeerSasPinned(deviceKey: device.signingKey, masterKey: masterKeys[user])
    }

    /// Sends `m.key.verification.cancel` with `code` in `flow` and ends it.
    private func cancel(_ flow: PeerSasFlow, _ code: PeerCancelCode) async throws(PeerError) {
        setStage(.cancelled(PeerSasCancellation(code: code.rawValue, by: .peer)), of: flow.id)
        try await sendVerificationContent(
            "cancel",
            verificationContent(in: flow.id, [ModelMember("code", .string(code.rawValue)), ModelMember("reason", .string(code.reason))]),
            to: flow)
    }

    /// Sends `m.key.verification.<kind>` with `members` and the flow's `transaction_id` to the other device of flow `id`.
    private func sendVerification(_ kind: String, in id: String, _ members: [ModelMember]) async throws(PeerError) {
        try await sendVerificationContent(kind, verificationContent(in: id, members), to: try verificationFlow(id))
    }

    /// Sends `content` as `m.key.verification.<kind>` to `flow`'s other device.
    private func sendVerificationContent(_ kind: String, _ content: JSONValue, to flow: PeerSasFlow) async throws(PeerError) {
        try await sendToDevice(type: Self.verificationPrefix + kind, content: content, to: flow.otherUser, device: flow.otherDevice)
        counts.verificationSent &+= 1
    }

    /// `members` and the flow's `transaction_id`, as every to-device verification message carries it.
    private func verificationContent(in id: String, _ members: [ModelMember]) -> JSONValue {
        .members(members + [ModelMember("transaction_id", .string(id))])
    }

    /// The canonical JSON of `content`, the bytes a commitment covers.
    private func canonicalBytes(_ content: JSONValue) throws(PeerError) -> [UInt8] {
        do {
            return try CanonicalJSON.encode(content)
        } catch {
            throw .crypto("canonical JSON: \(error)")
        }
    }

    /// A new ephemeral Curve25519 key for a flow.
    private func ephemeralKey() throws(PeerError) -> Curve25519PrivateKey {
        do {
            return try Curve25519PrivateKey.generate()
        } catch {
            throw .crypto("ephemeral key: \(error)")
        }
    }

    /// Flow `id`, or `unknownFlow`.
    private func verificationFlow(_ id: String) throws(PeerError) -> PeerSasFlow {
        guard let flow = verificationFlows.first(where: { $0.id == id }) else {
            throw .verification(.unknownFlow)
        }
        return flow
    }

    /// Moves flow `id` to `stage`.
    private func setStage(_ stage: PeerSasStage, of id: String) {
        guard let index = verificationFlows.firstIndex(where: { $0.id == id }) else {
            return
        }
        verificationFlows[index].stage = stage
    }
}

/// One verification flow of a peer as a test reads it.
package struct PeerVerification: Sendable, Equatable {
    /// The flow's ID, its `transaction_id`.
    package let id: String
    /// The other user.
    package let otherUser: UserId
    /// The other device.
    package let otherDevice: DeviceId
    /// Where the flow stands.
    package let phase: PeerSasPhase
}

/// Where a peer's verification flow stands.
package enum PeerSasPhase: Sendable, Equatable {
    /// The peer's request waits for `ready`.
    case requested
    /// The other device's request waits for `acceptVerification(_:)`.
    case requestReceived
    /// Both offered SAS; either side may start.
    case ready
    /// The other device's start without a request waits for `acceptVerification(_:)`.
    case startReceived
    /// The peer's start waits for `accept`.
    case started
    /// The peer accepted the other start and waits for the other ephemeral key.
    case accepted
    /// The peer, the starter, sent its ephemeral key and waits for the accepter's.
    case keysExchanging
    /// Both keys are known: these are the codes to compare, and `confirmSas(_:)` is the user's yes.
    case comparing(PeerSasCodes)
    /// The peer sent its MAC (its user confirmed these codes) and waits for the other MAC.
    case confirmed(PeerSasCodes)
    /// The other MAC matched these keys and the peer sent `done`; the other `done` has not come.
    case macChecked(PeerSasVerified)
    /// Both devices sent `done`: the peer verified these keys and the other device the peer's.
    case verified(PeerSasVerified)
    /// The flow was cancelled.
    case cancelled(PeerSasCancellation)
}

/// The codes both users compare.
package struct PeerSasCodes: Sendable, Equatable {
    /// The three numbers, when both offered `decimal`.
    package let decimals: SasDecimalCode?
    /// The seven emoji, when both offered `emoji`.
    package let emoji: SasEmojiCode?
}

/// The keys a peer verified by SAS.
package struct PeerSasVerified: Sendable, Equatable {
    /// The other device's Ed25519 key, unpadded Base64.
    package let deviceKey: String
    /// The other user's master key, unpadded Base64, when the other device MACed it.
    package let masterKey: String?

    /// The keys of a verification; the peer makes them, a test the ones it expects.
    package init(deviceKey: String, masterKey: String?) {
        self.deviceKey = deviceKey
        self.masterKey = masterKey
    }
}

/// How a verification flow was cancelled.
package struct PeerSasCancellation: Sendable, Equatable {
    /// The `code` of the cancel message.
    package let code: String
    /// Who sent it.
    package let by: PeerSasSide

    /// A cancellation; the peer records them, a test writes the one it expects.
    package init(code: String, by: PeerSasSide) {
        self.code = code
        self.by = by
    }
}

/// One side of a peer's verification flow.
package enum PeerSasSide: Sendable, Equatable {
    /// The peer.
    case peer
    /// The other device.
    case other
}

/// The cancellation codes a peer sends (spec `m.key.verification.cancel` and "Verification messages specific to SAS").
package enum PeerCancelCode: String, Sendable, CaseIterable {
    /// The user cancelled.
    case user = "m.user"
    /// The devices agree on no key agreement, hash, MAC or SAS method.
    case unknownMethod = "m.unknown_method"
    /// A message came out of sequence.
    case unexpectedMessage = "m.unexpected_message"
    /// A key was not verified.
    case keyMismatch = "m.key_mismatch"
    /// A message was invalid.
    case invalidMessage = "m.invalid_message"
    /// The commitment did not match the accepter's key.
    case mismatchedCommitment = "m.mismatched_commitment"
    /// The user said the codes differ.
    case mismatchedSas = "m.mismatched_sas"

    /// The `reason` the peer writes beside the code.
    var reason: String {
        switch self {
        case .user: "The user cancelled"
        case .unknownMethod: "No common method"
        case .unexpectedMessage: "Unexpected message"
        case .keyMismatch: "The keys could not be verified"
        case .invalidMessage: "Invalid message"
        case .mismatchedCommitment: "The commitment did not match"
        case .mismatchedSas: "The codes did not match"
        }
    }
}

/// Why a peer refused a verification step a test asked for.
package enum PeerVerificationRefusal: Error, Sendable, Equatable {
    /// The peer took part in no flow of that ID.
    case unknownFlow
    /// The flow stands where the step does not apply.
    case outOfStep(PeerSasPhase)
    /// The other device's request does not offer `m.sas.v1`.
    case noCommonMethod
    /// The peer's `/keys/query` does not list the other device.
    case unknownDevice
}

/// A peer's verification flow with the secrets it runs on.
struct PeerSasFlow: Sendable {
    /// The `transaction_id`.
    let id: String
    /// The other user.
    let otherUser: UserId
    /// The other device.
    let otherDevice: DeviceId
    /// The peer's ephemeral key of the flow.
    let ephemeral: Curve25519PrivateKey
    /// Where it stands.
    var stage: PeerSasStage

    /// The flow as a test reads it.
    var summary: PeerVerification {
        PeerVerification(id: id, otherUser: otherUser, otherDevice: otherDevice, phase: stage.phase)
    }
}

/// Where a peer's verification flow stands, with what each step needs.
enum PeerSasStage: Sendable {
    /// The peer's request waits for `ready`.
    case requestSent
    /// The other request, with the methods it offers, waits for the test.
    case requestReceived([String])
    /// Both offered SAS.
    case ready
    /// The other start without a request, its content as received, waits for the test.
    case startReceived(JSONValue)
    /// The peer's start waits for `accept`.
    case startSent(PeerSasStart)
    /// The peer accepted and waits for the other key.
    case acceptSent(PeerSasAgreement)
    /// The peer started, sent its key and holds the accepter's commitment.
    case keySent(PeerSasAgreement, commitment: String)
    /// The codes are shown; a MAC that came before the user's yes waits here.
    case comparing(PeerSasSession, earlyMac: JSONValue?)
    /// The peer's MAC is out.
    case macSent(PeerSasSession)
    /// The other MAC matched; the other `done` has not come.
    case awaitingDone(PeerSasVerified)
    /// Both sent `done`.
    case verified(PeerSasVerified)
    /// Cancelled.
    case cancelled(PeerSasCancellation)

    /// Whether the flow ended, verified or cancelled: a message after the end is ignored, not handled.
    var hasEnded: Bool {
        switch self {
        case .verified, .cancelled: true
        case .requestSent, .requestReceived, .ready, .startReceived, .startSent, .acceptSent, .keySent, .comparing, .macSent, .awaitingDone:
            false
        }
    }

    /// The phase a test reads.
    var phase: PeerSasPhase {
        switch self {
        case .requestSent: .requested
        case .requestReceived: .requestReceived
        case .ready: .ready
        case .startReceived: .startReceived
        case .startSent: .started
        case .acceptSent: .accepted
        case .keySent: .keysExchanging
        case .comparing(let session, _): .comparing(session.codes)
        case .macSent(let session): .confirmed(session.codes)
        case .awaitingDone(let verified): .macChecked(verified)
        case .verified(let verified): .verified(verified)
        case .cancelled(let cancellation): .cancelled(cancellation)
        }
    }
}

/// The peer's start as it sent it, and the keys it fixed.
struct PeerSasStart: Sendable {
    /// The canonical JSON of the start content, which the accepter's commitment covers.
    let canonical: [UInt8]
    /// The keys being verified.
    let pinned: PeerSasPinned
}

/// What both devices agreed on in a flow.
struct PeerSasAgreement: Sendable {
    /// Which side the peer is.
    let side: PeerSasRole
    /// The codes both show.
    let codes: [String]
    /// The keys being verified.
    let pinned: PeerSasPinned
    /// The canonical JSON of the start content.
    let canonicalStart: [UInt8]
}

/// The peer's side of SAS.
enum PeerSasRole: Sendable {
    /// The peer sent the start.
    case starter
    /// The peer sent the accept.
    case accepter
}

/// The other device's key and its user's master key, fixed when the flow started.
struct PeerSasPinned: Sendable {
    /// The device's Ed25519 key.
    let deviceKey: String
    /// The user's master key, when the user published one.
    let masterKey: String?
}

/// A flow whose two ephemeral keys are known.
struct PeerSasSession: Sendable {
    /// What both agreed on.
    let agreement: PeerSasAgreement
    /// The shared secret.
    let secret: SasSharedSecret
    /// The codes.
    let codes: PeerSasCodes
}
