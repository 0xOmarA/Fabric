internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Writes the effects of an own-membership transition (DC 9.1): the membership and both epochs, the live-end
/// seal on entering or leaving `joined`, the coverage reset on entering `joined`, and the invite's stripped
/// state, which goes once joined room state can supply its presentation.
///
/// The synced path and the definitive path (an intent's recorded outcome, a verified member event) share this
/// writer, so a join applied locally has exactly the epochs and seal a synced join has (Law 16).
enum OwnMembershipWriter {
    /// Writes `transition` for the room whose row holds `meta`.
    static func write(
        _ transition: OwnMembershipTransition, meta: RoomMeta, room: RoomId, nid: RoomNid, awaitingJoinState: Bool = false,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let epochs = try nextEpochs(transition, meta: meta)
        try RoomMetaStore.updateMembership(
            transition.to, membershipEpoch: epochs.membership, roomEpoch: epochs.room, room: room, nid: nid, in: &txn)
        if transition.entersJoined || transition.leavesJoined {
            try RoomMetaStore.seal(room: room, nid: nid, in: &txn)
        }
        // When a join request finishes before sync, the room can still take its name from the invitation.
        if transition.entersJoined, !awaitingJoinState {
            try clearInvite(room: room, nid: nid, in: &txn)
        }
    }

    /// Discards the invitation after joined state has replaced it.
    static func clearInvite(room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RoomMetaSQL.deleteInvite, Parameters(nid), effect: .changes([.membership: [.room(room)]]))
    }

    /// Resets coverage for a room that entered `joined` without a complete snapshot: its state is stale since
    /// the new epoch and its member list is not loaded (DC 6.7).
    static func resetCoverageForJoin(room: RoomId, nid: RoomNid, commit: CommitSeq, in txn: inout WriteTransaction) throws(StoreFailure) {
        try RoomMetaStore.updateStateCoverage(.stale(.epochChanged, since: commit), room: room, nid: nid, in: &txn)
        try RoomMetaStore.updateMemberCoverage(.partial(.notYetLoaded), commit: commit, room: room, nid: nid, in: &txn)
    }

    /// Replaces the room's stripped state with the invite's or knock's, and forgets a local dismissal of a
    /// different invite (DC 9.2).
    static func replaceInvite(
        _ stripped: StrippedRoomState, kind: StrippedKind, account: UserId, room: RoomId, nid: RoomNid, commit: CommitSeq,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let raws = stripped.events.map(\.raw)
        let own = stripped.events.last { decoded in
            guard case .valid(let event, _) = decoded else {
                return false
            }
            return event.type.rawValue == StateTypes.member && event.stateKey.rawValue.utf8.elementsEqual(account.rawValue.utf8)
        }
        let array = Array("[".utf8) + Array(raws.map(\.bytes).joined(separator: Array(",".utf8))) + Array("]".utf8)
        let digest = SHA256Digest.hash(own?.raw.bytes ?? array)
        let inviter: UserNid? =
            switch own {
            case .valid(let event, _): try txn.intern(event.sender)
            case .unrecognized, .malformed, .none: nil
            }
        let effect = StatementEffect.changes([.membership: [.room(room)]])
        try txn.execute(RoomMetaSQL.upsertInvite, Parameters(nid, kind, array, inviter, digest, commit), effect: effect)
        try txn.execute(RoomMetaSQL.deleteStaleDismissal, Parameters(nid, digest), effect: effect)
        if Self.showsEncryption(stripped) {
            try ExpectedEncryption.expect(room, nid: nid, source: .invitedEncrypted, invitees: [], in: &txn)
        }
    }

    /// Whether the stripped state carries a valid `m.room.encryption` with state key `""`: the room was seen encrypted,
    /// so no later source confirms it unencrypted (`ExpectedEncryption`). Stripped state is the inviting server's word,
    /// and believing it can only make a send wait, never let one out in clear.
    private static func showsEncryption(_ stripped: StrippedRoomState) -> Bool {
        stripped.events.contains { decoded in
            guard case .valid(let event, _) = decoded, event.type.rawValue == StateTypes.encryption, event.stateKey.rawValue.isEmpty else {
                return false
            }
            return (try? RoomEncryptionContent(json: event.content.view)) != nil
        }
    }

    /// The epochs after `transition`: both move on a transition into an active membership.
    private static func nextEpochs(_ transition: OwnMembershipTransition, meta: RoomMeta) throws(StoreFailure) -> EpochPair {
        guard transition.startsMembershipEpoch else {
            return EpochPair(membership: meta.membershipEpoch, room: meta.roomEpoch)
        }
        do {
            return EpochPair(membership: try meta.membershipEpoch.next(), room: try meta.roomEpoch.next())
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "room epoch exhausted"))
        }
    }
}

/// A membership epoch with its room epoch.
private struct EpochPair {
    /// The membership epoch.
    let membership: MembershipEpoch
    /// The room epoch.
    let room: RoomEpoch
}
