internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Hands a room's in-room verification events from a sync batch to EI (EI 1.24, CR-W7-4; DC 6.4 step 5g): inside
/// the room's savepoint, after the merge and the decryption of the room's events, every event this merge placed in
/// the main sequence that is an `m.room.message` of `msgtype` `m.key.verification.request` or an
/// `m.key.verification.*` event, in plaintext or decrypted, goes to `VerificationService.receiveInRoom` in timeline
/// order. EI decides what each one does (a request addressed to the user creates a responder flow, the others
/// advance their flow or wait in a placeholder for this device's own request).
///
/// Only the live stream hands events over: an event enters a main sequence once in the store's life (DC 7.3), so
/// a re-delivered or back-paginated copy is never handed over twice, and a bootstrap chunk's history is older than
/// any request EI would answer. The content of an encrypted event is its decrypted content with the envelope's
/// cleartext `m.relates_to`, which is the authoritative relation (spec "Mixing encrypted and unencrypted
/// relations"; the stored plaintext drops its own copy, EI 1.20).
///
/// ```swift
/// try InRoomVerificationIngest(flows: verification).handOver(events, merge: merge, room: room, delivery: delivery, in: &txn)
/// ```
struct InRoomVerificationIngest {
    /// EI's verification flows.
    let flows: VerificationService

    /// The prefix of the in-room verification event types.
    static let typePrefix = "m.key.verification."
    /// The `msgtype` of an in-room request.
    static let requestMessageType = "m.key.verification.request"

    /// Hands the verification events among `events` that `merge` placed in main to EI.
    func handOver(_ events: SyncTimelineEvents, merge: MergeOutcome?, room: RoomId, delivery: ApplyDelivery, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .stream = delivery, case .applied(let report)? = merge, !report.placedInMain.isEmpty,
            case .interned(let roomNid) = try txn.lookup(room)
        else {
            return
        }
        let placed = Set(report.placedInMain.map(\.event))
        let reader = DecryptedPayloadReader()
        for envelope in events.envelopes {
            guard case .interned(let reference) = try txn.lookup(envelope.eventId), reference.container == roomNid, placed.contains(reference.nid)
            else {
                continue
            }
            let candidate: VerificationCandidate
            if envelope.type.rawValue == "m.room.encrypted" {
                guard case .decrypted(let decrypted) = try reader.read(reference.nid, in: txn) else {
                    continue
                }
                guard let contents = try? decrypted.payload.contents() else {
                    throw .corruptRow(RowLocation(module: .e2ee, column: "decrypted_event.payload", defect: .undecodableJSON))
                }
                guard let content = try? contents.content.document().root.value() else {
                    continue
                }
                candidate = VerificationCandidate(type: contents.type.rawValue, content: Self.relating(content, as: envelope.content))
            } else {
                guard let content = try? envelope.content.view.value() else {
                    continue
                }
                candidate = VerificationCandidate(type: envelope.type.rawValue, content: content)
            }
            guard candidate.isVerification else {
                continue
            }
            try flows.receiveInRoom(
                RoomVerificationEvent(
                    room: room, eventId: envelope.eventId, sender: envelope.sender, type: candidate.type, content: candidate.content,
                    originServerTimestamp: envelope.originServerTimestamp.milliseconds),
                in: &txn)
        }
    }

    /// The decrypted `content` with the encrypted envelope's cleartext `m.relates_to`, when it has one.
    private static func relating(_ content: JSONValue, as envelope: EventContentView) -> JSONValue {
        guard case .object(var object) = content, let relation = envelope.view["m.relates_to"], let value = try? relation.value() else {
            return content
        }
        object["m.relates_to"] = value
        return .object(object)
    }
}

/// One placed event's plaintext type and content, before it is known to be a verification event.
private struct VerificationCandidate {
    /// The plaintext event type.
    let type: String
    /// The plaintext content.
    let content: JSONValue

    /// Whether EI takes it: an `m.key.verification.*` event, or an `m.room.message` request.
    var isVerification: Bool {
        if type.hasPrefix(InRoomVerificationIngest.typePrefix) {
            return true
        }
        guard type == "m.room.message", case .object(let object) = content else {
            return false
        }
        return object["msgtype"] == .string(InRoomVerificationIngest.requestMessageType)
    }
}
