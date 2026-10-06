package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// The encryption entry points DC's send kind uses, all inside fenced transactions (EI 1.17 to 1.19): the single
/// encryption decision, the preparation of a send's key shares (the only place a session rotates), and the
/// Megolm encryption of committed plaintext with exactly the prepared session.
///
/// Only the owner holds a `WriteTransaction`, so only the owner prepares and encrypts (backbone 3.4), and no
/// second process can reuse a Megolm index (C41). The send records what `prepareShares` returns in its payload
/// in the same transaction: the session reference and the to-device intents it depends on (`mustSucceedFirst`),
/// so the event is never sent before its keys are sent or withheld (C39), and `encrypt` refuses any session but
/// the prepared one, so a rotation in between sends the event back to sharing, never out without keys.
///
/// ```swift
/// let service = EncryptionService(context: context, creator: IntentCreator(kinds: kinds))
/// guard case .encrypt = try service.decide(room: room, eventType: type, in: snapshot) else { ... }
/// guard case .ready(let session, let dependencies, _) = try service.prepareShares(room: room, purpose: .roomEvent, send: id, in: &txn) else { ... }
/// let encrypted = try service.encrypt(room: room, purpose: .roomEvent, content: content, prepared: session, in: &txn)
/// ```
package struct EncryptionService: Sendable {
    /// What the service reads and shares with the share completion.
    let context: EncryptionContext
    /// Creates the to-device, claim, query and completion intents; its registry holds `SendToDeviceKind`,
    /// `ClaimKeysKind`, `QueryKeysKind` and `CompleteSharesKind`.
    let creator: IntentCreator

    /// A service over `context`, creating intents through `creator`.
    package init(context: EncryptionContext, creator: IntentCreator) {
        self.context = context
        self.creator = creator
    }

    /// The single decision for an event of `eventType` in `room`, from DC's sticky tri-state (backbone 5.5).
    package func decide(room: RoomId, eventType: EventType, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> EncryptionDecision
    {
        EncryptionDecision.of(try context.facts.encryption(of: room, in: snapshot), eventType: eventType)
    }

    /// Megolm-encrypts the committed plaintext with exactly the prepared session; the caller commits the result
    /// with its transaction ID (E2) and the result's custody watermark (EI 1.7). Never rotates and never creates
    /// a session: if the room's row no longer holds `prepared`, or holds it marked retiring (any 1.19 trigger, a
    /// boot-session change included), it throws `.sessionReplaced` and the send returns to `prepareShares`
    /// (attacks R1-IC-06, R1-B6, R2-INTEGRITY-12). The triggers no other transaction marks (the period on the
    /// homeserver clock, the `shared_history` boundary, a deleted or newly excluded device) are observed here,
    /// marked retiring in this transaction and refused the same way; without the homeserver's time the period
    /// cannot be checked, so the send is refused too and prepares again, which waits for the time.
    ///
    /// `purpose` is the one the shares were prepared for: the recipient check plans its devices the same way.
    package func encrypt(
        room: RoomId, purpose: SendPurpose, content: OutgoingContent, prepared: OutboundSessionRef, in txn: inout WriteTransaction
    ) throws(EncryptFailure) -> EncryptedContent {
        try MegolmEncryptStep(context: context).encrypt(room: room, purpose: purpose, content: content, prepared: prepared, in: &txn)
    }

    /// An in-room verification flow in `room` ended: its dedicated session retires, so the next send in the room
    /// prepares a new one shared by the ordinary policy (EI 1.18).
    package func verificationFlowEnded(room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        try OutboundMegolmStore.markRetiring(room: nid, in: &txn)
        Log.crypto.info("verification session of a room retired after its flow")
    }
}
