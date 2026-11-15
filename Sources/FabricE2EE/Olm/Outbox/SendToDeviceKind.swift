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
/// A secret or a forwarded room key (`OwnTrustedDevices.ownTrustedOnly`) is encrypted only for the own devices trusted
/// in the freezing transaction, whatever was true when the answer was queued: one that lost that trust meanwhile (a
/// master key the server changed, a device no longer cross-signed or listed, other keys for its ID) is left out and
/// logged, and nothing is sent when none is left. Every later attempt of the `PUT` passes through `freeze` again
/// (`resumption`), which checks once more and takes the devices no longer trusted out of the frozen body.
///
/// A recipient with no Olm session is left out of the body and logged: the caller claims keys first
/// (`e2ee.claimKeys`) and depends on that intent. `ToDeviceOutbox` creates intents of at most 100 devices or
/// about 60 KiB each.
///
/// ```swift
/// try kinds.register(SendToDeviceKind(device: own, sender: coordinator, custody: mirror))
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

    /// A kind sending from `device` through `sender`, gated by `custody`.
    package init(device: OwnDevice, sender: any RequestSender, custody: any OutboundCustody) {
        self.device = device
        self.sender = sender
        self.custody = custody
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
        case (.freeze, .frozen(let frozen)):
            guard case .encrypted(let type, _, let recipients) = payload.message,
                OwnTrustedDevices.ownTrustedOnly.contains(type.rawValue)
            else {
                return .next(.send, payload)
            }
            let admitted = try OwnTrustedDevices.admitted(recipients, of: type, owner: device, in: txn)
            guard let kept = frozen.keeping(admitted) else {
                return .succeeded
            }
            return .next(.send, SendToDevicePayload(batch: payload.batch, trace: payload.trace, message: payload.message, stage: .frozen(kept)))
        case (.freeze, .planned):
            let frozen: FrozenToDevice
            switch payload.message {
            case .plaintext(let type, let messages):
                frozen = FrozenToDevice(
                    eventType: type, transaction: TransactionId.generate(), body: Self.plaintextBody(messages),
                    output: .noOutboundOutput)
            case .encrypted(let type, let content, let recipients):
                let admitted = try OwnTrustedDevices.admitted(recipients, of: type, owner: device, in: txn)
                guard !admitted.isEmpty else {
                    return .succeeded
                }
                switch try ToDeviceEncryption.freeze(
                    type: type, content: content, trace: payload.trace, recipients: admitted, from: device, in: &txn)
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

    /// Issues the frozen `PUT` once the mirror holds its watermark.
    package func runRemote(_ step: SendToDeviceStep, _ payload: SendToDevicePayload, trace: TraceID) async throws(RemoteFailure)
        -> ToDeviceDelivery
    {
        guard case .send = step, case .frozen(let frozen) = payload.stage else {
            throw .classified(.localFault)
        }
        try await ToDeviceDelivery.send(frozen, from: device, sender: sender, custody: custody, trace: trace)
        return ToDeviceDelivery()
    }

    /// Marks the shares the request carried as sent.
    package func record(
        _ step: SendToDeviceStep, _ response: ToDeviceDelivery, _ payload: SendToDevicePayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<SendToDeviceStep, SendToDevicePayload> {
        try txn.execute(ShareSent.mark, payload.batch.bytes, effect: .bookkeeping)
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

    /// Every attempt after the first, and a send that may have left before a restart or a handover, goes back to
    /// `freeze`, which keeps the frozen bytes and their transaction ID, so the request stays idempotent. For a secret
    /// or a forwarded room key it checks the recipients' trust again in that transaction and drops the devices no
    /// longer trusted (an identity reset, a master key the server changed, a device signed out), so an answer that
    /// waits out an outage never leaves on the trust it was queued with.
    package func resumption(of step: SendToDeviceStep) -> Resumption<SendToDeviceStep> {
        switch step {
        case .freeze: .resendCommittedBytes
        case .send: .rebaseFrom(.freeze)
        }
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
    /// An accepted request.
    package init() {}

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
