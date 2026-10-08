internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import os

/// The effects of a transition as intents and writes in the applying transaction (EI 1.24).
extension VerificationService {
    /// Executes `effects` for `flow`, in order.
    func execute(_ effects: [VerificationEffect], flow: StoredFlow, in txn: inout WriteTransaction) throws(StoreFailure) {
        for effect in effects {
            switch effect {
            case .send(let body, let recipients):
                try send(body, to: recipients, flow: flow.identity, in: &txn)
            case .uploadSignatures(let targets):
                let trace = TraceID.random()
                let natural = flow.identity.id.rawValue + "|" + targets.map(\.name).joined(separator: ",")
                _ = try creator.insert(
                    NewIntent<UploadSignaturesKind>(
                        id: IntentID.random(), payload: UploadSignaturesPayload(flow: flow.identity.id, targets: targets, stage: .planned, misses: 0),
                        key: IdempotencyKey(kind: UploadSignaturesKind.id, naturalText: natural), source: .internalWork, dependencies: [],
                        trace: trace),
                    in: &txn)
            case .requestSecrets(let names, let target):
                try SecretRequests(device: device, creator: creator).request(names, from: target, in: &txn)
            case .verifyOwnMaster(let key):
                if let master = try? Ed25519PublicKey(validating: key.bytes) {
                    try IdentityPins.markVerified(device.user, master: master, in: &txn)
                }
            case .verifyPeerMaster(let user, let key):
                if let master = try? Ed25519PublicKey(validating: key.bytes), case .written = try IdentityPins.markVerified(user, master: master, in: &txn) {
                    try release.release(in: &txn)
                }
            case .refreshDeviceLists(let users):
                let tracker = DeviceTracker(creator: creator)
                try tracker.track(users, in: &txn)
                try tracker.markDirty(users, in: &txn)
            }
        }
    }

    /// Sends one flow event: plaintext to-device messages to the peer device (or every device asked), or an
    /// in-room event through DC's transport.
    func send(_ body: VerificationBody, to recipients: MessageRecipients, flow: FlowIdentity, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        switch flow.transport {
        case .toDevice:
            let devices: [DeviceId]
            switch recipients {
            case .peer:
                guard let peer = flow.peerDevice else {
                    Log.verification.fault("a flow event for the peer before any device answered; not sent")
                    return
                }
                devices = [peer]
            case .devices(let list):
                devices = list
            }
            let content = VerificationContent(route: .toDevice(transactionId: flow.id.rawValue), body: body).jsonValue()
            try ToDeviceOutbox(creator: creator).sendPlaintext(
                type: try SecretRequests.eventType(body.type.wireValue),
                messages: devices.map { PlaintextToDevice(user: flow.peerUser, target: .device($0), content: content) }, in: &txn)
        case .inRoom(let roomId):
            guard let event = try? EventId(flow.id.rawValue) else {
                return
            }
            let content = VerificationContent(route: .inRoom(requestEventId: event), body: body).jsonValue()
            if case .unavailable = try room.send(body.type, content: content, to: flow.peerUser, in: roomId, in: &txn) {
                Log.verification.notice("in-room verification event not sent: no room transport")
            }
        }
    }

    /// Sends `m.key.verification.cancel` with `code` for a flow this device does not know (to-device only; the
    /// spec exempts `start` and `cancel`).
    func cancelUnknown(_ id: FlowID, sender: UserId, device target: DeviceTarget, code: VerificationCancelCode, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let body = VerificationBody.cancel(VerificationCancel(code: code, reason: "Unknown verification"))
        let content = VerificationContent(route: .toDevice(transactionId: id.rawValue), body: body).jsonValue()
        try ToDeviceOutbox(creator: creator).sendPlaintext(
            type: try SecretRequests.eventType(VerificationEventType.cancel.wireValue),
            messages: [PlaintextToDevice(user: sender, target: target, content: content)], in: &txn)
    }
}
