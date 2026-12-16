package import FabricCore
internal import FabricCrypto
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Starting flows (EI 1.24, `startVerification`): own devices by to-device request, another user in the DM,
/// and the deprecated request-less start for a peer without request support (nio, N1).
extension VerificationService {
    /// Starts a flow with `target` under a fresh flow ID.
    package func start(_ target: VerificationTarget, in txn: inout WriteTransaction) throws(StoreFailure) -> StartOutcome {
        try start(target, id: FlowID.generate(), in: &txn)
    }

    /// Starts a flow with `target` under `id` (the command's identity, so the UI finds the flow it asked for).
    package func start(_ target: VerificationTarget, id: FlowID, in txn: inout WriteTransaction) throws(StoreFailure) -> StartOutcome {
        guard case .known(let now) = clock.now() else {
            return .refused(.homeserverTimeUnknown)
        }
        let tracker = DeviceTracker(creator: creator)
        try tracker.track([device.user], in: &txn)
        switch target {
        case .ownDevices:
            let verifier = try FlowContextBuilder.isVerifier(device, in: txn)
            let targets =
                verifier
                ? try FlowContextBuilder.peer(device.user, in: txn).devices.keys.filter { $0 != device.device }.sorted { $0.rawValue < $1.rawValue }
                : try TrustGraph.verifiers(of: device, in: txn)
            guard !targets.isEmpty else {
                return .refused(.noVerifierAvailable)
            }
            return .started(try request(targets, id: id, now: now, in: &txn))
        case .ownDevice(let peerDevice):
            let peer = try FlowContextBuilder.peer(device.user, in: txn)
            guard let stored = peer.devices[peerDevice], peerDevice != device.device else {
                return .refused(.peerDeviceUnknown)
            }
            guard try FlowContextBuilder.isVerifier(device, in: txn) || stored.signing == .crossSigned else {
                return .refused(.noVerifierAvailable)
            }
            return .started(try request([peerDevice], id: id, now: now, in: &txn))
        case .legacyDevice(let user, let peerDevice):
            return try legacyStart(user: user, device: peerDevice, id: id, now: now, in: &txn)
        case .user(let user):
            try tracker.track([user], in: &txn)
            let inRoom = InRoomVerificationRequest(fromDevice: device.device, methods: supportedMethods, to: user)
            switch try room.request(inRoom, to: user, in: &txn) {
            case .queued: return .requestedInRoom
            case .unavailable: return .refused(.inRoomUnavailable)
            case .noDirectChat:
                let devices = try FlowContextBuilder.peer(user, in: txn).devices.keys.sorted { $0.rawValue < $1.rawValue }
                guard !devices.isEmpty else {
                    return .refused(.peerDeviceUnknown)
                }
                return .started(try request(devices, of: user, id: id, now: now, in: &txn))
            }
        case .userInChat(let user, let chat):
            try tracker.track([user], in: &txn)
            let inRoom = InRoomVerificationRequest(fromDevice: device.device, methods: supportedMethods, to: user)
            switch try room.request(inRoom, to: user, inChat: chat, in: &txn) {
            case .queued: return .requestedInRoom
            case .unavailable, .noDirectChat: return .refused(.inRoomUnavailable)
            }
        }
    }

    /// DC sent this device's in-room request as `event` in `room` to `user`: the flow is created under the event ID,
    /// adopting and replaying any events that arrived for it first (the fan-out race of the transition table).
    package func recordInRoomRequest(_ event: EventId, room roomId: RoomId, to user: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let id = FlowID(event: event)
        guard case .known(let now) = clock.now() else {
            Log.verification.fault("an in-room request was recorded before any response carried the homeserver's time; no flow")
            return
        }
        let expiresAt = now.advanced(by: Self.flowLifetime)
        let request = RequestInfo(
            ourMethods: supportedMethods, theirMethods: [], targets: [], origin: .sentByUs, buffered: [])
        switch try VerificationFlowStore.flow(id, own: device, in: txn) {
        case .found(let placeholder):
            guard case .requested(let held) = placeholder.state.phase, case .awaitingOwnRequest = held.origin else {
                return
            }
            let adopted = StoredFlow(
                identity: FlowIdentity(id: id, transport: .inRoom(roomId), role: .initiator, peerUser: user, peerDevice: nil, pinned: nil),
                state: VerificationFlowState(phase: .requested(request), seen: []), startedAt: now, expiresAt: expiresAt, secrets: placeholder.secrets)
            try create(adopted, effects: [], in: &txn)
            for message in held.buffered {
                guard case .found(let current) = try VerificationFlowStore.flow(id, own: device, in: txn) else {
                    return
                }
                try apply(.message(message), to: current, in: &txn)
            }
        case .confirmedAbsent:
            let flow = StoredFlow(
                identity: FlowIdentity(id: id, transport: .inRoom(roomId), role: .initiator, peerUser: user, peerDevice: nil, pinned: nil),
                state: VerificationFlowState(phase: .requested(request), seen: []), startedAt: now, expiresAt: expiresAt, secrets: try Self.freshSecrets())
            try create(flow, effects: [], in: &txn)
        }
    }

    /// DC could not send this device's in-room request to `user` (CR-W7-9, CR-W7-10): its send in `chat` failed for
    /// good, or the direct chat it needed could not be created. No event ID, so no flow under it; the failure is
    /// recorded as a flow that is already `done(.failed)` under a fresh ID, so the user who asked sees why nothing
    /// happened instead of waiting (E7). A chat that was never created has no room to name, so that flow is
    /// stored as a refused start's is (`recordRefusal`): `.toDevice`, nothing ever sent. Without the homeserver's
    /// time there is no deadline to store, so it is only logged, as for a refused start.
    package func recordUnsentInRoomRequest(to user: UserId, chat: UnsentRequestChat, reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .known(let now) = clock.now() else {
            Log.verification.notice("an in-room request was not sent before the homeserver's time is known")
            return
        }
        let transport: FlowTransport
        let failure: VerificationFailure
        switch chat {
        case .room(let roomId):
            transport = .inRoom(roomId)
            failure = .notSent(reason)
        case .notCreated:
            transport = .toDevice
            failure = .chatNotCreated(reason)
        }
        let flow = StoredFlow(
            identity: FlowIdentity(id: FlowID.generate(), transport: transport, role: .initiator, peerUser: user, peerDevice: nil, pinned: nil),
            state: VerificationFlowState(phase: .done(.failed(failure)), seen: []), startedAt: now, expiresAt: now, secrets: try Self.freshSecrets())
        try create(flow, effects: [], in: &txn)
    }

    /// A to-device request to `targets` of the own user (a fan-out when several).
    private func request(_ targets: [DeviceId], id: FlowID, now: ServerInstant, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FlowID
    {
        try request(targets, of: device.user, id: id, now: now, in: &txn)
    }

    /// A to-device request to `targets` of `user`: the own user's devices, or (a guest without a joined direct chat with
    /// `user`, EI 1.24, 1.36) another user's devices, never a request posted in a group room.
    private func request(_ targets: [DeviceId], of user: UserId, id: FlowID, now: ServerInstant, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FlowID
    {
        let methods = supportedMethods
        let flow = StoredFlow(
            identity: FlowIdentity(id: id, transport: .toDevice, role: .initiator, peerUser: user, peerDevice: nil, pinned: nil),
            state: VerificationFlowState(
                phase: .requested(RequestInfo(ourMethods: methods, theirMethods: [], targets: targets, origin: .sentByUs, buffered: [])),
                seen: []),
            startedAt: now, expiresAt: now.advanced(by: Self.flowLifetime), secrets: try Self.freshSecrets())
        let body = VerificationBody.request(VerificationRequest(fromDevice: device.device, methods: methods, timestamp: now.milliseconds))
        try create(flow, effects: [.send(body, to: .devices(targets))], in: &txn)
        return id
    }

    /// A request-less start to a device of `user` that cannot answer requests: the keys are fixed and the start
    /// is sent at once (the user's start action is this command).
    private func legacyStart(user: UserId, device id: DeviceId, id flowID: FlowID, now: ServerInstant, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StartOutcome
    {
        let tracker = DeviceTracker(creator: creator)
        try tracker.track([user], in: &txn)
        guard try FlowContextBuilder.peer(user, in: txn).devices[id] != nil else {
            return .refused(.peerDeviceUnknown)
        }
        let requested = VerificationPhase.requested(
            RequestInfo(ourMethods: [.sasV1], theirMethods: [.sasV1], targets: [], origin: .sentByUs, buffered: []))
        let identity = FlowIdentity(id: flowID, transport: .toDevice, role: .initiator, peerUser: user, peerDevice: id, pinned: nil)
        let secrets = try Self.freshSecrets()
        guard let context = try FlowContextBuilder.context(for: identity, secrets: secrets, own: device, methods: supportedMethods, in: txn) else {
            return .refused(.accountMissing)
        }
        let transition = VerificationMachine.sendingStart(to: id, in: requested, context: context)
        guard case .sasNegotiating = transition.phase else {
            return .refused(.peerDeviceUnknown)
        }
        let flow = StoredFlow(
            identity: FlowIdentity(id: flowID, transport: .toDevice, role: .initiator, peerUser: user, peerDevice: id, pinned: transition.fixedPeer?.keys),
            state: VerificationFlowState(phase: transition.phase, seen: []), startedAt: now, expiresAt: now.advanced(by: Self.flowLifetime), secrets: secrets)
        try create(flow, effects: transition.effects, in: &txn)
        return .started(flowID)
    }

    /// Fresh flow secrets; a CSPRNG output that is no valid key is a local fault.
    static func freshSecrets() throws(StoreFailure) -> FlowSecrets {
        do {
            return try FlowSecrets.generate()
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "ephemeral key generation failed"))
        }
    }
}

/// Who `startVerification` verifies with.
package enum VerificationTarget: Sendable, Equatable {
    /// Self-verification: a request to every own device that can verify this one (a to-device fan-out), or to
    /// every other own device when this device is the verifier.
    case ownDevices
    /// One own device, by to-device request.
    case ownDevice(DeviceId)
    /// Another user, in the DM, created first when there is none (the person agreed to start a chat).
    case user(UserId)
    /// Another user, in the direct chat `RoomId` the person saw when they chose Verify: the request goes there or
    /// nowhere, and no chat is ever created for it, so a chat that went between the look and the request never leads
    /// to a new one nobody agreed to.
    case userInChat(UserId, RoomId)
    /// A device of a peer without request support (nio, N1): the deprecated request-less start.
    case legacyDevice(UserId, DeviceId)
}

/// What `start` did.
package enum StartOutcome: Sendable, Equatable {
    /// The flow exists with this ID.
    case started(FlowID)
    /// The in-room request is queued; the flow appears when DC records the request event.
    case requestedInRoom
    /// Nothing was started.
    case refused(StartRefusal)
}

/// Where this device's in-room request was to go when DC could not send it (`recordUnsentInRoomRequest`, CR-W7-10).
package enum UnsentRequestChat: Sendable, Hashable {
    /// The direct chat it was queued in, whose send failed for good.
    case room(RoomId)
    /// The direct chat it needed could not be created (`sync.openDM` failed for good), so it was never queued.
    case notCreated
}

/// Why a flow could not be started.
package enum StartRefusal: Sendable, Equatable {
    /// No own device can act as verifier for this one, and this device is not a verifier (element-web#25720).
    case noVerifierAvailable
    /// The device is not in the store (its list was never fetched) or is this device.
    case peerDeviceUnknown
    /// No response carried the homeserver's time yet, so no deadline could be stored (EI E9).
    case homeserverTimeUnknown
    /// In-room verification is not available in this composition.
    case inRoomUnavailable
    /// The store holds no Olm account.
    case accountMissing
}
