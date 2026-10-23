internal import FabricCore
internal import FabricStore
internal import Synchronization

/// Whether the owners of a bundle's sessions can still become known (EI 1.30, 1.21): a session is stored only with
/// the user who owns its creating device (`SessionAttribution`), and right after a join that device is often not
/// stored yet, because the room's members (the inviter among them) are queried only once the join's state is
/// applied. Importing then would drop those sessions for good, so the import waits while that knowledge is on its
/// way:
///
/// - the room's state is not applied yet (its encryption is unknown), so its members are not followed yet;
/// - the inviter's device list is not followed (the import starts following it) or not queried yet;
/// - some followed user's device list still waits for a query (`neverQueried` or `dirty`).
///
/// A `failing` list counts as known: its server could not answer, and waiting on a dead server would hold the
/// bundle back for nothing (C31). The wait also ends 48 hours after the bundle arrived (twice the join window, so
/// every qualifying join is at least a day old), whatever is still missing, so a bundle never waits forever. What
/// is still unattributed when the wait ends is the sessions of devices no followed user owns and no stored event
/// names, and those are not stored (1.21).
///
/// ```swift
/// switch try BundleAttributionCheck(facts: facts).readiness(of: bundle, now: clock.now(), in: snapshot) { ... }
/// ```
struct BundleAttributionCheck: Sendable {
    /// How long after its arrival a bundle may wait for its sessions' owners: twice the join window.
    static let longestWait = HistoryBundles.window * 2

    /// DC's room facts, for the room's encryption.
    let facts: any RoomFactsSource

    /// Whether `bundle`'s unattributed sessions may still get owners, as `snapshot` sees it at `now`.
    func readiness(of bundle: PendingBundle, now: Knowledge<ServerInstant>, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> BundleAttributionReadiness
    {
        if Self.waitedLongest(bundle, now: now) {
            return .settled
        }
        guard try facts.encryption(of: bundle.roomId, in: snapshot) != .unknown else {
            return .waiting(.roomState)
        }
        return try Self.lists(inviter: bundle.inviter, in: snapshot)
    }

    /// Whether `bundle`'s unattributed sessions may still get owners, as the write transaction `txn` sees it at `now`.
    func readiness(of bundle: PendingBundle, now: Knowledge<ServerInstant>, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> BundleAttributionReadiness
    {
        if Self.waitedLongest(bundle, now: now) {
            return .settled
        }
        guard try facts.encryption(of: bundle.roomId, in: txn) != .unknown else {
            return .waiting(.roomState)
        }
        return try Self.lists(inviter: bundle.inviter, in: txn)
    }

    /// Whether `bundle` arrived more than `longestWait` before `now`; an unknown clock never ends the wait.
    private static func waitedLongest(_ bundle: PendingBundle, now: Knowledge<ServerInstant>) -> Bool {
        guard case .known(let instant) = now else {
            return false
        }
        return bundle.receivedAt.advanced(by: longestWait) < instant
    }

    /// The device-list part: the inviter's list followed and queried, and no followed list waiting for a query.
    private static func lists<Source: CryptoStateSource & ~Copyable>(inviter: UserNid, in source: borrowing Source) throws(StoreFailure)
        -> BundleAttributionReadiness
    {
        switch try TrackedUserStore.user(inviter, in: source) {
        case .confirmedAbsent:
            return .waiting(.inviterNotFollowed)
        case .found(let record):
            guard case .tracked = record.tracking else {
                return .waiting(.inviterNotFollowed)
            }
            switch record.listState {
            case .neverQueried, .dirty: return .waiting(.deviceLists)
            case .fresh, .failing: break
            }
        }
        switch try TrackedUserStore.queryDemand(in: source) {
        case .pending: return .waiting(.deviceLists)
        case .none: return .settled
        }
    }
}

/// Whether a bundle's unattributed sessions may still get owners (EI 1.30).
enum BundleAttributionReadiness: Sendable, Equatable {
    /// Everything that could name them is known: what is still unattributed stays so.
    case settled
    /// Something that could name them is on its way.
    case waiting(BundleAttributionWait)
}

/// What a bundle's import waits for (EI 1.30).
enum BundleAttributionWait: Sendable, Equatable {
    /// The room's state, and with it the members to follow.
    case roomState
    /// The inviter's device list is not followed: the import starts following it.
    case inviterNotFollowed
    /// Device lists waiting for a query.
    case deviceLists
}

/// The decoded sessions of bundles whose import waits for their owners (EI 1.30), kept in memory between chunks so
/// the bundle is downloaded once per process. Nothing here is durable: the bundle stays `importing` while it waits,
/// so a process that dies drops them and the next owner downloads the bundle again.
///
/// A commit keeps or drops a bundle's sessions before its transaction commits. Either way a rollback loses nothing:
/// kept sessions are all of the bundle's, merged again idempotently by the next attempt, and a dropped bundle whose
/// `imported` state rolled back is still `importing`, so it is downloaded again.
///
/// ```swift
/// held.keep(copies)                                   // the commit that waits
/// if let copies = held.copies(for: bundle) { ... }    // the next chunk, once the wait is over
/// ```
final class BundleHeldCopies: Sendable {
    /// The held sessions per room and inviter.
    private let held = Mutex<[HeldBundleKey: BundleCopies]>([:])

    /// Nothing held.
    init() {}

    /// Keeps every decoded session of `copies`' bundle, replacing what was held for its room and inviter.
    func keep(_ copies: BundleCopies) {
        held.withLock { $0[HeldBundleKey(copies.bundle)] = copies }
    }

    /// The sessions held for `bundle`, when they are this bundle's (a newer bundle from the same inviter replaced it
    /// otherwise).
    func copies(for bundle: PendingBundle) -> BundleCopies? {
        held.withLock { held in
            guard let copies = held[HeldBundleKey(bundle)], copies.bundle.file == bundle.file else {
                return nil
            }
            return copies
        }
    }

    /// Drops what is held for `bundle`'s room and inviter.
    func drop(_ bundle: PendingBundle) {
        held.withLock { $0[HeldBundleKey(bundle)] = nil }
    }
}

/// The key of a held bundle: its room and inviter, as `pending_bundle`'s.
private struct HeldBundleKey: Hashable, Sendable {
    /// The room.
    let room: RoomNid
    /// The inviter.
    let inviter: UserNid

    /// The key of `bundle`.
    init(_ bundle: PendingBundle) {
        room = bundle.room
        inviter = bundle.inviter
    }
}
