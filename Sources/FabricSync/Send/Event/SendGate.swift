internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// The prerequisites of a send (DC 12.4 `awaitPrerequisites`), read through `RoomFactsSource`, the functions EI
/// reads (C35, C50). First, a send confined to unencrypted rooms (`SendConfinement`) in a room known encrypted is
/// withheld, whatever else holds, so a readiness wait for anything else ends as soon as the room is known encrypted.
/// Then the own join observed; for a room the account expects encrypted (`ExpectedEncryption`: created with encryption,
/// or invited with it), its `m.room.encryption` stored and every user its creation invited present, whatever the
/// stored encryption says meanwhile; the encryption state known, and for an encrypted room a complete
/// member list and a writable custody mirror (EI 1.7, attack R3-INTEGRITY-11). A room awaiting a state refresh, whose
/// `state_after` lagged its own timeline (DC 6.10), waits for the refresh rather than reading the members: the refresh
/// completes the list and corrects the history visibility, while a member read would leave the recipients unknown and
/// plan the next read at once. So does a room whose stream delta is being applied in state parts
/// (`PartsCoverageStore.holds`): a read planned then is answered at the position before the delta, older than the member
/// keys its earlier parts wrote, and the final part's commit, which restores the coverage, ends the wait.
///
/// The step evaluates it inside its transaction; the readiness wait evaluates the same order on a reader
/// snapshot through DC's `RoomFacts`, so it returns as soon as the step can make progress.
///
/// ```swift
/// switch try SendGate(context: context).evaluate(payload, in: txn) {
/// case .ready(.encrypted): ...   // prepareShares
/// case .wait(let prerequisite): ...
/// default: ...
/// }
/// ```
struct SendGate {
    /// The facts and the custody mirror.
    let context: SendContext

    /// The verdict inside the writer's transaction.
    func evaluate(_ payload: SendRoomEventPayload, in txn: borrowing WriteTransaction) throws(StoreFailure) -> GateVerdict {
        if case .unencryptedRooms = payload.confinement, case .encrypted = try context.facts.encryption(of: payload.room, in: txn) {
            return .withhold
        }
        switch try context.facts.ownMembership(of: payload.room, in: txn) {
        case .known(.joined): break
        case .known(.left), .known(.banned): return .notJoined
        case .known(.invited), .known(.knocked), .confirmedAbsent, .unknown, .unavailable: return .wait(.ownJoinObserved)
        }
        if let pending = try ExpectedEncryption.pending(payload.room, in: txn) {
            return Self.verdict(pending, unknown: try RoomFacts(account: context.account).encryption(of: payload.room, in: txn) == .unknown, payload)
        }
        let content = try Self.reactionContent(of: payload, in: txn)
        switch EncryptionDecision.of(try context.facts.encryption(of: payload.room, in: txn), eventType: payload.eventType, content: content) {
        case .awaitState: return .fetchEncryption
        case .refuse(.unsupportedAlgorithm(let algorithm)): return .refuse(algorithm)
        case .plaintext, .serverReadable: return .ready(.plaintext)
        case .encrypt:
            guard case .known = try context.facts.recipients(of: payload.room, in: txn) else {
                return try Self.membersComeFromTheStream(payload.room, facts: RoomFacts(account: context.account), in: txn)
                    ? .wait(.completeMembership) : .fetchMembers
            }
            guard case .writable = context.custody.availability() else {
                return .wait(.custodyMirrorWritable)
            }
            return .ready(.encrypted)
        }
    }

    /// A reaction's content as it will be frozen, its relation pointed at its target, for the decision's reading of its
    /// form (a bare reaction goes in clear where a message would be encrypted); nil for any other event.
    private static func reactionContent(of payload: SendRoomEventPayload, in txn: borrowing WriteTransaction) throws(StoreFailure) -> JSONObject? {
        guard payload.eventType.rawValue == "m.reaction", case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return nil
        }
        return RelationFill.apply(try OutgoingRows.content(of: record, in: txn), target: payload.target)
    }

    /// The verdict on a reader snapshot, read through DC's own facts.
    func evaluate(_ payload: SendRoomEventPayload, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> GateVerdict {
        let facts = RoomFacts(account: context.account)
        if case .unencryptedRooms = payload.confinement, case .encrypted = try facts.encryption(of: payload.room, in: snapshot) {
            return .withhold
        }
        switch try facts.ownMembership(of: payload.room, in: snapshot) {
        case .known(.joined): break
        case .known(.left), .known(.banned), .known(.outsider): return .notJoined
        case .known(.invited), .known(.knocked), .confirmedAbsent, .unknown, .unavailable: return .wait(.ownJoinObserved)
        }
        if let pending = try ExpectedEncryption.pending(payload.room, in: snapshot) {
            return Self.verdict(pending, unknown: try facts.encryption(of: payload.room, in: snapshot) == .unknown, payload)
        }
        switch try facts.encryption(of: payload.room, in: snapshot) {
        case .unknown:
            return .fetchEncryption
        case .unencrypted:
            return .ready(.plaintext)
        case .encrypted(let settings, _):
            guard case .megolmV1 = settings.algorithm else {
                return .refuse(settings.algorithm.wireValue)
            }
            guard case .known = try facts.recipients(of: payload.room, in: snapshot) else {
                return try Self.membersComeFromTheStream(payload.room, facts: facts, in: snapshot) ? .wait(.completeMembership) : .fetchMembers
            }
            guard case .writable = context.custody.availability() else {
                return .wait(.custodyMirrorWritable)
            }
            return .ready(.encrypted)
        }
    }

    /// The verdict for a room expected encrypted that still lacks `pending`: a send that has not asked yet reads the
    /// room's `m.room.encryption` from the state endpoint once while the state is unknown (the event settles it; a 404
    /// changes nothing, `RoomEncryptionStore.observe`); after that answer, or for the invitees, it waits for sync.
    private static func verdict(_ pending: PendingEncryption, unknown: Bool, _ payload: SendRoomEventPayload) -> GateVerdict {
        if case .encryption = pending, unknown, case .fresh = payload.stage {
            return .fetchEncryption
        }
        return .awaitCreation(pending)
    }

    /// Whether the room's incomplete member list waits for the stream's own work rather than a member read: the state
    /// refresh a lagging `state_after` asked for, or the rest of a delta applied in state parts.
    private static func membersComeFromTheStream<T: ReadableTransaction & ~Copyable>(_ room: RoomId, facts: RoomFacts, in txn: borrowing T)
        throws(StoreFailure) -> Bool
    {
        if try facts.awaitsStateRefresh(of: room, in: txn) {
            return true
        }
        guard case .interned(let nid) = try txn.lookup(room) else {
            return false
        }
        return try PartsCoverageStore.holds(nid: nid, in: txn)
    }
}

/// What the prerequisites allow.
enum GateVerdict: Sendable, Equatable {
    /// Everything holds: the event goes out in this form.
    case ready(SendForm)
    /// A prerequisite that resolves without a request is unmet.
    case wait(Prerequisite)
    /// The room is expected encrypted and sync has not shown all of it yet (`ExpectedEncryption`): the send waits for
    /// it, within `SendSteps.creationBound` of time online, and is never planned in clear meanwhile.
    case awaitCreation(PendingEncryption)
    /// The encryption state is unknown: read it from the state endpoint (C86).
    case fetchEncryption
    /// The member list is not complete: read it (C17).
    case fetchMembers
    /// The user left or was banned.
    case notJoined
    /// The room names an encryption algorithm Fabric does not implement.
    case refuse(String)
    /// The send is confined to unencrypted rooms (`SendConfinement`) and the room is encrypted: it never goes out.
    case withhold
}

/// Whether an event goes out encrypted.
enum SendForm: Sendable, Hashable {
    /// Megolm-encrypted.
    case encrypted
    /// In clear: the room is confirmed unencrypted, or the type is one servers must read.
    case plaintext

    /// The upload form of a media message's files.
    var uploadMode: UploadMode {
        switch self {
        case .encrypted: .ciphertext
        case .plaintext: .plaintext
        }
    }

    /// The step that freezes the event in this form.
    var freezingStep: SendRoomEventStep {
        switch self {
        case .encrypted: .prepareShares
        case .plaintext: .freeze
        }
    }
}
