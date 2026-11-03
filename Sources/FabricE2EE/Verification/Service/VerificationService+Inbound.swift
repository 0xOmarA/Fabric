package import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricProtocol
package import FabricStore
internal import os

/// Verification events arriving in the batch (EI 1.16, 1.24): to-device events of the flow framework and in-room
/// events from DC, with the rules for flows this device does not know yet.
extension VerificationService {
    /// Applies one to-device verification event of `type` from `sender`.
    package func receive(toDevice type: VerificationEventType, sender: UserId, content: JSONValue, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard let parsed = Self.parse(type: type, content: content), case .toDevice(let transaction) = parsed.content.route,
            let id = try? FlowID(transaction)
        else {
            Log.verification.notice("malformed to-device verification event ignored")
            return
        }
        let message = PeerMessage(sender: sender, device: parsed.content.body.fromDevice, body: parsed.content.body, canonicalContent: parsed.canonical)
        switch try VerificationFlowStore.flow(id, own: device, in: txn) {
        case .found(let flow):
            guard case .toDevice = flow.identity.transport else {
                return
            }
            try apply(.message(message), to: flow, in: &txn)
        case .confirmedAbsent:
            try unknownToDevice(message, id: id, in: &txn)
        }
    }

    /// Applies one in-room verification event DC hands over from a batch.
    ///
    /// DC hands over every placed verification event of every room, so most belong to flows between other people or to
    /// requests another of the user's devices sent. An event for a flow this device does not know opens nothing, with
    /// one exception: this device's own request to the event's sender in that room is queued or in flight and its event
    /// ID not recorded yet (the fan-out race), so the event waits in a placeholder until `recordInRoomRequest` adopts
    /// it. A placeholder is never shown and never sends anything (spec: users not named in a request's `to`, other than
    /// its sender, "should ignore all other events that have an m.reference relationship with this event").
    package func receiveInRoom(_ event: RoomVerificationEvent, in txn: inout WriteTransaction) throws(StoreFailure) {
        if event.type == "m.room.message" {
            try receiveInRoomRequest(event, in: &txn)
            return
        }
        guard let type = VerificationEventType(wireValue: event.type), let parsed = Self.parse(type: type, content: event.content),
            case .inRoom(let requestEvent) = parsed.content.route
        else {
            return
        }
        let id = FlowID(event: requestEvent)
        let message = PeerMessage(
            sender: event.sender, device: parsed.content.body.fromDevice, body: parsed.content.body, canonicalContent: parsed.canonical)
        switch try VerificationFlowStore.flow(id, own: device, in: txn) {
        case .found(let flow):
            if event.sender == device.user, message.device != device.device {
                try answeredElsewhere(flow, message: message, in: &txn)
                return
            }
            try apply(.message(message), to: flow, in: &txn)
        case .confirmedAbsent:
            guard event.sender != device.user, case .known(let now) = clock.now() else {
                return
            }
            guard case .unrecorded = try room.ownRequest(to: event.sender, in: event.room, in: txn) else {
                Log.verification.debug("in-room verification event of a flow this device takes no part in ignored")
                return
            }
            let placeholder = StoredFlow(
                identity: FlowIdentity(id: id, transport: .inRoom(event.room), role: .initiator, peerUser: event.sender, peerDevice: nil, pinned: nil),
                state: VerificationFlowState(
                    phase: .requested(RequestInfo(ourMethods: [], theirMethods: [], targets: [], origin: .awaitingOwnRequest, buffered: [message])),
                    seen: []),
                startedAt: now, expiresAt: now.advanced(by: Self.flowLifetime), secrets: try Self.freshSecrets())
            try create(placeholder, effects: [], in: &txn)
        }
    }

    /// A to-device event for a flow this device does not know: a request (or a legacy start) creates a responder
    /// flow; a cancel is dropped; anything else is answered with `m.unknown_transaction`.
    private func unknownToDevice(_ message: PeerMessage, id: FlowID, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch message.body {
        case .request(let request):
            try respond(
                to: message, id: id, transport: .toDevice, fromDevice: request.fromDevice, theirMethods: request.methods,
                requestedAt: request.timestamp, in: &txn)
        case .start(let start):
            guard case .sasV1(let offer) = start.method else {
                try cancelUnknown(id, sender: message.sender, device: .device(start.fromDevice), code: .unknownMethod, in: &txn)
                return
            }
            try respondToLegacyStart(message, start: start, offer: offer, id: id, in: &txn)
        case .cancel:
            return
        case .ready, .accept, .key, .mac, .done:
            let target: DeviceTarget = message.device.map { .device($0) } ?? .allDevices
            try cancelUnknown(id, sender: message.sender, device: target, code: .unknownTransaction, in: &txn)
        }
    }

    /// An in-room `m.key.verification.request` addressed to this account's user creates a responder flow under
    /// the request's event ID.
    private func receiveInRoomRequest(_ event: RoomVerificationEvent, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard event.sender != device.user, let document = try? JSONDocument.parse(event.content.encoded()),
            let message = try? RoomMessageContent(json: document.root), case .keyVerificationRequest(let request) = message.kind,
            request.to == device.user
        else {
            return
        }
        let id = FlowID(event: event.eventId)
        guard case .confirmedAbsent = try VerificationFlowStore.flow(id, own: device, in: txn) else {
            return
        }
        let canonical = (try? CanonicalJSON.encode(event.content)) ?? event.content.encoded()
        let peerMessage = PeerMessage(
            sender: event.sender, device: request.fromDevice,
            body: .request(VerificationRequest(fromDevice: request.fromDevice, methods: request.methods, timestamp: event.originServerTimestamp)),
            canonicalContent: canonical)
        try respond(
            to: peerMessage, id: id, transport: .inRoom(event.room), fromDevice: request.fromDevice, theirMethods: request.methods,
            requestedAt: event.originServerTimestamp, in: &txn)
    }

    /// Creates a responder flow for a request, unless the request is too old or too far ahead (S9), or this own
    /// device could not verify and the requester could not either (element-web#25720). Its deadline is the prompt's
    /// (spec "Key verification framework"): the request's timestamp plus 10 minutes or its receipt plus 2 minutes,
    /// whichever comes first (R2-NOTIFICATIONS-13); accepting moves it to the flow's own deadlines. A request from a
    /// device that already has an open attempt with this device cancels all of them (`cancelRepeatedAttempts`).
    private func respond(
        to message: PeerMessage, id: FlowID, transport: FlowTransport, fromDevice: DeviceId, theirMethods: [VerificationMethod],
        requestedAt timestamp: Int64?, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard case .known(let now) = clock.now(), let timestamp else {
            Log.verification.notice("verification request without a usable time ignored")
            return
        }
        let requested = ServerInstant(milliseconds: timestamp)
        guard requested.advanced(by: Self.maximumRequestAge) >= now, now.advanced(by: Self.maximumRequestLead) > requested else {
            Log.verification.info("verification request outside the accepted age ignored")
            return
        }
        guard !(message.sender == device.user && fromDevice == device.device), try mayAnswer(message.sender, device: fromDevice, in: txn) else {
            Log.verification.notice("own-device verification request ignored: neither device can act as verifier")
            return
        }
        let flow = StoredFlow(
            identity: FlowIdentity(id: id, transport: transport, role: .responder, peerUser: message.sender, peerDevice: fromDevice, pinned: nil),
            state: VerificationFlowState(
                phase: .requested(
                    RequestInfo(
                        ourMethods: policy.methods, theirMethods: theirMethods, targets: [], origin: .received(requestedAt: timestamp),
                        buffered: [])),
                seen: [MessageDigest(message)]),
            startedAt: now, expiresAt: min(requested.advanced(by: Self.flowLifetime), now.advanced(by: Self.promptLifetime)),
            secrets: try Self.freshSecrets())
        let earlier = try openAttempts(from: message.sender, device: fromDevice, in: txn)
        try create(flow, effects: [.refreshDeviceLists([message.sender])], in: &txn)
        try cancelRepeatedAttempts(earlier, and: flow, in: &txn)
    }

    /// A request-less start (deprecated, accepted from nio, N1) creates a responder flow the user accepts; it carries no
    /// timestamp, so its prompt lasts 2 minutes from receipt.
    private func respondToLegacyStart(_ message: PeerMessage, start: VerificationStart, offer: SasStart, id: FlowID, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .known(let now) = clock.now(), try mayAnswer(message.sender, device: start.fromDevice, in: txn) else {
            return
        }
        let origin = RequestOrigin.legacyStart(ReceivedStart(fromDevice: start.fromDevice, offer: offer, canonicalContent: message.canonicalContent))
        let flow = StoredFlow(
            identity: FlowIdentity(id: id, transport: .toDevice, role: .responder, peerUser: message.sender, peerDevice: start.fromDevice, pinned: nil),
            state: VerificationFlowState(
                phase: .requested(RequestInfo(ourMethods: [.sasV1], theirMethods: [.sasV1], targets: [], origin: origin, buffered: [])),
                seen: [MessageDigest(message)]),
            startedAt: now, expiresAt: now.advanced(by: Self.promptLifetime), secrets: try Self.freshSecrets())
        let earlier = try openAttempts(from: message.sender, device: start.fromDevice, in: txn)
        try create(flow, effects: [.refreshDeviceLists([message.sender])], in: &txn)
        try cancelRepeatedAttempts(earlier, and: flow, in: &txn)
    }

    /// The flows `user`'s `device` asked this device for that can still be cancelled (their keys not verified yet).
    private func openAttempts(from user: UserId, device peer: DeviceId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [StoredFlow] {
        try VerificationFlowStore.all(own: device, in: txn).filter { flow in
            guard flow.identity.role == .responder, flow.identity.peerUser == user, flow.identity.peerDevice == peer else {
                return false
            }
            switch flow.state.phase {
            case .requested, .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .qrHeld: return true
            case .confirmingSignatures, .awaitingSecrets, .done: return false
            }
        }
    }

    /// The same device started `new` while `earlier` attempts with it are open (spec: "When the same device attempts
    /// to initiate multiple verification attempts, the recipient should cancel all attempts with that device"): each of
    /// them and the new one is cancelled with `m.unexpected_message`, the spec naming no code, and ends with the local
    /// cause `repeatedAttempt`. Requests from other devices of the same user, and one after the earlier flow ended,
    /// are not repeats.
    private func cancelRepeatedAttempts(_ earlier: [StoredFlow], and new: StoredFlow, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !earlier.isEmpty else {
            return
        }
        Log.verification.notice("a device asked again while \(earlier.count, privacy: .public) attempts with it were open; all cancelled")
        for flow in earlier + [new] {
            guard case .found(let current) = try VerificationFlowStore.flow(flow.identity.id, own: device, in: txn) else {
                continue
            }
            try apply(.repeatedAttempt, to: current, in: &txn)
        }
    }

    /// Whether this device may answer a flow with `user`'s `requester`: always for another user; for an own
    /// device only when one of the two can act as verifier.
    private func mayAnswer(_ user: UserId, device requester: DeviceId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard user == device.user else {
            return true
        }
        if try FlowContextBuilder.isVerifier(device, in: txn) {
            return true
        }
        return try FlowContextBuilder.peer(device.user, in: txn).devices[requester]?.signing == .crossSigned
    }

    /// Another own device answered an in-room request addressed to this user: this device's open request ends
    /// (the spec has no `m.accepted` for in-room flows; seeing the other device's ready is the signal).
    private func answeredElsewhere(_ flow: StoredFlow, message: PeerMessage, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .requested = flow.state.phase, flow.identity.role == .responder else {
            return
        }
        switch message.body {
        case .ready, .cancel:
            let closed = StoredFlow(
                identity: flow.identity, state: VerificationFlowState(phase: .done(.cancelled(by: .peer, code: .accepted)), seen: flow.state.seen),
                startedAt: flow.startedAt, expiresAt: flow.expiresAt, secrets: flow.secrets)
            try VerificationFlowStore.save(closed, own: device.user, in: &txn)
        case .request, .start, .accept, .key, .mac, .done:
            return
        }
    }

    /// Parses a verification content and its canonical bytes.
    static func parse(type: VerificationEventType, content: JSONValue) -> ParsedVerification? {
        guard let document = try? JSONDocument.parse(content.encoded()), let parsed = try? VerificationContent(type: type, json: document.root)
        else {
            return nil
        }
        return ParsedVerification(content: parsed, canonical: (try? CanonicalJSON.encode(content)) ?? content.encoded())
    }
}

/// A parsed verification event with the canonical bytes of its content.
struct ParsedVerification: Sendable {
    /// The typed content.
    let content: VerificationContent
    /// The canonical JSON of the content as received.
    let canonical: [UInt8]
}

/// The device a framework message names.
extension VerificationBody {
    /// `from_device` of a request, ready or start.
    var fromDevice: DeviceId? {
        switch self {
        case .request(let request): request.fromDevice
        case .ready(let ready): ready.fromDevice
        case .start(let start): start.fromDevice
        case .accept, .key, .mac, .done, .cancel: nil
        }
    }
}
