internal import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricProtocol
package import FabricStore
internal import os

/// Step 2: to-device events (EI 1.16).
extension CryptoIngest {
    /// Applies `events` strictly in server order; the crash point `e2ee.afterToDevice(k)` is reached before
    /// event `k`. Malformed events are skipped (DC keeps them inert), Olm messages are de-duplicated,
    /// decrypted, checked and routed by inner type, and plaintext events are routed by type. After the last
    /// event, the waiting events of every session the batch delivered decrypt within the transaction's 200-event
    /// budget, notify candidates first; the rest are marked for `e2ee.redecrypt` (EI 1.20).
    package func applyToDevice(
        _ events: [Decoded<ToDeviceEvent>], context: IngestContext, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> ToDeviceSummary {
        var summary = ToDeviceSummary()
        let interval = events.isEmpty ? nil : Signposts.begin(.cryptoToDevice)
        defer { interval?.end() }
        guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
            Log.crypto.fault("to-device events before the Olm account exists; \(events.count, privacy: .public) skipped")
            summary.ignored = events.count
            return summary
        }
        let own = try OwnDeviceKeys(device: device, account: account)
        var waiting = WaitingSessions()
        for (index, event) in events.enumerated() {
            try CrashSite.reach(CrashPoint("e2ee.afterToDevice", index: index))
            switch event {
            case .valid(let event, _):
                try apply(event, own: own, account: account, context: context, summary: &summary, waiting: &waiting, in: &txn)
            case .unrecognized, .malformed:
                summary.discarded += 1
            }
        }
        summary.lateKeys = try decryption.decryptWaiting(waiting, in: &txn)
        // Every sync response runs this step; a response with nothing to count writes no kept line (backbone 7.1).
        guard summary.reportsAnything else {
            return summary
        }
        Log.crypto.notice(
            "to-device batch: \(summary.decrypted, privacy: .public) decrypted, \(summary.duplicates, privacy: .public) duplicates, \(summary.undecryptable, privacy: .public) undecryptable, \(summary.discarded, privacy: .public) discarded, \(summary.plaintext, privacy: .public) plaintext, \(summary.roomKeys, privacy: .public) room keys, \(summary.forwardedKeys, privacy: .public) forwarded keys, \(summary.withheldNotices, privacy: .public) withheld notices"
        )
        return summary
    }

    /// Another person's device asks for the key of a session of this account (`m.room_key_request`): a device the key was
    /// already sent to has lost it, or cannot read the Olm message that carried it, and the specification has it ask the
    /// sender (`end_to_end_encryption.md` lines 1862 to 1878). Its channel is repaired as an undecryptable message from it
    /// would (`ChannelRepair`, at most once an hour per device): a new Olm session, and its shares of the active sessions set
    /// back to where they began and sent again. A device the key never went to gets nothing here: the request names no
    /// share of its, so asking cannot let a device in (the owner's report 9 of 2026-11-22: a colleague could not read).
    private func askedAgain(
        for session: FabricCore.MegolmSessionId, by requester: DeviceId, of user: UserId, context: IngestContext, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(user),
            try KeyShareStore.rows(of: session, in: txn).contains(where: { row in
                guard row.user == nid, row.device == requester else {
                    return false
                }
                switch row.progress {
                case .encrypted, .sent: return true
                case .pending, .withheld, .withheldRetrying: return false
                }
            }),
            case .found(let stored) = try DeviceStore.device(requester, of: nid, in: txn), stored.listing == .listed
        else {
            Log.crypto.info("a key request from another person's device names no key sent to it; nothing is sent")
            return
        }
        let decision = try repair.trigger(peer: stored.curve25519, user: user, at: context.serverTime, in: &txn)
        Log.crypto.notice(
            "device \(LoggedIdentifier.device(requester.rawValue), privacy: .public) of \(user.rawValue, privacy: .public) asked again for a key it was sent: \(cases: decision)"
        )
    }

    /// Applies one well-formed event.
    private func apply(
        _ event: ToDeviceEvent, own: OwnDeviceKeys, account: StoredOlmAccount, context: IngestContext,
        summary: inout ToDeviceSummary, waiting: inout WaitingSessions, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard event.type.rawValue == OlmEnvelope.encryptedType else {
            try applyPlaintext(event, context: context, summary: &summary, in: &txn)
            return
        }
        guard let content = try? EncryptedEventContent(json: event.content.view), case .olm(let olm) = content.payload else {
            summary.discarded += 1
            return
        }
        guard let message = olm.messages.first(where: { $0.recipientKey == own.curve25519.base64 }) else {
            summary.notForThisDevice += 1
            return
        }
        guard let senderKey = try? Curve25519PublicKey(base64: olm.senderKey), let wireType = Int(exactly: message.type),
            let type = try? OlmMessageType(wire: wireType),
            let ciphertext = try? FabricCrypto.OlmCiphertext(type: type, base64: message.body)
        else {
            summary.discarded += 1
            return
        }
        let digest = OlmMessageDigest(sender: senderKey, message: ciphertext)
        guard case .new = try OlmSeenStore.lookup(digest, in: txn) else {
            summary.duplicates += 1
            return
        }
        try OlmSeenStore.record(digest, in: &txn)
        switch try OlmSessionManager.decrypt(ciphertext, from: senderKey, account: account, in: &txn) {
        case .failed(let failure):
            summary.undecryptable += 1
            Log.crypto.notice("olm message undecryptable: \(cases: failure)")
            _ = try repair.trigger(peer: senderKey, user: event.sender, at: context.serverTime, in: &txn)
        case .decrypted(let inbound):
            if case .oneTime = inbound.consumed {
                try keys.preKeyConsumed(in: &txn)
            }
            try applyDecrypted(
                inbound, from: event.sender, sessionKey: senderKey, own: own, summary: &summary, waiting: &waiting, in: &txn)
        }
    }

    /// Checks a decrypted payload, resolves its sender and routes it by inner type.
    private func applyDecrypted(
        _ inbound: OlmInbound, from sender: UserId, sessionKey: Curve25519PublicKey, own: OwnDeviceKeys,
        summary: inout ToDeviceSummary, waiting: inout WaitingSessions, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard case .success(let payload) = OlmPlaintextReader.payload(of: inbound.plaintext) else {
            summary.discarded += 1
            return
        }
        let resolution: SenderResolution
        switch try OlmPayloadChecks.sender(of: payload, sender: sender, sessionKey: sessionKey, own: own, in: txn) {
        case .success(let resolved):
            resolution = resolved
        case .failure(let rejection):
            Log.crypto.notice("decrypted to-device payload refused: \(cases: rejection)")
            summary.discarded += 1
            return
        }
        summary.decrypted += 1
        if case .query = resolution.listNeeded {
            try tracker.track([sender], in: &txn)
            _ = try tracker.markDirty([sender], in: &txn)
        }
        Log.crypto.debug("to-device \(payload.type, privacy: .public) decrypted")
        switch payload.type {
        case "m.room_key":
            switch try RoomKeyImport.importDirect(
                payload.content, from: sender, evidence: resolution.evidence, decryption: decryption, waiting: &waiting, in: &txn)
            {
            case .stored, .improved: summary.roomKeys += 1
            case .unchanged: break
            case .refused: summary.discarded += 1
            }
        case "m.forwarded_room_key":
            switch try ForwardedKeyImport.accept(
                payload.content, from: sender, channel: resolution.evidence, own: device, decryption: decryption, waiting: &waiting,
                in: &txn)
            {
            case .merged(.stored), .merged(.improved), .merged(.authenticated): summary.forwardedKeys += 1
            case .merged(.unchanged): break
            case .merged(.rejected), .refused: summary.discarded += 1
            }
        case "m.room_key.withheld":
            summary.count(try WithheldNotices.apply(payload.content, from: sender, over: .olm(sessionKey), in: &txn))
        case RepairChannelKind.dummyType:
            break
        default:
            try consume(
                type: payload.type, sender: sender, content: payload.content, channel: .olm(resolution.evidence),
                summary: &summary, in: &txn)
        }
    }

    /// Routes a plaintext event by type.
    private func applyPlaintext(_ event: ToDeviceEvent, context: IngestContext, summary: inout ToDeviceSummary, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        switch event.type.rawValue {
        case "m.room_key_request" where event.sender != device.user:
            guard let request = try? RoomKeyRequestContent(json: event.content.view), request.action == .request, let body = request.body else {
                summary.ignored += 1
                return
            }
            summary.plaintext += 1
            try askedAgain(for: body.sessionId, by: request.requestingDeviceId, of: event.sender, context: context, in: &txn)
        case "m.room_key_request":
            guard let request = try? RoomKeyRequestContent(json: event.content.view),
                request.requestingDeviceId != device.device
            else {
                summary.ignored += 1
                return
            }
            summary.plaintext += 1
            switch (request.action, request.body) {
            case (.request, .some(let body)):
                try IncomingRequestStore.open(
                    requester: request.requestingDeviceId, requestID: request.requestId, kind: .roomKey,
                    subject: Array(body.sessionId.rawValue.utf8), in: &txn)
            case (.requestCancellation, _):
                try IncomingRequestStore.cancel(requester: request.requestingDeviceId, requestID: request.requestId, kind: .roomKey, in: &txn)
            case (.request, .none), (.unknown, _):
                summary.discarded += 1
            }
        case "m.secret.request":
            guard event.sender == device.user, let request = try? SecretRequestContent(json: event.content.view),
                request.requestingDeviceId != device.device
            else {
                summary.ignored += 1
                return
            }
            summary.plaintext += 1
            switch (request.action, request.name) {
            case (.request, .some(let name)):
                try IncomingRequestStore.open(
                    requester: request.requestingDeviceId, requestID: request.requestId, kind: .secret,
                    subject: Array(name.wireValue.utf8), in: &txn)
            case (.requestCancellation, _):
                try IncomingRequestStore.cancel(requester: request.requestingDeviceId, requestID: request.requestId, kind: .secret, in: &txn)
            case (.request, .none), (.unknown, _):
                summary.discarded += 1
            }
        case "m.room_key.withheld":
            guard let content = try? event.content.view.value() else {
                summary.discarded += 1
                return
            }
            summary.count(try WithheldNotices.apply(content, from: event.sender, over: .plaintext, in: &txn))
        case "m.room_key", "m.forwarded_room_key", "m.secret.send", "m.room_key_bundle", RepairChannelKind.dummyType:
            Log.crypto.notice("to-device \(event.type.rawValue, privacy: .public) arrived unencrypted; ignored")
            summary.discarded += 1
        default:
            guard let content = try? event.content.view.value() else {
                summary.discarded += 1
                return
            }
            try consume(
                type: event.type.rawValue, sender: event.sender, content: content, channel: .plaintext, summary: &summary, in: &txn)
        }
    }

    /// Records the event in agent access's arrival journal unless its type is key material (an `m.secret.*` sent over
    /// Olm reaches here too), then hands it to the consumer of its type, or ignores it.
    private func consume(
        type: String, sender: UserId, content: JSONValue, channel: ToDeviceChannel, summary: inout ToDeviceSummary,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        if !ToDeviceKeyMaterial.covers(type) {
            try arrivals.record(type: type, sender: sender, encryption: ToDeviceArrivalChannel(channel), in: &txn)
        }
        guard let consumer = consumers[type], let eventType = try? EventType(type) else {
            Log.crypto.debug("to-device \(type, privacy: .public) ignored")
            summary.ignored += 1
            return
        }
        try consumer.consume(IngestedToDevice(type: eventType, sender: sender, content: content, channel: channel), in: &txn)
        if case .plaintext = channel {
            summary.plaintext += 1
        }
    }
}
