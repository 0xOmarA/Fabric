package import FabricCore
package import FabricStore

/// Read access to verification flows in any process (EI 5.1): PN's reader of open requested flows for its
/// `verificationRequest` alert (PN 1.7.3, R2-NOTIFICATIONS-13), and ES's flow views. Both re-read on `trust`
/// change records, which every flow write marks at the own user.
///
/// ```swift
/// let requests = try VerificationFlowReader(device: own).requestedFlows(in: snapshot)
/// ```
package struct VerificationFlowReader: Sendable {
    /// This device.
    private let device: OwnDevice

    /// A reader for `device`'s account.
    package init(device: OwnDevice) {
        self.device = device
    }

    /// The open flows another device or user asked this device for and the user has not answered: requester,
    /// flow ID, request timestamp and `expiresAt` on the homeserver clock (at most 10 minutes after receipt).
    package func requestedFlows(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RequestedFlow] {
        try VerificationFlowStore.all(own: device, in: snapshot).compactMap { flow -> RequestedFlow? in
            guard flow.identity.role == .responder, case .requested(let request) = flow.state.phase else {
                return nil
            }
            let requestedAt: Int64? =
                switch request.origin {
                case .received(let at): at
                case .legacyStart, .sentByUs, .awaitingOwnRequest: nil
                }
            let requester: FlowRequester =
                flow.identity.peerUser == device.user
                ? .ownDevice(flow.identity.peerDevice) : .user(flow.identity.peerUser, transport: flow.identity.transport)
            return RequestedFlow(id: flow.identity.id, requester: requester, requestedAt: requestedAt, expiresAt: flow.expiresAt)
        }
    }

    /// Every flow with its phase, for ES; the codes of a SAS on screen are part of the phase.
    package func flows(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [FlowSummary] {
        try VerificationFlowStore.all(own: device, in: snapshot).map(FlowSummary.init)
    }

    /// One flow, for ES.
    package func flow(_ id: FlowID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FlowSummary? {
        switch try VerificationFlowStore.flow(id, own: device, in: snapshot) {
        case .found(let flow): FlowSummary(flow)
        case .confirmedAbsent: nil
        }
    }
}

/// An open request waiting for the user.
package struct RequestedFlow: Sendable, Equatable {
    /// The flow.
    package let id: FlowID
    /// Who asks.
    package let requester: FlowRequester
    /// The request's own timestamp (milliseconds since the epoch); absent for a legacy request-less start, which
    /// carries none.
    package let requestedAt: Int64?
    /// When the request expires on the homeserver clock.
    package let expiresAt: ServerInstant

    /// A requested flow from its parts.
    package init(id: FlowID, requester: FlowRequester, requestedAt: Int64?, expiresAt: ServerInstant) {
        self.id = id
        self.requester = requester
        self.requestedAt = requestedAt
        self.expiresAt = expiresAt
    }
}

/// Who asked for a verification.
package enum FlowRequester: Sendable, Equatable {
    /// Another device of this account (to-device).
    case ownDevice(DeviceId?)
    /// Another user, in a room or (legacy) to-device.
    case user(UserId, transport: FlowTransport)
}

/// One flow as ES shows it.
package struct FlowSummary: Sendable, Equatable {
    /// The flow.
    package let id: FlowID
    /// The peer user.
    package let peerUser: UserId
    /// The peer device, once known.
    package let peerDevice: DeviceId?
    /// Whether this device started it.
    package let role: FlowRole
    /// How its events travel.
    package let transport: FlowTransport
    /// Its phase.
    package let phase: VerificationPhase
    /// Its deadline on the homeserver clock.
    package let expiresAt: ServerInstant

    /// The summary of a stored flow.
    init(_ flow: StoredFlow) {
        id = flow.identity.id
        peerUser = flow.identity.peerUser
        peerDevice = flow.identity.peerDevice
        role = flow.identity.role
        transport = flow.identity.transport
        phase = flow.state.phase
        expiresAt = flow.expiresAt
    }
}
