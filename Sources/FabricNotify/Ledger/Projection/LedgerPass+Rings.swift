internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import FabricVoIP

/// Step 7 of PN 1.7.4: rings decided over the room's whole delta after decryption (PN 1.9), presented in the ring
/// lane with their own sound, ended by a settlement, the user leaving, or their deadline. An account not offered calls
/// (`LedgerConfiguration.incomingCalls`, ES 1.4.7) is never rung: its live invite is a silent "Call from". A ring
/// suppressed because the room is public, the push rules are silent or the invite is for another user is recorded in
/// `notify_ring_ignored` in the same transaction, so the timeline can annotate the invite (CR-W7-21).
extension LedgerPass {
    /// Decides a call invite's candidate; `nil` when the store holds no call record for it (it is then treated as an
    /// ordinary event).
    mutating func callInvite(_ row: CandidateRow, event: StoredEvent, sender: UserId, evaluation: LedgerEvaluation, roomId: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> CandidateState?
    {
        guard case .interned(let inviteId) = try txn.identifier(of: event.nid), case .updated(let record)? = callChanges[inviteId] else {
            return nil
        }
        let homeserverNow = configuration.homeserverClock.now
        let busy: RingBusy
        switch homeserverNow {
        case .known(let now):
            switch try CallStateReader(ownUser: configuration.account).activeCall(at: now, in: txn) {
            case .active(let active) where active != record.call: busy = .inAnotherCall
            case .active, .none: busy = .idle
            }
        case .confirmedAbsent, .unknown, .unavailable:
            busy = .idle
        }
        // The invite's receipt: remembered while it waited for its key, behind a placeholder too; an invite placed in
        // this transaction is not remembered yet, and was received with this transaction's response.
        let arrival = memory.arrival(of: CandidateKey(room: row.room, subject: row.subject)) ?? receivedAt
        let inputs = RingInputs(
            direction: record.direction, invitee: record.invitee, joinRule: try joinRule(of: row.room, in: txn),
            push: evaluation.provisionalPresentation == nil ? .silent : .notifies, settlement: record.phase.settlement, arrival: row.arrival, age: row.age,
            lifetime: record.lifetime, sinceReceipt: now - arrival, busy: busy)
        let decision = RingDecider.decide(inputs)
        switch decision {
        case .ring, .waiting, .noRing(.catchUpArrival), .noRing(.unknownAgeOutsideLive), .noRing(.expired):
            guard state.delivery == .on else {
                return .suppressed(.deviceDeliveryOff)
            }
        case .noRing, .stop:
            break
        }
        let room = try EventReads.roomLabel(room: row.room, roomId: roomId, in: txn)
        let caller = try EventReads.senderLabel(room: row.room, sender: event.sender, senderId: sender, in: txn)
        switch decision {
        case .ring, .waiting:
            // ES 1.4.7: a ring's Answer and Decline send `m.call.*` events, which an account not offered calls cannot
            // send, so its invite is a silent "Call from" without them and leaves no ring to end.
            guard try configuration.incomingCalls.availability(in: txn) == .answerable else {
                draft(
                    try builder.call(.callFrom, room: room, roomNid: row.room, invite: event.nid, caller: caller, callerId: sender, media: record.media),
                    lane: .messages, claim: .silent)
                return .shown(.individual)
            }
        case .noRing, .stop:
            break
        }
        switch decision {
        case .ring(let remaining), .waiting(let remaining):
            let ringing: RingState
            let kind: CallNotificationKind
            let claim: SoundClaim
            if case .ring = decision {
                ringing = .ringing
                kind = .ring
                claim = .ring
            } else {
                ringing = .waiting
                kind = .waiting
                claim = .silent
            }
            let end: RingEnd =
                switch homeserverNow {
                case .known(let now): .at(now.advanced(by: remaining))
                case .confirmedAbsent, .unknown, .unavailable: .unknown
                }
            try RingAlertStore.write(
                RingRow(
                    room: row.room, callId: record.call.call.rawValue, invite: event.nid, lifetimeMilliseconds: StoredAge.milliseconds(record.lifetime),
                    end: end, state: ringing, outcome: nil), roomId: roomId, in: &txn)
            draft(
                try builder.call(kind, room: room, roomNid: row.room, invite: event.nid, caller: caller, callerId: sender, media: record.media),
                lane: .ringing, claim: claim)
            return .shown(.ring)
        case .noRing(.catchUpArrival), .noRing(.unknownAgeOutsideLive), .noRing(.expired):
            let within = RingDecider.catchUpStillWithinLifetime(lifetime: record.lifetime, age: row.age, sinceReceipt: now - arrival)
            let kind: CallNotificationKind = decision == .noRing(.expired) || !within ? .missed : .callFrom
            draft(
                try builder.call(kind, room: room, roomNid: row.room, invite: event.nid, caller: caller, callerId: sender, media: record.media),
                lane: .messages, claim: .silent)
            return .shown(.individual)
        case .noRing(.silentByRules):
            try IgnoredRings.record(event.nid, room: row.room, roomId: roomId, reason: .silentByRules, in: &txn)
            return .suppressed(.silentByRules)
        case .noRing(.publicRoom):
            try IgnoredRings.record(event.nid, room: row.room, roomId: roomId, reason: .publicRoom, in: &txn)
            return .suppressed(.notApplicable)
        case .noRing(.notForMe):
            try IgnoredRings.record(event.nid, room: row.room, roomId: roomId, reason: .notForMe, in: &txn)
            return .suppressed(.notApplicable)
        case .noRing(.ownCall), .noRing(.alreadySettled), .stop:
            return .suppressed(.notApplicable)
        }
    }

    /// Ends the room's open rings whose call the store settled in this transaction, whose invite record vanished,
    /// or every open ring when the user left the room (PN 1.9 "Stop").
    mutating func ringChanges(room: RoomNid, roomId: RoomId, membership: OwnMembership, in txn: inout WriteTransaction) throws(StoreFailure) {
        for change in callChanges.values {
            switch change {
            case .updated(let record) where record.call.room == roomId:
                guard let ring = try txn.query(RingAlertSQL.ringByCall, Parameters(room, record.call.call.rawValue)).first, ring.state != .ended else {
                    continue
                }
                if membership != .joined {
                    try stopRing(ring, outcome: .membershipEnded, record: record, roomId: roomId, in: &txn)
                } else if let outcome = RingDecider.stopOutcome(of: record) {
                    try stopRing(ring, outcome: outcome, record: record, roomId: roomId, in: &txn)
                }
            case .removed(let changedRoom, let invite) where changedRoom == roomId:
                guard case .interned(let reference) = try txn.lookup(invite) else {
                    continue
                }
                for ring in try txn.query(RingAlertSQL.openRings, NoBindings()) where ring.room == room && ring.invite == reference.nid {
                    try stopRing(ring, outcome: .callerEnded, record: nil, roomId: roomId, in: &txn)
                }
            case .updated, .removed:
                continue
            }
        }
        if membership != .joined {
            for ring in try txn.query(RingAlertSQL.openRings, NoBindings()) where ring.room == room {
                try stopRing(ring, outcome: .membershipEnded, record: nil, roomId: roomId, in: &txn)
            }
        }
    }

    /// Ends a ring: the ring is withdrawn, and a caller's hangup or the lifetime adds a missed call (exempt from the
    /// catch-up limits); answers and rejections, here or elsewhere, add nothing (V3). Without a call record (the
    /// invite was redacted) nothing is added.
    mutating func stopRing(_ ring: RingRow, outcome: RingOutcome, record: CallRecord?, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try RingAlertStore.write(
            RingRow(room: ring.room, callId: ring.callId, invite: ring.invite, lifetimeMilliseconds: ring.lifetimeMilliseconds, end: ring.end, state: .ended, outcome: outcome),
            roomId: roomId, in: &txn)
        try decisions.withdraw(try builder.identifier(.ring(room: ring.room, invite: ring.invite)), in: &txn)
        guard outcome.leavesMissedCall, let record, case .interned(let callerNid) = try txn.lookup(record.caller.user) else {
            return
        }
        let room = try EventReads.roomLabel(room: ring.room, roomId: roomId, in: txn)
        let caller = try EventReads.senderLabel(room: ring.room, sender: callerNid, senderId: record.caller.user, in: txn)
        draft(
            try builder.call(.missed, room: room, roomNid: ring.room, invite: ring.invite, caller: caller, callerId: record.caller.user, media: record.media),
            lane: .messages, claim: .silent)
    }

    /// The room's join rule as ringing needs it.
    private func joinRule(of room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RingJoinRule {
        let rule = try EventReads.stateContent(room: room, type: "m.room.join_rules", key: "", in: txn).flatMap {
            try? $0.root.member("content").member("join_rule").string()
        }
        return rule == "public" ? .public : .notPublic
    }
}

/// Milliseconds of a duration.
extension StoredAge {
    /// The whole milliseconds of `duration`.
    static func milliseconds(_ duration: Duration) -> Int64 {
        let components = duration.components
        return components.seconds &* 1_000 &+ components.attoseconds / 1_000_000_000_000_000
    }
}
