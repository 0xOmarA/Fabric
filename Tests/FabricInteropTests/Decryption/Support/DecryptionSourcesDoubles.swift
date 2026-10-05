import FabricCore
import FabricE2EE
import FabricStore
import Synchronization

/// DC's stored encrypted events as the decryption service reads them back: the events a test registered, by
/// integer, with their container rooms.
final class StoredEvents: EncryptedEventSource {
    /// The registered events.
    private let events = Mutex<[EventNid: StoredEncryptedEvent]>([:])

    /// An empty store.
    init() {}

    /// Registers `stored`.
    func add(_ stored: [StoredEncryptedEvent]) {
        events.withLock { table in stored.forEach { table[$0.event.nid] = $0 } }
    }

    /// Forgets `event`, as DC's eviction or redaction does.
    func remove(_ event: EventNid) {
        _ = events.withLock { $0.removeValue(forKey: event) }
    }

    /// The registered events among `nids`.
    func encryptedEvents(_ nids: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> [StoredEncryptedEvent] {
        events.withLock { table in nids.compactMap { table[$0] } }
    }
}

/// Membership that admits every event: the account was joined and could read the room's history.
struct VisibleMembership: EventMembershipSource {
    /// Visible.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<MembershipAtEvent>
    {
        .known(.visible)
    }
}

/// Notification relevance read from a set of notify candidates a test chose.
final class CandidateRelevance: NotificationRelevance {
    /// The candidate events.
    private let candidates = Mutex<Set<EventId>>([])

    /// No candidates yet.
    init() {}

    /// Makes `events` notify candidates.
    func mark(_ events: [EventId]) {
        candidates.withLock { $0.formUnion(events) }
    }

    /// `candidate` for a marked event, `muted` otherwise.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Knowledge<EventRelevance>
    {
        candidates.withLock { $0.contains(event.id) } ? .known(.candidate) : .known(.muted)
    }
}
