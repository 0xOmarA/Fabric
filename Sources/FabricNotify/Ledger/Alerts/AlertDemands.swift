internal import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricSync
internal import FabricWork

/// Reads which alerts the committed sources call for (PN 1.7.3): the open verification requests this device is the
/// responder of, and the notification responses that did not go out.
///
/// The same reads serve the writer's transaction (the incremental run and the repair) and a reader snapshot (the
/// audit's digest), through `AlertSourceReading`, so the audit compares the stored alerts with exactly what a run
/// would decide.
struct AlertDemands {
    /// This device.
    let device: OwnDevice
    /// The homeserver's time now, which decides whether a request has expired.
    let homeserverNow: Knowledge<ServerInstant>
    /// The account's variant of DC's work: a guest's refused Accept gets its own reason (PN 1.3.7).
    let profile: DataCoreProfile

    /// The alerts `kinds`' sources call for in `store`, in source order (flows newest deadline first, then intents in
    /// row order).
    func read<Store: AlertSourceReading & ~Copyable>(_ kinds: Set<AlertKind>, in store: borrowing Store) throws(StoreFailure) -> [AlertDemand] {
        var demands: [AlertDemand] = []
        if kinds.contains(.verificationRequest) {
            demands += try requests(in: store)
        }
        if kinds.contains(.responseNotSent) {
            demands += try unsentResponses(in: store)
        }
        return demands
    }

    /// The flows in phase `requested` whose responder is this device and whose `expiresAt` has not passed on the
    /// homeserver clock; while that clock is unknown none counts as expired (the ledger's deadline still withdraws
    /// at `expiresAt`, compared with the next owner's first `Date`).
    private func requests<Store: AlertSourceReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> [AlertDemand] {
        try VerificationFlowStore.all(own: device, in: store).compactMap { flow -> AlertDemand? in
            guard flow.identity.role == .responder, case .requested(let request) = flow.state.phase else {
                return nil
            }
            if case .known(let now) = homeserverNow, now >= flow.expiresAt {
                return nil
            }
            return AlertDemand(
                key: .verificationFlow(flow.identity.id.rawValue),
                origin: .verification(
                    PendingVerification(
                        peer: flow.identity.peerUser, device: flow.identity.peerDevice, transport: flow.identity.transport,
                        supportedMethod: request.sharesAMethod, expiresAt: flow.expiresAt)))
        }
    }

    /// The intents imported from a notification response that are parked, or failed for a reason other than a
    /// cancellation, on a room or call lane whose room the store has interned (DC 5.6, PN 1.8.7).
    private func unsentResponses<Store: AlertSourceReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> [AlertDemand] {
        var demands: [AlertDemand] = []
        for bytes in try store.query(StuckIntentsQuery.parkedOrFailed, NoBindings()) {
            guard let id = try? IntentID(bytes: bytes), case .found(let header) = try store.intentHeader(of: id), let stuck = NotSentReason(stuck: header),
                case .serial(let text, _) = header.lane, let lane = try? LaneKey(encoded: text), let roomId = Self.room(of: lane),
                case .interned(let room) = try store.lookup(roomId), case .found(.command(.notificationResponse)) = try store.intentSource(of: id)
            else {
                continue
            }
            let reason = try guestRefusal(of: header, in: roomId, store: store) ?? stuck
            demands.append(AlertDemand(key: .intent(id), origin: .response(StuckResponse(room: room, roomId: roomId, reason: reason))))
        }
        return demands
    }

    /// A guest's notification Accept the server refused because the room does not allow guests (PN 1.3.7, ES 1.4.7):
    /// a failed `sync.membership` response in a room the account is still invited to (a decline is never refused for
    /// `M_FORBIDDEN`, so a refusal there is the acceptance's), worded by DC's reading of the code and the room
    /// (`GuestJoinFailure`); `nil` for every other response, which keeps its reason.
    private func guestRefusal<Store: AlertSourceReading & ~Copyable>(
        of header: IntentHeader, in room: RoomId, store: borrowing Store
    ) throws(StoreFailure) -> NotSentReason? {
        guard case .guest = profile, header.kind == MembershipKind.id, header.state == .failed, case .known(let reason) = header.terminalReason,
            case .known(.invited) = try RoomFacts(account: device.user).ownMembership(of: room, in: store)
        else {
            return nil
        }
        let knowledge = try GuestJoinKnowledge.read(room, account: device.user, in: store)
        switch GuestJoinFailure.classify(stored: reason, knowledge: knowledge, server: device.user.server) {
        case .roomDoesNotAllowGuests: return .guestsNotAllowed
        case .unreachableFromGuest, .memberRefusal, .notGuestSpecific: return nil
        }
    }

    /// The room of a room, call or verification lane; the other lanes name no room, so a response on them raises no
    /// alert.
    private static func room(of lane: LaneKey) -> RoomId? {
        switch lane {
        case .room(let room), .call(let room, _), .verification(let room): room
        case .sharedDocument, .accountSecurity, .profile, .deviceRenames, .administration, .identityGate, .signatureUploads: nil
        }
    }
}

/// One alert a committed source calls for.
struct AlertDemand: Sendable, Equatable {
    /// The alert's key: the flow ID or the intent ID.
    let key: AlertKey
    /// What the alert says and where its source lives.
    let origin: AlertOrigin
}

/// The source of an alert.
enum AlertOrigin: Sendable, Equatable {
    /// An open verification request.
    case verification(PendingVerification)
    /// A notification response that did not go out.
    case response(StuckResponse)
}

/// An open verification request as its alert shows it.
struct PendingVerification: Sendable, Equatable {
    /// Who asks: the own user for another own device, or another user.
    let peer: UserId
    /// The requesting device, once known.
    let device: DeviceId?
    /// To-device, or in a DM room.
    let transport: FlowTransport
    /// Whether the request offers a method Fabric supports (EI's `RequestInfo.sharesAMethod`, PN 1.7.10).
    let supportedMethod: Bool
    /// The request's prompt deadline on the homeserver clock: the earlier of its timestamp plus 10 minutes and its
    /// receipt plus 2 minutes (EI 1.24).
    let expiresAt: ServerInstant
}

/// A notification response that did not go out.
struct StuckResponse: Sendable, Equatable {
    /// The room it was for.
    let room: RoomNid
    /// The room's identifier, for its label.
    let roomId: RoomId
    /// Why it waits.
    let reason: NotSentReason
}

/// A store the alert sources are read from: the writer's transaction or a reader snapshot.
protocol AlertSourceReading: TrustSource, RoomStateQuerying, ~Copyable {
    /// Whether the room ID is interned.
    func lookup(_ room: RoomId) throws(StoreFailure) -> InternLookup<RoomNid>
    /// The header of an intent.
    func intentHeader(of id: IntentID) throws(StoreFailure) -> IntentLookup<IntentHeader>
    /// The source of an intent (a command's origin, or internal work).
    func intentSource(of id: IntentID) throws(StoreFailure) -> IntentLookup<IntentSource>
}

/// The audit reads the sources in a snapshot.
extension ReadTransaction: AlertSourceReading {
    /// The header through FabricWork's snapshot read.
    func intentHeader(of id: IntentID) throws(StoreFailure) -> IntentLookup<IntentHeader> {
        try IntentRecords.header(of: id, in: self)
    }

    /// The source through FabricWork's snapshot read.
    func intentSource(of id: IntentID) throws(StoreFailure) -> IntentLookup<IntentSource> {
        try IntentRecords.source(of: id, in: self)
    }
}

/// The incremental run and the repair read the sources in the writer's transaction, its own writes included.
extension WriteTransaction: AlertSourceReading {
    /// The header through FabricWork's transaction read.
    func intentHeader(of id: IntentID) throws(StoreFailure) -> IntentLookup<IntentHeader> {
        try IntentRecords.header(of: id, in: self)
    }

    /// The source through FabricWork's transaction read.
    func intentSource(of id: IntentID) throws(StoreFailure) -> IntentLookup<IntentSource> {
        try IntentRecords.source(of: id, in: self)
    }
}

/// The reason a reply alert names, from the state of its intent.
extension NotSentReason {
    /// The reason of a parked or failed intent; `nil` for any other state and for a failure that is a cancellation
    /// (a cancelled reply withdraws its alert, PN 1.7.3). Parks the user resolves in the app keep their own reason;
    /// every other park (a failed dependency, a restricted account, unavailable storage, or a reason a newer build
    /// wrote) and every failure is `failed`: the reply did not go out and waits in the app.
    init?(stuck header: IntentHeader) {
        switch (header.state, header.parkReason, header.terminalReason) {
        case (.parked, .known(.blockedByPolicy), _): self = .blockedByPolicy
        case (.parked, .known(.interactiveAuthRequired), _): self = .interactiveAuthRequired
        case (.parked, .known(.signedOut), _): self = .signedOut
        case (.parked, _, _): self = .failed
        case (.failed, _, .known(.cancelled)): return nil
        case (.failed, _, _): self = .failed
        case (.pending, _, _), (.awaitingObservation, _, _), (.succeeded, _, _), (.cancelled, _, _): return nil
        }
    }
}

/// The parked and failed intents.
enum StuckIntentsQuery: StoreQuery {
    /// States 3 (parked) and 5 (failed).
    case parkedOrFailed

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID bytes.
    typealias Row = [UInt8]

    /// The SQL; served by `intent_runnable`, whose first column is the state.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE state IN (3, 5)" }
    /// `work`, whose table it reads.
    var module: SchemaModuleID { WorkModule.id }
}

/// The alerts that have a source of their own (kinds 1 and 2); quarantine alerts are the ledger's.
enum SourcedAlertsQuery: StoreQuery {
    /// Every verification and reply alert.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AlertRow

    /// The SQL; `notify_alert` holds one row per flow or intent still within retention, plus one per quarantined
    /// room.
    var sql: StaticString {
        "SELECT alert_key, kind, room_nid, generation, state, shown_at, expires_at FROM notify_alert WHERE kind IN (1, 2)"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
