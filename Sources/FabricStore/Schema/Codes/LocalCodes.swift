// Persisted codes of DC 3.4's receipt, account data, outgoing, cache, bootstrap and health tables. Codes are
// append-only. Columns whose domain value carries data (an account-data room, a relation target, a thread
// root) persist only the kind here, and the repository layer combines it with the column that holds the data.

/// `receipt.receipt_type`: the receipt's type (DC 11.1).
package enum ReceiptType: Int64, PersistedCode, CaseIterable {
    /// `m.read`.
    case read = 1
    /// `m.read.private`.
    case readPrivate = 2
    /// Another type; the text stays in `raw_type`.
    case unknown = 3
}

/// `receipt.thread` and `receipt_outbox.thread`: which timeline a receipt applies to (DC 11.1).
package enum ReceiptThread: Int64, PersistedCode, CaseIterable {
    /// An unthreaded receipt (`thread_root_nid` is the `-1` placeholder).
    case unthreaded = 1
    /// The main timeline (`thread_id = main`).
    case main = 2
    /// One thread (`thread_root_nid` names its root).
    case thread = 3
}

/// `account_data.scope`: whether a row is global or belongs to a room (`room_nid` is `-1` for global rows).
package enum AccountDataScopeKind: Int64, PersistedCode, CaseIterable {
    /// Global account data.
    case global = 1
    /// Room account data.
    case room = 2
}

/// `direct_entry.validity`: whether an `m.direct` entry is usable; malformed entries are kept (DC 13.3).
package enum DirectEntryValidity: Int64, PersistedCode, CaseIterable {
    /// A valid user ID key with a valid room ID value.
    case valid = 1
    /// The key is not a valid user ID.
    case invalidUserKey = 2
    /// The array element is not a valid room ID.
    case invalidRoomValue = 3
}

/// `outgoing.kind`: what an outgoing item sends (DC 12.1).
package enum OutgoingKind: Int64, PersistedCode, CaseIterable {
    /// A message.
    case message = 1
    /// A media message.
    case media = 2
    /// A reaction.
    case reaction = 3
    /// An edit.
    case edit = 4
    /// A redaction.
    case redaction = 5
    /// A sticker.
    case sticker = 6
    /// A poll.
    case poll = 7
    /// A state change.
    case stateChange = 8
    /// A call signalling event.
    case callSignal = 9
    /// A location.
    case location = 10
    /// An in-room verification event of a flow with another user (EI 1.24): sent on the room's verification lane
    /// and never shown as an echo row or a preview, since the flow itself is what the user sees.
    case verification = 11
    /// A response to a poll (`org.matrix.msc3381.poll.response`, sync version 13): shown as the poll's own vote while
    /// queued, never as an echo row or a preview.
    case pollResponse = 12
    /// The end of a poll (`org.matrix.msc3381.poll.end`, sync version 13): never an echo row or a preview.
    case pollEnd = 13
}

/// `outgoing.target_kind`: what an outgoing item relates to (DC 12.2).
package enum RelationTargetKind: Int64, PersistedCode, CaseIterable {
    /// No target.
    case none = 1
    /// A stored event (`target_event_nid`).
    case event = 2
    /// Another outgoing item not sent yet (`target_txn`).
    case pendingTxn = 3
}

/// `receipt_outbox.kind`: which own marker a row desires (DC 11.5).
package enum OwnMarkerKind: Int64, PersistedCode, CaseIterable {
    /// A public read receipt.
    case read = 1
    /// A private read receipt.
    case readPrivate = 2
    /// The `m.fully_read` marker.
    case fullyRead = 3
}

/// `typing_outbox.desired`: the typing state the user's composer last announced in a room (DC 12.1 `sync.typing`).
package enum OwnTyping: Int64, PersistedCode, CaseIterable {
    /// The user is typing.
    case typing = 1
    /// The user stopped (sent or cleared the message).
    case stopped = 2
}

/// `presence_outbox.desired`: the presence the user chose for the account (DC 12.1 `sync.presence`, `presence.md`).
package enum OwnPresence: Int64, PersistedCode, CaseIterable {
    /// Online.
    case online = 1
    /// Away (`unavailable`).
    case unavailable = 2
    /// Shown offline, also while syncing.
    case offline = 3
}

/// `event_fetch.outcome`: the cached result of a fetch by ID, negative ones included (DC 8.8).
package enum FetchOutcome: Int64, PersistedCode, CaseIterable {
    /// The event is stored.
    case stored = 1
    /// The server answered not found.
    case notFound = 2
    /// The server refused access.
    case forbidden = 3
    /// Fetches keep failing and are retried later.
    case failing = 4
}

/// `sender_lookup.outcome`: the state of resolving an unknown sender's member event (DC 9.3).
package enum SenderLookupOutcome: Int64, PersistedCode, CaseIterable {
    /// Queued.
    case pending = 1
    /// Resolved and stored.
    case resolved = 2
    /// The server says the user is not a member.
    case notMember = 3
    /// Lookups keep failing and are retried later.
    case failing = 4
    /// A local user mentioned by a synced message, still awaiting room membership.
    case mentionedPending = 5
    /// Room membership was absent. The local user's display name can now be read.
    case mentionedNonMember = 6
}

/// `bootstrap_plan.state`: one room's bootstrap chunk (DC 6.5).
package enum BootstrapChunkState: Int64, PersistedCode, CaseIterable {
    /// Not fetched yet.
    case pending = 1
    /// Being fetched.
    case inFlight = 2
    /// Applied.
    case done = 3
}

/// `room_health.state`: a room that is not healthy; healthy rooms have no row (DC 6.9).
package enum RoomHealthState: Int64, PersistedCode, CaseIterable {
    /// An anomaly was detected and the room is degraded.
    case degraded = 2
    /// A repair is running.
    case repairing = 3
}

/// `compaction_state.checkpoint`: how the compaction job's last `wal_checkpoint(TRUNCATE)` ended (DC 16).
package enum CheckpointStanding: Int64, PersistedCode, CaseIterable, Sendable {
    /// No checkpoint is owed: the last one truncated the log, or none has run yet.
    case current = 1
    /// A reader in some process held the log; the next run retries (`checkpointDeferred`).
    case deferred = 2
}

/// `compaction_state.encrypted_history`: the per-account setting "Keep all encrypted history on this Mac" (DC 16).
package enum EncryptedHistoryRetention: Int64, PersistedCode, CaseIterable, Sendable {
    /// Events of encrypted rooms are evictable under the same rule as unencrypted ones (attack R1-P13).
    case evictable = 1
    /// Eviction never touches encrypted rooms.
    case keptAll = 2
}
