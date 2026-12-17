package import FabricCore
internal import FabricE2EE
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// State read outside the sync stream: the chunks of a `GET /rooms/{roomId}/state` snapshot (the repair and
/// refresh procedures' `applyState`, DC 6.9, 9.1) and the answer of `GET /state/m.room.encryption/` (the send
/// path's `fetchEncryptionState`, DC 9.4, 12.4).
///
/// Every key is written with `streamWins`: a key the stream wrote after the request was issued keeps the
/// stream's value. The snapshot's last chunk deletes the non-member keys written before its first chunk and
/// not protected, so keys an abandoned earlier snapshot wrote are judged against this one (DC 6.9).
///
/// ```swift
/// let first = try ingest.applySnapshotChunk(events, room: room, issuedAt: issued, position: .first, in: &txn)
/// // ... more chunks, each its own transaction ...
/// let trail = try ingest.finishSnapshot(room: room, firstChunkCommit: firstCommit, issuedAt: issued, in: &txn)
/// ```
extension RoomStateIngest {
    /// Writes one chunk of a complete state snapshot; the first chunk marks the state `stale(repairing)` and
    /// returns the commit later chunks and the finish compare against. A room awaiting a refresh keeps
    /// `stale(laggingStateAfter)` until the finish, so its encryption goes on waiting while the chunks land (DC 6.10).
    package func applySnapshotChunk(
        _ events: [Decoded<TimelineEvent>], room: RoomId, issuedAt: CommitSeq, position: SnapshotChunkPosition, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> SnapshotChunkOutcome {
        let context = try snapshotContext(room: room, issuedAt: issuedAt, events: events, in: &txn)
        if case .first = position, case .known(let meta) = try RoomMetaStore.presence(of: context.nid, in: txn), !meta.stateCoverage.awaitsRefresh {
            try RoomMetaStore.updateStateCoverage(.stale(.repairing, since: context.commit), room: room, nid: context.nid, in: &txn)
        }
        let readings = events.map { StateItem.reading($0, room: room) }
        var changes: [MemberChange] = []
        var kept = 0
        var skipped = StateSections.skips(readings)
        for item in StateSections.items(readings) {
            switch try RoomStateWriter.write(item, as: .snapshot, context: context, in: &txn) {
            case .written(let write): changes.append(contentsOf: write.member.map { [$0] } ?? [])
            case .kept: kept += 1
            case .skipped(let reason): skipped.append(reason)
            }
        }
        return SnapshotChunkOutcome(commit: context.commit, memberChanges: changes, skipped: skipped, keptStreamKeys: kept)
    }

    /// Ends a complete state snapshot: deletes the absent non-member keys, sets state coverage `full` and
    /// member coverage complete, and confirms the room unencrypted (or records an encrypted room's downgrade)
    /// when no `m.room.encryption` remains. A member list the stream marked partial after the snapshot was fetched
    /// stays partial (`MemberCapture.markedPartial`): in a room confirmed unencrypted a `state_after` that lagged its own
    /// timeline for a member marks only the list (DC 6.10), and the snapshot may be the state that delta lagged behind.
    package func finishSnapshot(room: RoomId, firstChunkCommit: CommitSeq, issuedAt: CommitSeq, in txn: inout WriteTransaction)
        throws(StoreFailure) -> EncryptionTrail
    {
        let context = try snapshotContext(room: room, issuedAt: issuedAt, events: [], in: &txn)
        let before = try RoomEncryptionStore.encryption(of: context.nid, in: txn)
        try RoomStateWriter.deleteAbsent(of: .all, firstCommit: firstChunkCommit, context: context, in: &txn)
        if try txn.query(RoomStateSQL.rowByKey, Parameters(context.nid, StateTypes.encryption, "")).isEmpty {
            try RoomEncryptionStore.observe(
                .confirmedAbsent(SnapshotRef(evidence: .fullStateSnapshot, commit: context.commit)), evidence: .fullStateSnapshot, room: room,
                nid: context.nid, in: &txn)
        }
        try RoomMetaStore.updateStateCoverage(.full(asOf: context.commit), room: room, nid: context.nid, in: &txn)
        if case .known(let meta) = try RoomMetaStore.presence(of: context.nid, in: txn), meta.ownMembership == .joined {
            try OwnMembershipWriter.clearInvite(room: room, nid: context.nid, in: &txn)
        }
        if try !MemberCapture.markedPartial(after: issuedAt, room: context.nid, in: txn) {
            try RoomMetaStore.updateMemberCoverage(.complete(asOf: context.commit), commit: context.commit, room: room, nid: context.nid, in: &txn)
        }
        return EncryptionTrail(before: before, after: try RoomEncryptionStore.encryption(of: context.nid, in: txn))
    }

    /// Applies the answer of `GET /rooms/{roomId}/state/m.room.encryption/`: a 404 confirms the room
    /// unencrypted (or marks an encrypted room's downgrade); a returned event is written like any fetched key.
    package func applyEncryptionStateAnswer(
        _ answer: EncryptionStateAnswer, room: RoomId, issuedAt: CommitSeq, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> EncryptionTrail {
        let events: [Decoded<TimelineEvent>] =
            switch answer {
            case .event(let event): [event]
            case .notFound: []
            }
        let context = try snapshotContext(room: room, issuedAt: issuedAt, events: events, in: &txn, evidence: .stateEndpointEvent)
        let before = try RoomEncryptionStore.encryption(of: context.nid, in: txn)
        switch answer {
        case .notFound:
            try RoomEncryptionStore.observe(
                .confirmedAbsent(SnapshotRef(evidence: .stateEndpoint404, commit: context.commit)), evidence: .stateEndpoint404, room: room,
                nid: context.nid, in: &txn)
        case .event(let event):
            if case .item(let item) = StateItem.reading(event, room: room) {
                _ = try RoomStateWriter.write(item, as: .snapshot, context: context, in: &txn)
            }
        }
        return EncryptionTrail(before: before, after: try RoomEncryptionStore.encryption(of: context.nid, in: txn))
    }

    /// The write context of a fetched snapshot of `room`, creating the room's row if needed.
    private func snapshotContext(
        room: RoomId, issuedAt: CommitSeq, events: [Decoded<TimelineEvent>], in txn: inout WriteTransaction,
        evidence: EncryptionEvidence = .fullStateSnapshot
    ) throws(StoreFailure) -> StateWriteContext {
        let nid = try txn.intern(room)
        let commit = try PendingCommit.read(in: txn)
        _ = try RoomMetaStore.ensureRow(try RoomMetaStore.presence(of: nid, in: txn), room: room, nid: nid, commit: commit, in: &txn)
        let items = StateSections.items(events.map { StateItem.reading($0, room: room) })
        let create = items.last { $0.type.rawValue == StateTypes.create && $0.stateKey.rawValue.isEmpty }
        return StateWriteContext(
            room: room, nid: nid, commit: commit, rules: try StateValidationRules.resolve(create: create, room: nid, in: txn),
            protection: .streamWins(issuedAt: issuedAt), arrival: .snapshot, evidence: evidence)
    }
}

/// Which chunk of a fetched snapshot is being applied.
package enum SnapshotChunkPosition: Sendable, Hashable {
    /// The first chunk: it marks the state as being repaired.
    case first
    /// A later chunk.
    case subsequent
}

/// What one snapshot chunk did.
package struct SnapshotChunkOutcome: Sendable, Equatable {
    /// The chunk's commit; the first chunk's is the finish's `firstChunkCommit`.
    package let commit: CommitSeq
    /// Members whose indexed membership changed.
    package let memberChanges: [MemberChange]
    /// Events that could not be applied.
    package let skipped: [StateSkipReason]
    /// Keys left alone because the stream wrote them after the request.
    package let keptStreamKeys: Int
}

/// The answer of `GET /rooms/{roomId}/state/m.room.encryption/`.
package enum EncryptionStateAnswer: Sendable, Equatable {
    /// 200 with the event (`format=event`).
    case event(Decoded<TimelineEvent>)
    /// 404 `M_NOT_FOUND`: the room has no encryption state event.
    case notFound
}
