internal import FabricAPI
internal import FabricCore
internal import Synchronization

/// What reads found per account and the streams following it: the announcements behind
/// `CredentialStore.generationChanges(_:)`.
///
/// Each stream buffers every announcement without merging any: announcements are rare (a new token pair, an
/// unlock, an attach), each costs its consumer at most one read, and a consumer sees them in the order they
/// were made.
///
/// Reads run concurrently (the actor suspends inside each one), so a read that started before an unlock can
/// finish after a read that started after it. Each read therefore carries the order in which it started, and a
/// result older than the one recorded never replaces it. When such an older result is `unreadable` while the
/// recorded one is readable, the readable generation is announced again: the caller of the older read may be
/// about to wait, and it subscribed before it read, so the announcement reaches it.
final class GenerationBroadcast: Sendable {
    /// The state behind a lock.
    private let state = Mutex(GenerationTable())

    /// No accounts yet.
    init() {}

    /// A stream of `account`'s announcements from now on; nothing seen earlier is replayed. It is a `TrackedStream`
    /// (backbone 3.7), as `CredentialSource` asks: a follower parked on it is idle to a manual clock.
    func subscribe(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        let pair = TrackedStream<CredentialGeneration>.makeStream(bufferingPolicy: .unbounded)
        let number = state.withLock { table -> Int in
            table.nextFollower &+= 1
            table.followers[account, default: [:]][table.nextFollower] = pair.continuation
            return table.nextFollower
        }
        pair.continuation.onTermination = { [weak self] _ in
            self?.remove(number, of: account)
        }
        return pair.stream
    }

    /// The live streams of `account` (tests and diagnostics).
    func followerCount(of account: AccountKey) -> Int {
        state.withLock { $0.followers[account]?.count ?? 0 }
    }

    /// The position of a read that starts now, before it touches the store.
    func startRead() -> ReadOrder {
        state.withLock { table in
            let started = table.lastRead.map { $0.successor() } ?? .first
            table.lastRead = started
            return started
        }
    }

    /// Records what the read started at `readStarted` found and announces the generation when it is readable and
    /// the last recorded sighting was not the same readable generation.
    func record(_ sighting: CredentialSighting, for account: AccountKey, readStarted: ReadOrder) {
        let announcement = state.withLock { table -> Announcement? in
            let followers = Array(table.followers[account, default: [:]].values)
            let previous = table.last[account]
            if let previous, readStarted < previous.order {
                return Self.reannouncement(after: sighting, recorded: previous.sighting)
                    .map { Announcement(generation: $0, followers: followers) }
            }
            table.last[account] = RecordedSighting(sighting: sighting, order: readStarted)
            guard case .readable(let generation) = sighting, previous?.sighting != sighting else {
                return nil
            }
            return Announcement(generation: generation, followers: followers)
        }
        if let announcement {
            announcement.followers.forEach { $0.yield(announcement.generation) }
        }
    }

    /// The generation to announce again when a read older than the recorded one found the credentials unreadable
    /// while the recorded read found them readable.
    private static func reannouncement(after stale: CredentialSighting, recorded: CredentialSighting) -> CredentialGeneration? {
        switch (stale, recorded) {
        case (.unreadable, .readable(let generation)): generation
        case (.unreadable, .unreadable), (.readable, .readable), (.readable, .unreadable): nil
        }
    }

    /// Forgets one stream.
    private func remove(_ number: Int, of account: AccountKey) {
        state.withLock { table in
            _ = table.followers[account]?.removeValue(forKey: number)
        }
    }
}

/// The table of `GenerationBroadcast`.
private struct GenerationTable {
    /// The latest-started read recorded per account.
    var last: [AccountKey: RecordedSighting] = [:]
    /// The streams per account, by number.
    var followers: [AccountKey: [Int: TrackedStream<CredentialGeneration>.Continuation]] = [:]
    /// The last follower number handed out.
    var nextFollower = 0
    /// The position of the last read started; `nil` until the first read starts.
    var lastRead: ReadOrder?
}

/// What one read of an account's credentials found, as the followers see it.
enum CredentialSighting: Sendable, Equatable {
    /// A token is readable at this generation.
    case readable(CredentialGeneration)
    /// No token can be read: the sealing key is unavailable, the account is detached, no row is written yet or
    /// the store failed.
    case unreadable
}

/// A recorded sighting and the start position of the read that produced it.
private struct RecordedSighting: Sendable {
    /// What the read found.
    let sighting: CredentialSighting
    /// When the read started, relative to the other reads of this process.
    let order: ReadOrder
}

/// The order in which credential reads started; a later read compares greater.
struct ReadOrder: Sendable, Comparable {
    /// The position; wrapping after 2^64 reads is not a concern for one process's lifetime.
    private let position: UInt64

    /// The position of the first read this process starts.
    static let first = ReadOrder(position: 0)

    /// The position of the next read.
    func successor() -> ReadOrder {
        ReadOrder(position: position &+ 1)
    }

    /// Orders by position.
    static func < (lhs: ReadOrder, rhs: ReadOrder) -> Bool { lhs.position < rhs.position }
}

/// A generation to announce and the streams it goes to, collected under the lock and yielded outside it.
private struct Announcement {
    /// The generation.
    let generation: CredentialGeneration
    /// The streams following the account.
    let followers: [TrackedStream<CredentialGeneration>.Continuation]
}
