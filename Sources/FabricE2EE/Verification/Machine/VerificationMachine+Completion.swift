internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol

/// The end of a method and what follows (EI 1.24, C68, C70): the MAC exchange and its checks, the QR scan and
/// reciprocation, the signature uploads, and self-verification's secrets.
extension VerificationMachine {
    /// A peer message in a ready flow: only a start fits.
    static func receiveReady(_ message: PeerMessage, ready: ReadyInfo, context: VerificationContext) -> VerificationTransition {
        guard case .start(let start) = message.body else {
            return unexpected(in: .ready(ready), context: context)
        }
        return receivedStart(start, message: message, in: .ready(ready), context: context)
    }

    /// The user confirmed the codes: our MAC goes out, and a peer MAC that arrived early is checked now.
    static func confirmSas(_ display: SasDisplay, context: VerificationContext) -> VerificationTransition {
        let phase = VerificationPhase.sasComparing(display)
        guard let ours = ourMac(agreement: display.agreement, theirKey: display.theirKey, context: context) else {
            return cancelling(.keyMismatch, cause: .protocolViolation, in: phase, context: context)
        }
        let sending: [VerificationEffect] = [.send(.mac(ours), to: .peer)]
        if let early = display.earlyMac {
            return checkMac(early, agreement: display.agreement, theirKey: display.theirKey, sending: sending, context: context)
        }
        return .moving(to: .sasConfirmed(SasConfirmation(agreement: display.agreement, theirKey: display.theirKey)), sending)
    }

    /// Checks the peer's MAC (C70): the MAC of `KEY_IDS` first, then the key list, which must contain the
    /// peer device's key and only keys from the fixed set, each with the stored value. Anything else cancels
    /// with `m.key_mismatch`; the master key counts as verified only if it was MACed.
    static func checkMac(
        _ mac: SasMac, agreement: SasAgreement, theirKey: Curve25519PublicKey, sending: [VerificationEffect] = [],
        context: VerificationContext
    ) -> VerificationTransition {
        let phase = VerificationPhase.sasConfirmed(SasConfirmation(agreement: agreement, theirKey: theirKey))
        guard let pinned = context.flow.pinned, let secret = try? Sas.establish(context.secrets.ephemeral, theirKey) else {
            return keyMismatch(sending: sending, in: phase, context: context)
        }
        let peerContext = SasMacContext(
            senderUser: context.flow.peerUser, senderDevice: pinned.device, receiverUser: context.own.user,
            receiverDevice: context.own.device, flowId: context.flow.id.rawValue)
        let ids = mac.mac.entries.map(\.id.wireValue)
        let allowed = pinned.macKeys
        guard verifiesKeyList(mac.keys, secret: secret, choice: agreement.mac, context: peerContext, keyIds: ids),
            Set(ids).count == ids.count, ids.contains("ed25519:\(pinned.device.rawValue)"), ids.allSatisfy({ allowed[$0] != nil })
        else {
            return keyMismatch(sending: sending, in: phase, context: context)
        }
        for entry in mac.mac.entries {
            guard let key = allowed[entry.id.wireValue],
                verifiesKey(entry.value, secret: secret, choice: agreement.mac, context: peerContext, keyId: entry.id.wireValue, key: key)
            else {
                return keyMismatch(sending: sending, in: phase, context: context)
            }
        }
        let master = pinned.masterKey.flatMap { ids.contains("ed25519:\($0.base64)") ? $0 : nil }
        return complete(VerifiedSubjects(user: context.flow.peerUser, device: pinned.device, masterKey: master), sending: sending, context: context)
    }

    /// The user scanned the peer's code: its keys must equal the stored ones for its mode; on a match the
    /// reciprocate start goes out and the keys count as verified (spec "QR codes" step 6). While `awaitsKeys` (the
    /// request asked for the peer's list and the user can scan before its answer) the scan is held as
    /// `qrHeld(.scan)` until the query is answered (`deviceListAnswered`).
    static func scanned(_ bytes: [UInt8], ready: ReadyInfo, context: VerificationContext) -> VerificationTransition {
        let phase = VerificationPhase.ready(ready)
        guard ready.common(.reciprocateV1), ready.ourMethods.contains(.qrCodeScanV1), ready.theirMethods.contains(.qrCodeShowV1),
            let device = context.flow.peerDevice
        else {
            return .ignoring(phase, .notApplicable)
        }
        guard let code = try? VerificationQRCode(decoding: bytes), code.flowId == context.flow.id.rawValue else {
            return cancelling(.keyMismatch, cause: .scannedCodeIncorrect, in: phase, context: context)
        }
        guard !awaitsKeys(of: device, context: context) else {
            return .moving(to: .qrHeld(.scan(code)))
        }
        return checkingScan(code, device: device, in: phase, context: context)
    }

    /// A scanned code of this flow whose device's keys are stored or will not be: the keys are fixed and must equal the
    /// code's for its mode.
    static func checkingScan(_ code: VerificationQRCode, device: DeviceId, in phase: VerificationPhase, context: VerificationContext)
        -> VerificationTransition
    {
        let pinned: PinnedKeys
        switch fixKeys(device: device, context: context) {
        case .failure(let refusal):
            return refusal.transition(in: phase, context: context)
        case .success(let keys):
            pinned = keys
        }
        guard let subjects = scannedSubjects(code, pinned: pinned, context: context) else {
            return cancelling(.keyMismatch, cause: .scannedCodeIncorrect, in: phase, context: context)
        }
        let reciprocate = VerificationBody.start(
            VerificationStart(fromDevice: context.own.device, method: .reciprocateV1(secret: code.sharedSecret.base64)))
        let completed = complete(subjects, sending: [.send(reciprocate, to: .peer)], context: context)
        return VerificationTransition(
            phase: completed.phase, effects: completed.effects, fixedPeer: FixedPeer(device: device, keys: pinned),
            disposition: completed.disposition, progress: completed.progress)
    }

    /// The peer scanned our code and sent `m.reciprocate.v1`: a matching secret asks the user to confirm the
    /// scan; another secret is an attack attempt and cancels. While `awaitsKeys` (the request asked for the peer's list
    /// and the peer can scan before its answer) the reciprocate is held as `qrHeld(.reciprocate)` until the query is
    /// answered (`deviceListAnswered`).
    static func reciprocated(secret: String, in phase: VerificationPhase, context: VerificationContext) -> VerificationTransition {
        guard case .ready(let ready) = phase, let code = ready.shownCode, let device = context.flow.peerDevice else {
            return cancelling(.unknownMethod, cause: .protocolViolation, in: phase, context: context)
        }
        guard case .equal = code.sharedSecret.matches(base64: secret) else {
            return cancelling(.keyMismatch, cause: .reciprocateSecretMismatch, in: phase, context: context)
        }
        let exchange = QRExchange(shownCode: code)
        guard !awaitsKeys(of: device, context: context) else {
            return .moving(to: .qrHeld(.reciprocate(exchange)))
        }
        return exchanging(exchange, device: device, in: phase, context: context)
    }

    /// A reciprocated code whose peer device's keys are stored or will not be: the keys are fixed and the user is asked to
    /// confirm the scan.
    static func exchanging(_ exchange: QRExchange, device: DeviceId, in phase: VerificationPhase, context: VerificationContext)
        -> VerificationTransition
    {
        switch fixKeys(device: device, context: context) {
        case .failure(let refusal):
            return refusal.transition(in: phase, context: context)
        case .success(let keys):
            return .moving(to: .qrExchanging(exchange), fixing: FixedPeer(device: device, keys: keys))
        }
    }

    /// The user saw the peer's successful scan of our code: what our code claimed about the peer is verified.
    static func confirmScan(_ exchange: QRExchange, context: VerificationContext) -> VerificationTransition {
        let phase = VerificationPhase.qrExchanging(exchange)
        guard let pinned = context.flow.pinned, let claimed = try? Ed25519PublicKey(validating: exchange.shownCode.secondKey.bytes) else {
            return cancelling(.keyMismatch, cause: .protocolViolation, in: phase, context: context)
        }
        let subjects: VerifiedSubjects =
            switch exchange.shownCode.mode {
            case .verifyingAnotherUser: VerifiedSubjects(user: context.flow.peerUser, device: nil, masterKey: claimed)
            case .selfVerifyingTrustedMaster: VerifiedSubjects(user: context.flow.peerUser, device: pinned.device, masterKey: nil)
            case .selfVerifyingUntrustedMaster: VerifiedSubjects(user: context.flow.peerUser, device: nil, masterKey: claimed)
            }
        return complete(subjects, sending: [], context: context)
    }

    /// Both MACs (or the QR check) passed: `done` goes out, and the signatures this device can make follow.
    ///
    /// - an own device, this device holding the self-signing key: sign the peer device;
    /// - an own device that MACed (or showed) the own master key while this device does not hold the
    ///   self-signing key: this device is new, pins the master as verified and asks for the secrets;
    /// - another user whose master key was verified: sign it with the user-signing key, or pin it locally when
    ///   this device does not hold that key;
    /// - otherwise (a legacy peer without identity) the device is verified with nothing to upload.
    static func complete(_ subjects: VerifiedSubjects, sending: [VerificationEffect], context: VerificationContext)
        -> VerificationTransition
    {
        let effects = sending + [.send(.done, to: .peer)]
        if context.isOwnDeviceFlow {
            if case .held = context.standing.selfSigning, subjects.device != nil {
                return .moving(
                    to: .confirmingSignatures(PendingSignatures(subjects: subjects, pending: [.peerDevice], next: .finish)),
                    effects + [.uploadSignatures([.peerDevice])])
            }
            if let master = subjects.masterKey, master == context.standing.publishedOwnMaster {
                return requestingSecrets(subjects, effects: effects + [.verifyOwnMaster(Ed25519Key(bytes: master.bytes))], context: context)
            }
            return .moving(to: .done(.verified(subjects)), effects)
        }
        guard let master = subjects.masterKey else {
            return .moving(to: .done(.verified(subjects)), effects)
        }
        if case .held = context.standing.userSigning {
            return .moving(
                to: .confirmingSignatures(PendingSignatures(subjects: subjects, pending: [.peerMaster], next: .finish)),
                effects + [.uploadSignatures([.peerMaster])])
        }
        return .moving(to: .done(.verified(subjects)), effects + [.verifyPeerMaster(subjects.user, Ed25519Key(bytes: master.bytes))])
    }

    /// Signature uploads are visible: once none is pending the device lists are re-queried and the flow
    /// finishes or asks for the secrets. This device's own signature finishes self-verification once the cross-signing
    /// keys have arrived too (C68): the user is not kept waiting for the backup key, which the verified device may not
    /// hold (`PendingSecrets.awaitedMissing`); otherwise the flow keeps waiting for the rest, and the deadline ends it
    /// `verifiedWithoutSecrets` naming them.
    static func signaturesConfirmed(_ targets: [SignatureTarget], in phase: VerificationPhase, context: VerificationContext)
        -> VerificationTransition
    {
        switch phase {
        case .confirmingSignatures(let pending):
            let remaining = pending.pending.filter { !targets.contains($0) }
            guard remaining.isEmpty else {
                return .moving(to: .confirmingSignatures(PendingSignatures(subjects: pending.subjects, pending: remaining, next: pending.next)))
            }
            var effects: [VerificationEffect] = [.refreshDeviceLists(unique([pending.subjects.user, context.own.user]))]
            if let master = pending.subjects.masterKey, !context.isOwnDeviceFlow {
                effects.append(.verifyPeerMaster(pending.subjects.user, Ed25519Key(bytes: master.bytes)))
            }
            switch pending.next {
            case .finish: return .moving(to: .done(.verified(pending.subjects)), effects)
            case .requestSecrets: return requestingSecrets(pending.subjects, effects: effects, context: context)
            }
        case .awaitingSecrets(let pending) where pending.selfSignature == .uploading && targets.contains(.ownDevice):
            let signed = PendingSecrets(subjects: pending.subjects, requested: pending.requested, received: pending.received, selfSignature: .confirmed)
            let refresh: [VerificationEffect] = [.refreshDeviceLists([context.own.user])]
            guard signed.awaitedMissing.isEmpty else {
                return .moving(to: .awaitingSecrets(signed), refresh)
            }
            return .moving(to: .done(signed.finished), refresh)
        case .requested, .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .qrHeld, .awaitingSecrets, .done:
            return .ignoring(phase, .notApplicable)
        }
    }

    /// A requested secret was validated and stored; the self-signing key starts this device's self-signature, and
    /// the last awaited secret after a confirmed self-signature finishes the flow (C68).
    static func secretStored(_ name: SecretName, in phase: VerificationPhase) -> VerificationTransition {
        // The self-signing key came after the flow ended without it (a retry asked again): this device signs itself now;
        // the flow stays ended, and the signature's read-back finds nothing to move.
        if case .done(.verifiedWithoutSecrets(let missing)) = phase, name == .crossSigningSelfSigning, missing.contains(name) {
            return .moving(to: phase, [.uploadSignatures([.ownDevice])])
        }
        guard case .awaitingSecrets(let pending) = phase, pending.requested.contains(name), !pending.received.contains(name) else {
            return .ignoring(phase, phase.isOpen ? .notApplicable : .flowClosed)
        }
        let startsSelfSignature = name == .crossSigningSelfSigning && pending.selfSignature == .waitingForKey
        let next = PendingSecrets(
            subjects: pending.subjects, requested: pending.requested, received: pending.received + [name],
            selfSignature: startsSelfSignature ? .uploading : pending.selfSignature)
        if case .confirmed = next.selfSignature, next.awaitedMissing.isEmpty {
            return .moving(to: .done(next.finished))
        }
        return .moving(to: .awaitingSecrets(next), startsSelfSignature ? [.uploadSignatures([.ownDevice])] : [])
    }

    /// The user retries a secret transfer after `verifiedWithoutSecrets`: the missing secrets are requested
    /// again from the verified device; no new SAS is needed (C68). The flow stays done, as an ended flow never moves
    /// again: a secret that answers is kept by `SecretReceipt`, which answers the outstanding requests, not the flow.
    static func retrySecrets(_ missing: Set<SecretName>, context: VerificationContext) -> VerificationTransition {
        let phase = VerificationPhase.done(.verifiedWithoutSecrets(missing: missing))
        guard let pinned = context.flow.pinned, !missing.isEmpty else {
            return .ignoring(phase, .notApplicable)
        }
        var effects: [VerificationEffect] = [.requestSecrets(missing.sorted { $0.wireValue < $1.wireValue }, from: pinned.device)]
        if !missing.contains(.crossSigningSelfSigning), context.standing.selfSigning == .held {
            effects.append(.uploadSignatures([.ownDevice]))
        }
        return .moving(to: phase, effects)
    }

    /// Self-verification of this new device: the cross-signing keys are requested from the verified device and waited
    /// for. The backup key is requested and waited for when a backup version is known; while this device has not read the
    /// version yet it is requested too but not waited for (EI 1.24 step 2, 1.27): the verified device answers this flow
    /// only, so a key not asked for now would be lost, yet the server may have no backup, so the flow must not end
    /// `verifiedWithoutSecrets` for a key that may not exist. An answer is held until the version read judges it
    /// (`SecretReceipt`). With no version on the server the backup key is not asked for.
    private static func requestingSecrets(_ subjects: VerifiedSubjects, effects: [VerificationEffect], context: VerificationContext)
        -> VerificationTransition
    {
        guard let device = subjects.device ?? context.flow.peerDevice else {
            return .moving(to: .done(.verified(subjects)), effects)
        }
        let crossSigning: [SecretName] = [.crossSigningMaster, .crossSigningSelfSigning, .crossSigningUserSigning]
        let awaited: [SecretName]
        let asked: [SecretName]
        switch context.standing.backup {
        case .versionKnown:
            awaited = crossSigning + [.megolmBackupV1]
            asked = awaited
        case .notYetRead:
            awaited = crossSigning
            asked = crossSigning + [.megolmBackupV1]
        case .noVersion:
            awaited = crossSigning
            asked = crossSigning
        }
        let pending = PendingSecrets(subjects: subjects, requested: awaited, received: [], selfSignature: .waitingForKey)
        return .moving(to: .awaitingSecrets(pending), effects + [.requestSecrets(asked, from: device)])
    }

    /// The subjects a scanned code verifies, or `nil` when its keys do not match the stored ones.
    private static func scannedSubjects(_ code: VerificationQRCode, pinned: PinnedKeys, context: VerificationContext) -> VerifiedSubjects? {
        let peer = context.flow.peerUser
        switch code.mode {
        case .verifyingAnotherUser:
            guard !context.isOwnDeviceFlow, let theirs = pinned.masterKey, let ours = context.standing.trustedOwnMaster,
                code.firstKey == QRCodeKey(theirs), code.secondKey == QRCodeKey(ours)
            else {
                return nil
            }
            return VerifiedSubjects(user: peer, device: nil, masterKey: theirs)
        case .selfVerifyingTrustedMaster:
            guard context.isOwnDeviceFlow, let master = context.standing.publishedOwnMaster, code.firstKey == QRCodeKey(master),
                code.secondKey == QRCodeKey(context.own.deviceKey)
            else {
                return nil
            }
            return VerifiedSubjects(user: peer, device: nil, masterKey: master)
        case .selfVerifyingUntrustedMaster:
            guard context.isOwnDeviceFlow, let ours = context.standing.trustedOwnMaster, code.firstKey == QRCodeKey(pinned.deviceKey),
                code.secondKey == QRCodeKey(ours)
            else {
                return nil
            }
            return VerifiedSubjects(user: peer, device: pinned.device, masterKey: nil)
        }
    }

    /// Our MAC: this device's key and, when trusted, the own master key.
    private static func ourMac(agreement: SasAgreement, theirKey: Curve25519PublicKey, context: VerificationContext) -> SasMac? {
        guard let device = context.flow.pinned?.device, let secret = try? Sas.establish(context.secrets.ephemeral, theirKey) else {
            return nil
        }
        let macContext = SasMacContext(
            senderUser: context.own.user, senderDevice: context.own.device, receiverUser: context.flow.peerUser, receiverDevice: device,
            flowId: context.flow.id.rawValue)
        var keys = [("ed25519:\(context.own.device.rawValue)", context.own.deviceKey)]
        if let master = context.standing.trustedOwnMaster {
            keys.append(("ed25519:\(master.base64)", master))
        }
        let method = sendingMethod(agreement.mac)
        let entries = keys.compactMap { id, key -> KeyMapEntry? in
            guard let keyId = try? KeyID(parsing: id) else {
                return nil
            }
            return KeyMapEntry(id: keyId, value: Sas.mac(secret, method: method, context: macContext, keyId: id, key: key.base64))
        }
        let list = Sas.keyListMac(secret, method: method, context: macContext, keyIds: keys.map(\.0))
        return SasMac(mac: KeyMap(entries: entries), keys: list)
    }

    /// The encoding our MACs use. Under the legacy name nio 0.26 sends and checks the standard unpadded Base64
    /// of the tag (vodozemac's `calculate_mac`), not libolm's faulty encoding, so the legacy name is sent with
    /// the standard encoding; nio is the only peer the legacy method exists for (N1).
    private static func sendingMethod(_ choice: SasMacChoice) -> SasMacMethod {
        switch choice {
        case .v2, .legacy: .hkdfHmacSha256V2
        }
    }

    /// The encodings a received MAC may use: the standard one, and under the legacy name also libolm's.
    private static func receivingMethods(_ choice: SasMacChoice) -> [SasMacMethod] {
        switch choice {
        case .v2: [.hkdfHmacSha256V2]
        case .legacy: [.hkdfHmacSha256V2, .hkdfHmacSha256]
        }
    }

    /// Whether the received `KEY_IDS` MAC matches the IDs the message names.
    private static func verifiesKeyList(
        _ received: String, secret: SasSharedSecret, choice: SasMacChoice, context: SasMacContext, keyIds: [String]
    ) -> Bool {
        receivingMethods(choice).contains { method in
            Sas.verifyKeyListMac(received, secret, method: method, context: context, keyIds: keyIds) == .equal
        }
    }

    /// Whether a received key MAC matches our stored copy of the key.
    private static func verifiesKey(
        _ received: String, secret: SasSharedSecret, choice: SasMacChoice, context: SasMacContext, keyId: String, key: Ed25519PublicKey
    ) -> Bool {
        receivingMethods(choice).contains { method in
            Sas.verifyMac(received, secret, method: method, context: context, keyId: keyId, key: key.base64) == .equal
        }
    }

    /// A MAC that does not check out: `m.key_mismatch` after whatever was being sent.
    private static func keyMismatch(sending: [VerificationEffect], in phase: VerificationPhase, context: VerificationContext)
        -> VerificationTransition
    {
        let cancel = cancelling(.keyMismatch, cause: .sasMacMismatch, in: phase, context: context)
        return .moving(to: cancel.phase, sending + cancel.effects)
    }

    /// `users` without repeats, in order.
    private static func unique(_ users: [UserId]) -> [UserId] {
        users.reduce(into: []) { result, user in
            if !result.contains(user) {
                result.append(user)
            }
        }
    }
}
