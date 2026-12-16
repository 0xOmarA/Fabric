package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// Applies a room's state section inside its room savepoint (DC 6.4 step 5 (a) and (b), 6.6, 9.1): the own
/// membership transition, then the state, then the coverage the delta proves, the room list's hold of a room the
/// user was removed or banned from (`HeldRooms`, DC 10.5), and the refusal of a request to join (`KnockRefusals`).
///
/// The rules it enforces are the ones the state model rests on:
/// - only snapshots replace: with `state_after` the timeline's state events never touch the state map;
///   legacy `state` is followed by the replay of the timeline's state events, and only then (D3, C85);
/// - deltas never delete: a key missing from a delta says nothing, and only a complete snapshot deletes the
///   non-member keys it did not write (C49);
/// - a state block that carries the room's `m.room.create`, or a legacy block whose replayed timeline carries it,
///   is complete whatever its scope (D24), so a join's own block needs no refresh;
/// - invalid content takes its key and reads as absent (C47);
/// - encryption is sticky (C62, C86).
///
/// ```swift
/// let ingest = RoomStateIngest(account: account)
/// let outcome = try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
///     try ingest.apply(delta, from: .stream(kind), in: &txn)
/// }
/// ```
package struct RoomStateIngest: Sendable {
    /// The account's own user, whose member events drive the own-membership machine.
    package let account: UserId

    /// An ingest for `account`.
    package init(account: UserId) {
        self.account = account
    }

    /// Applies one room's delta: a whole room, or the final part of a room applied in state parts. `readBack` is the own
    /// membership the sync engine read back before this transaction for a stream delta whose section contradicts the
    /// stored one without an own member event (`needsOwnMembershipRead`, DC 9.1): it decides as definitive, so the
    /// transition commits with the delta's timeline.
    package func apply(_ delta: RoomDelta, from delivery: StateDelivery, readBack: OwnMembership? = nil, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomStateOutcome
    {
        let nid = try txn.intern(delta.room)
        let commit = try PendingCommit.read(in: txn)
        let presence = try RoomMetaStore.presence(of: nid, in: txn)
        let encryptionBefore = try RoomEncryptionStore.encryption(of: nid, in: txn)
        let sections = StateSections(delta, room: delta.room)
        let decision = membershipDecision(delta, sections: sections, presence: presence, delivery: delivery, readBack: readBack)
        let meta = try RoomMetaStore.ensureRow(presence, room: delta.room, nid: nid, commit: commit, in: &txn)
        let scope = sections.effectiveScope
        let context = StateWriteContext(
            room: delta.room, nid: nid, commit: commit,
            rules: try StateValidationRules.resolve(create: sections.create, room: nid, in: txn),
            protection: delivery.protection, arrival: delivery.arrival, evidence: delivery.evidence(for: scope))
        var writes = WriteTally()
        try writes.apply(sections.block, as: scope.source, context: context, in: &txn)
        try writes.apply(sections.replay, as: .legacyReplay, context: context, in: &txn)
        try observeTimelineEncryption(sections.timelineEncryption, context: context, in: &txn)
        if sections.create != nil, !sections.writesPowerLevels {
            try RoomStateWriter.revalidate(StateTypes.powerLevels, rules: context.rules, context: context, in: &txn)
        }
        if case .complete(let selection) = scope {
            let firstCommit: CommitSeq =
                switch meta.stateCoverage {
                case .stale(.applyingParts, let since): since
                case .stale, .full, .summaryTypes: commit
                }
            try finishSnapshot(selection, firstCommit: firstCommit, context: context, in: &txn)
        }
        var refresh = try writeMembership(decision, delta: delta, meta: meta, scope: scope, delivery: delivery, context: context, in: &txn)
        if case .transition(let transition) = decision {
            let event = sections.ownMembershipEvent(of: account).flatMap { $0.membership == transition.to ? $0 : nil }
            try HeldRooms.follow(transition, event: event, account: account, room: delta.room, nid: nid, in: &txn)
            try KnockRefusals.follow(transition, event: event, account: account, room: delta.room, nid: nid, in: &txn)
        }
        var memberList = MemberListEvidence.consistent
        var departures: [MemberChange] = []
        if case .stream = delivery {
            let lagging = try laggingState(sections, context: context, in: txn)
            departures = try laggingDepartures(lagging, context: context, in: txn)
            memberList = try checkMemberList(delta.hints.summary, lagging: lagging, context: context, in: &txn)
            if case .needed = try awaitRefresh(lagging: lagging, section: delta.section, context: context, in: &txn) {
                refresh = .needed
            }
            if case .needed = try refreshOtherState(sections, section: delta.section, context: context, in: txn) {
                refresh = .needed
            }
            try RoomMetaStore.touch(nid: nid, commit: commit, in: &txn)
        }
        return RoomStateOutcome(
            membership: decision, memberChanges: writes.memberChanges,
            encryption: EncryptionTrail(before: encryptionBefore, after: try RoomEncryptionStore.encryption(of: nid, in: txn)),
            refresh: refresh, skipped: writes.skipped + sections.skipped, keptStreamKeys: writes.kept, memberList: memberList,
            laggingDepartures: departures)
    }

    /// Applies one state part of an oversized room, before the room's final part (DC 6.4 step 5a).
    ///
    /// The first part of a complete snapshot marks the state `stale(applyingParts)`, whose commit the final
    /// part uses to delete the keys no part wrote; the first part of any room marks the member list partial,
    /// so no encrypted send uses a half-applied member list. A delta's parts leave state coverage alone: they
    /// delete nothing, and the non-member state arrives whole in the first part. The own membership is decided
    /// only by the final part, which carries the own member event.
    ///
    /// The caller passes every part of a room, and its final part, the scope of the room's whole block: the
    /// create event of a large join travels in the first part, so only the normaliser, which reads the whole
    /// block, can apply D24 and pass `.complete` for a join whose block carries it.
    package func apply(_ part: RoomStatePart, scope: SnapshotScope, from delivery: StateDelivery, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StatePartOutcome
    {
        let nid = try txn.intern(part.room)
        let commit = try PendingCommit.read(in: txn)
        let presence = try RoomMetaStore.presence(of: nid, in: txn)
        _ = try RoomMetaStore.ensureRow(presence, room: part.room, nid: nid, commit: commit, in: &txn)
        if part.index == 0 {
            if case .complete = scope {
                try RoomMetaStore.updateStateCoverage(.stale(.applyingParts, since: commit), room: part.room, nid: nid, in: &txn)
            }
            try RoomMetaStore.updateMemberCoverage(.partial(.partialData), commit: commit, room: part.room, nid: nid, in: &txn)
        }
        var writes = WriteTally()
        switch part.events {
        case .roomState(let events):
            let readings = events.map { StateItem.reading($0, room: part.room) }
            let items = StateSections.items(readings)
            let create = items.last { $0.type.rawValue == StateTypes.create && $0.stateKey.rawValue.isEmpty }
            let context = StateWriteContext(
                room: part.room, nid: nid, commit: commit, rules: try StateValidationRules.resolve(create: create, room: nid, in: txn),
                protection: delivery.protection, arrival: delivery.arrival, evidence: delivery.evidence(for: scope))
            try writes.apply(items, as: scope.source, context: context, in: &txn)
            writes.skipped += StateSections.skips(readings)
        case .stripped(let events):
            writes.skipped += events.map { _ in StateSkipReason.strippedStateInParts }
        }
        return StatePartOutcome(
            memberChanges: writes.memberChanges, encryption: try RoomEncryptionStore.encryption(of: nid, in: txn), skipped: writes.skipped)
    }

    /// Applies a definitive own membership: an intent's recorded outcome (Law 16) or the own member event read
    /// back after a mismatch (DC 9.1). A join resets coverage and seals the live end exactly as a synced join. It
    /// names no sender, so it never starts a hold of the room list; an active membership ends one (`HeldRooms`).
    package func applyOwnMembership(_ membership: OwnMembership, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure)
        -> OwnMembershipDecision
    {
        let nid = try txn.intern(room)
        let commit = try PendingCommit.read(in: txn)
        let presence = try RoomMetaStore.presence(of: nid, in: txn)
        let decision = OwnMembershipMachine.decide(prior: presence.prior, definitive: membership)
        let meta = try RoomMetaStore.ensureRow(presence, room: room, nid: nid, commit: commit, in: &txn)
        if case .transition(let transition) = decision {
            try OwnMembershipWriter.write(transition, meta: meta, room: room, nid: nid, awaitingJoinState: true, in: &txn)
            if transition.entersJoined {
                try OwnMembershipWriter.resetCoverageForJoin(room: room, nid: nid, commit: commit, in: &txn)
            }
            try HeldRooms.follow(transition, event: nil, account: account, room: room, nid: nid, in: &txn)
            try KnockRefusals.follow(transition, event: nil, account: account, room: room, nid: nid, in: &txn)
        }
        return decision
    }

    /// The own-membership decision for a delta; snapshots fetched outside the stream never decide. A mismatch the
    /// engine read back before the transaction is decided by that read.
    private func membershipDecision(
        _ delta: RoomDelta, sections: StateSections, presence: RoomPresence, delivery: StateDelivery, readBack: OwnMembership?
    ) -> OwnMembershipDecision {
        switch (delivery, presence) {
        case (.fetchedSnapshot, .known(let meta)):
            return .unchanged(meta.ownMembership)
        case (.fetchedSnapshot, .unseen):
            return .unchanged(.left)
        case (.stream, _):
            let decision = streamDecision(delta, sections: sections, presence: presence)
            guard case .mismatch = decision, let readBack else {
                return decision
            }
            return OwnMembershipMachine.decide(prior: presence.prior, definitive: readBack)
        }
    }

    /// The own-membership machine's decision for a stream delta from its own evidence alone.
    private func streamDecision(_ delta: RoomDelta, sections: StateSections, presence: RoomPresence) -> OwnMembershipDecision {
        let evidence = sections.ownMembership(of: account).map(OwnMembershipEvidence.memberEvent) ?? .sectionOnly(delta.section.group)
        return OwnMembershipMachine.decide(prior: presence.prior, evidence: evidence)
    }

    /// Whether a stream `delta` contradicts the own membership `snapshot` holds without an own member event, so its
    /// own member state is read back before its transaction (DC 9.1 "before changing anything"; BB CR-W13-4). The
    /// read makes the transition commit with the delta's timeline: a join a lazy server delivered without the user's
    /// member event, read back only after the delta was placed, set its notification horizon above the delta's gap,
    /// and the post-join events behind it were never filled or notified (PN-S6c, W13.1's `lazy-everywhere` sweep).
    package func needsOwnMembershipRead<Store: RoomStateQuerying & ~Copyable>(_ delta: RoomDelta, in snapshot: borrowing Store) throws(StoreFailure)
        -> Bool
    {
        switch delta.section.group {
        case .join, .leave: break
        case .invite, .knock: return false
        }
        guard case .interned(let nid) = try snapshot.lookup(delta.room) else {
            return false
        }
        let presence = try RoomMetaStore.presence(of: nid, in: snapshot)
        guard case .known = presence, case .mismatch = OwnMembershipMachine.decide(prior: presence.prior, evidence: .sectionOnly(delta.section.group))
        else {
            return false
        }
        return StateSections(delta, room: delta.room).ownMembership(of: account) == nil
    }

    /// Writes the decision's effects and the coverage the delta proves; returns whether a refresh is needed.
    private func writeMembership(
        _ decision: OwnMembershipDecision, delta: RoomDelta, meta: RoomMeta, scope: SnapshotScope, delivery: StateDelivery,
        context: StateWriteContext, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StateRefreshNeed {
        let final: OwnMembership
        switch decision {
        case .transition(let transition):
            try OwnMembershipWriter.write(transition, meta: meta, room: context.room, nid: context.nid, in: &txn)
            final = transition.to
        case .unchanged(let membership):
            final = membership
        case .mismatch(let mismatch):
            final = mismatch.stored
        }
        switch (delta.section, final) {
        case (.invite(let stripped), .invited):
            try OwnMembershipWriter.replaceInvite(
                stripped, kind: .invite, account: account, room: context.room, nid: context.nid, commit: context.commit, in: &txn)
        case (.knock(let stripped), .knocked):
            try OwnMembershipWriter.replaceInvite(
                stripped, kind: .knock, account: account, room: context.room, nid: context.nid, commit: context.commit, in: &txn)
        case (.invite, _), (.knock, _), (.join, _), (.leave, _):
            break
        }
        let coverage = try writeCoverage(decision, scope: scope, context: context, in: &txn)
        if case .unchanged(.joined) = decision, case .complete = scope, coverage.commit == context.commit {
            try OwnMembershipWriter.clearInvite(room: context.room, nid: context.nid, in: &txn)
        }
        guard case .stream(.incremental) = delivery, final == .joined, case .stale(.epochChanged, _) = coverage, case .join = delta.section
        else {
            return .notNeeded
        }
        return .needed
    }

    /// What a stream delta shows of the member list its state leaves (`MemberListEvidence`). A complete list it shows
    /// stale becomes partial, so an encrypted send reads the members again before it shares a key instead of encrypting
    /// to the stale list, which leaves out a member it misses (DC 6.10). The evidence is read whatever the list's
    /// coverage: the final part of a delta applied in parts finds the list partial, and the engine restores the coverage
    /// from before the parts only when the delta shows nothing stale (DC 6.7).
    ///
    /// A member event `lagging` names marks the list partial again at this commit even when it is partial already, so a
    /// member read planned before it never completes the list (`MemberCapture.admits`): such a read is taken at the
    /// position stored before this delta, where the member who joined is missing. Member counts mark only a complete
    /// list: the server sends a count whenever the room's membership changes, so marking a partial list again for every
    /// count would refuse every read of a busy room's members.
    private func checkMemberList(
        _ summary: RoomSummaryHints, lagging: [StateItem], context: StateWriteContext, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> MemberListEvidence {
        let memberLags = lagging.contains(where: \.isMember)
        let countsExceed = try countsExceedList(summary, context: context, in: txn)
        guard memberLags || countsExceed,
            case .known(let meta) = try RoomMetaStore.presence(of: context.nid, in: txn)
        else {
            return .consistent
        }
        switch meta.memberCoverage {
        case .complete:
            try RoomMetaStore.updateMemberCoverage(.partial(.partialData), commit: context.commit, room: context.room, nid: context.nid, in: &txn)
        case .partial(let reason) where memberLags:
            try RoomMetaStore.updateMemberCoverage(.partial(reason), commit: context.commit, room: context.room, nid: context.nid, in: &txn)
        case .partial:
            break
        }
        return .stale
    }

    /// Leaves a joined room's encryption waiting for a state refresh when its `state_after` lags its own timeline for a
    /// key that decides who gets the room's keys (`lagging`, DC 6.10): the state coverage becomes
    /// `stale(laggingStateAfter)` at this commit, which holds every encrypted send and every key share until a complete
    /// snapshot fetched after this commit lands (`RoomFacts.recipients`, `SendGate`), and the refresh is asked for. A room
    /// confirmed unencrypted shares no key, so it is not read again whole for each member disagreement (a large public
    /// room is where state resolution disagrees most): its member list is marked partial (`checkMemberList`), so the
    /// first send after the room turns encrypted reads the members, and a snapshot fetched before this commit no longer
    /// completes the list (`MemberCapture.markedPartial`). A lagging history visibility is refreshed there too: nothing
    /// else would correct it before the room turns encrypted and the visibility decides its first sessions, and a room
    /// changes it rarely.
    ///
    /// The block stays the room's state: the spec lets a client update its state only from `state_after` when it is
    /// present, never from the timeline, and a timeline event the block lacks may also be one state resolution kept out
    /// of the room's state, which a client cannot tell from a server whose block lagged. Taking the timeline's member
    /// would share keys with a user the room's state excludes; keeping the block without a refresh encrypts to the old
    /// view, and a member who joined never gets the key. `GET /state` answers from the room's state at the time it is
    /// asked, after this delta was served.
    private func awaitRefresh(lagging: [StateItem], section: MembershipSection, context: StateWriteContext, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StateRefreshNeed
    {
        guard !lagging.isEmpty, case .join = section, case .known(let meta) = try RoomMetaStore.presence(of: context.nid, in: txn),
            case .joined = meta.ownMembership
        else {
            return .notNeeded
        }
        if case .unencrypted = try RoomEncryptionStore.encryption(of: context.nid, in: txn), lagging.allSatisfy(\.isMember) {
            return .notNeeded
        }
        try RoomMetaStore.updateStateCoverage(.stale(.laggingStateAfter, since: context.commit), room: context.room, nid: context.nid, in: &txn)
        return .needed
    }

    /// Asks for a joined room's state refresh when its `state_after` lacks a later event its own timeline carries for a
    /// key that does not decide who gets the room's keys (`StateSections.otherStateOutsideBlock`, DC 6.10), unless the
    /// stored key holds the event: the block stays the room's state, as for the key-deciding ones (`awaitRefresh`), and
    /// `GET /state` reads the state the server settled on. The state coverage is left as it is, so no send waits.
    private func refreshOtherState(_ sections: StateSections, section: MembershipSection, context: StateWriteContext, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> StateRefreshNeed
    {
        guard case .join = section, case .known(let meta) = try RoomMetaStore.presence(of: context.nid, in: txn), case .joined = meta.ownMembership
        else {
            return .notNeeded
        }
        for item in sections.otherStateOutsideBlock() where try !holds(item, context: context, in: txn) {
            return .needed
        }
        return .notNeeded
    }

    /// Whether the room's joined or invited members fall short of the counts the server sent with the same batch
    /// (`m.joined_member_count`, `m.invited_member_count`): a server that lazy-loads members it was not asked to has
    /// left member events out (DC 6.10 "Lazy loading on incremental syncs", C17). The server sends a count only when it
    /// changed, so a list a later fetch completes is not marked partial again until the server reports another change
    /// (found by W13.1's `lazy-everywhere` sweep).
    private func countsExceedList(_ summary: RoomSummaryHints, context: StateWriteContext, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        let joined = summary.joinedMemberCount.value
        let invited = summary.invitedMemberCount.value
        guard joined != nil || invited != nil else {
            return false
        }
        let held = try txn.query(RoomStateSQL.memberCounts, Parameters(context.nid)).first ?? MemberCounts(joined: 0, invited: 0)
        let joinedShort = joined.map { held.joined < $0 } ?? false
        let invitedShort = invited.map { held.invited < $0 } ?? false
        return joinedShort || invitedShort
    }

    /// The events of the room's timeline that decide who gets its keys and that its `state_after` lacks
    /// (`StateSections.keyDecidingStateOutsideBlock`), unless the stored key holds them: the block is the room's state, so
    /// the member who joined is not in the list, the one who left still is, or the history visibility is the old one,
    /// and nothing in later batches has to repeat the event. A key that already holds the event, written by an earlier
    /// part of an oversized room, lacks nothing.
    private func laggingState(_ sections: StateSections, context: StateWriteContext, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> [StateItem]
    {
        var lagging: [StateItem] = []
        for item in sections.keyDecidingStateOutsideBlock(except: account) where try !holds(item, context: context, in: txn) {
            lagging.append(item)
        }
        return lagging
    }

    /// The members `lagging` shows leaving (DC 6.10): a member event whose membership takes its user out of the room's
    /// key recipients (a leave, a kick, a ban, a knock, or content that reads as absent) while the stored key, which
    /// the block decided, still holds the user joined or invited. The member index keeps the block's membership, so
    /// the departure changes no row and EI hears of it only through these (`CryptoIngest.applyMembershipChanges`
    /// retires the room's outbound session, S5): a send prepared before this delta would otherwise encrypt after it
    /// with a session the member who left holds, and they could read a message sent after they left. The retirement is
    /// a mark nothing but the session's replacement clears, so a member read answered at an older position, which
    /// still lists the member, cannot hand the session back; the replacement waits for the room's refresh in a room
    /// that may be encrypted (`awaitRefresh`).
    private func laggingDepartures(_ lagging: [StateItem], context: StateWriteContext, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> [MemberChange]
    {
        var departures: [MemberChange] = []
        for item in lagging {
            guard case .member(let user, let content) = MemberReading(item), case .interned(let userNid) = try txn.lookup(user),
                let row = try txn.query(RoomStateSQL.memberByUser, Parameters(context.nid, userNid)).first
            else {
                continue
            }
            let before = MemberIndexState.present(row.membership)
            let after = content.map { MemberIndexState.present(Membership($0.membership)) } ?? .absent
            if before.isJoinedOrInvited, !after.isJoinedOrInvited {
                departures.append(MemberChange(user: user, before: before, after: after))
            }
        }
        return departures
    }

    /// Whether `item`'s key holds `item` in the store.
    private func holds(_ item: StateItem, context: StateWriteContext, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let reference) = try txn.lookup(item.eventId),
            let row = try txn.query(RoomStateSQL.rowByKey, Parameters(context.nid, item.type.rawValue, item.stateKey.rawValue)).first
        else {
            return false
        }
        return row.event == reference.nid
    }

    /// Writes the coverage a complete snapshot proves, or the reset of a join without one; returns the
    /// resulting state coverage. A snapshot fetched before the stream left the room awaiting a refresh proves nothing
    /// about the keys that delta showed lagging (DC 6.10), so it leaves both coverages as they are, and one fetched before
    /// the stream marked the member list partial leaves the list partial (`MemberCapture.markedPartial`).
    private func writeCoverage(_ decision: OwnMembershipDecision, scope: SnapshotScope, context: StateWriteContext, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomStateCoverage
    {
        switch scope {
        case .complete(let selection):
            if case .streamWins(let issuedAt) = context.protection, case .known(let meta) = try RoomMetaStore.presence(of: context.nid, in: txn),
                meta.stateCoverage.awaitsRefresh(after: issuedAt)
            {
                return meta.stateCoverage
            }
            let state: RoomStateCoverage =
                switch selection.types {
                case .all: .full(asOf: context.commit)
                case .listed: .summaryTypes(asOf: context.commit)
                }
            let members: Completeness =
                switch selection.members {
                case .complete: .complete(asOf: context.commit)
                case .lazy: .partial(.partialData)
                }
            try RoomMetaStore.updateStateCoverage(state, room: context.room, nid: context.nid, in: &txn)
            if case .streamWins(let issuedAt) = context.protection, case .complete = members,
                try MemberCapture.markedPartial(after: issuedAt, room: context.nid, in: txn)
            {
                return state
            }
            try RoomMetaStore.updateMemberCoverage(members, commit: context.commit, room: context.room, nid: context.nid, in: &txn)
            return state
        case .delta:
            if case .transition(let transition) = decision, transition.entersJoined {
                try OwnMembershipWriter.resetCoverageForJoin(room: context.room, nid: context.nid, commit: context.commit, in: &txn)
                return .stale(.epochChanged, since: context.commit)
            }
            guard case .known(let meta) = try RoomMetaStore.presence(of: context.nid, in: txn) else {
                return .stale(.epochChanged, since: context.commit)
            }
            return meta.stateCoverage
        }
    }

    /// The final steps of a complete snapshot: delete the non-member keys it did not write, then confirm the
    /// room unencrypted (or record an encrypted room's downgrade) when the snapshot covers `m.room.encryption`
    /// and no row for it remains.
    private func finishSnapshot(_ selection: StateTypeSelection, firstCommit: CommitSeq, context: StateWriteContext, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try RoomStateWriter.deleteAbsent(of: selection.types, firstCommit: firstCommit, context: context, in: &txn)
        let covers =
            switch selection.types {
            case .all: true
            case .listed(let types): types.contains { $0.rawValue == StateTypes.encryption }
            }
        guard covers, try txn.query(RoomStateSQL.rowByKey, Parameters(context.nid, StateTypes.encryption, "")).isEmpty else {
            return
        }
        try RoomEncryptionStore.observe(
            .confirmedAbsent(SnapshotRef(evidence: context.evidence, commit: context.commit)), evidence: context.evidence,
            room: context.room, nid: context.nid, in: &txn)
    }

    /// Feeds valid `m.room.encryption` events of a `state_after` room's timeline to the encryption state:
    /// they do not touch the state map, but a valid event from any source makes the room encrypted (DC 9.4).
    private func observeTimelineEncryption(_ items: [StateItem], context: StateWriteContext, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for item in items {
            guard case .decoded(let view) = item.content, case .valid = context.rules.rules.validateStateContent(type: item.type, content: view),
                let content = try? RoomEncryptionContent(json: view)
            else {
                continue
            }
            let reference = try txn.intern(item.eventId, receivedIn: context.nid)
            guard reference.container == context.nid else {
                continue
            }
            try RoomStateWriter.record(item, event: reference.nid, context: context, in: &txn)
            try RoomEncryptionStore.observe(
                .validEvent(EncryptionSettings(content: content, event: reference.nid)), evidence: .streamStateEvent, room: context.room,
                nid: context.nid, in: &txn)
        }
    }
}

/// Key writes of one application, tallied.
private struct WriteTally {
    /// Member index changes in order.
    var memberChanges: [MemberChange] = []
    /// Skipped events.
    var skipped: [StateSkipReason] = []
    /// Keys kept for the stream.
    var kept = 0

    /// Writes `items` in order as `source`.
    mutating func apply(_ items: [StateItem], as source: StateSource, context: StateWriteContext, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for item in items {
            switch try RoomStateWriter.write(item, as: source, context: context, in: &txn) {
            case .written(let write):
                memberChanges.append(contentsOf: write.member.map { [$0] } ?? [])
            case .kept:
                kept += 1
            case .skipped(let reason):
                skipped.append(reason)
            }
        }
    }
}

/// The source a scope writes keys with.
extension SnapshotScope {
    /// The `room_state.source` of keys a block of this scope writes.
    var source: StateSource {
        switch self {
        case .complete: .snapshot
        case .delta: .streamDelta
        }
    }
}

/// The stored membership as the machine sees it.
extension RoomPresence {
    /// The machine's view of the stored value.
    var prior: PriorMembership {
        switch self {
        case .unseen: .unseen
        case .known(let meta): .stored(meta.ownMembership)
        }
    }
}

/// The membership group a section belongs to.
extension MembershipSection {
    /// The membership group of the section.
    var group: MembershipGroup {
        switch self {
        case .join: .join
        case .invite: .invite
        case .knock: .knock
        case .leave: .leave
        }
    }
}
