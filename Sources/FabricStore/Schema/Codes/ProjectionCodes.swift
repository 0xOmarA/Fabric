// Persisted codes of DC 3.5's projection outputs and DC 3.6's search tables. Codes are append-only.

/// `event_relation.rel_type`: the relation's type (DC 8.1).
package enum RelationType: Int64, PersistedCode, CaseIterable {
    /// `m.replace`.
    case replace = 1
    /// `m.annotation`.
    case annotation = 2
    /// `m.thread`.
    case thread = 3
    /// `m.reference`.
    case reference = 4
    /// Another type; the text stays in `raw_rel_type`.
    case unknown = 5
}

/// `event_relation.validity`: whether a relation counts (DC 8.2).
package enum RelationValidity: Int64, PersistedCode, CaseIterable {
    /// Valid.
    case valid = 1
    /// Invalid; `validity_reason` says why.
    case invalid = 2
    /// The relating event was redacted.
    case redacted = 3
    /// An `m.replace` whose new content is not decrypted yet.
    case pendingDecryption = 4
}

/// `event_thread.thread`: which timeline an event belongs to (DC 8.5).
package enum ThreadAssignmentKind: Int64, PersistedCode, CaseIterable {
    /// The main timeline.
    case main = 1
    /// A thread (`root_nid`).
    case thread = 2
    /// Waiting for the event it relates to (`waits_on`).
    case unresolved = 3
}

/// `thread_summary.participated`: whether the user took part in a thread (DC 8.5).
package enum Participation: Int64, PersistedCode, CaseIterable {
    /// The user has not sent into the thread.
    case no = 1
    /// The user sent the root or a reply.
    case yes = 2
}

/// `room_summary.name_source`: which input produced the display name (DC 10.2).
package enum NameSource: Int64, PersistedCode, CaseIterable {
    /// `m.room.name`.
    case name = 1
    /// The canonical alias.
    case canonicalAlias = 2
    /// The heroes.
    case heroes = 3
    /// "Empty room (was ...)".
    case emptyWas = 4
    /// The inviter of an invite.
    case inviter = 5
    /// The room ID, the last resort.
    case roomId = 6
}

/// `room_summary.kind`: the room's type from `m.room.create` (DC 9.6).
package enum RoomKind: Int64, PersistedCode, CaseIterable {
    /// An ordinary room.
    case room = 1
    /// A space.
    case space = 2
    /// Another type; the text stays in the create event.
    case unknown = 3
}

/// `room_summary.directness`: whether the room is a direct chat (DC 9.5).
package enum Directness: Int64, PersistedCode, CaseIterable {
    /// Not direct.
    case notDirect = 1
    /// Listed in `m.direct`.
    case direct = 2
}

/// `room_summary.encryption`: the encryption state as the room list shows it (DC 9.4).
package enum EncryptionDisplay: Int64, PersistedCode, CaseIterable {
    /// Not known yet.
    case unknown = 1
    /// Confirmed unencrypted.
    case unencrypted = 2
    /// Encrypted.
    case encrypted = 3
    /// Encrypted, with a downgrade observed.
    case encryptedDowngradeWarning = 4
}

/// `room_summary.latest_kind`: what the latest item is (DC 10.3).
package enum LatestKind: Int64, PersistedCode, CaseIterable {
    /// Nothing to show.
    case none = 1
    /// A stored event (`latest_event_nid`).
    case event = 2
    /// An outgoing item (`latest_txn`).
    case outgoing = 3
}

/// `room_summary.preview_state`: what the preview shows (DC 10.3).
package enum PreviewState: Int64, PersistedCode, CaseIterable {
    /// Text (`preview_text`).
    case text = 1
    /// The latest event cannot be decrypted.
    case undecryptable = 2
    /// The latest event was redacted.
    case redacted = 3
    /// Media without text.
    case media = 4
    /// No preview.
    case none = 5
}

/// `room_summary.send_queue`: the room's outgoing state, shown in every space filter (DC 12.3, R12).
package enum SendQueueState: Int64, PersistedCode, CaseIterable {
    /// Nothing outgoing.
    case empty = 1
    /// Items are on their way.
    case pending = 2
    /// An item is blocked or failed.
    case failed = 3
}

/// `room_summary.health`: whether the room is degraded (DC 6.9).
package enum SummaryHealth: Int64, PersistedCode, CaseIterable {
    /// Healthy.
    case healthy = 1
    /// Degraded; `room_health` holds the anomaly.
    case degraded = 2
}

/// `room_unread.thread`: which scope a count row covers (DC 11.3).
package enum UnreadScopeKind: Int64, PersistedCode, CaseIterable {
    /// The room total (`root_nid` is the `-1` placeholder).
    case roomTotal = 1
    /// The main timeline (`root_nid` is the `-1` placeholder).
    case main = 2
    /// One thread (`root_nid` names its root).
    case thread = 3
    /// The threads the user follows, summed (`root_nid` is the `-1` placeholder): what a Threads place outside the
    /// conversation reads; present only while it counts something, as a thread's row (no row reads as nothing unread).
    case followedThreads = 4
}

/// `room_unread.marked_unread`: the `m.marked_unread` flag (DC 11.3).
package enum MarkedUnread: Int64, PersistedCode, CaseIterable {
    /// Not marked.
    case no = 1
    /// Marked unread by the user.
    case yes = 2
}

/// `room_list_entry.section`: the room-list section, the first part of the sort key (DC 10.5).
package enum ListSection: Int64, PersistedCode, CaseIterable {
    /// Invites.
    case invites = 1
    /// Favourites.
    case favourites = 2
    /// Ordinary rooms.
    case rooms = 3
    /// Low priority.
    case lowPriority = 4
    /// Server notices.
    case serverNotices = 5
}

/// `space_edge.origin`: which events establish an edge (DC 9.6).
package enum EdgeOrigin: Int64, PersistedCode, CaseIterable {
    /// `m.space.child` in the parent.
    case child = 1
    /// A canonical `m.space.parent` in the child.
    case parentCanonical = 2
    /// A non-canonical `m.space.parent` claim.
    case parentClaim = 3
    /// Both directions.
    case both = 4
}

/// `search_pending.reason`: why an event is not indexed yet (DC 14.4).
package enum SearchPendingReason: Int64, PersistedCode, CaseIterable {
    /// The batch's inline indexing budget ran out.
    case overBudget = 1
    /// The plaintext is not available yet.
    case awaitingPlaintext = 2
    /// Indexing failed and is retried.
    case retry = 3
}

/// `search_doc.kind`: what a document's event is, for the visibility rules a query applies (DC 14.2, 14.5).
package enum SearchDocumentKind: Int64, PersistedCode, CaseIterable {
    /// Any indexed message, sticker or poll.
    case message = 1
    /// An `m.room.message` whose effective `msgtype` is `m.server_notice`: listed only in a room carrying the
    /// `m.server_notice` tag (`ServerNoticeRule`).
    case serverNotice = 2
}

/// `search_coverage.reaches_start`: how far a room's stored history reaches (DC 14.7).
package enum HistoryReach: Int64, PersistedCode, CaseIterable {
    /// Gaps remain.
    case gapsRemain = 1
    /// The room start is reached.
    case reachesRoomStart = 2
    /// The visibility limit is reached.
    case reachesVisibilityLimit = 3
}
