package import FabricCore
package import FabricProtocol
package import FabricStore

/// Read access to verification flows in any process (EI 5.1): PN's reader of open requested flows for its
/// `verificationRequest` alert (PN 1.7.3, 1.7.10, R2-NOTIFICATIONS-13), and ES's flow views. Both re-read on `trust`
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

    /// The open flows another device or user asked this device for and the user has not answered, newest first (the
    /// one a single prompt offers): requester, flow ID, the request's methods, timestamp, receipt and its prompt
    /// deadline `expiresAt` on the homeserver clock, the earlier of the timestamp plus 10 minutes and the receipt plus
    /// 2 minutes (spec "Key verification framework", R2-NOTIFICATIONS-13).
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
            return RequestedFlow(
                id: flow.identity.id, requester: requester, methods: request.theirMethods,
                support: request.sharesAMethod ? .supported : .noSupportedMethod, requestedAt: requestedAt, receivedAt: flow.startedAt,
                expiresAt: flow.expiresAt)
        }
        .sorted { $0.receivedAt > $1.receivedAt }
    }

    /// Every flow with its phase, for ES; the codes of a SAS on screen are part of the phase. A placeholder for this
    /// device's own in-room request that is not recorded yet is no flow the user can see or act on, so it is left out.
    package func flows(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [FlowSummary] {
        try VerificationFlowStore.all(own: device, in: snapshot).filter { !Self.isPlaceholder($0) }.map(FlowSummary.init)
    }

    /// One flow, for ES; a placeholder reads as absent.
    package func flow(_ id: FlowID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FlowSummary? {
        switch try VerificationFlowStore.flow(id, own: device, in: snapshot) {
        case .found(let flow): Self.isPlaceholder(flow) ? nil : FlowSummary(flow)
        case .confirmedAbsent: nil
        }
    }

    /// Whether `flow` only holds events for this device's own in-room request until its event ID is recorded.
    private static func isPlaceholder(_ flow: StoredFlow) -> Bool {
        guard case .requested(let request) = flow.state.phase, case .awaitingOwnRequest = request.origin else {
            return false
        }
        return true
    }
}

/// An open request waiting for the user.
package struct RequestedFlow: Sendable, Equatable {
    /// The flow.
    package let id: FlowID
    /// Who asks.
    package let requester: FlowRequester
    /// The methods the request offers, as received (`m.sas.v1` for a legacy start).
    package let methods: [VerificationMethod]
    /// Whether Fabric can answer with one of them; a request it cannot is offered with Ignore only (PN 1.7.10).
    package let support: RequestSupport
    /// The request's own timestamp (milliseconds since the epoch); absent for a legacy request-less start, which
    /// carries none.
    package let requestedAt: Int64?
    /// When this device received it, on the homeserver clock.
    package let receivedAt: ServerInstant
    /// The prompt deadline on the homeserver clock: the earlier of the timestamp plus 10 minutes and the receipt plus
    /// 2 minutes. The flow ends `timedOut` there, with nothing sent.
    package let expiresAt: ServerInstant

    /// A requested flow from its parts.
    package init(
        id: FlowID, requester: FlowRequester, methods: [VerificationMethod], support: RequestSupport, requestedAt: Int64?, receivedAt: ServerInstant,
        expiresAt: ServerInstant
    ) {
        self.id = id
        self.requester = requester
        self.methods = methods
        self.support = support
        self.requestedAt = requestedAt
        self.receivedAt = receivedAt
        self.expiresAt = expiresAt
    }
}

/// Whether Fabric can answer a request (`RequestInfo.sharesAMethod`).
package enum RequestSupport: Sendable, Equatable {
    /// One of its methods is one Fabric runs: the prompt offers Verify.
    case supported
    /// None is: the spec has the user told so and left to reject it by hand; nothing cancels it before that.
    case noSupportedMethod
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
    /// When it began on the homeserver clock (a received request's receipt).
    package let startedAt: ServerInstant
    /// Its deadline on the homeserver clock.
    package let expiresAt: ServerInstant

    /// The summary of a stored flow (the reader's, and a test's that scripts what the reader returns).
    package init(_ flow: StoredFlow) {
        id = flow.identity.id
        peerUser = flow.identity.peerUser
        peerDevice = flow.identity.peerDevice
        role = flow.identity.role
        transport = flow.identity.transport
        phase = flow.state.phase
        startedAt = flow.startedAt
        expiresAt = flow.expiresAt
    }
}
