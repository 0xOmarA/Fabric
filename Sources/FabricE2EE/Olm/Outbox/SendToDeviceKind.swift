package import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// The to-device outbox (`e2ee.sendToDevice`, EI 1.15, 1.34): room keys, forwards, secrets, dummies, requests,
/// withheld notices and verification messages.
///
/// Steps: `freeze` (local, freezing) Olm-encrypts the event for every recipient with its most recently used
/// session (or takes the plaintext messages as they are), commits every successor session state together with
/// the complete body and a fresh transaction ID (E2), and advances the custody watermark; `send` waits until
/// the Keychain mirror holds that watermark and issues `PUT /sendToDevice/{type}/{txnId}` with exactly those
/// bytes, retried with the same ID by either process after a handover. Its recording transaction marks the
/// key shares the request carried (`key_share.batch_id` naming this intent) as sent.
///
/// A secret or a forwarded room key (`OwnTrustedDevices.ownTrustedOnly`) leaves only for the own devices trusted at
/// the moment of each attempt, whatever was true when the answer was queued or frozen: before every `PUT` the send
/// step reads their trust on a fresh snapshot, carries only the devices still trusted, and sends nothing when none is
/// (`runRemote`).
///
/// A recipient with no Olm session is left out of the body and logged: the caller claims keys first
/// (`e2ee.claimKeys`) and depends on that intent. `ToDeviceOutbox` creates intents of at most 100 devices or
/// about 60 KiB each.
///
/// ```swift
/// try kinds.register(SendToDeviceKind(device: own, sender: coordinator, custody: mirror, readers: readers))
/// let ids = try outbox.sendEncrypted(type: roomKey, content: content, to: recipients, in: &txn)
/// ```
package struct SendToDeviceKind: IntentKind {
    /// `e2ee.sendToDevice`.
    package static let id = IntentKindID("e2ee.sendToDevice")
    /// Key shares must eventually arrive.
    package static let profile = RetryProfile.mustSucceed
    /// The first step.
    package static let initialStep = SendToDeviceStep.freeze
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent (EI 1.34).
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The sending device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The custody mirror and identity gate.
    private let custody: any OutboundCustody
    /// The owner's readers, on which each attempt of a secret or forwarded key reads its recipients' trust.
    private let readers: ReaderPool

    /// A kind sending from `device` through `sender`, gated by `custody`, reading trust through `readers`.
    package init(device: OwnDevice, sender: any RequestSender, custody: any OutboundCustody, readers: ReaderPool) {
        self.device = device
        self.sender = sender
        self.custody = custody
        self.readers = readers
    }

    /// `freeze` commits the request; `send` is the idempotent `PUT`.
    package func placement(of step: SendToDeviceStep) -> StepPlacement {
        switch step {
        case .freeze: .local(.freezesRequest)
        case .send: .remote(.idempotent, .response)
        }
    }

    /// Independent of every other intent.
    package func lane(for payload: SendToDevicePayload) -> Lane {
        .independent
    }

    /// Encryption waits for the identity gate; the request waits for the mirror to hold its watermark.
    package func awaitReadiness(for step: SendToDeviceStep, _ payload: SendToDevicePayload) async {
        switch (step, payload.stage) {
        case (.freeze, _):
            if case .encrypted = payload.message {
                await custody.awaitOutboundAllowed()
            }
        case (.send, .frozen(let frozen)):
            if case .committed(let watermark) = frozen.output {
                _ = await custody.awaitMirrored(watermark)
            }
        case (.send, .planned):
            break
        }
    }

    /// Encrypts and freezes the request.
    package func runLocal(_ step: SendToDeviceStep, _ payload: SendToDevicePayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SendToDeviceStep, SendToDevicePayload>
    {
        switch (step, payload.stage) {
        case (.freeze, .frozen):
            return .next(.send, payload)
        case (.freeze, .planned):
            let frozen: FrozenToDevice
            switch payload.message {
            case .plaintext(let type, let messages):
                frozen = FrozenToDevice(
                    eventType: type, transaction: TransactionId.generate(), body: Self.plaintextBody(messages),
                    output: .noOutboundOutput)
            case .encrypted(let type, let content, let recipients):
                switch try ToDeviceEncryption.freeze(
                    type: type, content: content, trace: payload.trace, recipients: recipients, from: device, in: &txn)
                {
                case .frozen(let encrypted): frozen = encrypted
                case .nothingToSend: return .succeeded
                case .accountMissing: return .failed(.localFault)
                }
            }
            try CrashSite.reach(CrashPoint("e2ee.afterOlmSuccessorBeforeCommit"))
            return .next(.send, SendToDevicePayload(batch: payload.batch, trace: payload.trace, message: payload.message, stage: .frozen(frozen)))
        case (.send, _):
            return .failed(.localFault)
        }
    }

    /// Issues the frozen `PUT` once the mirror holds its watermark. A secret or a forwarded room key
    /// (`OwnTrustedDevices.ownTrustedOnly`) first reads, on a fresh snapshot, which of its recipients this Mac still
    /// trusts, and the attempt carries only their messages, under the same transaction ID; with none left nothing is
    /// sent and the intent ends. Every retry passes here, so an answer held by an outage never leaves on the trust it
    /// was queued or frozen with (an identity reset, a master key the server changed, a device signed out), and the
    /// engine's growing pause between attempts is kept.
    package func runRemote(_ step: SendToDeviceStep, _ payload: SendToDevicePayload, trace: TraceID) async throws(RemoteFailure)
        -> ToDeviceDelivery
    {
        guard case .send = step, case .frozen(let frozen) = payload.stage else {
            throw .classified(.localFault)
        }
        guard let leaving = try await trusted(frozen, of: payload.message, batch: payload.batch) else {
            return ToDeviceDelivery(sent: false)
        }
        try await ToDeviceDelivery.send(leaving, from: device, sender: sender, custody: custody, trace: trace)
        return ToDeviceDelivery()
    }

    /// Rechecks queued backup key requests and limits secret replies and forwarded keys to trusted recipients.
    /// Returns nil when no recipient qualifies or the request was cancelled after its answer was queued.
    private func trusted(_ frozen: FrozenToDevice, of message: ToDeviceMessage, batch: IntentID) async throws(RemoteFailure) -> FrozenToDevice? {
        if case .plaintext(let type, let messages) = message, type.rawValue == "m.secret.request" {
            return try await currentSecretRequests(frozen, messages: messages)
        }
        guard case .encrypted(let type, _, let recipients) = message, OwnTrustedDevices.ownTrustedOnly.contains(type.rawValue) else {
            return frozen
        }
        let device = self.device
        let admitted: [ToDeviceRecipient]
        do {
            admitted = try await readers.read { snapshot throws(StoreFailure) in
                try IncomingRequestStore.isCancelledAnswer(batch: batch, in: snapshot)
                    ? [] : try OwnTrustedDevices.admitted(recipients, of: type, owner: device, in: snapshot)
            }.value
        } catch {
            Log.crypto.error("the trust of a held answer's recipients could not be read: \(cases: error)")
            throw .notSent(.storageTransient)
        }
        return frozen.keeping(admitted)
    }

    /// A queued backup ask may have expired, or its backup or intended recipient may have changed.
    private func currentSecretRequests(_ frozen: FrozenToDevice, messages: [PlaintextToDevice]) async throws(RemoteFailure) -> FrozenToDevice? {
        let own = device
        let admitted: [PlaintextToDevice]
        do {
            admitted = try await readers.read { snapshot throws(StoreFailure) in
                try messages.filter { message throws(StoreFailure) in
                    try BackupSecretRequest.canSend(message, own: own, in: snapshot)
                }
            }.value
        } catch {
            throw .notSent(.storageTransient)
        }
        guard !admitted.isEmpty else {
            return nil
        }
        if admitted.count == messages.count {
            return frozen
        }
        return FrozenToDevice(eventType: frozen.eventType, transaction: frozen.transaction, body: Self.plaintextBody(admitted), output: frozen.output)
    }

    /// Marks the shares the request carried as sent.
    package func record(
        _ step: SendToDeviceStep, _ response: ToDeviceDelivery, _ payload: SendToDevicePayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<SendToDeviceStep, SendToDevicePayload> {
        try txn.execute(ShareSent.mark, payload.batch.bytes, effect: .bookkeeping)
        if response.sent {
            // An answer to another own device's request counts as given now that it left (the audit's S-5).
            try IncomingRequestStore.delivered(batch: payload.batch, in: &txn)
        }
        return .succeeded
    }

    /// A rejected to-device request fails the intent; the share layer decides what to do with its shares.
    package func interpret(_ rejection: ErrorCode, at step: SendToDeviceStep) -> RejectionMeaning {
        Log.crypto.error("to-device request rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// Never asked: the `PUT` is idempotent by transaction ID.
    package func verify(_ step: SendToDeviceStep, _ payload: SendToDevicePayload, trace: TraceID) async
        -> VerificationOutcome<ToDeviceDelivery>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: SendToDeviceStep, _ payload: SendToDevicePayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The frozen bytes are resent as they are; a secret or forwarded key leaves out, at each attempt, the devices no
    /// longer trusted (`runRemote`).
    package func resumption(of step: SendToDeviceStep) -> Resumption<SendToDeviceStep> {
        .resendCommittedBytes
    }

    /// `{"messages": {user: {device: content}}}` of plaintext messages, users and devices in the given order.
    private static func plaintextBody(_ messages: [PlaintextToDevice]) -> JSONValue {
        let users = messages.reduce(into: [(user: UserId, devices: JSONObject)]()) { users, message in
            let device = JSONObject.Member(key: JSONKey(message.target.wire), value: message.content)
            if let position = users.firstIndex(where: { $0.user == message.user }) {
                users[position].devices[device.key] = device.value
            } else {
                users.append((user: message.user, devices: JSONObject(members: [device])))
            }
        }
        let members = users.map { JSONObject.Member(key: JSONKey($0.user.rawValue), value: .object($0.devices)) }
        return ["messages": .object(JSONObject(members: members))]
    }
}

/// A `PUT /sendToDevice` that the server accepted.
package struct ToDeviceDelivery: Sendable, Equatable {
    /// Whether anything left: false when no recipient was trusted any more, or the answer was cancelled.
    package let sent: Bool

    /// An accepted request (`sent`), or none sent.
    package init(sent: Bool = true) {
        self.sent = sent
    }

    /// Waits for the mirror to hold `frozen`'s watermark, then sends it; the crash points around the request
    /// stand for a process killed after the freezing commit and after the server accepted the request
    /// (EI 4.3), each ending this owner's run as a lost lease would.
    static func send(
        _ frozen: FrozenToDevice, from device: OwnDevice, sender: any RequestSender, custody: any OutboundCustody,
        trace: TraceID
    ) async throws(RemoteFailure) {
        if case .committed(let watermark) = frozen.output {
            let readiness = await custody.awaitMirrored(watermark)
            guard case .mirrored = readiness else {
                throw RemoteFailure(custody: readiness)
            }
        }
        if case .fail = CrashPoint("e2ee.afterShareCommitBeforePut").reach() {
            throw .classified(.ownershipLost)
        }
        do {
            _ = try await sender.send(
                ToDevicePut(frozen), scope: device.scope, options: SendOptions(priority: .userInitiated, trace: trace))
        } catch {
            throw RemoteFailure(e2ee: error)
        }
        if case .fail = CrashPoint("e2ee.afterToDevicePutBeforeRecord").reach() {
            throw .classified(.ownershipLost)
        }
    }
}

/// Marks the key shares carried by one request as sent.
private enum ShareSent: StoreStatement {
    /// The update.
    case mark

    /// The intent that carried them.
    typealias Bindings = [UInt8]

    /// The SQL: `encrypted` shares of the batch become `sent`.
    var sql: StaticString { "UPDATE key_share SET state = 3 WHERE batch_id = ? AND state = 2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

extension FrozenToDevice {
    /// The same request carrying only the messages for `recipients`' devices, with the same transaction ID and
    /// watermark; nil when it would carry none.
    func keeping(_ recipients: [ToDeviceRecipient]) -> FrozenToDevice? {
        guard case .object(let root) = body, case .object(let messages)? = root["messages"] else {
            return nil
        }
        var users = JSONObject()
        for user in messages.members {
            guard case .object(let byDevice) = user.value else {
                continue
            }
            let devices = byDevice.members.filter { device in
                recipients.contains { $0.user.rawValue == user.key.rawValue && $0.device.rawValue == device.key.rawValue }
            }
            if !devices.isEmpty {
                users[user.key] = .object(JSONObject(members: devices))
            }
        }
        guard !users.members.isEmpty else {
            return nil
        }
        return FrozenToDevice(eventType: eventType, transaction: transaction, body: ["messages": .object(users)], output: output)
    }
}
