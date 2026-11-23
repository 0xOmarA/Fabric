// Persisted codes of DC 3.2's position, room, state and membership tables.
//
// Each enum is the one decoder of its column: `RowCursor.code(_:_:)` turns an unknown code into
// `corruptRow(.unknownCode)`, never into a default (DC 2.2). Codes are append-only; a removed case keeps its
// number retired.

/// `sync_position.stream_phase`: whether the account has a stream position yet (DC 6.5).
package enum StreamPhase: Int64, PersistedCode, CaseIterable {
    /// The skeleton sync has not finished; no token is stored.
    case awaitingSkeleton = 1
    /// A token from the server is stored and every request carries it as `since`.
    case streaming = 2
}

/// `room_meta.own_membership`: the user's own membership in the room (DC 9.1).
package enum OwnMembership: Int64, PersistedCode, CaseIterable {
    /// Joined.
    case joined = 1
    /// Invited and not yet answered.
    case invited = 2
    /// Knocked and waiting.
    case knocked = 3
    /// Left, kicked or rejected.
    case left = 4
    /// Banned.
    case banned = 5
    /// Never joined: a public room of the server's directory whose history anyone may read, stored so search covers it
    /// (owner 2026-11-22). It is in no list, sends nothing (no receipt, typing or presence) and notifies nothing; a join
    /// moves it to `joined` like any other room.
    case outsider = 6
}

/// `held_room.kind`: why a room the user no longer belongs to stays in the room list (DC 10.5, owner decision 16,
/// answer 18). The kind decides the row's caption and its actions (Forget or Remove from List).
package enum HeldKind: Int64, PersistedCode, CaseIterable {
    /// Another user removed (kicked) the user, or lifted a ban on a held room.
    case removed = 1
    /// Another user banned the user.
    case banned = 2
}

/// `room_meta.live_state`: whether the room's live end is continuous with the stream (DC 6.8).
package enum LiveState: Int64, PersistedCode, CaseIterable {
    /// The live end is closed by a gap; `live_epoch` is absent.
    case sealed = 1
    /// The live end follows the stream within `live_epoch`.
    case continuous = 2
}

/// `room_meta.state_coverage`: how much of the room's current state the store holds (DC 6.7).
package enum StateCoverage: Int64, PersistedCode, CaseIterable {
    /// Only the summary types of the skeleton filter.
    case summaryTypes = 1
    /// The complete current state.
    case full = 2
    /// Known to be out of date; `state_stale_reason` says why.
    case stale = 3
}

/// `room_meta.state_stale_reason`: why state coverage is `stale` (DC 6.4, 6.7).
package enum StaleReason: Int64, PersistedCode, CaseIterable {
    /// The membership epoch changed.
    case epochChanged = 1
    /// Continuity with the stream was lost.
    case continuityLost = 2
    /// A repair is replacing the state.
    case repairing = 3
    /// An oversized delta is being applied in bounded parts.
    case applyingParts = 4
    /// A stream delta's `state_after` lacked a later event its own timeline carries for a key that decides who gets
    /// the room's keys; a state refresh reads the room's state again (DC 6.10).
    case laggingStateAfter = 5
}

/// `room_meta.member_coverage`: whether the member list is complete (backbone 5.5, DC 9.3).
package enum MemberCoverage: Int64, PersistedCode, CaseIterable {
    /// Partial; `member_partial_reason` says why.
    case partial = 1
    /// Complete as of `member_coverage_commit`.
    case complete = 2
}

/// `room_meta.bootstrap`: the room's place in the bootstrap of a new stream (DC 6.5).
package enum RoomBootstrap: Int64, PersistedCode, CaseIterable {
    /// The room needs no bootstrap chunk.
    case notNeeded = 1
    /// A chunk is still to be fetched.
    case pending = 2
    /// Its chunk was applied.
    case done = 3
}

/// `room_state.validity`: whether a state event's content is usable (backbone 8.2, DC 6.6).
package enum StateContentValidity: Int64, PersistedCode, CaseIterable {
    /// The content decodes for its type.
    case valid = 1
    /// The content is invalid and reads as absent; the event stays in effect so a later delta can replace it.
    case invalidTreatedAbsent = 2
}

/// `room_state.source`: how a state row was written (DC 6.6).
package enum StateSource: Int64, PersistedCode, CaseIterable {
    /// A stream delta.
    case streamDelta = 1
    /// A snapshot that replaces the room's state.
    case snapshot = 2
    /// The legacy `state` block replayed before the timeline.
    case legacyReplay = 3
}

/// `room_member.membership`: a member's membership as its member event says (DC 9.3).
package enum Membership: Int64, PersistedCode, CaseIterable {
    /// `join`.
    case join = 1
    /// `invite`.
    case invite = 2
    /// `knock`.
    case knock = 3
    /// `leave`.
    case leave = 4
    /// `ban`.
    case ban = 5
    /// A value the spec does not define; the raw text stays in the event.
    case unknown = 6
}

/// `room_encryption.state`: the room's sticky encryption state; an absent row is unknown (DC 9.4).
package enum RoomEncryptionState: Int64, PersistedCode, CaseIterable {
    /// Confirmed unencrypted by authoritative evidence.
    case unencrypted = 1
    /// Encrypted; never leaves this state (C62, C86).
    case encrypted = 2
}

/// `room_encryption.confirmed_by`: the evidence that set the encryption state (DC 9.4).
package enum EncryptionEvidence: Int64, PersistedCode, CaseIterable {
    /// The initial sync's state snapshot.
    case initialSyncSnapshot = 1
    /// A full-state snapshot.
    case fullStateSnapshot = 2
    /// `GET /state/m.room.encryption` answered 404.
    case stateEndpoint404 = 3
    /// `GET /state/m.room.encryption` returned the event.
    case stateEndpointEvent = 4
    /// A state event in the stream.
    case streamStateEvent = 5
    /// The room was created by Fabric with encryption in its initial state.
    case createdWithInitialState = 6
}

/// `room_expected_encryption.source`: why the account expects a room encrypted before its `m.room.encryption` is seen
/// (DC 9.4).
package enum ExpectedEncryptionSource: Int64, PersistedCode, CaseIterable {
    /// The account created the room with `m.room.encryption` in `initial_state`.
    case createdWithInitialState = 1
    /// The account was invited with a valid `m.room.encryption` in the invite's stripped state.
    case invitedEncrypted = 2
    /// The account queued a change of the room's `m.room.encryption` (Room Settings' Turn On, or an agent's state change),
    /// recorded in the transaction that queues it, before the server has it or echoes it.
    case turnedOnHere = 3
}

/// `room_encryption.downgrade`: whether an encrypted room's state was later seen without encryption (DC 9.4).
package enum DowngradeObservation: Int64, PersistedCode, CaseIterable {
    /// Nothing unusual seen.
    case none = 1
    /// The encryption state event went missing or became invalid; the room stays encrypted and warns.
    case encryptionStateMissingOrInvalid = 2
}

/// `room_invite.kind`: which stripped state a row holds (DC 9.2).
package enum StrippedKind: Int64, PersistedCode, CaseIterable {
    /// An invite.
    case invite = 1
    /// A knock.
    case knock = 2
}

/// `invite_dismissal.reason`: why an invite was dismissed locally (DC 9.2).
package enum DismissReason: Int64, PersistedCode, CaseIterable {
    /// The user dismissed it.
    case user = 1
    /// The server forgot the room.
    case serverForgotRoom = 2
    /// The inviter's server could not be reached.
    case inviterUnreachable = 3
    /// The inviter is ignored.
    case ignoredInviter = 4
}
