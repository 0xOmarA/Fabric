internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// The writes of a room's sync delta that follow its timeline merge (DC 6.4 step 5c, 7.3, 8.7, 8.9, 11.1).
///
/// - Receipts and the fully-read marker that named an event this merge placed in main take effect now
///   (`ReceiptResolution`), so events read elsewhere are known to be read when placed (attack R3-INTEGRITY-03).
/// - The relating events bundled in the batch's events (the latest edit, a thread's latest reply) are stored
///   unplaced like any fetched event (8.9).
/// - Redactions are settled last, over every event the delta stored (timeline, state block and bundles), so a
///   redaction and its target in one batch, and a target arriving after its redaction, both commit redacted.
struct SyncRoomSettlement {
    /// The account whose receipts resolve.
    let account: UserId
    /// The redaction cascade with EI's payload eraser.
    let cascade: RedactionCascade

    /// Settles `room` after its merge `outcome` of `timeline`, whose state block stored `stateEvents`.
    func settle(
        _ outcome: MergeOutcome?, timeline: SyncTimelineEvents, stateEvents: [EventId], room: RoomId, arrival: Arrival,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> SyncRoomSettled {
        if let outcome {
            try ReceiptResolution.resolve(after: outcome, room: room, account: account, in: &txn)
        }
        try OutgoingReconciliation.settle(timeline.envelopes, room: room, account: account, in: &txn)
        let roomNid = try txn.intern(room)
        let slots = TimelineSlots(room: room, roomNid: roomNid)
        var bundled: [EventId] = []
        for envelope in timeline.envelopes {
            for decoded in BundledRelatingEvents.of(envelope).events {
                guard case .valid(let relating, let raw) = decoded, relating.room == room else {
                    continue
                }
                let reference = try txn.intern(relating.eventId, receivedIn: roomNid)
                guard reference.container == roomNid else {
                    continue
                }
                try slots.store(BatchEvent(relating, raw: raw.bytes), as: reference.nid, arrival: arrival, &txn)
                bundled.append(relating.eventId)
            }
        }
        let rules = try StateValidationRules.stored(room: roomNid, in: txn).rules
        let redactions = try cascade.settle(stored: timeline.ids + stateEvents + bundled, room: room, rules: rules, in: &txn)
        return SyncRoomSettled(bundled: bundled, redactions: redactions)
    }
}

/// What settling a room's delta stored and redacted.
struct SyncRoomSettled {
    /// The relating events bundled in the timeline's events that were stored for this room, which EI decrypts
    /// with the timeline's own (DC 8.9: bundled events enter the same decryption path).
    let bundled: [EventId]
    /// The redactions the settlement applied.
    let redactions: RedactionSettlement
}
