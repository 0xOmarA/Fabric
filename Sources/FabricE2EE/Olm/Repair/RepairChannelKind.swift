package import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// Repairs one Olm channel (`e2ee.repairChannel`, EI 1.15, 1.34, C37): finds the peer's device, claims a key,
/// creates a new session, sends `m.dummy` over it and resets the device's shares of active outbound sessions
/// to `pending`; once the dummy is delivered it queues a share completion of each of those sessions, so the keys it
/// missed go out over the new channel without waiting for this account to write in the room again.
///
/// `ChannelRepair.trigger` creates it at most once per peer per hour; the `olm_repair` row names it, and it
/// counts as in flight while its intent is live. A peer whose device is not in any stored list has its user's
/// list marked dirty and the repair ends; so does a rejected claim or send, which the engine records as
/// failed. Either way the next undecryptable message after the hour starts another.
///
/// ```swift
/// try kinds.register(RepairChannelKind(device: own, sender: coordinator, custody: mirror, creator: creator))
/// ```
package struct RepairChannelKind: IntentKind {
    /// `e2ee.repairChannel`.
    package static let id = IntentKindID("e2ee.repairChannel")
    /// A wedged channel must eventually be repaired.
    package static let profile = RetryProfile.mustSucceed
    /// The first step.
    package static let initialStep = RepairChannelStep.resolve
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent (EI 1.34).
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// The `m.dummy` event type.
    package static let dummyType = "m.dummy"

    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The custody mirror and identity gate.
    private let custody: any OutboundCustody
    /// Marks an unknown peer's list dirty.
    private let tracker: DeviceTracker
    /// Creates the share completions that follow a repair; its registry holds `CompleteSharesKind` and `QueryKeysKind`.
    private let creator: IntentCreator

    /// A kind repairing channels of `device` through `sender`, gated by `custody`, creating its follow-up work through
    /// `creator`.
    package init(device: OwnDevice, sender: any RequestSender, custody: any OutboundCustody, creator: IntentCreator) {
        self.device = device
        self.sender = sender
        self.custody = custody
        self.creator = creator
        tracker = DeviceTracker(creator: creator)
    }

    /// Where each step runs.
    package func placement(of step: RepairChannelStep) -> StepPlacement {
        switch step {
        case .resolve: .local(.ordinary)
        case .claim, .send: .remote(.idempotent, .response)
        case .establish: .local(.freezesRequest)
        }
    }

    /// Independent of every other intent.
    package func lane(for payload: RepairChannelPayload) -> Lane {
        .independent
    }

    /// Claiming and session creation wait for the identity gate; the request waits for the mirror.
    package func awaitReadiness(for step: RepairChannelStep, _ payload: RepairChannelPayload) async {
        switch (step, payload.stage) {
        case (.claim, _), (.establish, _):
            await custody.awaitOutboundAllowed()
        case (.send, .frozen(_, let frozen)):
            if case .committed(let watermark) = frozen.output {
                _ = await custody.awaitMirrored(watermark)
            }
        case (.resolve, _), (.send, _):
            break
        }
    }

    /// Resolves the device, or creates the session and freezes the dummy.
    package func runLocal(_ step: RepairChannelStep, _ payload: RepairChannelPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<RepairChannelStep, RepairChannelPayload>
    {
        switch (step, payload.stage) {
        case (.resolve, .resolve):
            return try resolve(payload, in: &txn)
        case (.establish, .claimed(let recipient, let key)):
            return try establish(payload, recipient: recipient, key: key, in: &txn)
        case (.resolve, _), (.establish, _), (.claim, _), (.send, _):
            return .failed(.localFault)
        }
    }

    /// Claims the key or sends the dummy.
    package func runRemote(_ step: RepairChannelStep, _ payload: RepairChannelPayload, trace: TraceID) async throws(RemoteFailure)
        -> RepairResponse
    {
        switch (step, payload.stage) {
        case (.claim, .claim(let recipient)):
            let received: Received<KeysClaimResult>
            do {
                received = try await sender.send(
                    KeysClaim(devices: [recipient]), scope: device.scope, options: SendOptions(priority: .userInitiated, trace: trace))
            } catch {
                throw RemoteFailure(e2ee: error)
            }
            let result = ClaimResult(for: recipient, in: received.value)
            guard result != .transientFailure else {
                throw .classified(.serverTransient)
            }
            return .claimed(result)
        case (.send, .frozen(_, let frozen)):
            try await ToDeviceDelivery.send(frozen, from: device, sender: sender, custody: custody, trace: trace)
            return .delivered
        case (.claim, _), (.send, _), (.resolve, _), (.establish, _):
            throw .classified(.localFault)
        }
    }

    /// Records the claim or the delivery.
    package func record(
        _ step: RepairChannelStep, _ response: RepairResponse, _ payload: RepairChannelPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<RepairChannelStep, RepairChannelPayload> {
        switch (response, payload.stage) {
        case (.claimed(.key(let key)), .claim(let recipient)):
            return .next(.establish, payload.at(.claimed(recipient, key)))
        case (.claimed(.noKeysAvailable), _), (.claimed(.transientFailure), _):
            Log.crypto.notice("olm channel repair ended: the peer device has no keys available")
            try ChannelRepair.finish(peer: payload.peer, in: &txn)
            return .succeeded
        case (.delivered, .frozen(let recipient, _)):
            let queued = try ChannelRepair.queueResetShares(of: recipient, creator: creator, in: &txn)
            Log.crypto.notice("olm channel repaired: new session and m.dummy delivered; \(queued, privacy: .public) sessions' keys follow")
            try ChannelRepair.finish(peer: payload.peer, in: &txn)
            return .succeeded
        case (.delivered, _):
            return .failed(.localFault)
        case (.claimed(.key), _):
            return .failed(.localFault)
        }
    }

    /// A rejected claim or send ends the repair; the next undecryptable message after the hour starts another.
    package func interpret(_ rejection: ErrorCode, at step: RepairChannelStep) -> RejectionMeaning {
        Log.crypto.error("olm channel repair rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// Never asked: both requests are repeated.
    package func verify(_ step: RepairChannelStep, _ payload: RepairChannelPayload, trace: TraceID) async
        -> VerificationOutcome<RepairResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: RepairChannelStep, _ payload: RepairChannelPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Both requests are repeated as committed.
    package func resumption(of step: RepairChannelStep) -> Resumption<RepairChannelStep> {
        .resendCommittedBytes
    }

    /// Finds the device of `payload.user` whose identity key is the peer's.
    private func resolve(_ payload: RepairChannelPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<RepairChannelStep, RepairChannelPayload>
    {
        let candidates = try DeviceStore.devices(withCurve: payload.peer, in: txn)
        guard case .interned(let nid) = try txn.lookup(payload.user),
            let stored = candidates.first(where: { $0.user == nid && $0.conflict == .none })
        else {
            Log.crypto.notice("olm channel repair: the peer device is not in a stored list; its list is queried")
            try tracker.track([payload.user], in: &txn)
            _ = try tracker.markDirty([payload.user], in: &txn)
            try ChannelRepair.finish(peer: payload.peer, in: &txn)
            return .succeeded
        }
        return .next(.claim, payload.at(.claim(ToDeviceRecipient(user: payload.user, device: stored))))
    }

    /// Creates the session, freezes `m.dummy` over it and resets the device's shares.
    private func establish(
        _ payload: RepairChannelPayload, recipient: ToDeviceRecipient, key: Curve25519PublicKey, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<RepairChannelStep, RepairChannelPayload> {
        guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
            Log.crypto.fault("olm channel repair without an Olm account")
            return .failed(.localFault)
        }
        guard case .established = try OlmSessionManager.establish(with: recipient.curve25519, oneTimeKey: key, account: account, in: &txn)
        else {
            try ChannelRepair.finish(peer: payload.peer, in: &txn)
            return .succeeded
        }
        let dummy: EventType
        do {
            dummy = try EventType(Self.dummyType)
        } catch {
            return .failed(.localFault)
        }
        switch try ToDeviceEncryption.freeze(
            type: dummy, content: .object(JSONObject()), trace: TraceID.random(), recipients: [recipient], from: device, in: &txn)
        {
        case .frozen(let frozen):
            try ChannelRepair.resetShares(of: recipient, in: &txn)
            return .next(.send, payload.at(.frozen(recipient, frozen)))
        case .nothingToSend, .accountMissing:
            return .failed(.localFault)
        }
    }
}

/// What a remote step of `e2ee.repairChannel` received.
package enum RepairResponse: Sendable, Equatable {
    /// The claim's result for the peer device.
    case claimed(ClaimResult)
    /// The dummy was accepted.
    case delivered
}
