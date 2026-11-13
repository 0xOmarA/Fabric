package import FabricCore
internal import FabricCrypto
internal import FabricJSON
package import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Runs verification flows inside the owner's transactions (EI 1.24, E1): applies an input to a flow through the
/// pure `VerificationMachine`, stores the new state with its deadline on the homeserver clock, and turns the
/// transition's effects into intents in the same transaction, after the new phase is written (effects are
/// executed by intents after the new phase commits).
///
/// Inputs come from the batch (to-device events through `VerificationToDeviceConsumer`, in-room events from
/// DC), from commands (`VerificationCommandHandler`), from the signature upload kind and the secret receipt, and
/// from deadlines (`expireDue`, which the owner's lease-scoped `VerificationDeadlines` calls when a deadline
/// passes and the to-device consumer calls before each event). Every flow write marks `trust` at the own user for PN's alert and ES's flow
/// views. Verifying another user's identity reopens, in the same transaction, the sends its change blocked (EI 1.18,
/// C69).
///
/// ```swift
/// let service = VerificationService(device: own, creator: creator, clock: homeserverClock, room: transport, release: release)
/// let started = try service.start(.ownDevices, in: &txn)
/// try service.perform(.confirmSas, on: flow, in: &txn)
/// ```
package struct VerificationService: Sendable {
    /// A flow without progress for this long times out, and no flow before its signatures runs longer than this from
    /// its start however often it progresses (S9: "Clients should time out a verification that does not complete
    /// within 10 minutes").
    package static let flowLifetime = Duration.seconds(600)
    /// An unanswered request's prompt lasts at most this long after its receipt (spec "Key verification framework":
    /// dismissed "10 minutes after the `timestamp` ... or 2 minutes after Bob's client receives the message, whichever
    /// comes first").
    package static let promptLifetime = Duration.seconds(120)
    /// A request older than this is ignored (S9).
    static let maximumRequestAge = Duration.seconds(600)
    /// A request this far in the future or more is ignored (S9).
    static let maximumRequestLead = Duration.seconds(300)

    /// This device.
    let device: OwnDevice
    /// Creates the effects' intents.
    let creator: IntentCreator
    /// The homeserver clock every persisted deadline uses (EI E9).
    let clock: any HomeserverClock
    /// The in-room transport (DC).
    let room: any VerificationRoomTransport
    /// Reopens the sends a verified identity no longer blocks.
    let release: BlockedSendRelease
    /// Which methods and transports this account's flows use (a guest: SAS only, never in a group room, EI 1.24, 1.36).
    let policy: VerificationPolicy

    /// A service for `device` creating intents through `creator` (whose registry holds `SendToDeviceKind`,
    /// `ClaimKeysKind`, `QueryKeysKind` and `UploadSignaturesKind`), reading deadlines from `clock`, sending
    /// in-room events through `room` and releasing the sends a verification unblocks through `release`.
    package init(
        device: OwnDevice, creator: IntentCreator, clock: any HomeserverClock, room: any VerificationRoomTransport, release: BlockedSendRelease
    ) {
        self.init(device: device, creator: creator, clock: clock, room: room, release: release, policy: .member)
    }

    /// A service whose flows follow `policy`.
    package init(
        device: OwnDevice, creator: IntentCreator, clock: any HomeserverClock, room: any VerificationRoomTransport, release: BlockedSendRelease,
        policy: VerificationPolicy
    ) {
        self.device = device
        self.creator = creator
        self.clock = clock
        self.room = room
        self.release = release
        self.policy = policy
    }

    /// Applies a user action to the flow `id`.
    @discardableResult
    package func perform(_ action: VerificationAction, on id: FlowID, in txn: inout WriteTransaction) throws(StoreFailure)
        -> TransitionDisposition
    {
        guard case .found(let flow) = try VerificationFlowStore.flow(id, own: device, in: txn) else {
            return .ignored(.notApplicable)
        }
        return try apply(.action(action), to: flow, in: &txn)
    }

    /// Reports the outcome of work the flow `id` started (signature uploads, secrets).
    package func report(_ input: VerificationInput, to id: FlowID, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .found(let flow) = try VerificationFlowStore.flow(id, own: device, in: txn) else {
            Log.verification.notice("a report arrived for a flow that no longer exists")
            return
        }
        try apply(input, to: flow, in: &txn)
    }

    /// A requested secret was stored: every flow waiting for secrets learns of it, and so does a flow that ended
    /// verified without it, which signs this device once the self-signing key came late (staying ended).
    package func secretStored(_ name: SecretName, in txn: inout WriteTransaction) throws(StoreFailure) {
        for flow in try VerificationFlowStore.all(own: device, in: txn) {
            switch flow.state.phase {
            case .awaitingSecrets, .done(.verifiedWithoutSecrets):
                try apply(.secretStored(name), to: flow, in: &txn)
            default:
                continue
            }
        }
    }

    /// A `/keys/query` answer for `users` was applied (or their server could not answer), in the transaction that
    /// records it: every open flow with one of them that holds a step for the peer device's keys (`acceptHeld`,
    /// `startHeld`, `qrHeld`) learns of it, and sends its accept, start or reciprocating start, asks the user to confirm
    /// the peer's scan, fails, or keeps waiting for the next answer; a ready flow without a code to show learns of it
    /// too, and shows the code once the answer brought the keys it needs.
    package func deviceListsAnswered(_ users: [UserId], in txn: inout WriteTransaction) throws(StoreFailure) {
        for user in users {
            guard case .interned(let nid) = try txn.lookup(user) else {
                continue
            }
            for flow in try VerificationFlowStore.open(with: nid, own: device, in: txn) {
                switch flow.state.phase {
                case .sasNegotiating(.acceptHeld), .sasNegotiating(.startHeld), .qrHeld:
                    try apply(.deviceListAnswered, to: flow, in: &txn)
                case .ready(let ready) where ready.shownCode == nil:
                    try apply(.deviceListAnswered, to: flow, in: &txn)
                case .requested, .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .confirmingSignatures, .awaitingSecrets, .done:
                    continue
                }
            }
        }
    }

    /// Commits the timeout of every open flow whose deadline is at or before `now` on the homeserver clock; a new
    /// owner calls it with the `Date` of its first response, so a flow never outlives its deadline because the
    /// process that armed the timer is gone. Returns how many flows it applied the deadline to.
    @discardableResult
    package func expireDue(now: ServerInstant, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        var applied = 0
        for id in try VerificationFlowStore.due(at: now, in: txn) {
            guard case .found(let flow) = try VerificationFlowStore.flow(id, own: device, in: txn) else {
                continue
            }
            if case .requested(let request) = flow.state.phase, case .awaitingOwnRequest = request.origin {
                try VerificationFlowStore.delete(id, own: device.user, in: &txn)
                Log.verification.info("flow \(Self.tag(id), privacy: .public) placeholder expired before its request was recorded; deleted")
            } else {
                try apply(.deadlinePassed, to: flow, in: &txn, now: .known(now))
            }
            applied += 1
        }
        return applied
    }

    /// Applies one input to a stored flow: the machine's transition, the new state and deadline, then the
    /// effects.
    @discardableResult
    func apply(
        _ input: VerificationInput, to flow: StoredFlow, in txn: inout WriteTransaction, now override: Knowledge<ServerInstant>? = nil
    ) throws(StoreFailure) -> TransitionDisposition {
        guard let context = try FlowContextBuilder.context(for: flow.identity, secrets: flow.secrets, own: device, methods: policy.methods, in: txn) else {
            Log.verification.fault("verification input without an Olm account; ignored")
            return .ignored(.notApplicable)
        }
        let step = flow.state.applying(input, context: context)
        let transition = step.transition
        // An ended flow never moves again (a retry re-asks for secrets and stays done): whatever input reaches a done flow,
        // it is never reopened, so no screen that showed its end comes back to life.
        if case .done = flow.state.phase, step.state.phase != flow.state.phase {
            Log.verification.fault("an ended verification flow would have moved again; refused")
            return .ignored(.flowClosed)
        }
        guard case .applied = transition.disposition else {
            Log.verification.debug("verification input not applied: \(cases: transition.disposition)")
            if step.state != flow.state {
                let remembered = StoredFlow(
                    identity: flow.identity, state: step.state, startedAt: flow.startedAt, expiresAt: flow.expiresAt, secrets: flow.secrets)
                try VerificationFlowStore.save(remembered, own: device.user, in: &txn)
            }
            return transition.disposition
        }
        let identity = FlowIdentity(
            id: flow.identity.id, transport: flow.identity.transport, role: flow.identity.role, peerUser: flow.identity.peerUser,
            peerDevice: transition.fixedPeer?.device ?? flow.identity.peerDevice,
            pinned: transition.fixedPeer?.keys ?? flow.identity.pinned)
        let expiresAt: ServerInstant
        switch (transition.progress, override ?? clock.now()) {
        case (.progressed, .known(let now)): expiresAt = Self.deadline(of: step.state.phase, progressedAt: now, startedAt: flow.startedAt)
        case (.progressed, _), (.unchanged, _): expiresAt = flow.expiresAt
        }
        let next = StoredFlow(identity: identity, state: step.state, startedAt: flow.startedAt, expiresAt: expiresAt, secrets: flow.secrets)
        try VerificationFlowStore.save(next, own: device.user, in: &txn)
        Log.verification.info(
            "flow \(Self.tag(flow.identity.id), privacy: .public) \(Self.name(of: flow.state.phase), privacy: .public) -> \(Self.name(of: step.state.phase), privacy: .public)"
        )
        try execute(transition.effects, flow: next, in: &txn)
        return .applied
    }

    /// The deadline of a flow that progressed into `phase` at `now` (S9): 10 minutes without progress, and for a
    /// flow whose keys are not verified yet never later than 10 minutes after it began; signature read-back and the
    /// secrets keep the idle rule alone, since their checks already passed.
    static func deadline(of phase: VerificationPhase, progressedAt now: ServerInstant, startedAt: ServerInstant) -> ServerInstant {
        let idle = now.advanced(by: flowLifetime)
        switch phase {
        case .requested, .ready, .sasNegotiating, .sasComparing, .sasConfirmed, .qrExchanging, .qrHeld:
            return min(idle, startedAt.advanced(by: flowLifetime))
        case .confirmingSignatures, .awaitingSecrets, .done:
            return idle
        }
    }

    /// Stores a new flow and executes the effects of its creation.
    func create(_ flow: StoredFlow, effects: [VerificationEffect], in txn: inout WriteTransaction) throws(StoreFailure) {
        try VerificationFlowStore.save(flow, own: device.user, in: &txn)
        Log.verification.info("flow \(Self.tag(flow.identity.id), privacy: .public) created: \(Self.name(of: flow.state.phase), privacy: .public)")
        try execute(effects, flow: flow, in: &txn)
    }

    /// The short hash of a flow ID that logs carry (EI 1.32).
    static func tag(_ id: FlowID) -> String {
        Base64.encode(Array(SHA256Digest.hash(Array(id.rawValue.utf8)).prefix(6)))
    }

    /// The name of a phase for logs.
    static func name(of phase: VerificationPhase) -> String {
        switch phase {
        case .requested: "requested"
        case .ready: "ready"
        case .sasNegotiating: "sasNegotiating"
        case .sasComparing: "sasComparing"
        case .sasConfirmed: "sasConfirmed"
        case .qrExchanging: "qrExchanging"
        case .qrHeld: "qrHeld"
        case .confirmingSignatures: "confirmingSignatures"
        case .awaitingSecrets: "awaitingSecrets"
        case .done(.verified): "done(verified)"
        case .done(.verifiedWithoutSecrets): "done(verifiedWithoutSecrets)"
        case .done(.cancelled(_, let code)): "done(cancelled \(code.wireValue))"
        case .done(.timedOut): "done(timedOut)"
        case .done(.failed): "done(failed)"
        }
    }
}

/// The service learns of every applied `/keys/query` answer, for its held accepts, starts, scans and reciprocates and the
/// codes its ready flows could not show yet.
extension VerificationService: DeviceListAnswers {}

/// Which verification an account may run (EI 1.24, 1.36).
package enum VerificationPolicy: Sendable, Equatable {
    /// Every method this build supports, in-room requests in a direct chat created when needed: a full account.
    case member
    /// `m.sas.v1` only, no signature upload (a guest holds no key to sign with), started in a joined direct chat or
    /// otherwise by to-device messages, never in a group room and never by creating a chat: a guest.
    case guest

    /// The methods the account offers.
    package var methods: [VerificationMethod] {
        switch self {
        case .member: VerificationMachine.supportedMethods
        case .guest: [.sasV1]
        }
    }
}
