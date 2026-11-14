package import FabricCore
package import FabricStore

/// What the decryption service reads from other subsystems inside the writer's transaction (EI 1.20, 5.2 D1,
/// P7; backbone 10.2, G2): the stored ciphertext of waiting events, our membership when an event was sent,
/// whether an event would notify, and the key backup's state for a session.
///
/// The protocols are declared here, at the lowest consuming level, and implemented above it: DC implements
/// `EncryptedEventSource` and `EventMembershipSource` (the latter is `RoomFactsSource.membershipAt`), PN
/// implements `NotificationRelevance`, and EI's key backup (W8.3) implements `SessionBackupStatus`. Every
/// answer is computed from the store alone, so a re-applied batch sees the same values.
///
/// ```swift
/// let sources = DecryptionSources(events: dcEvents, membership: roomFacts, relevance: ledger, backup: backup)
/// let service = DecryptionService(sources: sources)
/// ```
package struct DecryptionSources: Sendable {
    /// DC's stored encrypted events, read back when a late key arrives.
    package let events: any EncryptedEventSource
    /// DC's membership at an event, for the undecryptable reason.
    package let membership: any EventMembershipSource
    /// PN's notification relevance, for the re-decryption priority.
    package let relevance: any NotificationRelevance
    /// The key backup's state per session, for the undecryptable reason and key requests.
    package let backup: any SessionBackupStatus

    /// Sources from their parts.
    package init(
        events: any EncryptedEventSource, membership: any EventMembershipSource, relevance: any NotificationRelevance,
        backup: any SessionBackupStatus
    ) {
        self.events = events
        self.membership = membership
        self.relevance = relevance
        self.backup = backup
    }

    /// The sources of a store whose other subsystems are not wired in (EI's own tests, the E2EE core before the
    /// account runtime composes DC and PN): no stored event can be read back, so waiting events stay marked for
    /// the re-decryption job; membership and relevance are unknown, so reasons stay `unknown` and priorities
    /// `background`; and no backup is usable, which is true while no key backup exists.
    package static let detached = DecryptionSources(
        events: DetachedEventSource(), membership: DetachedMembership(), relevance: DetachedRelevance(),
        backup: NoKeyBackup())
}

/// DC's stored encrypted events, read back by their integers (EI 1.20): the waiting lookup of a late key and
/// the re-decryption job decrypt events that arrived in earlier transactions.
///
/// An event the store no longer holds as an encrypted event (evicted, redacted, never stored) is left out of
/// the answer; its waiting row then stays until DC deletes it.
package protocol EncryptedEventSource: Sendable {
    /// The stored encrypted events among `events`, each with its container room, in any order.
    func encryptedEvents(_ events: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [StoredEncryptedEvent]
}

/// Our membership and the room's history visibility when an event was sent (DC's `RoomFactsSource.membershipAt`,
/// EI 5.2 D1), which tells `sentBeforeJoin` apart from a key that has not arrived yet.
package protocol EventMembershipSource: Sendable {
    /// Whether history visibility let this account see `event` in `room` when it was sent.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Knowledge<MembershipAtEvent>
}

/// Whether an encrypted event would notify once decrypted (PN, backbone 10.2, EI 5.2 P7): notify candidates are
/// re-decrypted first when their key arrives (EI 1.20).
package protocol NotificationRelevance: Sendable {
    /// The relevance of `event` in `room`.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Knowledge<EventRelevance>
}

/// The key backup's state for one session (EI 1.20, 1.22, 1.27): whether a trusted backup may still deliver it.
package protocol SessionBackupStatus: Sendable {
    /// The backup's state for `session` of `room`.
    func status(of session: MegolmSessionId, in room: RoomId, txn: borrowing WriteTransaction)
        throws(StoreFailure) -> BackupForSession
}

/// One stored encrypted event with the room it was received in.
package struct StoredEncryptedEvent: Sendable, Equatable {
    /// The container room (DC 6.4): the only room the payload may name.
    package let room: RoomId
    /// The event.
    package let event: EncryptedEventRef

    /// An event of `room`.
    package init(room: RoomId, event: EncryptedEventRef) {
        self.room = room
        self.event = event
    }
}

/// Whether this account could see an event when it was sent.
package enum MembershipAtEvent: Sendable, Equatable {
    /// We were joined, or history visibility let us read it.
    case visible
    /// We were not joined and history visibility excluded us.
    case notVisible
}

/// Whether an event would notify.
package enum EventRelevance: Sendable, Equatable {
    /// It would notify (a notify candidate of the ledger).
    case candidate
    /// It would not notify.
    case muted
}

/// What the key backup can do for one session.
package enum BackupForSession: Sendable, Equatable {
    /// No trusted, enabled backup exists, or its fetch for this session answered "not found".
    case noUsableBackup
    /// A trusted backup exists and a fetch for this session is pending.
    case fetchPending
    /// The backup's copy of the session was found and refused.
    case copyUnusable(BackupImportFailure)
}

/// Why a backup's copy of a session cannot be used (EI 1.27; W8.3 appends further cases with new codes).
package enum BackupImportFailure: Int64, Sendable, Hashable, CaseIterable {
    /// The `session_data` does not decode as a backed-up session.
    case malformedSessionData = 1
    /// The `session_data` failed to decrypt (MAC or padding), as vodozemac's `PkDecryption` decides.
    case decryptionFailed = 2
    /// The decrypted session is not the session it is filed under.
    case sessionMismatch = 3
    /// The decrypted session names a signing key for its creating device that is not an Ed25519 key.
    case invalidClaimedKey = 4
}

/// No stored event can be read back (no DC event store is attached).
struct DetachedEventSource: EncryptedEventSource {
    /// Nothing.
    func encryptedEvents(_ events: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [StoredEncryptedEvent]
    {
        []
    }
}

/// Membership at an event is not known (no DC room facts are attached).
struct DetachedMembership: EventMembershipSource {
    /// Not loaded.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Knowledge<MembershipAtEvent>
    {
        .unknown(.notYetLoaded)
    }
}

/// Relevance is not known (no notification ledger is attached).
struct DetachedRelevance: NotificationRelevance {
    /// Not loaded.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Knowledge<EventRelevance>
    {
        .unknown(.notYetLoaded)
    }
}

/// No key backup: the account runtime replaces it with W8.3's backup state once that exists.
package struct NoKeyBackup: SessionBackupStatus {
    /// The status source.
    package init() {}

    /// No backup can deliver any session.
    package func status(of session: MegolmSessionId, in room: RoomId, txn: borrowing WriteTransaction)
        throws(StoreFailure) -> BackupForSession
    {
        .noUsableBackup
    }
}
